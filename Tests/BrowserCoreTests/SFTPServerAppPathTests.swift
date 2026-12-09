import Foundation
import Testing
@testable import BrowserCore
@testable import SSHTestSupport

// 030 T125 (FR-101): the app's own path when the user opens a saved connection, against a real server:
// MainWindowController.connect's sequence over the real ConnectionManager (askpass socket, prompt rules, run
// folder), then a pane lists the start folder through it, F3 downloads, and closing cleans up.

@Suite("SFTP real server: app path") @MainActor
struct SFTPServerAppPathTests {
    /// A ConnectionManager wired like App.swift's, with test paths instead of the user's.
    @MainActor
    final class AppRig {
        let folder: String
        let home: String
        let book: ConnectionsBook
        let manager: ConnectionManager
        let model: PaneModel
        let tabs: PaneTabs
        let sheets = SheetScript()

        init(server: LocalSSHServer, connection: Connection, trustHost: Bool) throws {
            folder = LocalSSHServer.canonical(NSTemporaryDirectory()) + "/afa-" + LocalSSHServer.randomTag(6)
            home = folder + "/home"
            try FileManager.default.createDirectory(atPath: home + "/.ssh", withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try FileManager.default.createDirectory(atPath: folder + "/state", withIntermediateDirectories: true)
            if trustHost {
                try (server.knownHostsLine + "\n").write(toFile: home + "/.ssh/known_hosts", atomically: true, encoding: .utf8)
            }
            book = ConnectionsBook(list: ConnectionList(connections: [connection]),
                                   store: FileSessionStore(folder: URL(filePath: folder + "/state"), fileName: ConnectionsBook.fileName))
            manager = ConnectionManager(book: book, secrets: InMemorySecretStore(),
                                        environment: LocalSSHServer.clientEnvironment(home: home),
                                        run: AppTempRun(base: folder),
                                        askPassExecutable: LocalSSHServer.appExecutable ?? "/usr/bin/false", home: home)
            model = PaneModel(side: .left, startFolder: URL(filePath: folder, directoryHint: .isDirectory), watchFolders: false)
            tabs = PaneTabs(model: model)
            model.remoteSource = manager
        }

        /// MainWindowController.connect(_:in:newTab:oneTimePassword:) from the Connections tab (in the tab).
        func open(_ id: ConnectionID) async -> Result<ConnectResult, RemoteError> {
            let connection = manager.connection(id)!
            let hold = UserToken()
            let start = connection.startFolder.flatMap { $0.hasPrefix("/") ? $0 : nil } ?? "/"
            await tabs.openRemote(RemoteRef(connection: id, path: start), newTab: false)?.value
            model.setRemoteState(.connecting(.resolving))
            let result = await manager.connect(id, ui: sheets, oneTimePassword: nil, hold: hold)
            defer { manager.release(hold, of: id) }
            if case .success(let connected) = result {
                await tabs.openRemote(RemoteRef(connection: id, path: connected.start), newTab: false)?.value
                model.setRemoteState(manager.state(id))
            }
            manager.tabsUse(tabs.connectionsInUse)
            return result
        }

        var names: [String] { model.rows.compactMap(\.entry).map(\.name).sorted() }

        func close() {
            manager.closeAll()
            try? FileManager.default.removeItem(atPath: folder)
        }
    }

    @Test func openASavedConnectionAndBrowse() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        let folder = try server.makeFolder("app")
        try server.seed(folder, ["docs/readme.txt": .file("read me"), "photo.jpg": .bytes(2048), "link": .link("docs")])
        let connection = server.connection(name: "App path", startFolder: folder)
        let app = try AppRig(server: server, connection: connection, trustHost: true)
        defer { app.close() }

        let result = await within(30) { await app.open(connection.id) }
        guard case .success(let connected)? = result else {
            Issue.record("open failed: \(String(describing: result))\n\(server.logText.suffix(1500))")
            return
        }
        #expect(connected.start == folder)
        #expect(app.model.remote == RemoteRef(connection: connection.id, path: folder))
        #expect(app.model.remoteConnected)
        #expect(app.names == ["docs", "link", "photo.jpg"])
        #expect(app.model.notice == nil)
        #expect(app.manager.state(connection.id).isConnected)
        // The tab holds the connection after the connect's own hold ended.
        #expect(app.manager.connectedSession(connection.id)?.users.isEmpty == false)
        // The last-used date was recorded.
        #expect(app.book.list.connection(connection.id)?.lastUsed != nil)

        // Return on a folder, on a link to a folder, then back up.
        let docs = try #require(app.model.rows.firstIndex { $0.entry?.name == "docs" })
        app.model.moveCursor(to: docs)
        await app.model.openCursorRow()?.value
        #expect(app.model.remote?.path == folder + "/docs")
        #expect(app.names == ["readme.txt"])
        await app.model.goToParent()?.value
        #expect(app.model.remote?.path == folder)
        let link = try #require(app.model.rows.firstIndex { $0.entry?.name == "link" })
        app.model.moveCursor(to: link)
        await app.model.openCursorRow()?.value
        #expect(app.model.remote?.path == folder + "/link")
        #expect(app.names == ["readme.txt"])

        // F3: the download into the run folder's private copy folder.
        let copyFolder = try app.manager.makeCopyFolder()
        let local = copyFolder.appending(path: "readme.txt")
        let downloaded: Result<Void, RemoteError>? = await within(20) {
            await withCheckedContinuation { continuation in
                _ = app.manager.download(RemoteRef(connection: connection.id, path: folder + "/docs/readme.txt"), to: local) {
                    continuation.resume(returning: $0)
                }
            }
        }
        #expect((try? downloaded?.get()) != nil, "\(String(describing: downloaded))")
        #expect(try String(contentsOf: local, encoding: .utf8) == "read me")

        // Closing the window: no ssh left, the manager's items are gone; quit (042) removes the run folder.
        let session = try #require(app.manager.connectedSession(connection.id))
        let control = session.paths.controlSocket
        let runFolder = session.paths.runFolder
        let pids = LocalSSHServer.processes(containing: control).map(\.pid)
        app.manager.closeAll()
        #expect(waitForExit(pids))
        #expect(LocalSSHServer.processes(containing: control).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: control))
        #expect(!FileManager.default.fileExists(atPath: runFolder + "/files"))
        #expect(FileManager.default.fileExists(atPath: runFolder + "/" + AppTempRun.lockName))
        app.manager.run.remove()
        #expect(!FileManager.default.fileExists(atPath: runFolder))
    }

    @Test func firstConnectAsksForTheHostKeyAndRemembersIt() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        _ = try LocalSSHServer.appExecutableOrSkip()
        let folder = try server.makeFolder("trust")
        let connection = server.connection(name: "Trust", startFolder: folder)
        let app = try AppRig(server: server, connection: connection, trustHost: false)
        defer { app.close() }
        app.sheets.trust = true
        app.sheets.remember = true
        let first = await within(30) { await app.open(connection.id) }
        guard case .success? = first else {
            Issue.record("first open: \(String(describing: first))")
            return
        }
        #expect(app.sheets.hostKeyQuestions.count == 1)
        #expect(app.sheets.hostKeyQuestions.first?.fingerprint == KnownHosts.fingerprint(ofLine: server.knownHostsLine))
        // Remember: the key went to the (throwaway) HOME's known_hosts, never the developer's.
        let remembered = try String(contentsOfFile: app.home + "/.ssh/known_hosts", encoding: .utf8)
        #expect(remembered.contains(String(server.hostKeyPublic.split(separator: " ")[1])))

        // Next time: no question.
        app.manager.closeAll()
        let second = await within(30) { await app.open(connection.id) }
        guard case .success? = second else {
            Issue.record("second open: \(String(describing: second))")
            return
        }
        #expect(app.sheets.hostKeyQuestions.count == 1)
    }

    @Test func notTrustedLeavesThePaneNotConnected() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        _ = try LocalSSHServer.appExecutableOrSkip()
        let connection = server.connection(name: "Refuse")
        let app = try AppRig(server: server, connection: connection, trustHost: false)
        defer { app.close() }
        app.sheets.trust = false
        let result = await within(30) { await app.open(connection.id) }
        #expect(result == .failure(.cancelled))
        #expect(!app.manager.state(connection.id).isConnected)
        #expect(!FileManager.default.fileExists(atPath: app.home + "/.ssh/known_hosts"))
    }

    @Test func passphraseKeyThroughTheSheetsAndKeychainRules() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        _ = try LocalSSHServer.appExecutableOrSkip()
        let folder = try server.makeFolder("ppapp")
        let connection = server.connection(name: "Key with passphrase", key: server.passphraseKey, startFolder: folder)
        let app = try AppRig(server: server, connection: connection, trustHost: true)
        defer { app.close() }
        // The sheet is answered with "Save the passphrase in my keychain" on.
        app.sheets.secret = { _ in (LocalSSHServer.passphrase, true) }
        let result = await within(30) { await app.open(connection.id) }
        guard case .success? = result else {
            Issue.record("open: \(String(describing: result))")
            return
        }
        #expect(app.sheets.secretPrompts.map(\.kind) == [.passphrase])
        // Saved only after it worked, and the connection now saves its passphrase.
        #expect(app.manager.secrets.contains(.passphrase(keyPath: server.passphraseKey)))
        #expect(app.book.list.connection(connection.id)?.auth == .keyFile(path: server.passphraseKey, savePassphrase: true))
        // Next connect: from the store, no sheet.
        app.manager.closeAll()
        let again = await within(30) { await app.open(connection.id) }
        guard case .success? = again else {
            Issue.record("second open: \(String(describing: again))")
            return
        }
        #expect(app.sheets.secretPrompts.count == 1)
    }

    @Test func testConnectionButtonReportsSuccessAndFailure() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        let connection = server.connection(name: "Sheet test")
        let app = try AppRig(server: server, connection: connection, trustHost: true)
        defer { app.close() }
        let ok = await within(30) { await app.manager.test(connection, ui: app.sheets, oneTimePassword: nil) }
        #expect(ok?.ok == true, "\(String(describing: ok))")
        var broken = connection
        broken.port = 1
        let failed = await within(30) { await app.manager.test(broken, ui: app.sheets, oneTimePassword: nil) }
        #expect(failed?.ok == false)
        #expect(failed?.text.isEmpty == false)
    }
}
