import Foundation

// 030: one saved connection in use (research R2, R3; data-model.md `SFTPSession`). One signed-in `ssh -M -N`
// master; every listing or operation is a short `sftp -b -` client over it, at most four at a time.
// Event-driven: process exits, stdout lines, the control socket's appearance and askpass requests.

/// Who holds a connection open: a tab, an operation, a connect in progress.
public struct UserToken: Hashable, Sendable {
    public let raw: String
    public init(_ raw: String = UUID().uuidString) { self.raw = raw }
}

/// What the server offers beyond SFTP v3 (from the first client's output).
public struct ServerCapabilities: Sendable, Equatable {
    public var posixRename: Bool
    public var hardlink: Bool
    public var copyData: Bool

    public init(posixRename: Bool = false, hardlink: Bool = false, copyData: Bool = false) {
        self.posixRename = posixRename
        self.hardlink = hardlink
        self.copyData = copyData
    }

    /// Extension names anywhere in the lines (`posix-rename@openssh.com`, …).
    public static func parse(_ lines: [String]) -> ServerCapabilities {
        let text = lines.joined(separator: "\n")
        return ServerCapabilities(posixRename: text.contains("posix-rename@openssh.com"),
                                  hardlink: text.contains("hardlink@openssh.com"),
                                  copyData: text.contains("copy-data"))
    }
}

/// Where a connect is.
public enum ConnectPhase: Sendable, Equatable {
    case resolving
    case signingIn
    case waitingForUser(PromptKind)
    case starting
}

/// A connection's state (data-model.md `ConnectionState`).
public enum ConnectionState: Sendable, Equatable {
    case notConnected
    case connecting(ConnectPhase)
    case connected(home: String, capabilities: ServerCapabilities)
    case disconnected(RemoteError)
    case failed(RemoteError)

    public var isConnected: Bool { if case .connected = self { true } else { false } }
    public var isConnecting: Bool { if case .connecting = self { true } else { false } }
}

/// Answers prompts: the app's sheets and keychain (US4); a script in tests.
@MainActor
public protocol SessionPrompter: AnyObject {
    /// `attempt` counts prompts of the same family within one connect (2 = a saved password was rejected).
    func answer(_ prompt: PromptKind, attempt: Int, reply: @escaping @MainActor (AskPassReply) -> Void)
}

/// Fires once when a file appears in a folder (kqueue on the folder; no polling).
@MainActor
public protocol FileAppearanceWatcher: AnyObject {
    func watch(folder: String, file: String, onAppear: @escaping @MainActor () -> Void) -> Cancellable
}

@MainActor
public protocol Cancellable: AnyObject {
    func cancel()
}

/// The live watcher: a vnode source on the folder; each write event checks for the file.
@MainActor
public final class LiveFileAppearanceWatcher: FileAppearanceWatcher {
    public init() {}

    public func watch(folder: String, file: String, onAppear: @escaping @MainActor () -> Void) -> Cancellable {
        FolderEventWatch(folder: folder, file: file, onAppear: onAppear)
    }
}

@MainActor
private final class FolderEventWatch: Cancellable {
    private var source: DispatchSourceFileSystemObject?
    private var fired = false

    init(folder: String, file: String, onAppear: @escaping @MainActor () -> Void) {
        let fd = open(folder, O_EVTONLY | O_CLOEXEC)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .link], queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.fired, FileManager.default.fileExists(atPath: file) else { return }
                self.fired = true
                self.cancel()
                onAppear()
            }
        }
        source.setCancelHandler { close(fd) }
        self.source = source
        source.resume()
        // It may already be there (created between the start and the watch).
        if FileManager.default.fileExists(atPath: file) {
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, !self.fired else { return }
                    self.fired = true
                    self.cancel()
                    onAppear()
                }
            }
        }
    }

    func cancel() {
        source?.cancel()
        source = nil
    }
}

/// Holds an operation for a cancellation handler.
private final class OperationBox: @unchecked Sendable {
    @MainActor var operation: SFTPOperation?
}

/// A connect's outcome.
public struct ConnectResult: Sendable, Equatable {
    public let home: String
    /// Where the first listing goes: the Start in folder, else home.
    public let start: String
    /// The Start in folder as typed when it wasn't found (home is used; the pane says so).
    public let startFolderMissing: String?
}

/// One listing or operation (a client process, or waiting for a free slot).
@MainActor
public final class SFTPOperation {
    fileprivate let commands: [SFTPCommand]
    fileprivate let path: String?
    fileprivate let onLine: (String) -> Void
    fileprivate var onExit: ((Result<[String], RemoteError>) -> Void)?
    fileprivate var process: RunningProcess?
    fileprivate var lines: [String] = []
    /// The client's stderr at its end (the start script reads the server's extensions from it).
    fileprivate var stderr = ""
    /// Runs `sftp -vv` (the start script only).
    fileprivate var verbose = false
    fileprivate weak var session: SFTPSession?
    public private(set) var isFinished = false

    fileprivate init(commands: [SFTPCommand], path: String?, onLine: @escaping (String) -> Void,
                     onExit: @escaping (Result<[String], RemoteError>) -> Void) {
        self.commands = commands
        self.path = path
        self.onLine = onLine
        self.onExit = onExit
    }

    /// Stop: ends only this client (or takes it out of the queue). It finishes with `.cancelled`.
    public func cancel() {
        guard !isFinished else { return }
        if let process {
            process.cancel()
            finish(.failure(.cancelled))
        } else {
            session?.dequeue(self)
            finish(.failure(.cancelled))
        }
    }

    fileprivate func finish(_ result: Result<[String], RemoteError>) {
        guard !isFinished else { return }
        isFinished = true
        let callback = onExit
        onExit = nil
        callback?(result)
    }
}

@MainActor
public final class SFTPSession {
    public static let maxClients = 4

    public private(set) var connection: Connection
    public let paths: SessionPaths
    public private(set) var state: ConnectionState = .notConnected {
        didSet {
            guard state != oldValue else { return }
            // 031 R1: the probe's answer belongs to one connection; a new one probes again.
            if !state.isConnected { shell = .unknown }
            onStateChange?(state)
        }
    }
    /// 031 R1: whether this account gets a shell, probed once per connect (`probeShell`).
    public private(set) var shell: ShellAvailability = .unknown {
        didSet { if shell != oldValue { onShellChange?(shell) } }
    }
    public var onShellChange: ((ShellAvailability) -> Void)?
    public private(set) var resolved: SSHResolvedConfig?
    public private(set) var users: Set<UserToken> = []
    /// The live askpass token of the connect in progress (nil otherwise).
    public private(set) var askPassToken: String?
    public var onStateChange: ((ConnectionState) -> Void)?
    /// Called after a master ended while connected (the tabs show Disconnected).
    public var onDisconnect: ((RemoteError) -> Void)?

    private let runner: ProcessRunner
    var runnerForExec: ProcessRunner { runner }
    var environmentForExec: [String: String] { environment }
    var toolsForExec: SSHTools { tools }
    var currentGeneration: Int { masterGeneration }
    private let watcher: FileAppearanceWatcher
    private let askPassExecutable: String
    private let environment: [String: String]
    private let now: () -> Date
    private let calendar: Calendar
    private let makeToken: () -> String
    private let tools: SSHTools
    private let userHome: String

    private var master: RunningProcess?
    private var socketWatch: Cancellable?
    private var prompter: SessionPrompter?
    private var waiters: [CheckedContinuation<Result<ConnectResult, RemoteError>, Never>] = []
    private var attempts: [String: Int] = [:]
    private var cancelledByUser = false
    private var running: [SFTPOperation] = []
    private var queued: [SFTPOperation] = []
    private var lastResult: ConnectResult?
    private var masterStderr = ""
    /// Counts masters, so the exit of an old one (after a disconnect) is never taken for the current one's.
    private var masterGeneration = 0
    /// 031: `ssh` commands running over the master (ended with it).
    private var execs: [ExecHandle] = []
    private var probing = false

    public init(connection: Connection, paths: SessionPaths, askPassExecutable: String, runner: ProcessRunner,
                watcher: FileAppearanceWatcher, environment: [String: String], now: @escaping () -> Date = Date.init,
                calendar: Calendar = .current, makeToken: @escaping () -> String = SFTPSession.randomToken,
                tools: SSHTools = .system, home: String = SSHCommandLine.userHome) {
        self.tools = tools
        self.userHome = home
        self.connection = connection
        self.paths = paths
        self.askPassExecutable = askPassExecutable
        self.runner = runner
        self.watcher = watcher
        self.environment = environment
        self.now = now
        self.calendar = calendar
        self.makeToken = makeToken
    }

    /// 128 random bits as hex.
    public nonisolated static func randomToken() -> String {
        (0..<16).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
    }

    public var home: String? {
        if case .connected(let home, _) = state { return home }
        return nil
    }

    public var capabilities: ServerCapabilities? {
        if case .connected(_, let capabilities) = state { return capabilities }
        return nil
    }

    /// The facts messages are built from.
    public func context(path: String? = nil) -> RemoteErrorContext {
        RemoteErrorContext(connection, path: path, resolvedUser: resolved?.user)
    }

    /// Edits apply at the next connect (US3-8).
    public func update(_ connection: Connection) {
        guard connection.id == self.connection.id else { return }
        self.connection = connection
    }

    // MARK: Connect

    /// Signs in (or joins a connect in progress). Connected already: the same result at once.
    public func connect(prompter: SessionPrompter) async -> Result<ConnectResult, RemoteError> {
        if state.isConnected, let lastResult { return .success(lastResult) }
        return await withCheckedContinuation { continuation in
            waiters.append(continuation)
            if !state.isConnecting { begin(prompter: prompter) }
        }
    }

    private func begin(prompter: SessionPrompter) {
        self.prompter = prompter
        attempts = [:]
        cancelledByUser = false
        masterStderr = ""
        askPassToken = makeToken()
        state = .connecting(.resolving)
        var lines: [String] = []
        _ = runner.start(SSHCommandLine.resolve(connection, base: environment, tools: tools), stdin: nil,
                         onStdoutLine: { lines.append($0) },
                         onExit: { [weak self] exit in
                             guard let self, self.state == .connecting(.resolving) else { return }
                             guard exit.status == 0 else {
                                 return self.fail(SSHFailure.classify(stderr: exit.stderr, exitStatus: exit.status,
                                                                      context: self.context()))
                             }
                             self.resolved = SSHResolvedConfig.parse(lines.joined(separator: "\n"))
                             self.startMaster()
                         })
    }

    private func startMaster() {
        state = .connecting(.signingIn)
        unlink(paths.controlSocket)
        let socketName = (paths.controlSocket as NSString).lastPathComponent
        socketWatch = watcher.watch(folder: paths.runFolder, file: paths.runFolder + "/" + socketName) { [weak self] in
            self?.socketAppeared()
        }
        let askPass = AskPassEnv(executable: askPassExecutable, socket: paths.askPassSocket, token: askPassToken ?? "")
        let invocation = SSHCommandLine.master(connection, resolved: resolved ?? SSHResolvedConfig(), paths: paths,
                                               askPass: askPass, base: environment, tools: tools, home: userHome)
        masterGeneration += 1
        let generation = masterGeneration
        master = runner.start(invocation, stdin: nil, onStdoutLine: { _ in },
                              onExit: { [weak self] exit in
                                  guard let self, generation == self.masterGeneration else { return }
                                  self.masterExited(exit)
                              })
    }

    /// An askpass request for this session: false when its token isn't the live one (dropped).
    public func handle(_ request: AskPassRequest, reply: @escaping @MainActor (AskPassReply) -> Void) -> Bool {
        guard let token = askPassToken, request.token == token, state.isConnecting, let prompter else { return false }
        let kind = AskPassPrompt.classify(text: request.prompt, kind: request.kind, method: connection.auth)
        let attempt = (attempts[kind.family] ?? 0) + 1
        attempts[kind.family] = attempt
        state = .connecting(.waitingForUser(kind))
        prompter.answer(kind, attempt: attempt) { [weak self] answer in
            guard let self else { return reply(.cancel) }
            if case .connecting(.waitingForUser) = self.state { self.state = .connecting(.signingIn) }
            if answer == .cancel {
                self.cancelledByUser = true
                reply(.cancel)
                self.master?.terminate()
            } else {
                reply(answer)
            }
        }
        return true
    }

    private func socketAppeared() {
        socketWatch = nil
        guard state.isConnecting, !cancelledByUser else { return }
        state = .connecting(.starting)
        _ = runner.start(SSHCommandLine.check(paths: paths, host: connection.host, base: environment, tools: tools), stdin: nil,
                         onStdoutLine: { _ in },
                         onExit: { [weak self] exit in
                             guard let self, self.state == .connecting(.starting) else { return }
                             guard exit.status == 0 else {
                                 self.master?.terminate()
                                 return self.fail(SSHFailure.classify(stderr: exit.stderr, exitStatus: exit.status,
                                                                      context: self.context()))
                             }
                             self.runStartScript()
                         })
    }

    /// `pwd`, then the Start in folder (`-cd`: a missing one keeps the connection), `pwd` again, `version`.
    private func runStartScript() {
        let start = connection.startFolder.map { $0.trimmingCharacters(in: .whitespaces) }.flatMap { $0.isEmpty || $0 == "~" ? nil : $0 }
        var commands: [SFTPCommand] = [.pwd]
        if let start {
            // `~/x` is relative to the first folder, which is home.
            let target = start.hasPrefix("~/") ? String(start.dropFirst(2)) : start
            commands += [.ignoringErrors(.cd(target)), .pwd]
        }
        commands.append(.version)
        let box = OperationBox()
        let operation = SFTPOperation(commands: commands, path: start, onLine: { _ in }, onExit: { [weak self] result in
            guard let self, self.state == .connecting(.starting) else { return }
            let stderr = box.operation?.stderr ?? ""
            box.operation = nil
            let lines: [String]
            switch result {
            case .success(let output): lines = output
            case .failure(let error):
                self.master?.terminate()
                return self.fail(error)
            }
            let sections = SFTPBatch.sections(lines)
            let pwds = sections.filter { $0.command == "pwd" }.compactMap { Self.workingDirectory($0.lines) }
            guard let home = pwds.first else {
                self.master?.terminate()
                return self.fail(.noSFTP)
            }
            var startPath = home
            var missing: String?
            if let start {
                let expected = RemotePath.resolve(typed: start, current: home, home: home)
                let landed = pwds.count > 1 ? pwds[1] : home
                if expected != home, landed == home { missing = start } else { startPath = landed }
            }
            let capabilities = ServerCapabilities.parse(lines + stderr.split(separator: "\n").map(String.init))
            let result = ConnectResult(home: home, start: startPath, startFolderMissing: missing)
            self.lastResult = result
            self.askPassToken = nil
            self.state = .connected(home: home, capabilities: capabilities)
            self.resumeWaiters(.success(result))
            self.pump()
        })
        operation.session = self
        operation.verbose = true
        box.operation = operation
        launch(operation, tolerateFailure: true)
    }

    /// `Remote working directory: /home/deploy`.
    nonisolated static func workingDirectory(_ lines: [String]) -> String? {
        for line in lines {
            if let range = line.range(of: "Remote working directory: ") {
                // An empty answer is no folder (a broken server), not the folder "".
                let path = String(line[range.upperBound...])
                return path.isEmpty ? nil : path
            }
        }
        return nil
    }

    private func masterExited(_ exit: ProcessExit) {
        master = nil
        socketWatch?.cancel()
        socketWatch = nil
        masterStderr = exit.stderr
        switch state {
        case .connecting:
            if cancelledByUser {
                state = .notConnected
                askPassToken = nil
                resumeWaiters(.failure(.cancelled))
            } else {
                fail(SSHFailure.classify(stderr: exit.stderr, exitStatus: exit.status == 0 ? 255 : exit.status,
                                         context: context()))
            }
        case .connected:
            var error = SSHFailure.classify(stderr: exit.stderr, exitStatus: 255, context: context())
            if case .connection = error { error = .connectionLost }
            if case .failed = error { error = .connectionLost }
            dropOperations(error)
            state = .disconnected(error)
            lastResult = nil
            onDisconnect?(error)
        default:
            break
        }
    }

    private func fail(_ error: RemoteError) {
        askPassToken = nil
        socketWatch?.cancel()
        socketWatch = nil
        state = .failed(error)
        resumeWaiters(.failure(error))
    }

    private func resumeWaiters(_ result: Result<ConnectResult, RemoteError>) {
        let waiting = waiters
        waiters = []
        for waiter in waiting { waiter.resume(returning: result) }
    }

    // MARK: Users

    public func retain(_ token: UserToken) {
        users.insert(token)
    }

    /// The last user gone: the master ends (FR-003).
    public func release(_ token: UserToken) {
        guard users.remove(token) != nil, users.isEmpty else { return }
        disconnect()
    }

    /// Ends the master (SIGTERM) and every client; a connect in progress ends as cancelled.
    public func disconnect() {
        dropOperations(.cancelled)
        socketWatch?.cancel()
        socketWatch = nil
        lastResult = nil
        let wasConnecting = state.isConnecting
        askPassToken = nil
        if let master {
            master.terminate()
            self.master = nil
            // Its exit is the old generation's: ignored.
            masterGeneration += 1
        }
        if wasConnecting {
            cancelledByUser = true
            resumeWaiters(.failure(.cancelled))
        }
        state = .notConnected
    }

    // MARK: Operations

    /// Runs a script over the master; waits for a slot when four clients run. `onExit` gets the stdout lines
    /// or the error (with `path` in its message).
    @discardableResult
    public func run(_ commands: [SFTPCommand], path: String? = nil, onLine: @escaping (String) -> Void = { _ in },
                    onExit: @escaping (Result<[String], RemoteError>) -> Void) -> SFTPOperation {
        let operation = SFTPOperation(commands: commands, path: path, onLine: onLine, onExit: onExit)
        operation.session = self
        guard state.isConnected else {
            operation.finish(.failure(stateError))
            return operation
        }
        queued.append(operation)
        pump()
        return operation
    }

    private var stateError: RemoteError {
        switch state {
        case .disconnected(let error), .failed(let error): error
        default: .connectionLost
        }
    }

    /// Lists a folder: `cd` then `ls -lnaf`, parsed.
    @discardableResult
    public func listing(_ path: String, completion: @escaping (Result<SFTPListing, RemoteError>) -> Void) -> SFTPOperation {
        let folder = RemoteRef(connection: connection.id, path: path)
        return run([.cd(folder.path), .ls(nil)], path: folder.path) { [weak self] result in
            guard let self else { return completion(.failure(.cancelled)) }
            switch result {
            case .failure(let error):
                completion(.failure(error))
            case .success(let lines):
                let body = SFTPBatch.sections(lines).last { $0.command.hasPrefix("ls ") }?.lines ?? []
                completion(.success(SFTPListingParser.parse(lines: body, folder: folder, now: self.now(),
                                                            calendar: self.calendar)))
            }
        }
    }

    /// `listing` as async; task cancellation stops the client.
    public func list(_ path: String) async -> Result<SFTPListing, RemoteError> {
        let box = OperationBox()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                box.operation = listing(path) { continuation.resume(returning: $0) }
            }
        } onCancel: {
            Task { @MainActor in box.operation?.cancel() }
        }
    }

    /// How many clients run now (tests).
    public var runningCount: Int { running.count }
    public var queuedCount: Int { queued.count }

    fileprivate func dequeue(_ operation: SFTPOperation) {
        queued.removeAll { $0 === operation }
    }

    private func pump() {
        while running.count < Self.maxClients, !queued.isEmpty, state.isConnected {
            let operation = queued.removeFirst()
            launch(operation, tolerateFailure: false)
        }
    }

    private func launch(_ operation: SFTPOperation, tolerateFailure: Bool) {
        let script: String
        do {
            script = try SFTPBatch.script(operation.commands)
        } catch {
            if case .unusable(let name) = error { operation.finish(.failure(.unusableName(name))) }
            pump()
            return
        }
        running.append(operation)
        let invocation = SSHCommandLine.client(paths: paths, host: connection.host, base: environment, tools: tools,
                                               verbose: operation.verbose)
        operation.process = runner.start(invocation, stdin: Data(script.utf8), onStdoutLine: { [weak operation] line in
            guard let operation, !operation.isFinished else { return }
            operation.lines.append(line)
            operation.onLine(line)
        }, onExit: { [weak self, weak operation] exit in
            guard let self else { return }
            if let operation {
                self.running.removeAll { $0 === operation }
                operation.stderr = exit.stderr
                // Debug lines (`-vv`) never decide what went wrong.
                let exit = ProcessExit(status: exit.status, stderr: SFTPBatch.withoutDebugLines(exit.stderr),
                                       signalled: exit.signalled)
                if exit.status == 0, !tolerateFailure, SFTPBatch.isSoftFailure(stderr: exit.stderr) {
                    operation.finish(.failure(SSHFailure.classify(stderr: exit.stderr, exitStatus: exit.status,
                                                                  context: self.context(path: operation.path))))
                } else if exit.status == 0 || (tolerateFailure && !operation.lines.isEmpty) {
                    operation.finish(.success(operation.lines))
                } else {
                    operation.finish(.failure(SSHFailure.classify(stderr: exit.stderr, exitStatus: exit.status,
                                                                  context: self.context(path: operation.path))))
                }
            }
            self.pump()
        })
    }

    private func dropOperations(_ error: RemoteError) {
        let all = running + queued
        running = []
        queued = []
        let commands = execs
        execs = []
        for command in commands { command.cancel() }
        for operation in all {
            operation.process?.cancel()
            operation.finish(.failure(error))
        }
    }
}

extension SFTPOperation: Cancellable {}

/// 031: a running `ssh` exec (Stop ends it; it finishes as cancelled).
@MainActor
final class ExecHandle: Cancellable {
    var process: RunningProcess?
    var onExit: ((Result<ExecResult, RemoteError>) -> Void)?
    private(set) var isFinished = false

    func cancel() {
        guard !isFinished else { return }
        process?.cancel()
        finish(.failure(.cancelled))
    }

    func finish(_ result: Result<ExecResult, RemoteError>) {
        guard !isFinished else { return }
        isFinished = true
        let callback = onExit
        onExit = nil
        callback?(result)
    }
}

extension SFTPSession {
    /// 031: runs `command` in the server's shell over the master (`SSHCommandLine.exec`, research R1/R3). `ssh`'s
    /// own failure (status 255) is classified like a client's; any other status is the command's and comes back
    /// as a result. Ends with the master.
    @discardableResult
    public func exec(_ command: String, completion: @escaping (Result<ExecResult, RemoteError>) -> Void) -> Cancellable {
        let handle = ExecHandle()
        handle.onExit = completion
        guard state.isConnected else {
            handle.finish(.failure(.connectionLost))
            return handle
        }
        var lines: [String] = []
        let context = self.context()
        execs.append(handle)
        handle.process = runnerForExec.start(SSHCommandLine.exec(paths: paths, host: connection.host, command: command,
                                                                 base: environmentForExec, tools: toolsForExec),
                                             stdin: nil, onStdoutLine: { lines.append($0) },
                                             onExit: { [weak self, weak handle] exit in
            guard let handle else { return }
            self?.execs.removeAll { $0 === handle }
            if exit.status == 255 {
                var error = SSHFailure.classify(stderr: exit.stderr, exitStatus: exit.status, context: context)
                if case .failed = error { error = .connectionLost }
                handle.finish(.failure(error))
            } else {
                handle.finish(.success(ExecResult(status: exit.status, stdout: lines, stderr: exit.stderr)))
            }
        })
        return handle
    }

    /// 031 R1: asks once per connect whether the account gets a shell. No retry, no timer: a failed probe reads as
    /// SFTP only, a disconnect leaves it unknown.
    public func probeShell() {
        guard state.isConnected, shell == .unknown, !probing else { return }
        probing = true
        let generation = currentGeneration
        exec(RemoteShell.probeCommand) { [weak self] result in
            guard let self else { return }
            self.probing = false
            guard generation == self.currentGeneration, self.state.isConnected else { return }
            switch result {
            case .success(let output): self.shell = RemoteShell.probeVerdict(output)
            case .failure(.cancelled): break
            case .failure: self.shell = .sftpOnly
            }
        }
    }
}
