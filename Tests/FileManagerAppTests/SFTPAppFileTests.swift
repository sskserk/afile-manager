import AppKit
@testable import BrowserCore
@testable import FileManagerApp
@testable import SSHTestSupport
import Testing

// 030 follow-up (full SFTP test coverage, matrix rows 27–31): F3 and F4 on server files in the whole window against
// the real local sshd: the private copy, the download sheet's Stop, each save's upload, the changed-on-server
// question and a failed upload.

@Suite("SFTP app: view and edit", .serialized) @MainActor
struct SFTPAppFileTests {
    init() { TestApp.start() }

    /// A connected server tab on `folder` with `items` (left pane), cursor on `cursor`.
    private func open(_ rig: AppRig, _ server: LocalSSHServer, _ folder: String, cursor: String) async throws -> PaneViewController {
        let pane = rig.controller.left
        try await rig.open(server.connection(name: "Files", startFolder: folder), in: pane)
        try rig.cursor(on: cursor, in: pane)
        return pane
    }

    private func editor(_ rig: AppRig) async throws -> EditorViewController {
        try await rig.until("the editor") { (rig.controller.fileView as? EditorViewController)?.canEdit == true }
        return rig.controller.fileView as! EditorViewController
    }

    /// Types `text` as the editor's whole text, then ⌘S.
    private func save(_ text: String, in editor: EditorViewController, _ rig: AppRig) {
        editor.textView.string = text
        NotificationCenter.default.post(name: NSText.didChangeNotification, object: editor.textView)
        rig.perform(#selector(EditorViewController.saveFileCommand(_:)))
    }

    // MARK: Row 27: F3

    @Test func f3ViewsAPrivateCopy() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        let folder = try server.makeFolder("f3")
        try server.seed(folder, ["notes.txt": .file("hello from the server")])
        let rig = try AppRig(server: server)
        defer { rig.close(); ScreenGuard.expectNothingOnScreen() }
        _ = try await open(rig, server, folder, cursor: "notes.txt")
        rig.perform(#selector(ItemCommands.viewCommand(_:)))
        try await rig.until("the viewer") { rig.controller.fileView != nil }
        let viewer = try #require(rig.controller.fileView)
        #expect(!(viewer is EditorViewController))
        let copy = viewer.url
        #expect(copy.lastPathComponent == "notes.txt")
        #expect(!copy.path.hasPrefix(folder), "a private copy, not the server's file")
        #expect(try String(contentsOf: copy, encoding: .utf8) == "hello from the server")
        // The copy's folder is private (0700, FR-042).
        #expect(AppRig.mode(copy.deletingLastPathComponent().path) == 0o700)
        // F3 / F10 closes the viewer: the copy goes at once.
        rig.perform(#selector(ViewerViewController.quitViewerCommand(_:)))
        try await rig.until("the viewer to close") { rig.controller.fileView == nil }
        #expect(!FileManager.default.fileExists(atPath: copy.path))
        #expect(AppRig.text(folder + "/notes.txt") == "hello from the server", "the server's file is untouched")
    }

    // MARK: Row 28: F3 over 1 MB, Stop

    @Test func f3LargeFileStop() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        let folder = try server.makeFolder("f3big")
        try server.seed(folder, ["big.bin": .bytes(8_000_000)])
        let rig = try AppRig(server: server)
        defer { rig.close(); ScreenGuard.expectNothingOnScreen() }
        let pane = try await open(rig, server, folder, cursor: "big.bin")
        rig.perform(#selector(ItemCommands.viewCommand(_:)))
        // The download sheet is up at once (over 1 MB), with Stop.
        let sheet = try await rig.sheet(5)
        #expect(rig.sheets.text.contains(RemoteText.opening("big.bin", connection: "Files")))
        rig.sheets.click(L10n.tr("common.stop"))
        try await rig.until("the download sheet to close") { rig.sheets.sheet !== sheet }
        #expect(rig.controller.fileView == nil, "stopped: no viewer")
        #expect(pane.model.notice == nil || pane.model.notice?.isEmpty == true, "a stop is not an error")
        // Nothing is busy any more: F3 again works (and this time it finishes).
        rig.perform(#selector(ItemCommands.viewCommand(_:)))
        try await rig.until("the viewer after the second F3", 60) { rig.controller.fileView != nil }
        let copy = try #require(rig.controller.fileView?.url)
        #expect((try? FileManager.default.attributesOfItem(atPath: copy.path)[.size] as? Int) == 8_000_000)
    }

    // MARK: Row 29: F4, save uploads

    @Test func f4SaveUploads() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        let folder = try server.makeFolder("f4")
        try server.seed(folder, ["index.html": .file("<p>old</p>\n")])
        let rig = try AppRig(server: server)
        defer { rig.close(); ScreenGuard.expectNothingOnScreen() }
        _ = try await open(rig, server, folder, cursor: "index.html")
        rig.perform(#selector(ItemCommands.editCommand(_:)))
        let editor = try await editor(rig)
        #expect(editor.textView.string == "<p>old</p>\n")
        save("<p>new</p>\n", in: editor, rig)
        try await rig.until("the upload") { AppRig.text(folder + "/index.html") == "<p>new</p>\n" }
        try await rig.until("the uploaded subtitle") { rig.window.subtitle.contains("index.html") && rig.window.subtitle.contains("Files") }
        // A second save uploads again (its own stamp is the expected one now: no question).
        save("<p>newer</p>\n", in: editor, rig)
        try await rig.until("the second upload") { AppRig.text(folder + "/index.html") == "<p>newer</p>\n" }
        #expect(rig.sheets.sheet == nil)
        // No temporary upload name is left on the server.
        #expect(AppRig.serverNames(folder) == ["index.html"])
        rig.perform(#selector(ViewerViewController.quitViewerCommand(_:)))
        try await rig.until("the editor to close") { rig.controller.fileView == nil }
    }

    /// ⌘S twice in a row: the second save happens while the first upload runs, and must still reach the server (it
    /// was dropped: the server kept the first text while the editor said it was uploaded).
    @Test func f4SecondSaveDuringAnUploadIsUploaded() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        let folder = try server.makeFolder("f4twice")
        try server.seed(folder, ["a.txt": .file("0\n")])
        let rig = try AppRig(server: server)
        defer { rig.close(); ScreenGuard.expectNothingOnScreen() }
        _ = try await open(rig, server, folder, cursor: "a.txt")
        rig.perform(#selector(ItemCommands.editCommand(_:)))
        let editor = try await editor(rig)
        save("1\n", in: editor, rig)
        save("2\n", in: editor, rig)
        try await rig.until("the second save on the server") { AppRig.text(folder + "/a.txt") == "2\n" }
        #expect(rig.sheets.sheet == nil, "our own first upload is not a change on the server")
        #expect(AppRig.serverNames(folder) == ["a.txt"])
    }

    // MARK: Row 30: changed on the server

    @Test func f4ChangedOnTheServer() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        let folder = try server.makeFolder("f4changed")
        try server.seed(folder, ["conf.txt": .file("mine v0\n")])
        let rig = try AppRig(server: server)
        defer { rig.close(); ScreenGuard.expectNothingOnScreen() }
        _ = try await open(rig, server, folder, cursor: "conf.txt")
        rig.perform(#selector(ItemCommands.editCommand(_:)))
        let editor = try await editor(rig)
        // Someone else changes the file on the server meanwhile (another size and time).
        let path = folder + "/conf.txt"
        try "theirs, longer than before\n".write(toFile: path, atomically: false, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3600)], ofItemAtPath: path)

        save("mine v1\n", in: editor, rig)
        try await rig.sheet()
        #expect(rig.sheets.button(L10n.tr("srv.edit.keepEditing")) != nil)
        rig.sheets.click(L10n.tr("srv.edit.keepEditing"))
        try await rig.noSheet()
        #expect(AppRig.text(path) == "theirs, longer than before\n", "Keep editing writes nothing")

        save("mine v2\n", in: editor, rig)
        try await rig.sheet()
        rig.sheets.click(L10n.tr("srv.edit.replace"))
        try await rig.until("Replace to upload") { AppRig.text(path) == "mine v2\n" }
        // Replaced: the next save is ours again, no question.
        save("mine v3\n", in: editor, rig)
        try await rig.until("the next upload") { AppRig.text(path) == "mine v3\n" }
        #expect(rig.sheets.sheet == nil)
    }

    // MARK: Row 31: upload failure

    @Test func f4UploadFailsWhenTheConnectionIsGone() async throws {
        let server = try await LocalSSHServer.startOrSkip()
        defer { server.stop() }
        let folder = try server.makeFolder("f4lost")
        try server.seed(folder, ["a.txt": .file("a\n")])
        let rig = try AppRig(server: server)
        defer { rig.close(); ScreenGuard.expectNothingOnScreen() }
        let pane = try await open(rig, server, folder, cursor: "a.txt")
        rig.perform(#selector(ItemCommands.editCommand(_:)))
        let editor = try await editor(rig)
        await server.stopped()
        try await rig.until("the loss") { !pane.model.remoteConnected }
        save("b\n", in: editor, rig)
        try await rig.sheet()
        #expect(rig.sheets.labels().contains { $0.contains("a.txt") }, "the alert names the file: \(rig.sheets.labels())")
        rig.sheets.click(L10n.tr("common.ok"))
        try await rig.noSheet()
        // The edit is still in the editor (and in its copy): nothing lost.
        #expect(editor.textView.string == "b\n")
        #expect(AppRig.text(editor.url.path) == "b\n")
        #expect(AppRig.text(folder + "/a.txt") == "a\n")
    }
}
