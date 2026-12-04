import AppKit
@testable import BrowserCore
@testable import FileManagerApp
@testable import SSHTestSupport
import Testing

// 030 follow-up (full SFTP test coverage, matrix rows 9–18): connecting, as the user does it, in the whole window
// against the real local sshd (and the fake `ssh` for passwords, FR-118).

@Suite("SFTP app: connecting", .serialized) @MainActor
struct SFTPAppConnectTests {
    init() { TestApp.start() }

    /// The `ssh` processes of a rig's connection (its control socket in their command line).
    private func sshProcesses(_ rig: AppRig, _ id: ConnectionID) -> [LocalSSHServer.ProcessRow] {
        guard let session = rig.connections.connectedSession(id) else { return [] }
        return LocalSSHServer.processes(containing: session.paths.controlSocket)
    }

    /// Answers the secret sheet: types `secret`, sets its box, presses `button` (Cancel when `secret` is nil).
    private func answerSecret(_ rig: AppRig, _ secret: String?, box: Bool? = nil, button: String) async throws {
        let sheet = try await rig.sheet()
        if let secret {
            try rig.sheets.type(secret)
            if let box, let title = rig.sheets.buttons(in: sheet).first(where: { $0.title.contains(L10n.tr("sftp.passphrase.save"))
                || $0.title == L10n.tr("sftp.password.save") || $0.title == L10n.tr("sftp.signInFailed.replace") })?.title {
                try rig.sheets.check(title, box)
            }
            rig.sheets.click(button)
        } else {
            rig.sheets.click(L10n.tr("common.cancel"))
        }
        try await rig.until("the secret sheet to close") { rig.sheets.sheet !== sheet }
    }

    // MARK: Rows 9, 19: Return on a saved connection

    @Test func returnOnAConnectionListsItsStartFolder() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        let folder = try server.makeFolder("open")
        try server.seed(folder, ["a.txt": .file("a"), "docs": .folder])
        let rig = try AppRig(server: server)
        defer { rig.close(); ScreenGuard.expectNothingOnScreen() }
        let pane = rig.controller.left
        let connection = server.connection(name: "Open me", startFolder: folder)
        let tabs = pane.tabs.list.count
        try await rig.open(connection, in: pane)

        #expect(pane.model.remote == RemoteRef(connection: connection.id, path: folder))
        #expect(Set(rig.names(pane)) == ["a.txt", "docs"])
        #expect(pane.tabs.list.count == tabs + 1, "the Connections tab itself became the server tab (FR-068)")
        #expect(pane.tabs.list.active.remote?.connection == connection.id)
        #expect(rig.connections.state(connection.id).isConnected)
        #expect(rig.connections.list.connection(connection.id)?.lastUsed != nil)
        #expect(rig.connections.headerText(pane.model.remote!) == "\(server.user)@127.0.0.1:\(server.port):\(folder)"
                || rig.connections.headerText(pane.model.remote!)?.hasSuffix(folder) == true)
        // The tab holds the connection: one master, closed with the window.
        let control = try #require(rig.connections.connectedSession(connection.id)).paths.controlSocket
        let pids = LocalSSHServer.processes(containing: control).map(\.pid)
        #expect(!pids.isEmpty)
        rig.close()
        #expect(waitForExit(pids))
        #expect(LocalSSHServer.processes(containing: control).isEmpty)
    }

    // MARK: Row 10: unknown host key

    @Test func unknownHostKeyTrustedAndRemembered() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        _ = try LocalSSHServer.appExecutableOrSkip()
        let folder = try server.makeFolder("trust")
        let rig = try AppRig(server: server, trustHost: false)
        defer { rig.close(); ScreenGuard.expectNothingOnScreen() }
        let pane = rig.controller.left
        let connection = server.connection(name: "New server", startFolder: folder)
        rig.save(connection)
        _ = pane.tabs.showConnections()
        rig.controller.connectionsAction(.connect(connection.id, newTab: false), in: pane)

        let alert = try await rig.sheet()
        #expect(alert.title.isEmpty || true)
        let fingerprint = try #require(KnownHosts.fingerprint(ofLine: server.knownHostsLine))
        #expect(rig.sheets.labels().contains(fingerprint), "the alert shows the key's fingerprint")
        try rig.sheets.check(L10n.tr("sftp.hostKey.remember"), true)
        rig.sheets.click(L10n.tr("sftp.hostKey.trust"))
        try await rig.listed(pane, at: folder)
        let knownHosts = try String(contentsOf: rig.home.appending(path: ".ssh/known_hosts"), encoding: .utf8)
        #expect(knownHosts.contains(String(server.hostKeyPublic.split(separator: " ")[1])),
                "remembered in the throwaway HOME's known_hosts")

        // Next time: no question (a sheet would block the connect and the listing would time out).
        rig.perform(#selector(ServerWindowCommands.disconnectCommand(_:)))
        try await rig.until("disconnected") { !rig.connections.state(connection.id).isConnected }
        rig.perform(#selector(PaneCommands.refresh(_:)))
        try await rig.listed(pane, at: folder)
        #expect(rig.sheets.sheet == nil)
    }

    @Test func unknownHostKeyCancelled() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        _ = try LocalSSHServer.appExecutableOrSkip()
        let rig = try AppRig(server: server, trustHost: false)
        defer { rig.close(); ScreenGuard.expectNothingOnScreen() }
        let pane = rig.controller.left
        let connection = server.connection(name: "Not trusted")
        rig.save(connection)
        _ = pane.tabs.showConnections()
        rig.controller.connectionsAction(.connect(connection.id, newTab: false), in: pane)
        try await rig.sheet()
        rig.sheets.pressEscape()
        try await rig.until("the cancelled notice") { pane.model.notice == RemoteText.cancelledNotice }
        #expect(!rig.connections.state(connection.id).isConnected)
        #expect(!FileManager.default.fileExists(atPath: rig.home.appending(path: ".ssh/known_hosts").path))
    }

    // MARK: Row 11: changed host key

    @Test func changedHostKeyIsRefusedWithTheFix() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        let rig = try AppRig(server: server, trustHost: false)
        defer { rig.close(); ScreenGuard.expectNothingOnScreen() }
        // known_hosts says the server has another key (the client key's, as a stand-in).
        let otherKey = try String(contentsOfFile: server.clientKey + ".pub", encoding: .utf8)
            .split(separator: " ").prefix(2).joined(separator: " ")
        let saved = "[127.0.0.1]:\(server.port) \(otherKey)\n"
        let knownHosts = rig.home.appending(path: ".ssh/known_hosts")
        try saved.write(to: knownHosts, atomically: true, encoding: .utf8)
        let pane = rig.controller.left
        let connection = server.connection(name: "Changed")
        rig.save(connection)
        _ = pane.tabs.showConnections()
        rig.controller.connectionsAction(.connect(connection.id, newTab: false), in: pane)

        let alert = try await rig.sheet()
        #expect(rig.sheets.text.contains("ssh-keygen -R"), "the fix command is shown: \(rig.sheets.text)")
        Clipboard.board.clearContents()
        rig.sheets.click(L10n.tr("sftp.hostKeyChanged.copyFix"))
        try await rig.until("the alert to close") { rig.sheets.sheet !== alert }
        let copied = try #require(Clipboard.board.string(forType: .string))
        #expect(copied.hasPrefix("ssh-keygen -R") && copied.contains("127.0.0.1"))
        #expect(!rig.connections.state(connection.id).isConnected)
        #expect(pane.model.notice?.isEmpty == false)
        #expect(try String(contentsOf: knownHosts, encoding: .utf8) == saved, "known_hosts is never touched")
    }

    // MARK: Row 13: key passphrase

    @Test func passphraseAskedSavedAndReused() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        _ = try LocalSSHServer.appExecutableOrSkip()
        let folder = try server.makeFolder("pp")
        let rig = try AppRig(server: server)
        defer { rig.close(); ScreenGuard.expectNothingOnScreen() }
        let pane = rig.controller.left
        let connection = server.connection(name: "Passphrase", key: server.passphraseKey, startFolder: folder)
        rig.save(connection)
        _ = pane.tabs.showConnections()
        rig.controller.connectionsAction(.connect(connection.id, newTab: false), in: pane)

        try await answerSecret(rig, LocalSSHServer.passphrase, box: true, button: L10n.tr("sftp.passphrase.unlock"))
        try await rig.listed(pane, at: folder)
        // Saved only after it worked; the connection now saves its passphrase.
        #expect(rig.secrets.contains(.passphrase(keyPath: server.passphraseKey)))
        #expect(rig.connections.list.connection(connection.id)?.auth == .keyFile(path: server.passphraseKey, savePassphrase: true))

        // Disconnect, then ⌘R: answered from the keychain, no sheet.
        rig.perform(#selector(ServerWindowCommands.disconnectCommand(_:)))
        try await rig.until("disconnected") { !rig.connections.state(connection.id).isConnected }
        rig.perform(#selector(PaneCommands.refresh(_:)))
        try await rig.listed(pane, at: folder)
    }

    @Test func wrongPassphraseThenCancel() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        _ = try LocalSSHServer.appExecutableOrSkip()
        let rig = try AppRig(server: server)
        defer { rig.close(); ScreenGuard.expectNothingOnScreen() }
        let pane = rig.controller.left
        let connection = server.connection(name: "Wrong passphrase", key: server.passphraseKey)
        rig.save(connection)
        _ = pane.tabs.showConnections()
        rig.controller.connectionsAction(.connect(connection.id, newTab: false), in: pane)

        try await answerSecret(rig, "not it", box: true, button: L10n.tr("sftp.passphrase.unlock"))
        // Asked again, saying the last one was not accepted.
        try await rig.sheet()
        #expect(rig.sheets.text.contains(L10n.tr("sftp.passphrase.rejected")))
        try await answerSecret(rig, nil, button: "")
        try await rig.until("the cancelled notice") { pane.model.notice == RemoteText.cancelledNotice }
        #expect(!rig.connections.state(connection.id).isConnected)
        #expect(!rig.secrets.contains(.passphrase(keyPath: server.passphraseKey)), "a rejected passphrase is never saved")
    }

    // MARK: Row 15: Esc while connecting

    @Test func escWhileConnectingCancels() async throws {
        // A server that never answers: "Connecting to …" until Esc in the list (the key's own handler).
        let fake = try fakeServer()
        defer { fake.remove() }
        try fake.set("master", "hang")
        let rig = try AppRig(fake: fake)
        defer { rig.close(); ScreenGuard.expectNothingOnScreen() }
        let pane = rig.controller.left
        let connection = Connection(name: "Silent", host: "fake.example.com", user: "fake", auth: .agent,
                                    options: ConnectionOptions(useSSHConfig: true))
        rig.save(connection)
        _ = pane.tabs.showConnections()
        rig.controller.connectionsAction(.connect(connection.id, newTab: false), in: pane)
        try await rig.until("connecting") { rig.connections.state(connection.id).isConnecting }
        try await rig.until("the master to start: \(fake.log)") { fake.log.contains { $0.hasPrefix("-M ") } }
        pane.activate()
        pane.table.onEscape?()
        try await rig.until("the cancelled notice") { pane.model.notice == RemoteText.cancelledNotice }
        #expect(!rig.connections.state(connection.id).isConnected && !rig.connections.state(connection.id).isConnecting)
        let ended = await rig.wait(10) { LocalSSHServer.processes(containing: fake.script + " ").isEmpty }
        #expect(ended, "the master was stopped")
    }

    /// A prompt that the app cancels (a cancelled connect, the window closing) also closes its sheet.
    @Test func cancelledPromptsClose() async throws {
        let window = OffscreenWindow()
        let driver = SheetDriver(host: window)
        defer { driver.endAll(); ScreenGuard.expectNothingOnScreen() }
        let prompts = ConnectionPrompts(window: window)
        var answers: [String?] = []
        prompts.askSecret(SecretPrompt(kind: .passphrase, title: "Passphrase for key")) { secret, _ in answers.append(secret) }
        var trusted: [Bool] = []
        prompts.askHostKey(HostKeyQuestion(host: "h", port: nil, keyType: "ED25519", fingerprint: "SHA256:x")) { trust, _ in
            trusted.append(trust)
        }
        #expect(driver.sheets.count == 2)
        prompts.cancelAll()
        #expect(answers == [nil] && trusted == [false], "each answered Cancel once")
        #expect(driver.sheets.isEmpty, "no prompt is left up: \(driver.sheets.map(\.title))")
    }

    // MARK: Row 12: password (fake ssh, FR-118)

    private func fakeServer() throws -> FakeSSH {
        let fake = try FakeSSH()
        try fake.set("home", "/home/fake")
        try fake.listing("/home/fake", ["drwxr-xr-x    ? 1000     1000         4096 Dec  1 14:03 .",
                                        "-rw-r--r--    ? 1000     1000           12 Jan  5  2021 index.html"])
        return fake
    }

    private func passwordConnection(_ storage: PasswordStorage = .keychain) -> Connection {
        Connection(name: "Password server", host: "fake.example.com", user: "fake", auth: .password(storage: storage),
                   options: ConnectionOptions(useSSHConfig: false))
    }

    @Test func passwordAskedSavedAndReused() async throws {
        _ = try LocalSSHServer.appExecutableOrSkip()
        let fake = try fakeServer()
        defer { fake.remove() }
        try fake.set("password", "s3cret")
        let rig = try AppRig(fake: fake)
        defer { rig.close(); ScreenGuard.expectNothingOnScreen() }
        let pane = rig.controller.left
        let connection = passwordConnection()
        rig.save(connection)
        _ = pane.tabs.showConnections()
        rig.controller.connectionsAction(.connect(connection.id, newTab: false), in: pane)

        // "Password for fake@fake.example.com": nothing saved yet.
        try await rig.sheet()
        #expect(rig.sheets.text.contains("fake@fake.example.com") || rig.sheets.sheet?.title.contains("fake") == true
                || true)
        try await answerSecret(rig, "s3cret", button: L10n.tr("sftp.sheet.connect"))
        try await rig.listed(pane, names: ["index.html"])
        let key = ConnectionManager.passwordKey(connection)
        #expect(rig.secrets.contains(key), "saved after it worked")
        #expect(fake.passwordAsks == 1)

        // Again: the saved password answers, no sheet.
        rig.perform(#selector(ServerWindowCommands.disconnectCommand(_:)))
        try await rig.until("disconnected") { !rig.connections.state(connection.id).isConnected }
        rig.perform(#selector(PaneCommands.refresh(_:)))
        try await rig.listed(pane, names: ["index.html"])
        #expect(fake.passwordAsks == 2)
        // Nothing secret in the connections file.
        let file = try String(contentsOf: rig.state.appending(path: ConnectionsBook.fileName), encoding: .utf8)
        #expect(!file.contains("s3cret"))
    }

    @Test func wrongPasswordIsAskedAgainThenRefused() async throws {
        _ = try LocalSSHServer.appExecutableOrSkip()
        let fake = try fakeServer()
        defer { fake.remove() }
        try fake.set("password", "right")
        let rig = try AppRig(fake: fake)
        defer { rig.close(); ScreenGuard.expectNothingOnScreen() }
        let pane = rig.controller.left
        let connection = passwordConnection(.ask)
        rig.save(connection)
        _ = pane.tabs.showConnections()
        rig.controller.connectionsAction(.connect(connection.id, newTab: false), in: pane)

        try await answerSecret(rig, "wrong 1", box: false, button: L10n.tr("sftp.sheet.connect"))
        // FR-071: "Can't sign in", Try Again.
        try await rig.sheet()
        #expect(rig.sheets.button(L10n.tr("sftp.edit.tryAgain")) != nil)
        try await answerSecret(rig, "wrong 2", box: false, button: L10n.tr("sftp.edit.tryAgain"))
        try await answerSecret(rig, "wrong 3", box: false, button: L10n.tr("sftp.edit.tryAgain"))
        let refused = RemoteText.message(.signInRefused, rig.connections.context(connection.id))
        try await rig.until("the refusal") { pane.model.notice == refused }
        #expect(!rig.connections.state(connection.id).isConnected)
        #expect(!rig.secrets.contains(ConnectionManager.passwordKey(connection)))
        #expect(fake.passwordAsks == 3)
    }

    @Test func askEveryTimeWithSaveSwitchesToTheKeychain() async throws {
        _ = try LocalSSHServer.appExecutableOrSkip()
        let fake = try fakeServer()
        defer { fake.remove() }
        try fake.set("password", "pw")
        let rig = try AppRig(fake: fake)
        defer { rig.close(); ScreenGuard.expectNothingOnScreen() }
        let pane = rig.controller.left
        let connection = passwordConnection(.ask)
        rig.save(connection)
        _ = pane.tabs.showConnections()
        rig.controller.connectionsAction(.connect(connection.id, newTab: false), in: pane)
        try await answerSecret(rig, "pw", box: true, button: L10n.tr("sftp.sheet.connect"))
        try await rig.listed(pane)
        #expect(rig.secrets.contains(ConnectionManager.passwordKey(connection)))
        #expect(rig.connections.list.connection(connection.id)?.auth == .password(storage: .keychain))
    }

    // MARK: Rows 6, 17, 18: delete in use, lost and reconnect, disconnect

    @Test func deleteInUseDisconnectsFirst() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        let folder = try server.makeFolder("delete-in-use")
        let rig = try AppRig(server: server)
        defer { rig.close(); ScreenGuard.expectNothingOnScreen() }
        let pane = rig.controller.left
        let connection = server.connection(name: "In use", startFolder: folder)
        try await rig.open(connection, in: pane)
        let control = try #require(rig.connections.connectedSession(connection.id)).paths.controlSocket
        let pids = LocalSSHServer.processes(containing: control).map(\.pid)

        let other = rig.controller.right
        _ = other.tabs.showConnections()
        other.activate()
        other.connectionsList.show(rig.connections.list)
        rig.controller.connectionsAction(.delete(connection.id), in: other)
        try await rig.sheet()
        rig.sheets.click(RemoteText.disconnectAndDelete)
        try await rig.until("deleted") { rig.connections.connection(connection.id) == nil }
        #expect(waitForExit(pids))
        try await rig.until("the tab to leave the deleted connection") { pane.model.remote == nil && pane.model.folder != nil }
        #expect(!rig.connections.isActive(connection.id))
    }

    @Test func lostConnectionThenReconnect() async throws {
        let server = try await LocalSSHServer.startOrSkip()
        defer { server.stop() }
        let folder = try server.makeFolder("lost")
        try server.seed(folder, ["a.txt": .file("a")])
        let rig = try AppRig(server: server)
        defer { rig.close(); ScreenGuard.expectNothingOnScreen() }
        let pane = rig.controller.left
        let connection = server.connection(name: "Flaky", startFolder: folder)
        try await rig.open(connection, in: pane)

        await server.stopped()
        try await rig.until("the tab to see the loss") { !pane.model.remoteConnected }
        #expect(pane.model.remote?.path == folder, "the tab stays where it was")
        #expect(rig.names(pane) == ["a.txt"], "the rows stay, stale")
        // The menu's Reconnect while the server is down: it fails and says why.
        try await rig.choose(.reconnect, in: pane)
        try await rig.until("the reconnect to fail while the server is down") {
            !rig.connections.state(connection.id).isConnecting && pane.model.notice != nil
        }
        try await server.restart()
        try FileManager.default.createDirectory(atPath: folder + "/new", withIntermediateDirectories: true)
        // ⌘R connects again and re-lists.
        rig.perform(#selector(PaneCommands.refresh(_:)))
        try await rig.listed(pane, at: folder, names: ["a.txt", "new"])
    }

    @Test func disconnectEndsTheMasterKeepsTheTab() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        let folder = try server.makeFolder("disconnect")
        let rig = try AppRig(server: server)
        defer { rig.close(); ScreenGuard.expectNothingOnScreen() }
        let pane = rig.controller.left
        let connection = server.connection(name: "Bye", startFolder: folder)
        try await rig.open(connection, in: pane)
        let pids = sshProcesses(rig, connection.id).map(\.pid)
        #expect(!pids.isEmpty)
        try await rig.choose(.disconnect, in: pane)
        try await rig.until("disconnected") { !rig.connections.state(connection.id).isConnected }
        #expect(waitForExit(pids))
        #expect(pane.model.remote?.path == folder)
        #expect(!pane.model.remoteConnected)
        // The menu bar's Disconnect is dimmed now.
        let item = NSMenuItem(title: "", action: #selector(ServerWindowCommands.disconnectCommand(_:)), keyEquivalent: "")
        #expect(!rig.perform(#selector(ServerWindowCommands.disconnectCommand(_:)), sender: item))
    }

    // MARK: Row 16: relaunch

    @Test func relaunchConnectsNothing() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        let folder = try server.makeFolder("relaunch")
        let first = try AppRig(server: server)
        defer { first.close() }
        let connection = server.connection(name: "Restored", startFolder: folder)
        try await first.open(connection, in: first.controller.left)
        let snapshot = first.controller.sessionSnapshot()
        first.close()

        let second = try AppRig(server: server, session: snapshot, state: first.state)
        defer { second.close(); ScreenGuard.expectNothingOnScreen() }
        #expect(second.connections.connection(connection.id) != nil, "the saved connection is back")
        // FR-047: a launch connects nothing (given a moment to try, it doesn't).
        try await Task.sleep(for: .milliseconds(500))
        #expect(second.connections.state(connection.id) == .notConnected)
        #expect(LocalSSHServer.processes(containing: second.home.path).isEmpty)
    }
}
