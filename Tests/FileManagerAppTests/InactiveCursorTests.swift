import AppKit
import BrowserCore
import Testing
@testable import FileManagerApp

/// 001 FR-C01–FR-C04: only the pane with the keyboard draws its cursor bar.
@Suite("Inactive pane cursor", .serialized) @MainActor
struct InactiveCursorTests {
    init() { TestApp.start() }

    func cursorRowView(_ pane: PaneViewController) throws -> EntryRowView {
        pane.table.layoutSubtreeIfNeeded()
        let row = max(pane.model.cursor, 0)
        return try #require(pane.table.rowView(atRow: row, makeIfNecessary: true) as? EntryRowView)
    }

    @Test func onlyTheActivePaneDrawsTheCursorBar() async throws {
        let rig = try AppRig(files: ["a.txt", "b.txt"])
        defer { rig.close() }
        let left = rig.controller.left, right = rig.controller.right
        for pane in [left, right] {
            pane.model.refresh()
            await rig.wait { pane.model.rows.contains { $0.entry?.name == "a.txt" } && pane.table.numberOfRows > 1 }
        }
        left.activate()
        #expect(left.table.showsCursor && !right.table.showsCursor)
        #expect(try cursorRowView(left).drawsCursor)
        let other = try cursorRowView(right)
        #expect(other.isSelected, "the cursor row is still remembered")
        #expect(!other.drawsCursor, "but draws no bar")
        right.activate()
        #expect(right.table.showsCursor && !left.table.showsCursor, "Tab / a click swaps it")
        #expect(try cursorRowView(right).drawsCursor)
        #expect(!(try cursorRowView(left).drawsCursor))
        // FR-C02: a marked row under the hidden cursor is not the cursor, so it keeps the marked tint.
        let hidden = try cursorRowView(left)
        hidden.marked = true
        #expect(hidden.marked && !hidden.drawsCursor)
    }
}
