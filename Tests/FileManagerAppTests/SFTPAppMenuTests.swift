import AppKit
@testable import BrowserCore
@testable import FileManagerApp
@testable import SSHTestSupport
import Testing

// 030 follow-up (full SFTP test coverage, matrix rows 47–62): every item of a server tab's right-click menu (031),
// clicked in the menu the pane builds, its action sent through the window's responder chain, its sheet answered, and
// its effect checked on the real local sshd's files and in the pane.

@Suite("SFTP app: right-click menu", .serialized) @MainActor
struct SFTPAppMenuTests {
    init() { TestApp.start() }

    /// A connected server tab (left) on a fresh folder with `items`; the right pane shows the local start folder.
    private func serverTab(_ rig: AppRig, _ server: LocalSSHServer, _ name: String, _ items: [String: SeedItem])
        async throws -> (pane: PaneViewController, folder: String, connection: Connection) {
        let folder = try server.makeFolder(name)
        try server.seed(folder, items)
        let pane = rig.controller.left
        let connection = server.connection(name: "Menu server", startFolder: folder)
        try await rig.open(connection, in: pane)
        let right = rig.controller.right
        right.model.refresh()
        try await rig.until("the local pane") { right.model.listing != nil }
        pane.activate()
        return (pane, folder, connection)
    }

    private func waitForShell(_ rig: AppRig, _ connection: Connection) async throws {
        try await rig.until("the shell probe") { rig.connections.shell(connection.id) == .available }
    }

    // MARK: Row 47: View, Edit, Open, Open in New Tab

    @Test func viewEditOpenAndNewTab() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        let rig = try AppRig(server: server)
        defer { rig.close(); ScreenGuard.expectNothingOnScreen() }
        let (pane, folder, connection) = try await serverTab(rig, server, "open", ["f.txt": .file("text"), "d/in.txt": .file("i")])

        try await rig.choose(.view, on: "f.txt", in: pane)
        try await rig.until("the viewer") { rig.controller.fileView != nil }
        #expect(!(rig.controller.fileView is EditorViewController))
        rig.perform(#selector(ViewerViewController.quitViewerCommand(_:)))
        try await rig.until("back") { rig.controller.fileView == nil }

        try await rig.choose(.edit, on: "f.txt", in: pane)
        try await rig.until("the editor") { (rig.controller.fileView as? EditorViewController)?.canEdit == true }
        rig.perform(#selector(ViewerViewController.quitViewerCommand(_:)))
        try await rig.until("back") { rig.controller.fileView == nil }

        try await rig.choose(.open, on: "d", in: pane)
        try await rig.listed(pane, at: folder + "/d", names: ["in.txt"])
        rig.perform(#selector(PaneCommands.goToEnclosingFolder(_:)))
        try await rig.listed(pane, at: folder)

        // Open in New Tab (⌘↩): a new tab of this pane on the folder, connected and listed.
        let tabs = pane.tabs.list.count
        try await rig.choose(.openInNewTab, on: "d", in: pane)
        try await rig.until("the new tab") { pane.tabs.list.count == tabs + 1 }
        #expect(pane.tabs.list.active.remote == RemoteRef(connection: connection.id, path: folder + "/d"))
        try await rig.listed(pane, at: folder + "/d", names: ["in.txt"])
    }

    // MARK: Row 48: Download to “x” (F5), Move to “x” (F6)

    @Test func transferAndMoveItems() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        let rig = try AppRig(server: server)
        defer { rig.close(); ScreenGuard.expectNothingOnScreen() }
        let (pane, folder, _) = try await serverTab(rig, server, "xfer", ["copy.txt": .file("c"), "move.txt": .file("m")])
        try await rig.choose(.transfer, on: "copy.txt", in: pane)
        try await rig.until("the download dialog") { rig.sheets.button(L10n.tr("keys.download")) != nil }
        rig.sheets.click(L10n.tr("keys.download"))
        try await rig.until("the download") { AppRig.text(rig.start.appending(path: "copy.txt").path) == "c" }
        try await rig.noSheet()

        try await rig.choose(.move, on: "move.txt", in: pane)
        try await rig.until("the move dialog") { rig.sheets.button(L10n.tr("keys.move")) != nil }
        rig.sheets.click(L10n.tr("keys.move"))
        try await rig.until("the move") { !AppRig.exists(folder + "/move.txt") }
        #expect(AppRig.text(rig.start.appending(path: "move.txt").path) == "m")
        #expect(AppRig.exists(folder + "/copy.txt"))
    }

    // MARK: Row 49: New Folder

    @Test func newFolder() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        let rig = try AppRig(server: server)
        defer { rig.close(); ScreenGuard.expectNothingOnScreen() }
        let (pane, folder, _) = try await serverTab(rig, server, "mkdir", ["taken": .folder])
        try await rig.choose(.newFolder, in: pane)
        try await rig.sheet()
        let create = try #require(rig.sheets.button(L10n.tr("srv.create")))
        for bad in ["", "a/b", "taken", ".."] {
            try rig.sheets.type(bad)
            #expect(!create.isEnabled, "“\(bad)” is refused in the sheet")
        }
        try rig.sheets.type("docs")
        #expect(create.isEnabled)
        rig.sheets.click(L10n.tr("srv.create"))
        try await rig.until("the folder") {
            var isFolder: ObjCBool = false
            return FileManager.default.fileExists(atPath: folder + "/docs", isDirectory: &isFolder) && isFolder.boolValue
        }
        try await rig.until("the cursor on it") { pane.model.cursorRow?.entry?.name == "docs" }
    }

    // MARK: Row 50: New File

    @Test func newFileOpensTheEditor() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        let rig = try AppRig(server: server)
        defer { rig.close(); ScreenGuard.expectNothingOnScreen() }
        let (pane, folder, _) = try await serverTab(rig, server, "touch", [:])
        try await rig.choose(.newFile, in: pane)
        try await rig.sheet()
        try rig.sheets.type("notes.md")
        rig.sheets.click(L10n.tr("srv.create"))
        try await rig.until("the empty file") { AppRig.text(folder + "/notes.md") == "" }
        // Far's ⇧F4: it opens in the editor; a save uploads it.
        try await rig.until("the editor") { (rig.controller.fileView as? EditorViewController)?.canEdit == true }
        let editor = try #require(rig.controller.fileView as? EditorViewController)
        #expect(editor.url.lastPathComponent == "notes.md")
        editor.textView.string = "# Notes\n"
        rig.perform(#selector(EditorViewController.saveFileCommand(_:)))
        try await rig.until("the upload") { AppRig.text(folder + "/notes.md") == "# Notes\n" }
        rig.perform(#selector(ViewerViewController.quitViewerCommand(_:)))
        try await rig.until("back") { rig.controller.fileView == nil }
        #expect(rig.names(pane) == ["notes.md"])
    }

    // MARK: Row 51: New Link

    @Test func newLink() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        let rig = try AppRig(server: server)
        defer { rig.close(); ScreenGuard.expectNothingOnScreen() }
        let (pane, folder, _) = try await serverTab(rig, server, "ln", ["target.txt": .file("t"), "old-link": .link("nowhere")])
        // Relative (the default).
        try await rig.choose(.newLink, on: "target.txt", in: pane)
        try await rig.sheet()
        try rig.sheets.type("rel")
        rig.sheets.click(L10n.tr("srv.link.button"))
        try await rig.until("the link") { AppRig.linkTarget(folder + "/rel") == "target.txt" }
        try await rig.noSheet()

        // Absolute: the relative box off.
        try await rig.choose(.newLink, on: "target.txt", in: pane)
        try await rig.sheet()
        try rig.sheets.type("abs")
        try rig.sheets.check(L10n.tr("srv.link.relative", "target.txt"), false)
        rig.sheets.click(L10n.tr("srv.link.button"))
        try await rig.until("the absolute link") { AppRig.linkTarget(folder + "/abs") == folder + "/target.txt" }
        try await rig.noSheet()

        // Over an existing link: only with Replace.
        try await rig.choose(.newLink, on: "target.txt", in: pane)
        try await rig.sheet()
        try rig.sheets.type("old-link")
        #expect(rig.sheets.button(L10n.tr("srv.link.button"))?.isEnabled == false, "taken by a link: Replace first")
        try rig.sheets.check(L10n.tr("srv.link.replace"), true)
        rig.sheets.click(L10n.tr("srv.link.button"))
        try await rig.until("the replaced link") { AppRig.linkTarget(folder + "/old-link") == "target.txt" }
        try await rig.noSheet()
        #expect(AppRig.text(folder + "/target.txt") == "t")
    }

    // MARK: Row 52: Rename

    @Test func rename() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        let rig = try AppRig(server: server)
        defer { rig.close(); ScreenGuard.expectNothingOnScreen() }
        let (pane, folder, _) = try await serverTab(rig, server, "mv", ["old.txt": .file("o"), "other.txt": .file("x")])
        try await rig.choose(.rename, on: "old.txt", in: pane)
        try await rig.sheet()
        let field = try #require(rig.sheets.fields().first)
        #expect(field.stringValue == "old.txt")
        try rig.sheets.type("other.txt")
        #expect(rig.sheets.button(L10n.tr("common.rename"))?.isEnabled == false, "never over an existing name")
        try rig.sheets.type("new.txt")
        rig.sheets.click(L10n.tr("common.rename"))
        try await rig.until("the rename") { AppRig.text(folder + "/new.txt") == "o" && !AppRig.exists(folder + "/old.txt") }
        try await rig.until("the cursor on it") { pane.model.cursorRow?.entry?.name == "new.txt" }
        #expect(AppRig.text(folder + "/other.txt") == "x")
    }

    // MARK: Row 53: Duplicate

    @Test func duplicateOneAndSeveral() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        let rig = try AppRig(server: server)
        defer { rig.close(); ScreenGuard.expectNothingOnScreen() }
        let (pane, folder, connection) = try await serverTab(rig, server, "dup", ["a.txt": .file("a"), "dir/f": .file("f")])
        try await waitForShell(rig, connection)
        try await rig.choose(.duplicate, on: "a.txt", in: pane)
        try await rig.sheet()
        let suggested = try #require(rig.sheets.fields().first).stringValue
        #expect(suggested == ServerNames.copyName("a.txt", isFolder: false, taken: ["a.txt", "dir"]))
        rig.sheets.click(L10n.tr("srv.duplicate.button"))
        try await rig.until("the copy") { AppRig.text(folder + "/" + suggested) == "a" }
        try await rig.noSheet()
        try await rig.until("the re-listing with the copy") { rig.names(pane).contains(suggested) }

        try rig.select(["a.txt", "dir"], in: pane)
        try await rig.choose(.duplicate, on: "dir", in: pane)
        try await rig.sheet()
        rig.sheets.click(L10n.tr("srv.duplicate.button"))
        try await rig.until("two more copies") { AppRig.serverNames(folder).count == 5 }
        try await rig.noSheet()
        let names = AppRig.serverNames(folder)
        #expect(names.filter { $0.hasPrefix("dir") }.count == 2)
        let dirCopy = try #require(names.first { $0.hasPrefix("dir") && $0 != "dir" })
        #expect(AppRig.text(folder + "/" + dirCopy + "/f") == "f", "a folder is copied whole (cp -R)")
    }

    // MARK: Row 54: Delete Permanently

    @Test func deletePermanently() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        let rig = try AppRig(server: server)
        defer { rig.close(); ScreenGuard.expectNothingOnScreen() }
        let (pane, folder, _) = try await serverTab(rig, server, "rm", ["gone.txt": .file("g"), "tree/a/b.txt": .file("b"),
                                                                      "keep.txt": .file("k")])
        // Cancel (Return and Esc both go to Cancel here) deletes nothing.
        try await rig.choose(.deletePermanently, on: "gone.txt", in: pane)
        try await rig.sheet()
        rig.sheets.pressReturn()
        try await rig.noSheet()
        #expect(AppRig.exists(folder + "/gone.txt"))

        try rig.select(["gone.txt", "tree"], in: pane)
        try await rig.choose(.deletePermanently, on: "tree", in: pane)
        try await rig.sheet()
        rig.sheets.click(L10n.tr("srv.delete.button"))
        try await rig.until("the delete") { AppRig.serverNames(folder) == ["keep.txt"] }
        try await rig.until("the done notice") { pane.model.notice?.isEmpty == false && pane.model.notice != nil }
        try await rig.listed(pane, names: ["keep.txt"])
    }

    // MARK: Row 55: Permissions and Info

    @Test func permissionsApply() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        let rig = try AppRig(server: server)
        defer { rig.close(); ScreenGuard.expectNothingOnScreen() }
        let (pane, folder, _) = try await serverTab(rig, server, "chmod", ["f.txt": .file("12345")])
        chmod(folder + "/f.txt", 0o644)
        pane.model.refresh()
        try await rig.until("the re-listed rights") { (try? rig.entry("f.txt", in: pane).permissions).flatMap { $0 }.map { $0 & 0o7777 } == 0o644 }
        try await rig.choose(.permissions, on: "f.txt", in: pane)
        try await rig.sheet()
        let octal = try #require(rig.sheets.control(labelled: L10n.tr("srv.perm.octal")) as? NSTextField)
        #expect(octal.stringValue == "0644")
        #expect(rig.sheets.labels().contains(NSUserName()) || rig.sheets.labels().contains { $0.contains(NSUserName()) },
                "the owner, by name: \(rig.sheets.labels())")
        try rig.sheets.type("600", labelled: L10n.tr("srv.perm.octal"))
        rig.sheets.click(L10n.tr("srv.perm.apply"))
        try await rig.until("chmod") { AppRig.mode(folder + "/f.txt") == 0o600 }
        try await rig.noSheet()
        try await rig.until("the done notice") { pane.model.notice == L10n.tr("srv.perm.done", CopyText.count(1, .item)) }
    }

    @Test func permissionsRecursiveOnlyFoldersX() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        let rig = try AppRig(server: server)
        defer { rig.close(); ScreenGuard.expectNothingOnScreen() }
        let (pane, folder, _) = try await serverTab(rig, server, "chmodr", ["site/index.html": .file("x"),
                                                                           "site/bin/run.sh": .file("#!/bin/sh")])
        chmod(folder + "/site", 0o700)
        chmod(folder + "/site/bin", 0o700)
        chmod(folder + "/site/index.html", 0o600)
        chmod(folder + "/site/bin/run.sh", 0o700)
        pane.model.refresh()
        try await rig.until("the re-listed rights") { (try? rig.entry("site", in: pane).permissions).flatMap { $0 }.map { $0 & 0o7777 } == 0o700 }
        try await rig.choose(.permissions, on: "site", in: pane)
        try await rig.sheet()
        try rig.sheets.type("755", labelled: L10n.tr("srv.perm.octal"))
        try rig.sheets.check(L10n.tr("srv.perm.recursive"), true)
        try rig.sheets.check(L10n.tr("srv.perm.onlyFoldersX"), true)
        rig.sheets.click(L10n.tr("srv.perm.apply"))
        try await rig.until("chmod -R") { AppRig.mode(folder + "/site/index.html") == 0o644 }
        try await rig.idle()
        #expect(AppRig.mode(folder + "/site") == 0o755)
        #expect(AppRig.mode(folder + "/site/bin") == 0o755)
        #expect(AppRig.mode(folder + "/site/bin/run.sh") == 0o755)
    }

    // MARK: Row 56: Calculate Size

    @Test func calculateSize() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        let rig = try AppRig(server: server)
        defer { rig.close(); ScreenGuard.expectNothingOnScreen() }
        let (pane, _, _) = try await serverTab(rig, server, "du", ["tree/a.bin": .bytes(1000), "tree/sub/b.bin": .bytes(234)])
        try await rig.choose(.calculateSize, on: "tree", in: pane)
        let expected = L10n.tr("srv.size.result", L10n.tr("srv.quoted", "tree"),
                               ServerActions.sizeText(RemoteSize(bytes: 1234, files: 2, folders: 2)))
        let alternative = L10n.tr("srv.size.result", L10n.tr("srv.quoted", "tree"),
                                  ServerActions.sizeText(RemoteSize(bytes: 1234, files: 2, folders: 1)))
        try await rig.until("the size: \(expected)") { [expected, alternative].contains(pane.model.notice ?? "") }
    }

    // MARK: Row 57: Download to…

    @Test func downloadTo() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        let rig = try AppRig(server: server)
        defer { rig.close(); ScreenGuard.expectNothingOnScreen() }
        let (pane, _, _) = try await serverTab(rig, server, "dlto", ["report.pdf": .file("pdf")])
        let target = try TempFolder()
        try await rig.choose(.downloadTo, on: "report.pdf", in: pane)
        try await rig.sheet()
        try rig.sheets.type(target.path, labelled: L10n.tr("srv.downloadTo.folder"))
        rig.sheets.click(L10n.tr("srv.downloadTo.button"))
        // Then F5's download dialog for that folder.
        try await rig.until("the download dialog") { rig.sheets.button(L10n.tr("keys.download")) != nil }
        rig.sheets.click(L10n.tr("keys.download"))
        try await rig.until("the download") { AppRig.text(target("report.pdf").path) == "pdf" }
        try await rig.noSheet()
    }

    // MARK: Row 58: Upload from Clipboard

    @Test func uploadFromClipboard() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        let rig = try AppRig(server: server)
        defer { rig.close(); ScreenGuard.expectNothingOnScreen() }
        let (pane, folder, _) = try await serverTab(rig, server, "paste", [:])
        let source = try TempFolder(files: ["one.txt", "two.txt"])
        // Finder's Copy: file URLs on the (test's private) clipboard.
        Clipboard.board.clearContents()
        Clipboard.board.writeObjects([source("one.txt") as NSURL, source("two.txt") as NSURL])
        try await rig.choose(.uploadFromClipboard, in: pane)
        try await rig.until("the upload dialog") { rig.sheets.button(L10n.tr("sftp.edit.upload")) != nil }
        rig.sheets.click(L10n.tr("sftp.edit.upload"))
        try await rig.until("the upload") { AppRig.serverNames(folder) == ["one.txt", "two.txt"] }
        try await rig.noSheet()
        Clipboard.board.clearContents()
        // Nothing on the clipboard: the item is dimmed.
        let menu = try rig.menu(row: -1, in: pane)
        #expect(try rig.item(.uploadFromClipboard, in: menu).isEnabled == false)
    }

    // MARK: Row 59: the copy items

    @Test func copyItemsFillTheClipboard() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        let rig = try AppRig(server: server)
        defer { rig.close(); ScreenGuard.expectNothingOnScreen() }
        let (pane, folder, connection) = try await serverTab(rig, server, "copy", ["f.txt": .file(""), "g.txt": .file("")])
        func clip() -> String? { Clipboard.board.string(forType: .string) }

        try await rig.choose(.copyPath, on: "f.txt", in: pane)
        #expect(clip() == connection.sftpAddress(path: folder + "/f.txt").url)
        #expect(clip()?.hasPrefix("sftp://") == true)
        try await rig.choose(.copyAddress, on: "f.txt", in: pane)
        #expect(clip() == "\(server.user)@127.0.0.1:\(folder)/f.txt")
        try await rig.choose(.copyName, on: "f.txt", in: pane)
        #expect(clip() == "f.txt")
        try await rig.choose(.copyFolderPath, in: pane)
        #expect(clip() == connection.sftpAddress(path: folder).url)
        // Several selected: one per line.
        try rig.select(["f.txt", "g.txt"], in: pane)
        try await rig.choose(.copyName, on: "g.txt", in: pane)
        #expect(clip() == "f.txt\ng.txt")
        // Never a secret.
        #expect(clip()?.contains("password") != true)
    }

    // MARK: Row 60: Insert Path in Terminal

    @Test func insertPathTypesTheAddress() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        let rig = try AppRig(server: server)
        defer { rig.close(); ScreenGuard.expectNothingOnScreen() }
        let (pane, folder, _) = try await serverTab(rig, server, "insert", ["f.txt": .file("")])
        rig.typed = []
        try await rig.choose(.insertPath, on: "f.txt", in: pane)
        let text = String(decoding: rig.typed, as: UTF8.self)
        #expect(text.contains("\(server.user)@127.0.0.1:\(folder)/f.txt"), "typed: \(text)")
        // Not port 22: the pane says how to reach it.
        #expect(pane.model.notice == L10n.tr("sftp.term.portNote", String(server.port)))
    }

    // MARK: Row 61: Open SSH Terminal Here

    @Test func sshTerminalRefusedWithoutAShell() async throws {
        let server = try await LocalSSHServer.startOrSkip(sftpOnly: true)
        defer { server.stop() }
        let rig = try AppRig(server: server)
        defer { rig.close(); ScreenGuard.expectNothingOnScreen() }
        let (pane, _, connection) = try await serverTab(rig, server, "noshell", ["f.txt": .file("")])
        try await rig.until("the probe's no") { rig.connections.shell(connection.id) == .sftpOnly }
        let menu = try rig.menu(row: -1, in: pane)
        if let item = menu.items.first(where: { $0.identifier == ServerMenuBuilder.identifier(.openSSHTerminal) }) {
            #expect(!item.isEnabled, "no shell: dimmed")
        }
        // ⌥⌘T from the menu bar is dimmed too, and opens nothing.
        #expect(!rig.perform(#selector(ServerWindowCommands.openSSHTerminalCommand(_:))))
        #expect(SSHTerminalWindow.open.isEmpty)
        // Duplicate needs a shell as well: dimmed, or (if sent) a notice and nothing copied.
        try rig.cursor(on: "f.txt", in: pane)
        if rig.perform(#selector(ServerItemCommands.duplicateOnServerCommand(_:))) {
            #expect(pane.model.notice == L10n.tr("sftp.term.noShell"))
        }
        #expect(rig.sheets.sheet == nil)
    }

    // MARK: Row 62: the folder menu: Reload, Show Hidden Files, Edit Connection, Disconnect, Reconnect, Close Tab

    @Test func folderMenuItems() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        let rig = try AppRig(server: server)
        defer { rig.close(); ScreenGuard.expectNothingOnScreen() }
        let (pane, folder, connection) = try await serverTab(rig, server, "folder", ["a.txt": .file(""), ".hidden": .file("")])
        // Reload: a file made behind the app's back appears.
        try server.seed(folder, ["new.txt": .file("")])
        try await rig.choose(.reload, in: pane)
        try await rig.until("the reload") { rig.names(pane).contains("new.txt") }
        // Show Hidden Files (checked as the window's setting).
        let hiddenShown = rig.names(pane).contains(".hidden")
        try await rig.choose(.showHiddenFiles, in: pane)
        try await rig.until("hidden files toggled") { rig.names(pane).contains(".hidden") != hiddenShown }
        try await rig.choose(.showHiddenFiles, in: pane)
        try await rig.until("hidden files back") { rig.names(pane).contains(".hidden") == hiddenShown }

        // Edit Connection…: the sheet, saying a change applies at the next connect.
        try await rig.choose(.editConnection, in: pane)
        let sheet = try await rig.sheet()
        #expect(sheet.title == L10n.tr("sftp.sheet.titleEdit"))
        #expect(rig.sheets.labels().contains(L10n.tr("sftp.sheet.appliesNextConnect")))
        rig.sheets.pressEscape()
        try await rig.noSheet()

        // Disconnect, then the lost tab's menu: Reconnect.
        try await rig.choose(.disconnect, in: pane)
        try await rig.until("disconnected") { !pane.model.remoteConnected }
        let lost = try rig.menu(row: -1, in: pane)
        #expect(lost.items.contains { $0.identifier == ServerMenuBuilder.identifier(.reconnect) })
        try await rig.choose(.reconnect, in: pane)
        try await rig.listed(pane, at: folder)
        #expect(rig.connections.state(connection.id).isConnected)

        // Close Tab: on the lost tab's menu (a connected tab closes with ⌘W), with another tab in the pane: ⌘T copies
        // the server tab, so there are two tabs of the connection; the one closed is the one right-clicked.
        let tabs = pane.tabs.list.count
        rig.perform(#selector(TabCommands.newTab(_:)))
        try await rig.until("a new tab") { pane.tabs.list.count == tabs + 1 }
        let serverTabs = pane.tabs.list.tabs.filter { $0.remote?.connection == connection.id }
        #expect(serverTabs.count == 2)
        try await rig.choose(.disconnect, in: pane)
        try await rig.until("disconnected again") { !pane.model.remoteConnected }
        let closing = pane.tabs.list.active.id
        try await rig.choose(.closeTab, in: pane)
        try await rig.until("the tab closed") { pane.tabs.list.count == tabs }
        #expect(pane.tabs.list.tab(closing) == nil)
        #expect(pane.tabs.list.tabs.filter { $0.remote?.connection == connection.id }.count == 1)
    }
}
