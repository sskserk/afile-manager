import AppKit
@testable import BrowserCore
@testable import FileManagerApp
@testable import SSHTestSupport
import Testing

// 030 follow-up (full SFTP test coverage, matrix rows 32–45): F5 / F6 between this Mac and the server and between
// tabs of one server, the "already exists" questions, Stop, drops and file promises, in the whole window against the
// real local sshd. The server's files are a local folder: every result is checked there.

@Suite("SFTP app: copy and move", .serialized) @MainActor
struct SFTPAppTransferTests {
    init() { TestApp.start() }

    /// Left: a connected server tab on `folder`. Right: the rig's local start folder.
    private func panes(_ rig: AppRig, _ server: LocalSSHServer, _ folder: String, name: String = "Transfers")
        async throws -> (server: PaneViewController, local: PaneViewController, connection: Connection) {
        let left = rig.controller.left
        let connection = server.connection(name: name, startFolder: folder)
        try await rig.open(connection, in: left)
        let right = rig.controller.right
        right.model.refresh()
        try await rig.until("the local pane") { right.model.folder != nil && right.model.listing != nil }
        return (left, right, connection)
    }

    private func write(_ text: String, _ url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    /// The local pane re-read (after files were made behind its back).
    private func relist(_ rig: AppRig, _ pane: PaneViewController, _ names: Set<String>) async throws {
        pane.model.refresh()
        try await rig.until("the local listing \(names)") { Set(rig.names(pane)).isSuperset(of: names) }
    }

    /// Presses the transfer dialog's button once it is up.
    private func confirmTransfer(_ rig: AppRig, _ direction: TransferDirection, move: Bool = false) async throws {
        try await rig.until("the transfer dialog") {
            rig.sheets.button(RemoteText.transferButton(direction, move: move)) != nil
        }
        // Keep dates / permissions are on by default.
        #expect(rig.sheets.button(RemoteText.keepDates)?.state == .on)
        rig.sheets.click(RemoteText.transferButton(direction, move: move))
    }

    // MARK: Row 32: F5 upload

    @Test func f5Uploads() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        let folder = try server.makeFolder("up")
        let rig = try AppRig(server: server)
        defer { rig.close(); ScreenGuard.expectNothingOnScreen() }
        let (remote, local, _) = try await panes(rig, server, folder)
        try write("one", rig.start.appending(path: "one.txt"))
        try write("two", rig.start.appending(path: "two.txt"))
        try write("deep", rig.start.appending(path: "dir/inner/deep.txt"))
        try await relist(rig, local, ["one.txt", "two.txt", "dir"])
        try rig.select(["one.txt", "dir"], in: local)
        // F5 from the local pane (the window's Copy… item / key).
        #expect(rig.perform(#selector(ItemCommands.copyCommand(_:))))
        try await confirmTransfer(rig, .upload)
        try await rig.until("the upload") { AppRig.text(folder + "/dir/inner/deep.txt") == "deep" }
        try await rig.noSheet()
        #expect(AppRig.serverNames(folder) == ["dir", "one.txt"])
        #expect(AppRig.text(folder + "/one.txt") == "one")
        // The server tab re-listed with the cursor on what landed; the source deselected what was done.
        try await rig.listed(remote, names: ["dir", "one.txt"])
        try await rig.until("the cursor on what landed", 10) {
            ["dir", "one.txt"].contains(remote.model.cursorRow?.entry?.name ?? "")
        }
        #expect(local.model.selectedEntries.isEmpty)
        #expect(FileManager.default.fileExists(atPath: rig.start.appending(path: "one.txt").path), "a copy keeps the original")
    }

    // MARK: Row 33: F5 download of a folder tree

    @Test func f5DownloadsAFolderTree() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        let folder = try server.makeFolder("down")
        try server.seed(folder, ["site/index.html": .file("<h1>"), "site/img/logo.png": .bytes(4096), "site/empty": .folder,
                                 "readme.md": .file("r")])
        let rig = try AppRig(server: server)
        defer { rig.close(); ScreenGuard.expectNothingOnScreen() }
        let (remote, local, _) = try await panes(rig, server, folder)
        try rig.cursor(on: "site", in: remote)
        rig.perform(#selector(ItemCommands.copyCommand(_:)))
        try await confirmTransfer(rig, .download)
        let landed = rig.start.appending(path: "site")
        try await rig.until("the download") { AppRig.text(landed.appending(path: "index.html").path) == "<h1>" }
        try await rig.noSheet()
        #expect((try? Data(contentsOf: landed.appending(path: "img/logo.png")))?.count == 4096)
        var isFolder: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: landed.appending(path: "empty").path, isDirectory: &isFolder) && isFolder.boolValue)
        try await rig.until("the local pane to re-list") { rig.names(local).contains("site") }
        #expect(AppRig.exists(folder + "/site/index.html"), "a copy keeps the server's original")
    }

    // MARK: Row 34: F6 both ways

    @Test func f6UploadMoves() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        let folder = try server.makeFolder("mvup")
        let rig = try AppRig(server: server)
        defer { rig.close(); ScreenGuard.expectNothingOnScreen() }
        let (_, local, _) = try await panes(rig, server, folder)
        try write("moving", rig.start.appending(path: "m.txt"))
        try await relist(rig, local, ["m.txt"])
        try rig.cursor(on: "m.txt", in: local)
        rig.perform(#selector(ItemCommands.moveCommand(_:)))
        try await confirmTransfer(rig, .upload, move: true)
        try await rig.until("the move") {
            AppRig.text(folder + "/m.txt") == "moving" && !FileManager.default.fileExists(atPath: rig.start.appending(path: "m.txt").path)
        }
        try await rig.noSheet()
    }

    @Test func f6DownloadMoves() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        let folder = try server.makeFolder("mvdown")
        try server.seed(folder, ["d.txt": .file("down"), "keep.txt": .file("k")])
        let rig = try AppRig(server: server)
        defer { rig.close(); ScreenGuard.expectNothingOnScreen() }
        let (remote, _, _) = try await panes(rig, server, folder)
        try rig.cursor(on: "d.txt", in: remote)
        rig.perform(#selector(ItemCommands.moveCommand(_:)))
        try await confirmTransfer(rig, .download, move: true)
        try await rig.until("the move") { !AppRig.exists(folder + "/d.txt") }
        #expect(AppRig.text(rig.start.appending(path: "d.txt").path) == "down")
        #expect(AppRig.serverNames(folder) == ["keep.txt"])
        try await rig.listed(remote, names: ["keep.txt"])
    }

    // MARK: Row 35: already exists

    @Test func existingNamesReplaceSkipKeepBoth() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        let folder = try server.makeFolder("clash")
        try server.seed(folder, ["a.txt": .file("server a"), "b.txt": .file("server b"), "c.txt": .file("server c")])
        let rig = try AppRig(server: server)
        defer { rig.close(); ScreenGuard.expectNothingOnScreen() }
        let (_, local, _) = try await panes(rig, server, folder)
        for name in ["a.txt", "b.txt", "c.txt"] { try write("local " + name, rig.start.appending(path: name)) }
        try await relist(rig, local, ["a.txt", "b.txt", "c.txt"])
        try rig.select(["a.txt", "b.txt", "c.txt"], in: local)
        rig.perform(#selector(ItemCommands.copyCommand(_:)))
        try await confirmTransfer(rig, .upload)

        // Every question comes before anything is written; one per name (the "for the others" box stays off).
        var answered: [String] = []
        for _ in 0..<3 {
            try await rig.until("a clash question") { rig.sheets.button(RemoteText.keepBoth) != nil }
            let text = rig.sheets.text
            #expect(AppRig.text(folder + "/a.txt") == "server a", "nothing written before the last answer")
            let name = ["a.txt", "b.txt", "c.txt"].first { text.contains($0) && !answered.contains($0) } ?? "?"
            answered.append(name)
            let question = rig.sheets.sheet
            switch name {
            case "a.txt": rig.sheets.click(L10n.tr("sftp.transfer.replace"))
            case "b.txt": rig.sheets.click(L10n.tr("sftp.transfer.skip"))
            default: rig.sheets.click(RemoteText.keepBoth)
            }
            try await rig.until("the next question") { rig.sheets.sheet !== question }
        }
        #expect(Set(answered) == ["a.txt", "b.txt", "c.txt"])
        let keptBoth = KeepBothName.make("c.txt", number: 1, isFolder: false)
        try await rig.until("the transfer") { AppRig.text(folder + "/" + keptBoth) == "local c.txt" }
        try await rig.noSheet()
        #expect(AppRig.text(folder + "/a.txt") == "local a.txt", "Replace")
        #expect(AppRig.text(folder + "/b.txt") == "server b", "Skip")
        #expect(AppRig.text(folder + "/c.txt") == "server c", "Keep both leaves the old one")
        #expect(AppRig.serverNames(folder) == ["a.txt", "b.txt", keptBoth, "c.txt"].sorted())
    }

    // MARK: Row 36: Stop

    @Test func stopEndsAnUpload() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        let folder = try server.makeFolder("stop")
        let rig = try AppRig(server: server)
        defer { rig.close(); ScreenGuard.expectNothingOnScreen() }
        let (_, local, _) = try await panes(rig, server, folder)
        // A 2 GB file with no blocks on disk: long enough to stop, nothing much written before the Stop.
        let big = rig.start.appending(path: "huge.bin")
        FileManager.default.createFile(atPath: big.path, contents: nil)
        let handle = try FileHandle(forWritingTo: big)
        try handle.truncate(atOffset: 2_000_000_000)
        try handle.close()
        try await relist(rig, local, ["huge.bin"])
        try rig.cursor(on: "huge.bin", in: local)
        rig.perform(#selector(ItemCommands.copyCommand(_:)))
        try await confirmTransfer(rig, .upload)
        // The progress sheet, with Stop and In background.
        try await rig.until("the progress sheet", 10) { rig.sheets.button(RemoteText.inBackground) != nil }
        rig.sheets.click(L10n.tr("common.stop"))
        // Stopped: the summary says so; nothing half-written stays on the server.
        try await rig.until("the stopped summary", 60) {
            rig.sheets.sheet != nil && rig.sheets.button(RemoteText.inBackground) == nil
        }
        #expect(rig.sheets.text.contains(CopyText.cancelledTitle) || rig.sheets.sheet?.title.isEmpty == false)
        rig.sheets.click(L10n.tr("common.ok"))
        try await rig.noSheet()
        try await rig.until("no leftover on the server") { AppRig.serverNames(folder).isEmpty }
        #expect(!rig.controller.fileOperationBusy)
    }

    // MARK: Rows 37–39: between tabs of one server, between servers

    /// Both panes on one server (one connection): left in `a`, right in `b`, each reached with Return.
    private func twoTabs(_ rig: AppRig, _ server: LocalSSHServer, _ root: String) async throws
        -> (PaneViewController, PaneViewController, Connection) {
        let connection = server.connection(name: "Same server", startFolder: root)
        let left = rig.controller.left
        let right = rig.controller.right
        for (pane, sub) in [(left, "a"), (right, "b")] {
            try await rig.open(connection, in: pane)
            try rig.cursor(on: sub, in: pane)
            rig.perform(#selector(ItemCommands.openItem(_:)))
            try await rig.listed(pane, at: root + "/" + sub)
        }
        return (left, right, connection)
    }

    @Test func f6BetweenTabsOfOneServer() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        let root = try server.makeFolder("twotabs")
        try server.seed(root, ["a/x.txt": .file("x"), "a/y.txt": .file("y"), "b/y.txt": .file("old y")])
        let rig = try AppRig(server: server)
        defer { rig.close(); ScreenGuard.expectNothingOnScreen() }
        let (left, right, _) = try await twoTabs(rig, server, root)
        try rig.select(["x.txt", "y.txt"], in: left)
        rig.perform(#selector(ItemCommands.moveCommand(_:)))
        try await rig.sheet()
        rig.sheets.click(L10n.tr("keys.move"))
        // y.txt exists there: the question (Replace for files).
        try await rig.until("the clash question") { rig.sheets.button(L10n.tr("sftp.transfer.replace")) != nil }
        rig.sheets.click(L10n.tr("sftp.transfer.replace"))
        try await rig.until("the move") { AppRig.serverNames(root + "/a").isEmpty }
        #expect(AppRig.text(root + "/b/x.txt") == "x")
        #expect(AppRig.text(root + "/b/y.txt") == "y")
        try await rig.listed(right, names: ["x.txt", "y.txt"])
        try await rig.listed(left, names: [])
    }

    @Test func f5BetweenTabsOfOneServerCopies() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        let root = try server.makeFolder("twocopy")
        try server.seed(root, ["a/tree/f.txt": .file("f"), "b/.keep": .file("")])
        let rig = try AppRig(server: server)
        defer { rig.close(); ScreenGuard.expectNothingOnScreen() }
        let (left, _, connection) = try await twoTabs(rig, server, root)
        try await rig.until("the shell probe") { rig.connections.shell(connection.id) == .available }
        try rig.cursor(on: "tree", in: left)
        rig.perform(#selector(ItemCommands.copyCommand(_:)))
        try await rig.sheet()
        rig.sheets.click(L10n.tr("keys.copy"))
        try await rig.until("cp -R") { AppRig.text(root + "/b/tree/f.txt") == "f" }
        #expect(AppRig.text(root + "/a/tree/f.txt") == "f", "a copy keeps the original")
        try await rig.until("the done notice") { left.model.notice == L10n.tr("srv.copy.done", CopyText.count(1, .item)) }
    }

    @Test func betweenTwoServersIsRefused() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        let one = try server.makeFolder("one")
        let two = try server.makeFolder("two")
        try server.seed(one, ["x.txt": .file("x")])
        let rig = try AppRig(server: server)
        defer { rig.close(); ScreenGuard.expectNothingOnScreen() }
        let left = rig.controller.left
        let right = rig.controller.right
        // Two saved connections (to one sshd, but two connections for the app: two servers).
        try await rig.open(server.connection(name: "Server one", startFolder: one), in: left)
        try await rig.open(server.connection(name: "Server two", startFolder: two), in: right)
        try rig.cursor(on: "x.txt", in: left)
        rig.perform(#selector(ItemCommands.copyCommand(_:)))
        #expect(left.model.notice == L10n.tr("sftp.copy.betweenServers"))
        rig.perform(#selector(ItemCommands.moveCommand(_:)))
        #expect(left.model.notice == L10n.tr("sftp.move.acrossConnections"))
        #expect(rig.sheets.sheet == nil)
        #expect(AppRig.serverNames(two).isEmpty)
    }

    // MARK: Rows 41–44: drops

    @Test func dropLocalFilesUploads() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        let folder = try server.makeFolder("dropup")
        let rig = try AppRig(server: server)
        defer { rig.close(); ScreenGuard.expectNothingOnScreen() }
        let (remote, local, _) = try await panes(rig, server, folder)
        try write("dropped", rig.start.appending(path: "report.pdf"))
        try await relist(rig, local, ["report.pdf"])
        let drag = FakeDrag(files: [rig.start.appending(path: "report.pdf")], from: local)
        defer { drag.release() }
        #expect(rig.drop(drag, on: remote))
        try await confirmTransfer(rig, .upload)
        try await rig.until("the upload") { AppRig.text(folder + "/report.pdf") == "dropped" }
        try await rig.listed(remote, names: ["report.pdf"])
        #expect(FileManager.default.fileExists(atPath: rig.start.appending(path: "report.pdf").path), "no key: Copy")
    }

    @Test func dropFromAnotherAppOnAFolderRow() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        let folder = try server.makeFolder("dropfinder")
        try server.seed(folder, ["www/.keep": .file("")])
        let rig = try AppRig(server: server)
        defer { rig.close(); ScreenGuard.expectNothingOnScreen() }
        let (remote, _, _) = try await panes(rig, server, folder)
        let outside = try TempFolder(files: ["photo.jpg"])
        // From Finder: no source list of ours, Copy only.
        let drag = FakeDrag(files: [outside("photo.jpg")], from: nil)
        defer { drag.release() }
        #expect(rig.drop(drag, on: remote, row: try rig.row("www", in: remote)))
        try await confirmTransfer(rig, .upload)
        try await rig.until("the upload into www") { AppRig.text(folder + "/www/photo.jpg") == "x" }
        #expect(!NSApp.isActive, "the test process can't come to the front")
    }

    @Test func dropServerItemsDownloads() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        let folder = try server.makeFolder("dropdown")
        try server.seed(folder, ["log.txt": .file("log"), "site/a.html": .file("a")])
        let rig = try AppRig(server: server)
        defer { rig.close(); ScreenGuard.expectNothingOnScreen() }
        let (remote, local, _) = try await panes(rig, server, folder)
        let drag = FakeDrag(rows: [try rig.row("log.txt", in: remote), try rig.row("site", in: remote)], of: remote)
        defer { drag.release() }
        #expect(rig.drop(drag, on: local))
        try await confirmTransfer(rig, .download)
        try await rig.until("the download") {
            AppRig.text(rig.start.appending(path: "log.txt").path) == "log"
                && AppRig.text(rig.start.appending(path: "site/a.html").path) == "a"
        }
        try await rig.until("the local pane re-listed") { Set(rig.names(local)).isSuperset(of: ["log.txt", "site"]) }
    }

    @Test func dropBetweenTabsOfOneServerMoves() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        let root = try server.makeFolder("dropmove")
        try server.seed(root, ["a/m.txt": .file("m"), "b/.keep": .file("")])
        let rig = try AppRig(server: server)
        defer { rig.close(); ScreenGuard.expectNothingOnScreen() }
        let (left, right, _) = try await twoTabs(rig, server, root)
        let drag = FakeDrag(rows: [try rig.row("m.txt", in: left)], of: left)
        defer { drag.release() }
        #expect(rig.drop(drag, on: right))
        try await rig.sheet()
        rig.sheets.click(L10n.tr("keys.move"))
        try await rig.until("the move on the server") { AppRig.text(root + "/b/m.txt") == "m" && !AppRig.exists(root + "/a/m.txt") }
    }

    @Test func dropOnALostConnectionIsRefused() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        let folder = try server.makeFolder("droplost")
        let rig = try AppRig(server: server)
        defer { rig.close(); ScreenGuard.expectNothingOnScreen() }
        let (remote, local, connection) = try await panes(rig, server, folder)
        remote.activate()
        rig.perform(#selector(ServerWindowCommands.disconnectCommand(_:)))
        try await rig.until("disconnected") { !rig.connections.state(connection.id).isConnected && !remote.model.remoteConnected }
        try write("x", rig.start.appending(path: "x.txt"))
        try await relist(rig, local, ["x.txt"])
        let drag = FakeDrag(files: [rig.start.appending(path: "x.txt")], from: local)
        defer { drag.release() }
        #expect(!rig.drop(drag, on: remote))
        #expect(remote.model.notice == RemoteText.message(.connectionLost, rig.connections.context(connection.id)))
        #expect(rig.sheets.sheet == nil)
        #expect(AppRig.serverNames(folder).isEmpty)
    }

    // MARK: Row 45: file promises

    @Test func promisesDownloadKeepingBoth() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        let folder = try server.makeFolder("promise")
        try server.seed(folder, ["log.txt": .file("new log"), "site/i.html": .file("i")])
        let rig = try AppRig(server: server)
        defer { rig.close(); ScreenGuard.expectNothingOnScreen() }
        let (remote, _, _) = try await panes(rig, server, folder)
        // The Desktop (a throwaway folder) already has a log.txt.
        let desktop = try TempFolder(files: ["log.txt"])
        // What the pane writes on the drag pasteboard for each row: the file promise and its delegate.
        let providers = try ["log.txt", "site"].map { name in
            try #require(remote.tableView(remote.table, pasteboardWriterForRow: try rig.row(name, in: remote))
                as? NSFilePromiseProvider)
        }
        // Finder asks for each promised item, as AppKit calls the delegate.
        nonisolated(unsafe) var errors: [Error?] = []
        for provider in providers {
            let delegate = try #require(provider.delegate)
            let name = delegate.filePromiseProvider(provider, fileNameForType: provider.fileType)
            delegate.filePromiseProvider(provider, writePromiseTo: desktop.url.appending(path: name)) { errors.append($0) }
        }
        try await rig.until("both promises", 60) { errors.count == 2 }
        #expect(errors.allSatisfy { $0 == nil }, "\(errors)")
        try await rig.noSheet()
        // Never replaced: the new one is “log (1).txt”.
        #expect(AppRig.text(desktop("log.txt").path) == "x")
        #expect(AppRig.text(desktop(KeepBothName.make("log.txt", number: 1, isFolder: false)).path) == "new log")
        #expect(AppRig.text(desktop("site/i.html").path) == "i")
    }
}
