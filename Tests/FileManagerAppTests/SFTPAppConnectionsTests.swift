import AppKit
@testable import BrowserCore
@testable import FileManagerApp
@testable import SSHTestSupport
import Testing

// 030 follow-up (full SFTP test coverage, matrix rows 1–8, 14): managing saved connections through the window's own
// sheets: New / Edit Connection, Rename and groups, Duplicate, Delete, Import from ~/.ssh/config, Test connection.

@Suite("SFTP app: saved connections", .serialized) @MainActor
struct SFTPAppConnectionsTests {
    init() { TestApp.start() }

    private func label(_ key: String) -> String { L10n.tr(key) }

    /// The connections file as written on disk.
    private func file(_ rig: AppRig) throws -> String {
        try String(contentsOf: rig.state.appending(path: ConnectionsBook.fileName), encoding: .utf8)
    }

    /// The pane's Connections tab with the cursor on `id`.
    private func connectionsTab(_ rig: AppRig, cursor id: ConnectionID? = nil) -> PaneViewController {
        let pane = rig.controller.left
        _ = pane.tabs.showConnections()
        pane.activate()
        pane.connectionsList.show(rig.connections.list)
        if let id { pane.connectionsList.select(.connection(id)) }
        return pane
    }

    /// Fills the connection sheet for a key-file connection to `server` (no ~/.ssh/config).
    private func fillForServer(_ rig: AppRig, _ server: LocalSSHServer, name: String, port: Int? = nil) throws {
        try rig.sheets.type(name, labelled: label("sftp.sheet.name"))
        try rig.sheets.type("127.0.0.1", labelled: label("sftp.sheet.host"))
        try rig.sheets.type(String(port ?? server.port), labelled: label("sftp.sheet.port"))
        try rig.sheets.type(server.user, labelled: label("sftp.sheet.user"))
        try rig.sheets.segment(1, labelled: label("sftp.sheet.signInWith"))
        try rig.sheets.type(server.clientKey, labelled: label("sftp.sheet.keyFile"))
        // Advanced: never the developer's ~/.ssh/config.
        let advanced = try #require(rig.sheets.control(labelled: label("sftp.sheet.advanced")) as? NSButton)
        if advanced.state == .off { SheetDriver.press(advanced) }
        try rig.sheets.check(label("sftp.sheet.useConfig"), false)
    }

    // MARK: Rows 1, 2: New Connection

    @Test func newConnectionIsSaved() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        let rig = try AppRig(server: server)
        defer { rig.close(); ScreenGuard.expectNothingOnScreen() }
        _ = connectionsTab(rig)
        #expect(rig.perform(#selector(ConnectionCommands.newConnectionCommand(_:))))
        let sheet = try await rig.sheet()
        #expect(sheet.title == label("sftp.sheet.titleNew"))
        #expect(rig.sheets.button(label("sftp.sheet.save"))?.isEnabled == false, "nothing to save yet")
        try fillForServer(rig, server, name: "Build box")
        try rig.sheets.type("/srv/www", labelled: label("sftp.sheet.startIn"))
        rig.sheets.click(label("sftp.sheet.save"))
        try await rig.noSheet()

        let saved = try #require(rig.connections.list.connections.first { $0.name == "Build box" })
        #expect(saved.host == "127.0.0.1" && saved.port == server.port && saved.user == server.user)
        #expect(saved.auth == .keyFile(path: server.clientKey, savePassphrase: false))
        #expect(saved.startFolder == "/srv/www")
        #expect(saved.options.useSSHConfig == false)
        #expect(try file(rig).contains("Build box"), "written to the connections file")
        // Saved, not connected (FR-047).
        #expect(rig.connections.state(saved.id) == .notConnected)
    }

    @Test func typedPasswordGoesToTheKeychainOnly() async throws {
        let rig = try AppRig()
        defer { rig.close(); ScreenGuard.expectNothingOnScreen() }
        _ = connectionsTab(rig)
        rig.perform(#selector(ConnectionCommands.newConnectionCommand(_:)))
        try await rig.sheet()
        try rig.sheets.type("Web", labelled: label("sftp.sheet.name"))
        try rig.sheets.type("web.example.com", labelled: label("sftp.sheet.host"))
        try rig.sheets.type("deploy", labelled: label("sftp.sheet.user"))
        try rig.sheets.segment(0, labelled: label("sftp.sheet.signInWith"))
        try rig.sheets.type("hunter2-secret", labelled: label("sftp.sheet.password"))
        try rig.sheets.check(label("sftp.sheet.saveKeychain"), true)
        rig.sheets.click(label("sftp.sheet.save"))
        try await rig.noSheet()
        let saved = try #require(rig.connections.list.connections.first { $0.name == "Web" })
        #expect(saved.auth == .password(storage: .keychain))
        let key = ConnectionManager.passwordKey(saved)
        #expect(rig.secrets.read(key) == .found(Data("hunter2-secret".utf8)))
        #expect(!(try file(rig).contains("hunter2-secret")), "never in the connections file")
    }

    // MARK: Rows 3, 14: Edit Connection

    @Test func editMovesTheSavedPassword() async throws {
        let rig = try AppRig()
        defer { rig.close(); ScreenGuard.expectNothingOnScreen() }
        let connection = Connection(name: "Shop", host: "shop.example.com", user: "old", auth: .password(storage: .keychain))
        rig.save(connection)
        let oldKey = ConnectionManager.passwordKey(connection)
        try rig.secrets.write(Data("pw".utf8), for: oldKey)
        _ = connectionsTab(rig, cursor: connection.id)
        // File › Edit Connection… (⌥⌘E) on the Connections tab's cursor connection.
        #expect(rig.perform(#selector(ConnectionCommands.editConnectionCommand(_:))))
        let sheet = try await rig.sheet()
        #expect(sheet.title == label("sftp.sheet.titleEdit"))
        let user = try #require(rig.sheets.control(labelled: label("sftp.sheet.user")) as? NSTextField)
        #expect(user.stringValue == "old")
        try rig.sheets.type("new", labelled: label("sftp.sheet.user"))
        rig.sheets.click(label("sftp.sheet.save"))
        try await rig.noSheet()
        let saved = try #require(rig.connections.connection(connection.id))
        #expect(saved.user == "new")
        // FR-018: the password moved to the new keychain key.
        #expect(rig.secrets.read(ConnectionManager.passwordKey(saved)) == .found(Data("pw".utf8)))
        #expect(!rig.secrets.contains(oldKey))
    }

    @Test func askEveryTimeForgetsTheSavedPassword() async throws {
        let rig = try AppRig()
        defer { rig.close(); ScreenGuard.expectNothingOnScreen() }
        let connection = Connection(name: "Forget", host: "forget.example.com", user: "u", auth: .password(storage: .keychain))
        rig.save(connection)
        let key = ConnectionManager.passwordKey(connection)
        try rig.secrets.write(Data("pw".utf8), for: key)
        _ = connectionsTab(rig, cursor: connection.id)
        rig.perform(#selector(ConnectionCommands.editConnectionCommand(_:)))
        try await rig.sheet()
        try rig.sheets.check(label("sftp.sheet.askEveryTime"), true)
        rig.sheets.click(label("sftp.sheet.save"))
        try await rig.noSheet()
        #expect(rig.connections.connection(connection.id)?.auth == .password(storage: .ask))
        #expect(!rig.secrets.contains(key), "Ask every time removes the saved password")
    }

    // MARK: Row 4: groups, rename, move

    @Test func renameAndMoveIntoANewGroup() async throws {
        let rig = try AppRig()
        defer { rig.close(); ScreenGuard.expectNothingOnScreen() }
        let connection = Connection(name: "Old name", host: "h.example.com", user: "u", auth: .agent)
        rig.save(connection)
        let pane = connectionsTab(rig, cursor: connection.id)

        // F7: New group.
        rig.controller.connectionsAction(.newGroup, in: pane)
        try await rig.sheet()
        try rig.sheets.type("Work")
        rig.sheets.click(label("common.ok"))
        try await rig.noSheet()
        let group = try #require(rig.connections.list.groups.first { $0.name == "Work" })

        // F6: the name and the group in one sheet.
        rig.controller.connectionsAction(.rename(connection.id), in: pane)
        let sheet = try await rig.sheet()
        try rig.sheets.type("New name")
        let popUp = try #require(SheetDriver.views(NSPopUpButton.self, in: sheet.contentView).first)
        popUp.selectItem(withTitle: "Work")
        rig.sheets.click(label("common.rename"))
        try await rig.noSheet()
        let saved = try #require(rig.connections.connection(connection.id))
        #expect(saved.name == "New name" && saved.group == group.id)

        // A taken name is refused in the sheet (Rename dimmed).
        let other = Connection(name: "Taken", host: "t.example.com", user: "u", auth: .agent)
        rig.save(other)
        rig.controller.connectionsAction(.rename(connection.id), in: pane)
        try await rig.sheet()
        try rig.sheets.type("Taken")
        #expect(rig.sheets.button(label("common.rename"))?.isEnabled == false)
        rig.sheets.pressEscape()
        try await rig.noSheet()
        #expect(rig.connections.connection(connection.id)?.name == "New name")
    }

    // MARK: Row 5: Duplicate

    @Test func duplicateKeepsTheSettings() async throws {
        let rig = try AppRig()
        defer { rig.close(); ScreenGuard.expectNothingOnScreen() }
        let connection = Connection(name: "Twin", host: "twin.example.com", port: 2222, user: "u",
                                    auth: .keyFile(path: "/k", savePassphrase: false), startFolder: "/srv")
        rig.save(connection)
        let pane = connectionsTab(rig, cursor: connection.id)
        rig.controller.connectionsAction(.duplicate(connection.id), in: pane)
        let copies = rig.connections.list.connections.filter { $0.host == "twin.example.com" }
        #expect(copies.count == 2)
        let copy = try #require(copies.first { $0.id != connection.id })
        #expect(copy.name != "Twin" && copy.name.hasPrefix("Twin"))
        #expect(copy.port == 2222 && copy.user == "u" && copy.startFolder == "/srv" && copy.auth == connection.auth)
    }

    // MARK: Row 6: Delete

    @Test func deleteRemovesTheKeychainItem() async throws {
        let rig = try AppRig()
        defer { rig.close(); ScreenGuard.expectNothingOnScreen() }
        let connection = Connection(name: "Gone", host: "gone.example.com", user: "u", auth: .password(storage: .keychain))
        rig.save(connection)
        let key = ConnectionManager.passwordKey(connection)
        try rig.secrets.write(Data("pw".utf8), for: key)
        let pane = connectionsTab(rig, cursor: connection.id)
        rig.controller.connectionsAction(.delete(connection.id), in: pane)
        try await rig.sheet()
        // The keychain box is there, checked.
        let box = try #require(rig.sheets.buttons().first { $0.title == RemoteText.deleteKeychainBox([key]) })
        #expect(box.state == .on)
        rig.sheets.click(label("delete.button.delete"))
        try await rig.noSheet()
        #expect(rig.connections.connection(connection.id) == nil)
        #expect(!rig.secrets.contains(key))
        #expect(!(try file(rig).contains("Gone")))
    }

    @Test func deleteKeepsTheKeychainItemWhenUnchecked() async throws {
        let rig = try AppRig()
        defer { rig.close(); ScreenGuard.expectNothingOnScreen() }
        let connection = Connection(name: "Keep", host: "keep.example.com", user: "u", auth: .password(storage: .keychain))
        rig.save(connection)
        let key = ConnectionManager.passwordKey(connection)
        try rig.secrets.write(Data("pw".utf8), for: key)
        let pane = connectionsTab(rig, cursor: connection.id)
        rig.controller.connectionsAction(.delete(connection.id), in: pane)
        try await rig.sheet()
        try rig.sheets.check(RemoteText.deleteKeychainBox([key]), false)
        rig.sheets.click(label("delete.button.delete"))
        try await rig.noSheet()
        #expect(rig.connections.connection(connection.id) == nil)
        #expect(rig.secrets.contains(key))
    }

    // MARK: Row 7: Import from ~/.ssh/config

    @Test func importFillsTheSheetFromSSHG() async throws {
        let fake = try FakeSSH()
        defer { fake.remove() }
        let rig = try AppRig(fake: fake)
        defer { rig.close(); ScreenGuard.expectNothingOnScreen() }
        _ = connectionsTab(rig)
        rig.perform(#selector(ConnectionCommands.newConnectionCommand(_:)))
        let panel = try await rig.sheet()
        // The aliases come from the sheet's injectable list (the developer's real ~/.ssh/config is never read).
        let sheet = try #require(rig.controller.connectionSheet)
        sheet.configHosts = { [SSHConfigHost(alias: "fakehost", identityFile: nil, sourceFile: "/test/config")] }
        let popUp = try #require(SheetDriver.views(NSPopUpButton.self, in: panel.contentView)
            .first { $0.accessibilityLabel() == RemoteText.importTitle })
        let menu = try #require(popUp.menu)
        menu.delegate?.menuNeedsUpdate?(menu)
        let item = try #require(menu.items.first { $0.title == "fakehost" })
        NSApp.sendAction(try #require(item.action), to: item.target, from: item)
        // `ssh -G -- fakehost` ran (the fake answers user fake, port 22).
        try await rig.until("the fields to fill") {
            (rig.sheets.control(labelled: label("sftp.sheet.name")) as? NSTextField)?.stringValue == "fakehost"
        }
        #expect(fake.log.contains { $0.hasPrefix("-G -- fakehost") })
        #expect((rig.sheets.control(labelled: label("sftp.sheet.host")) as? NSTextField)?.stringValue == "fakehost",
                "an alias stays an alias (its own settings apply)")
        rig.sheets.click(label("sftp.sheet.save"))
        try await rig.noSheet()
        let saved = try #require(rig.connections.list.connections.first { $0.name == "fakehost" })
        #expect(saved.options.useSSHConfig)
    }

    // MARK: Row 8: Test connection

    @Test func testConnectionButtonAgainstTheServer() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        let rig = try AppRig(server: server)
        defer { rig.close(); ScreenGuard.expectNothingOnScreen() }
        _ = connectionsTab(rig)
        rig.perform(#selector(ConnectionCommands.newConnectionCommand(_:)))
        let panel = try await rig.sheet()
        try fillForServer(rig, server, name: "Tested")
        // The result line: the label straight in the sheet's column (the issue labels sit in rows).
        let result = try #require(SheetDriver.views(NSTextField.self, in: panel.contentView).first {
            !$0.isEditable && $0.isSelectable && ($0.superview as? NSStackView)?.orientation == .vertical
        })
        let testButton = try #require(rig.sheets.button(RemoteText.testButton))
        rig.sheets.click(RemoteText.testButton)
        try await rig.until("a test result") {
            testButton.title == RemoteText.testButton && !result.isHidden && result.stringValue != RemoteText.testing
        }
        #expect(result.textColor == .secondaryLabelColor, "succeeded: \(result.stringValue)")
        #expect(rig.connections.list.connections.isEmpty, "a test saves nothing")

        // A port nobody listens on: the failure, in red.
        try rig.sheets.type("1", labelled: label("sftp.sheet.port"))
        rig.sheets.click(RemoteText.testButton)
        try await rig.until("the failure") {
            testButton.title == RemoteText.testButton && result.stringValue != RemoteText.testing && result.textColor == .systemRed
        }
        #expect(!result.stringValue.isEmpty)
        rig.sheets.pressEscape()
        try await rig.noSheet()
        #expect(rig.connections.list.connections.isEmpty)
    }
}
