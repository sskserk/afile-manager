import AppKit
@testable import BrowserCore
@testable import FileManagerApp
@testable import SSHTestSupport
import Testing

/// A whole main window (both panes, menus' responders, coordinators) on an `OffscreenWindow`, with every bit of
/// state in a throwaway folder: session, favourites and connections files there, an in-memory secret store (never
/// the keychain), a throwaway HOME for `ssh`, and both panes on a temporary folder. Nothing connects unless a test
/// asks; nothing is shown.
///
///     let rig = try AppRig()
///     let pane = rig.controller.left
///     let server = try await rig.serverTab(in: pane, entries: [AppRig.file("a.txt")])
///     let menu = pane.menu(forRowForTesting: 0)
@MainActor
final class AppRig {
    let folder: URL
    let window = OffscreenWindow()
    let secrets: InMemorySecretStore
    let connections: ConnectionManager
    let controller: MainWindowController
    let sheets: SheetDriver
    /// The start folder of both panes (local).
    let start: URL
    /// The throwaway HOME `ssh` gets (its `.ssh/known_hosts` trusts the rig's server unless told not to).
    let home: URL
    /// The folder with the session, favourites and connections files.
    let state: URL
    /// The real server the rig's connections sign in to (nil: nothing connects).
    let server: LocalSSHServer?

    /// `files`: names created in the panes' start folder.
    ///
    /// With a `server` (030 follow-up, full SFTP coverage), the window's ConnectionManager is wired like
    /// App.swift's against that real local sshd: the askpass helper is the built app, `ssh` runs with a throwaway
    /// HOME (no agent, the developer's `~/.ssh` never read), secrets go to the in-memory store, and the run folder
    /// is in the temporary folder. `trustHost`: HOME's known_hosts already trusts the server. `tools`: another
    /// `ssh`/`sftp` (the fake one). `session`: the window's saved session (a relaunch); `state`: reuse another rig's
    /// state folder (its connections file); `secrets`: reuse another rig's secrets.
    /// `fake`: the fake `ssh`/`sftp` (FakeSSH.swift) instead of a server: its HOME and tools, the real askpass.
    init(files: [String] = [], server: LocalSSHServer? = nil, trustHost: Bool = true, tools: SSHTools = .system,
         fake: FakeSSH? = nil, session: SessionState? = nil, state reuse: URL? = nil,
         secrets reuseSecrets: InMemorySecretStore? = nil) throws {
        TestApp.start()
        self.server = server
        folder = URL(filePath: LocalSSHServer.canonical(NSTemporaryDirectory()), directoryHint: .isDirectory)
            .appending(path: "fm-app-tests-" + UUID().uuidString, directoryHint: .isDirectory)
        start = folder.appending(path: "start", directoryHint: .isDirectory)
        home = folder.appending(path: "home", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: start, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: home.appending(path: ".ssh"), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        for name in files { FileManager.default.createFile(atPath: start.appending(path: name).path, contents: Data()) }
        state = reuse ?? folder.appending(path: "state", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
        secrets = reuseSecrets ?? InMemorySecretStore()
        let book = reuse != nil ? ConnectionsBook.load(folder: state)
            : ConnectionsBook(list: ConnectionList(), store: FileSessionStore(folder: state, fileName: ConnectionsBook.fileName))
        if let fake {
            connections = ConnectionManager(book: book, secrets: secrets, environment: fake.environment,
                                            run: AppTempRun(base: LocalSSHServer.canonical(NSTemporaryDirectory())),
                                            askPassExecutable: LocalSSHServer.appExecutable ?? "/usr/bin/false",
                                            tools: fake.tools, home: fake.home)
        } else if let server {
            if trustHost {
                try (server.knownHostsLine + "\n").write(to: home.appending(path: ".ssh/known_hosts"), atomically: true,
                                                         encoding: .utf8)
            }
            // The run folder (control sockets) must fit the socket path limit: the temporary folder itself.
            connections = ConnectionManager(book: book, secrets: secrets,
                                            environment: LocalSSHServer.clientEnvironment(home: home.path),
                                            run: AppTempRun(base: LocalSSHServer.canonical(NSTemporaryDirectory())),
                                            askPassExecutable: LocalSSHServer.appExecutable ?? "/usr/bin/false",
                                            tools: tools, home: home.path)
        } else {
            connections = ConnectionManager(book: book, secrets: secrets,
                                            environment: ["HOME": home.path, "PATH": "/usr/bin:/bin"],
                                            run: AppTempRun(base: folder.path), askPassExecutable: "/usr/bin/false",
                                            tools: tools, home: home.path)
        }
        let favorites = FavoritesBook(list: FavoriteList(), store: FileSessionStore(folder: state, fileName: "favorites.json"))
        let saver = SessionSaver(store: FileSessionStore(folder: state), enabled: false)
        let pane = PaneSession(tabs: [TabSession(folder: start.path)], activeIndex: 0, home: start)
        controller = MainWindowController(session: session ?? SessionState(left: pane, right: pane), saver: saver,
                                          favorites: favorites, connections: connections, window: window)
        sheets = SheetDriver(host: window)
        // What the window types into its terminal (insertions) is kept here: no test starts the developer's shell.
        controller.shell.sendOverride = { [weak self] bytes in self?.typed.append(contentsOf: bytes) }
    }

    /// The bytes the window sent to its terminal's shell.
    var typed: [UInt8] = []

    deinit {
        let folder = folder
        try? FileManager.default.removeItem(at: folder)
    }

    /// Ends what is still up and stops what the window started (call at the end of a test).
    func close() {
        sheets.endAll()
        controller.shell.stop()
        connections.closeAll()
        connections.run.remove()
    }

    /// Waits (at most `seconds`) until `condition` holds; listings arrive on the main queue. Test code only.
    @discardableResult
    func wait(_ seconds: Double = 5, until condition: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while !condition() {
            if Date() > end { return false }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return true
    }

    // MARK: Server tabs

    /// Saves a connection (no secret; nothing connects).
    @discardableResult
    func addConnection(_ name: String = "Test server", host: String = "test.invalid") -> Connection {
        let connection = Connection(name: name, host: host, user: "tester", auth: .agent)
        connections.book.change { _ = $0.save(connection) }
        return connection
    }

    /// Turns `pane`'s active tab into a server tab showing `path` on `connection`, listed by a fake source (no
    /// process, no network) with `entries`, in the given state. `connected: false` shows a lost connection.
    @discardableResult
    func serverTab(in pane: PaneViewController, connection: Connection? = nil, path: String = "/srv",
                   entries: [Entry] = [], connected: Bool = true) async -> FakeFolderSource {
        let connection = connection ?? addConnection()
        let ref = RemoteRef(connection: connection.id, path: path)
        let source = FakeFolderSource(entries: { ref in entries.map { $0.moved(to: ref) } })
        pane.model.remoteSource = source
        await pane.tabs.openRemote(ref, newTab: false)?.value
        pane.model.setRemoteState(connected ? .connected(home: "/home/tester", capabilities: ServerCapabilities())
                                            : .disconnected(.connectionLost))
        return source
    }

    // MARK: Entries

    static func file(_ name: String, size: Int64 = 12, permissions: UInt16 = 0o644) -> Entry {
        Entry(url: URL(filePath: "/" + name), name: name, kind: .file, size: size, modified: Date(timeIntervalSince1970: 1_700_000_000),
              isHidden: name.hasPrefix("."), permissions: permissions)
    }

    static func folder(_ name: String, permissions: UInt16 = 0o755) -> Entry {
        Entry(url: URL(filePath: "/" + name, directoryHint: .isDirectory), name: name, kind: .folder, size: nil,
              modified: Date(timeIntervalSince1970: 1_700_000_000), isHidden: name.hasPrefix("."), permissions: permissions)
    }
}

extension Entry {
    /// The same entry inside a server folder (its URL as the pane would get it from SFTP).
    func moved(to ref: RemoteRef) -> Entry {
        let url = RemoteURL.make(RemoteRef(connection: ref.connection, path: RemotePath.appending(name, to: ref.path)))
        return Entry(url: url, name: name,
                     kind: kind, size: size, modified: modified, isHidden: isHidden, permissions: permissions)
    }
}

/// Lists server folders from memory, at once (the pane's `RemoteFolderSource`).
@MainActor
final class FakeFolderSource: RemoteFolderSource {
    private let entries: (RemoteRef) -> [Entry]
    private(set) var listed: [RemoteRef] = []

    init(entries: @escaping (RemoteRef) -> [Entry]) {
        self.entries = entries
    }

    func list(_ ref: RemoteRef, completion: @escaping @MainActor (Result<FolderListing, ListingError>) -> Void)
        -> Cancellable {
        listed.append(ref)
        completion(.success(FolderListing(folder: RemoteURL.make(ref), entries: entries(ref))))
        return Never_()
    }

    private final class Never_: Cancellable { func cancel() {} }
}
