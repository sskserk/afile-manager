import AppKit
@testable import BrowserCore
import Testing
@testable import FileManagerApp

// 002 follow-up (R001–R003): the row menu's Rename… renames the right-clicked item, wherever the cursor is.

@Suite("Row menu Rename", .serialized) @MainActor
struct RowMenuRenameTests {
    init() { TestApp.start() }

    @Test func renameActsOnTheRightClickedItem() async throws {
        let rig = try AppRig(files: ["a.txt", "b.txt"])
        defer { rig.close() }
        let pane = rig.controller.left
        pane.model.refresh()
        await rig.wait { pane.model.rows.compactMap(\.entry).count >= 2 }
        pane.activate()
        let rowB = try #require(pane.model.rows.firstIndex { $0.entry?.name == "b.txt" })
        let menu = try #require(pane.table.menuForRow?(rowB))
        let item = try #require(menu.items.first { $0.title == MenuItem.rename.label() })
        #expect(item.action != nil)
        #expect(Responders.handler(for: item, in: rig.window) != nil)
        // Choosing it renames b.txt (the right-clicked row), not the cursor's item.
        var renamed: URL?
        let original = pane.onRename
        pane.onRename = { renamed = $0 }
        defer { pane.onRename = original }
        let b = try #require(pane.model.rows[rowB].entry?.url)
        pane.perform(.rename, primary: b, targets: [b], kind: .row)
        #expect(renamed?.lastPathComponent == "b.txt")
    }
}
