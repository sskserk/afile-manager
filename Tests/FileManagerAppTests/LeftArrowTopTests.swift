import AppKit
import BrowserCore
import Testing
@testable import FileManagerApp

/// 001 follow-up FR-L01–FR-L04: a plain ← moves the list's cursor to the top; nothing that uses ← today changes.
@Suite("← to the top", .serialized) @MainActor
struct LeftArrowTopTests {
    init() { TestApp.start() }

    func rig() async throws -> AppRig {
        let rig = try AppRig(files: ["a.txt", "b.txt", "c.txt", "d.txt"])
        try FileManager.default.createDirectory(at: rig.start.appending(path: "src/core"),
                                                withIntermediateDirectories: true)
        let pane = rig.controller.left
        pane.model.refresh()
        await rig.wait { pane.model.rows.contains { $0.entry?.name == "src" } }
        pane.activate()
        return rig
    }

    /// An arrow key as AppKit delivers it to the list (in-process, never posted to the system).
    func left(_ flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
        let character = String(Character(UnicodeScalar(NSLeftArrowFunctionKey)!))
        return try #require(NSEvent.keyEvent(with: .keyDown, location: .zero,
                                             modifierFlags: flags.union([.numericPad, .function]), timestamp: 0,
                                             windowNumber: 0, context: nil, characters: character,
                                             charactersIgnoringModifiers: character, isARepeat: false, keyCode: 123))
    }

    func row(_ pane: PaneViewController, _ name: String) throws -> Int {
        try #require(pane.model.rows.firstIndex { $0.entry?.name == name })
    }

    @Test func leftGoesToTheTopAndKeepsTheMarks() async throws {
        let rig = try await rig()
        defer { rig.close() }
        let pane = rig.controller.left
        pane.model.moveCursor(to: try row(pane, "b.txt"))
        pane.model.toggleSelection(advance: true)
        #expect(pane.model.cursor == (try row(pane, "c.txt")))
        pane.table.keyDown(with: try left())
        #expect(pane.model.cursor == 0, "the first row (..)")
        #expect(pane.model.selection.count == 1, "the marks stay")
        pane.table.keyDown(with: try left())
        #expect(pane.model.cursor == 0, "already at the top: stays")
    }

    @Test func modifiedLeftDoesNotMoveIt() async throws {
        let rig = try await rig()
        defer { rig.close() }
        let pane = rig.controller.left
        let start = try row(pane, "d.txt")
        for flags: NSEvent.ModifierFlags in [[.shift], [.option], [.control]] {
            pane.model.moveCursor(to: start)
            pane.table.keyDown(with: try left(flags))
            #expect(pane.model.cursor == start, "\(flags) leaves the cursor")
        }
    }

    /// 035 FR-P01: in a tree every ← climbs one folder, then to the top; open folders stay open.
    @Test func aTreeClimbsFolderByFolder() async throws {
        let rig = try await rig()
        defer { rig.close() }
        let pane = rig.controller.left
        rig.controller.toggleTreeCommand(nil)
        pane.model.moveCursor(to: try row(pane, "src"))
        pane.model.treeRightKey()
        await rig.wait { pane.model.rows.contains { $0.entry?.identity == "src/core" } }
        pane.model.treeRightKey()
        #expect(pane.model.cursorRow?.entry?.identity == "src/core")
        pane.table.keyDown(with: try left())
        #expect(pane.model.cursorRow?.entry?.identity == "src", "one folder up")
        #expect(pane.model.rows.contains { $0.entry?.identity == "src/core" }, "nothing closed")
        pane.table.keyDown(with: try left())
        #expect(pane.model.cursor == 0, "from the root level: the top")
        pane.table.keyDown(with: try left())
        #expect(pane.model.cursor == 0)
        rig.controller.toggleTreeCommand(nil)
    }

    @Test func anOpenQuickSearchClosesThenTheCursorGoesUp() async throws {
        let rig = try await rig()
        defer { rig.close() }
        let pane = rig.controller.left
        pane.model.moveCursor(to: try row(pane, "c.txt"))
        pane.openQuickSearch()
        #expect(pane.quickSearch != nil)
        pane.table.keyDown(with: try left())
        #expect(pane.quickSearch == nil)
        #expect(pane.model.cursor == 0)
    }
}
