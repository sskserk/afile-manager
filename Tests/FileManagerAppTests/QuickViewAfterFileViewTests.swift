import AppKit
@testable import BrowserCore
@testable import FileManagerApp
import Testing

/// Bug 2026-12-14: Quick View on, F4 on a file, edit, quit the editor: the panel came back empty. Closing a viewer
/// or editor must bring the side panel back over its slot and refresh it to the file pane's cursor.
@MainActor
@Suite(.serialized) struct QuickViewAfterFileViewTests {
    init() { TestApp.start() }

    private func rig() async throws -> AppRig {
        let rig = try AppRig(files: ["a.txt", "b.txt"])
        for pane in [rig.controller.left, rig.controller.right] {
            pane.model.refresh()
            await rig.wait(20) { pane.model.rows.contains { $0.entry?.name == "a.txt" } }
        }
        try "hello quick view".write(to: rig.start.appending(path: "a.txt"), atomically: true, encoding: .utf8)
        rig.controller.left.activate()
        try rig.cursor(on: "a.txt", in: rig.controller.left)
        return rig
    }

    private func expectPanelShows(_ text: String, _ rig: AppRig) async throws {
        let panel = try #require(rig.controller.sidePanel)
        try await rig.until("the panel to show “\(text)”") { panel.shownText.contains(text) }
        #expect(!panel.view.isHidden, "the panel is shown")
        #expect(panel.view.superview != nil)
        #expect(panel.view.frame.width > 0 && panel.view.frame.height > 0, "the panel lies over its slot")
    }

    @Test(arguments: [true, false]) func quickViewComesBackAfterTheFileView(editing: Bool) async throws {
        let rig = try await rig()
        defer { rig.close(); ScreenGuard.expectNothingOnScreen() }
        rig.controller.togglePanel(.quickView, announcing: false)
        try await expectPanelShows("hello quick view", rig)

        _ = rig.perform(editing ? #selector(ItemCommands.editCommand(_:)) : #selector(ItemCommands.viewCommand(_:)))
        try await rig.until("the file view") {
            editing ? (rig.controller.fileView as? EditorViewController)?.canEdit == true : rig.controller.fileView != nil
        }
        if editing, let editor = rig.controller.fileView as? EditorViewController {
            editor.textView.string = "edited text"
            NotificationCenter.default.post(name: NSText.didChangeNotification, object: editor.textView)
            _ = rig.perform(#selector(EditorViewController.saveFileCommand(_:)))
            try await rig.until("the save") { AppRig.text(rig.start.appending(path: "a.txt").path) == "edited text" }
        }
        _ = rig.perform(#selector(ViewerViewController.quitViewerCommand(_:)))
        try await rig.until("the file view to close") { rig.controller.fileView == nil }

        try await expectPanelShows(editing ? "edited text" : "hello quick view", rig)
    }
}
