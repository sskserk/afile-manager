import AppKit
import BrowserCore
import Testing
@testable import FileManagerApp

/// 036: the pane list draws Finder's zebra rows in every mode.
@Suite("Zebra rows", .serialized) @MainActor
struct ZebraRowsTests {
    init() { TestApp.start() }

    @Test func stripesInFlatTreeAndThumbnailModes() async throws {
        let rig = try AppRig(files: ["a.txt", "b.txt", "c.txt"])
        defer { rig.close() }
        try FileManager.default.createDirectory(at: rig.start.appending(path: "src"), withIntermediateDirectories: true)
        let pane = rig.controller.left
        pane.model.refresh()
        await rig.wait { pane.model.rows.contains { $0.entry?.name == "src" } }
        pane.activate()
        #expect(pane.table.usesAlternatingRowBackgroundColors, "flat list")
        rig.controller.toggleTreeCommand(nil)
        #expect(pane.model.showsTree)
        #expect(pane.table.usesAlternatingRowBackgroundColors, "tree")
        rig.controller.toggleThumbnailsCommand(nil)
        #expect(pane.table.rowHeight == 48)
        #expect(pane.table.usesAlternatingRowBackgroundColors, "tree with thumbnails")
        rig.controller.toggleThumbnailsCommand(nil)
        rig.controller.toggleTreeCommand(nil)
        #expect(rig.controller.right.table.usesAlternatingRowBackgroundColors, "the other pane too")
    }
}
