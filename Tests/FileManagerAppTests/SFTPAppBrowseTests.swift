import AppKit
@testable import BrowserCore
@testable import FileManagerApp
@testable import SSHTestSupport
import Testing

// 030 follow-up (full SFTP test coverage, matrix rows 19–26): browsing a server tab in the whole window against the
// real local sshd: listing, Return / `..`, hidden files, sorting, quick search, the function key bar.

@Suite("SFTP app: browsing", .serialized) @MainActor
struct SFTPAppBrowseTests {
    init() { TestApp.start() }

    // MARK: Rows 19, 20: list, Return on a folder and a link, `..`

    @Test func navigateFoldersLinksAndBack() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        let folder = try server.makeFolder("browse")
        try server.seed(folder, ["docs/readme.txt": .file("read me"), "docs/sub": .folder, "photo.jpg": .bytes(2048),
                                 "to-docs": .link("docs"), "with space.txt": .file("s"), "ünïcode.txt": .file("u")])
        let rig = try AppRig(server: server)
        defer { rig.close(); ScreenGuard.expectNothingOnScreen() }
        let pane = rig.controller.left
        let connection = server.connection(name: "Browse", startFolder: folder)
        try await rig.open(connection, in: pane)
        #expect(Set(rig.names(pane)) == ["docs", "photo.jpg", "to-docs", "with space.txt", "ünïcode.txt"])
        let ref = try #require(pane.model.remote)
        #expect(rig.connections.headerText(ref) == "\(server.user)@127.0.0.1:\(folder)")
        let photo = try rig.entry("photo.jpg", in: pane)
        #expect(photo.size == 2048 && photo.kind == .file)
        // A link's target kind isn't in an SFTP listing: shown as a link, Return tries the folder first.
        #expect(try rig.entry("to-docs", in: pane).kind.isLink)

        // Return on a folder.
        try rig.cursor(on: "docs", in: pane)
        rig.perform(#selector(ItemCommands.openItem(_:)))
        try await rig.listed(pane, at: folder + "/docs", names: ["readme.txt", "sub"])
        // `..` (the first row): back, the cursor on the folder we came from.
        pane.model.moveCursor(to: 0)
        #expect(pane.model.cursorRow?.entry == nil, "row 0 is ..")
        rig.perform(#selector(ItemCommands.openItem(_:)))
        try await rig.listed(pane, at: folder)
        #expect(pane.model.cursorRow?.entry?.name == "docs")
        // Return on a link to a folder: into it, by its own path.
        try rig.cursor(on: "to-docs", in: pane)
        rig.perform(#selector(ItemCommands.openItem(_:)))
        try await rig.listed(pane, at: folder + "/to-docs", names: ["readme.txt", "sub"])
        // ⌘↑ (Enclosing Folder).
        rig.perform(#selector(PaneCommands.goToEnclosingFolder(_:)))
        try await rig.listed(pane, at: folder)
    }

    // MARK: Row 21: `..` at the root

    @Test func parentOfTheRootIsTheConnectionsTab() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        let rig = try AppRig(server: server)
        defer { rig.close(); ScreenGuard.expectNothingOnScreen() }
        let pane = rig.controller.left
        let connection = server.connection(name: "Root", startFolder: "/")
        try await rig.open(connection, in: pane)
        #expect(pane.model.remote?.path == "/")
        pane.model.moveCursor(to: 0)
        #expect(pane.model.cursorRow?.entry == nil, "the root has a .. row (it leads to the Connections tab)")
        rig.perform(#selector(ItemCommands.openItem(_:)))
        try await rig.until("the Connections tab") { pane.model.showsConnections }
        #expect(pane.model.remote == nil)
        // The connection stays up only while a tab shows it.
        try await rig.until("the connection to end with its last tab") { !rig.connections.isActive(connection.id) }
    }

    // MARK: Rows 23, 24: hidden files and sorting

    @Test func hiddenFilesToggle() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        let folder = try server.makeFolder("hidden")
        try server.seed(folder, [".env": .file("x"), "shown.txt": .file("y")])
        let rig = try AppRig(server: server)
        defer {
            // The setting is the window's; leave it as it was.
            rig.close()
            ScreenGuard.expectNothingOnScreen()
        }
        let pane = rig.controller.left
        try await rig.open(server.connection(name: "Hidden", startFolder: folder), in: pane)
        let startShown = rig.names(pane).contains(".env")
        rig.perform(#selector(WindowCommands.toggleHiddenFiles(_:)))
        try await rig.listed(pane, names: startShown ? ["shown.txt"] : [".env", "shown.txt"])
        rig.perform(#selector(WindowCommands.toggleHiddenFiles(_:)))
        try await rig.listed(pane, names: startShown ? [".env", "shown.txt"] : ["shown.txt"])
    }

    @Test func sortBySizeAndBack() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        let folder = try server.makeFolder("sort")
        try server.seed(folder, ["a-big": .bytes(3000), "b-small": .bytes(10), "c-mid": .bytes(500)])
        let rig = try AppRig(server: server)
        defer { rig.close(); ScreenGuard.expectNothingOnScreen() }
        let pane = rig.controller.left
        try await rig.open(server.connection(name: "Sort", startFolder: folder), in: pane)
        rig.perform(#selector(PaneCommands.sortByName(_:)))
        let byName = rig.names(pane)
        #expect(byName == ["a-big", "b-small", "c-mid"] || byName == ["c-mid", "b-small", "a-big"])
        rig.perform(#selector(PaneCommands.sortBySize(_:)))
        let bySize = rig.names(pane)
        #expect(bySize == ["a-big", "c-mid", "b-small"] || bySize == ["b-small", "c-mid", "a-big"], "\(bySize)")
        rig.perform(#selector(PaneCommands.sortByName(_:)))
        #expect(Set(rig.names(pane)) == ["a-big", "b-small", "c-mid"])
        #expect(pane.model.sort.column == .name)
    }

    // MARK: Row 25: quick search

    @Test func quickSearchFindsServerNames() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        let folder = try server.makeFolder("qs")
        try server.seed(folder, ["alpha.txt": .file(""), "beta.txt": .file(""), "gamma.txt": .file("")])
        let rig = try AppRig(server: server)
        defer { rig.close(); ScreenGuard.expectNothingOnScreen() }
        let pane = rig.controller.left
        try await rig.open(server.connection(name: "QS", startFolder: folder), in: pane)
        try rig.cursor(on: "alpha.txt", in: pane)
        // ⌥ + a letter opens the box with that letter (the key decoding is QuickSearchKeys, a pure test).
        pane.openQuickSearch()
        pane.typeIntoQuickSearch("g")
        #expect(pane.model.cursorRow?.entry?.name == "gamma.txt")
        pane.typeIntoQuickSearch("x")
        #expect(pane.model.cursorRow?.entry?.name == "gamma.txt", "no match: the cursor stays")
        pane.closeQuickSearch()
        #expect(pane.quickSearch == nil)
    }

    // MARK: Row 26: the function key bar on server tabs

    @Test func functionKeyBarOnAServerTab() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        let folder = try server.makeFolder("keys")
        try server.seed(folder, ["a.txt": .file("a")])
        let rig = try AppRig(server: server)
        defer { rig.close(); ScreenGuard.expectNothingOnScreen() }
        let bar = try #require(SheetDriver.views(FunctionKeyBarView.self, in: rig.window.contentView).first)
        let left = rig.controller.left
        let connection = server.connection(name: "Keys", startFolder: folder)
        try await rig.open(connection, in: left)
        try rig.cursor(on: "a.txt", in: left)
        func cell(_ number: Int) -> FunctionKeyCell? { bar.cells.first { $0.number == number && !$0.shift } }
        try await rig.until("the bar to show the server tab") { cell(5)?.label == L10n.tr("keys.download") }
        #expect(cell(5)?.enabled == true)
        #expect(cell(6)?.enabled == true)
        #expect(cell(7).map { $0.enabled && !$0.isPlaceholder } == true, "F7 New Folder is real on a server")
        #expect(cell(8)?.enabled == true)

        // The local pane facing the connected server tab: F5 reads Upload.
        let right = rig.controller.right
        right.activate()
        try await rig.until("Upload on the local side") { cell(5)?.label == L10n.tr("keys.upload") }

        // Both panes on one server with a shell: F5 reads Copy (cp -R on the server).
        try await rig.until("the shell probe") { rig.connections.shell(connection.id) == .available }
        // The right pane opens the same connection from its Connections tab (already connected: no new master).
        try await rig.open(connection, in: right)
        right.activate()
        try await rig.until("Copy between tabs of one server") { cell(5)?.label == L10n.tr("keys.copy") }

        // Lost: the file keys go dim.
        rig.perform(#selector(ServerWindowCommands.disconnectCommand(_:)))
        try await rig.until("F5 to dim on the lost tab") { cell(5)?.enabled == false }
    }
}
