import Foundation

/// 030: the connections the window uses (data-model.md; research R2, R3, R7, R10). Owns the saved list,
/// one `SFTPSession` per connection in use, the run folder and the askpass socket, and lists server folders
/// for the panes. Nothing connects except `connect`, which runs only on a user command (FR-047).
///
/// AppKit-free, so it lives in BrowserCore and the real-server tests drive the app's own connect path (FR-101). The
/// app passes its keychain store and its run's temporary folder (042); tests pass an in-memory store, their own
/// environment, run folder, askpass program and home folder (FR-102).
@MainActor
public final class ConnectionManager: RemoteFolderSource {
    public let book: ConnectionsBook
    public let secrets: SecretStore
    private let runner: ProcessRunner
    private let watcher: FileAppearanceWatcher
    private let environment: [String: String]
    /// 042: the run whose folder holds the sockets, known_hosts files and temporary copies.
    public let run: AppTempRun
    private let askPassExecutable: String
    private let tools: SSHTools
    private let home: String
    private var sessions: [ConnectionID: SFTPSession] = [:]
    private var runFolder: String?
    private var askPassSocket: String?
    private var askPassServer: AskPassServer?
    /// The sheet's Test connection in progress (its own session, never shared with the tabs).
    private var currentTest: ConnectionTest?
    /// The token every tab of a connection shares (the tabs are counted by the window).
    private static let tabsToken = UserToken("tabs")

    /// A connection's state changed (the panes showing it redraw).
    public var onStateChange: ((ConnectionID, ConnectionState) -> Void)?
    /// A connection ended while connected (FR-032): its tabs turn stale.
    public var onDisconnect: ((ConnectionID, RemoteError) -> Void)?
    /// 031 R1: the shell probe answered (the function key bar redraws its ⇧F5).
    public var onShellChange: ((ConnectionID, ShellAvailability) -> Void)?

    public init(book: ConnectionsBook, secrets: SecretStore, runner: ProcessRunner = LiveProcessRunner(),
                watcher: FileAppearanceWatcher = LiveFileAppearanceWatcher(),
                environment: [String: String] = ProcessInfo.processInfo.environment,
                run: AppTempRun,
                askPassExecutable: String = Bundle.main.executablePath ?? CommandLine.arguments[0],
                tools: SSHTools = .system, home: String = SSHCommandLine.userHome) {
        self.book = book
        self.secrets = secrets
        self.runner = runner
        self.watcher = watcher
        self.environment = environment
        self.run = run
        self.askPassExecutable = askPassExecutable
        self.tools = tools
        self.home = home
    }

    public var list: ConnectionList { book.list }
    public func connection(_ id: ConnectionID) -> Connection? { book.list.connection(id) }

    public func state(_ id: ConnectionID) -> ConnectionState {
        sessions[id]?.state ?? .notConnected
    }

    public func context(_ id: ConnectionID, path: String? = nil) -> RemoteErrorContext {
        if let session = sessions[id] { return session.context(path: path) }
        guard let connection = connection(id) else { return RemoteErrorContext(name: "?", host: "?", path: path) }
        return RemoteErrorContext(connection, path: path)
    }

    /// The `user@host:/path` the header shows (the resolved user when the connection has none).
    public func headerText(_ ref: RemoteRef) -> String? {
        guard let connection = connection(ref.connection) else { return nil }
        return RemoteText.headerText(connection, path: ref.path, resolvedUser: sessions[ref.connection]?.resolved?.user)
    }

    // MARK: Keychain keys

    /// The keychain key of a connection's password: its host, its User field and its port as saved.
    public static func passwordKey(_ connection: Connection) -> SecretKey {
        ConnectionList.passwordKey(connection)
    }

    // MARK: Connecting

    /// Signs in (prompting through `ui`), then records the last-used date, a remembered host key and a
    /// secret the user chose to save, only after success (FR-017, FR-019, FR-049). `oneTimePassword`: the
    /// password typed in the sheet for an "Ask every time" connection.
    ///
    /// A successful connect keeps holding the connection until the caller's `release(hold)`, after the tab
    /// that shows it took it over (else the master would end in between); a failed one holds nothing.
    public func connect(_ id: ConnectionID, ui: PromptPresenter, oneTimePassword: String? = nil, hold: UserToken)
        async -> Result<ConnectResult, RemoteError>
    {
        guard let connection = connection(id) else { return .failure(.failed("")) }
        let session: SFTPSession
        do {
            session = try self.session(for: connection)
        } catch {
            return .failure(.failed(""))
        }
        session.update(connection)
        if session.state.isConnected {
            session.retain(hold)
            if case .success(let result) = await session.connect(prompter: Self.noPrompts) { return .success(result) }
            session.release(hold)
        }
        // T077: a key file that can't be read or a missing agent fails before `ssh` starts.
        if !session.state.isConnecting, let problem = PreConnectCheck.problem(connection, environment: environment) {
            return .failure(problem)
        }
        session.retain(hold)
        let prompter = PromptPolicy(connection: connection, secrets: secrets, ui: ui,
                                    oneTimePassword: oneTimePassword.map { Data($0.utf8) })
        let result = await session.connect(prompter: prompter)
        if case .success = result {
            // 031 R1: one probe per connect, over the master just made.
            session.probeShell()
            book.change { $0.touch(id, at: Date()) }
            if prompter.remember, let resolved = session.resolved {
                let target = KnownHosts.firstUserFile(resolved: resolved, useConfig: connection.options.useSSHConfig,
                                                      privateFile: session.paths.knownHostsFile, home: home)
                _ = try? KnownHosts.appendAccepted(from: URL(filePath: session.paths.knownHostsFile), to: target)
            }
            prompter.commit()
            if prompter.switchToKeychain || prompter.savePassphrase {
                book.change { list in
                    guard var saved = list.connection(id) else { return }
                    switch saved.auth {
                    case .password where prompter.switchToKeychain: saved.auth = .password(storage: .keychain)
                    case .keyFile(let path, _) where prompter.savePassphrase: saved.auth = .keyFile(path: path, savePassphrase: true)
                    default: break
                    }
                    list.save(saved)
                }
            }
        }
        prompter.wipe()
        if case .failure = result { session.release(hold) }
        return result
    }

    /// FR-068: Cancel / Esc while connecting: the master ends and the connect finishes as cancelled.
    public func cancelConnect(_ id: ConnectionID) {
        guard let session = sessions[id], session.state.isConnecting else { return }
        session.disconnect()
    }

    /// FR-079 Disconnect: the connection ends for every tab on it (they stay, not connected).
    public func disconnect(_ id: ConnectionID) {
        sessions[id]?.disconnect()
    }

    /// The live session of a connected connection (transfers run their scripts on it).
    public func connectedSession(_ id: ConnectionID) -> SFTPSession? {
        guard let session = sessions[id], session.state.isConnected else { return nil }
        return session
    }

    /// 031 R1: whether the connection's account gets a shell (unknown until its probe answered).
    public func shell(_ id: ConnectionID) -> ShellAvailability {
        guard let session = sessions[id], session.state.isConnected else { return .unknown }
        return session.shell
    }

    /// The `user` a connection signs in as (its User, else what `ssh -G` resolved).
    public func resolvedUser(_ id: ConnectionID) -> String? { sessions[id]?.resolved?.user }

    /// Ends a connect's hold: the tabs have taken the connection over, or nothing uses it and it ends.
    public func release(_ hold: UserToken, of id: ConnectionID) {
        sessions[id]?.release(hold)
    }

    private static let noPrompts = NoPrompts()

    private final class NoPrompts: SessionPrompter {
        func answer(_ prompt: PromptKind, attempt: Int, reply: @escaping @MainActor (AskPassReply) -> Void) {
            reply(.cancel)
        }
    }

    /// The tabs of the window show these connections: they stay open; every other one ends (FR-003).
    public func tabsUse(_ ids: Set<ConnectionID>) {
        for (id, session) in sessions {
            if ids.contains(id) {
                if session.state.isConnected || session.state.isConnecting { session.retain(Self.tabsToken) }
            } else {
                session.release(Self.tabsToken)
            }
        }
    }

    /// Window close and quit: every master ends, the askpass socket closes and this manager's items in the run
    /// folder (sockets, known_hosts files, temporary copies) are removed. The run folder itself is the app's (042).
    public func closeAll() {
        currentTest?.stop()
        currentTest = nil
        for session in sessions.values { session.disconnect() }
        askPassServer?.close()
        askPassServer = nil
        if let runFolder { Self.removeOwnItems(in: runFolder) }
        runFolder = nil
        askPassSocket = nil
        sessions = [:]
    }

    // MARK: Sessions and the run folder

    private func session(for connection: Connection) throws -> SFTPSession {
        if let existing = sessions[connection.id] { return existing }
        let folder = try ensureRunFolder()
        try ensureAskPassServer(folder: folder)
        let paths = try SessionPaths(runFolder: folder, tag: Self.randomTag(6), askPassSocket: askPassSocket ?? "")
        let session = SFTPSession(connection: connection, paths: paths,
                                  askPassExecutable: askPassExecutable,
                                  runner: runner, watcher: watcher, environment: environment, tools: tools, home: home)
        let id = connection.id
        session.onStateChange = { [weak self] state in self?.onStateChange?(id, state) }
        session.onDisconnect = { [weak self] error in self?.onDisconnect?(id, error) }
        session.onShellChange = { [weak self] shell in self?.onShellChange?(id, shell) }
        sessions[id] = session
        return session
    }

    private func ensureRunFolder() throws -> String {
        if let runFolder { return runFolder }
        let folder = try run.folder()
        runFolder = folder
        return folder
    }

    /// The items this manager makes in the run folder: `c-*` control sockets, `k-*` known_hosts files, the `a-*`
    /// askpass socket and `files/` (temporary copies). The shell's `sh-*` hooks are not its own.
    static func removeOwnItems(in folder: String) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
        for name in names where name == "files" || ["c-", "k-", "a-"].contains(where: { name.hasPrefix($0) }) {
            try? FileManager.default.removeItem(atPath: folder + "/" + name)
        }
    }

    private func ensureAskPassServer(folder: String) throws {
        guard askPassServer == nil else { return }
        let socket = folder + "/a-" + Self.randomTag(6)
        askPassServer = try AskPassServer(socketPath: socket) { [weak self] request, reply in
            guard let self else { return false }
            for session in self.sessions.values where session.askPassToken == request.token {
                return session.handle(request, reply: reply)
            }
            if let test = self.currentTest?.session, test.askPassToken == request.token {
                return test.handle(request, reply: reply)
            }
            return false
        }
        askPassSocket = socket
    }

    /// A private folder for one temporary copy: `<run>/files/<6>` (0700, FR-042).
    public func makeCopyFolder() throws -> URL {
        let files = try ensureRunFolder() + "/files"
        let folder = files + "/" + Self.randomTag(6)
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        chmod(files, 0o700)
        return URL(filePath: folder, directoryHint: .isDirectory)
    }

    public static func randomTag(_ count: Int) -> String {
        let alphabet = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
        return String((0..<count).map { _ in alphabet.randomElement()! })
    }

    // MARK: RemoteFolderSource

    public func list(_ ref: RemoteRef, completion: @escaping @MainActor (Result<FolderListing, ListingError>) -> Void)
        -> Cancellable {
        guard let session = sessions[ref.connection], session.state.isConnected else {
            let error = notConnectedError(ref.connection)
            let context = context(ref.connection, path: ref.path)
            DispatchQueue.main.async { MainActor.assumeIsolated { completion(.failure(.remote(error, context))) } }
            return Done()
        }
        let operation = session.listing(ref.path) { [weak session] result in
            switch result {
            case .success(let listing):
                completion(.success(FolderListing(folder: RemoteURL.make(ref), entries: listing.entries)))
            case .failure(let error):
                let context = session?.context(path: ref.path) ?? RemoteErrorContext(name: "", host: "", path: ref.path)
                completion(.failure(.remote(error, context)))
            }
        }
        return OperationHandle(operation)
    }

    private func notConnectedError(_ id: ConnectionID) -> RemoteError {
        switch sessions[id]?.state {
        case .disconnected(let error)?, .failed(let error)?: error
        default: .connectionLost
        }
    }

    /// Downloads one file to `local` (F3). The connection is held until it ends.
    public func download(_ ref: RemoteRef, to local: URL, completion: @escaping @MainActor (Result<Void, RemoteError>) -> Void)
        -> Cancellable? {
        guard let session = sessions[ref.connection], session.state.isConnected else {
            completion(.failure(notConnectedError(ref.connection)))
            return nil
        }
        let hold = UserToken()
        session.retain(hold)
        let operation = session.run([.get(ref.path, local.path(percentEncoded: false))], path: ref.path) { [weak session] result in
            session?.release(hold)
            switch result {
            case .success: completion(.success(()))
            case .failure(let error): completion(.failure(error))
            }
        }
        return OperationHandle(operation)
    }

    private final class Done: Cancellable {
        func cancel() {}
    }

    private final class OperationHandle: Cancellable {
        let operation: SFTPOperation
        init(_ operation: SFTPOperation) { self.operation = operation }
        func cancel() { operation.cancel() }
    }

    // MARK: Launch housekeeping (research R3)

    /// Leftovers of a run that ended without removing its folder (a crash): each control socket's master is told
    /// to exit (`ssh -O exit`, the socket only: no network), then the run folder, with its temporary copies and
    /// terminal hooks, is removed. 042: only `afm` and `/private/tmp` are looked at, never the temp folder itself.
    public static func cleanUpStaleRuns(_ folders: [URL] = AppTempHousekeeping.staleRunFolders(),
                                        runner: ProcessRunner = LiveProcessRunner()) {
        let base = ProcessInfo.processInfo.environment
        for folder in folders {
            let sockets = SFTPHousekeeping.controlSockets(in: folder)
            var pending = sockets.count
            guard pending > 0 else {
                try? FileManager.default.removeItem(at: folder)
                continue
            }
            for socket in sockets {
                _ = runner.start(SSHCommandLine.exitStale(socket: socket.path(percentEncoded: false), base: base), stdin: nil,
                                 onStdoutLine: { _ in }, onExit: { _ in
                                     pending -= 1
                                     if pending == 0 { try? FileManager.default.removeItem(at: folder) }
                                 })
            }
        }
    }
}

extension ConnectionManager {
    /// The sheet's Save (FR-011, FR-012, US4-1): the connection goes to the connections file, a typed
    /// password or passphrase to the keychain when the user chose to save it, and an item no longer wanted
    /// ("Ask every time") is removed. Nothing secret is ever written anywhere else.
    public func save(_ draft: ConnectionDraft) -> Connection? {
        guard list.validate(draft).isEmpty else { return nil }
        let old = draft.id.flatMap { list.connection($0) }
        let connection = draft.connection(keeping: old)
        let typed = draft.password.map { !$0.isEmpty } ?? false
        // FR-018 / FR-012: a changed host, user or port moves the saved password; "Ask every time" removes it
        // (unless another connection still uses the same item).
        let steps = SecretMove.plan(old: old, new: connection, typedPassword: typed, others: list.connections)
        book.change { $0.save(connection) }
        secrets.apply(steps)
        switch connection.auth {
        case .password(.keychain):
            if let password = draft.password, !password.isEmpty {
                try? secrets.write(Data(password.utf8), for: Self.passwordKey(connection))
            }
        case .password(.ask):
            break
        case .keyFile(let path, let save):
            if save, let passphrase = draft.passphrase, !passphrase.isEmpty {
                try? secrets.write(Data(passphrase.utf8), for: .passphrase(keyPath: path))
            }
        case .agent:
            break
        }
        return list.connection(connection.id) ?? connection
    }

    /// Whether the keychain has the connection's password or passphrase (the sheet's placeholders). Only the
    /// item's existence is looked up, so macOS asks nothing.
    public func hasSavedSecret(_ connection: Connection) -> (password: Bool, passphrase: Bool) {
        switch connection.auth {
        case .password(.keychain):
            return (secrets.contains(Self.passwordKey(connection)), false)
        case .keyFile(let path, true):
            return (false, secrets.contains(.passphrase(keyPath: path)))
        default:
            return (false, false)
        }
    }

    // MARK: Managing (US3)

    /// Whether a tab or a connect uses the connection now (edit note, delete question).
    public func isActive(_ id: ConnectionID) -> Bool {
        let state = state(id)
        return state.isConnected || state.isConnecting
    }

    /// The keychain items deleting `ids` would remove that exist (US3-6, US3-7).
    public func existingSecrets(deleting ids: Set<ConnectionID>) -> [SecretKey] {
        list.removableSecrets(deleting: ids).filter { secrets.contains($0) }
    }

    /// "Disconnect and Delete": the connection's master ends and its session is forgotten.
    public func forget(_ id: ConnectionID) {
        sessions[id]?.disconnect()
        sessions[id] = nil
    }

    /// Deletes connections (and a group), then the keychain items the user chose to remove.
    public func delete(_ ids: Set<ConnectionID>, group: GroupID? = nil, removing keys: [SecretKey]) {
        for id in ids { forget(id) }
        book.change { list in
            if let group { list.deleteGroup(group) }
            for id in ids { list.delete(id) }
        }
        for key in keys { secrets.delete(key) }
    }

    /// Import (T070): `ssh -G -- alias`, which reads the config and never connects. Nil when it fails.
    public func resolve(alias: String) async -> SSHResolvedConfig? {
        await withCheckedContinuation { continuation in
            var lines: [String] = []
            _ = runner.start(SSHCommandLine.resolve(alias: alias, base: environment, tools: tools), stdin: nil,
                             onStdoutLine: { lines.append($0) },
                             onExit: { exit in
                                 continuation.resume(returning: exit.status == 0
                                     ? SSHResolvedConfig.parse(lines.joined(separator: "\n")) : nil)
                             })
        }
    }

    /// Test connection (T071, FR-014): the sheet's values through the same path as a real connect, prompts
    /// included (as child sheets of the connection sheet). Returns the inline result. Only a host key the user
    /// chose to remember is kept; a typed password and the "Save" boxes of prompts are never stored, and the
    /// connections file is not touched.
    public func test(_ connection: Connection, ui: PromptPresenter, oneTimePassword: String?) async -> (text: String, ok: Bool) {
        currentTest?.stop()
        let session: SFTPSession
        do {
            let folder = try ensureRunFolder()
            try ensureAskPassServer(folder: folder)
            let paths = try SessionPaths(runFolder: folder, tag: Self.randomTag(6), askPassSocket: askPassSocket ?? "")
            session = SFTPSession(connection: connection, paths: paths,
                                  askPassExecutable: askPassExecutable,
                                  runner: runner, watcher: watcher, environment: environment, tools: tools, home: home)
        } catch {
            return (RemoteText.message(.failed(""), RemoteErrorContext(connection)), false)
        }
        let test = ConnectionTest(session: session)
        currentTest = test
        let prompter = PromptPolicy(connection: connection, secrets: secrets, ui: ui,
                                    oneTimePassword: oneTimePassword.map { Data($0.utf8) })
        let result = await test.run(prompter: prompter)
        if case .success = result, prompter.remember, let resolved = session.resolved {
            let target = KnownHosts.firstUserFile(resolved: resolved, useConfig: connection.options.useSSHConfig,
                                                  privateFile: session.paths.knownHostsFile, home: home)
            _ = try? KnownHosts.appendAccepted(from: URL(filePath: session.paths.knownHostsFile), to: target)
        }
        prompter.wipe()
        if currentTest === test { currentTest = nil }
        let ok = if case .success = result { true } else { false }
        return (ConnectionTest.text(result, context: session.context()), ok)
    }

    /// Stop (the sheet's Test button while testing, Cancel, window close).
    public func stopTest() {
        currentTest?.stop()
    }
}
