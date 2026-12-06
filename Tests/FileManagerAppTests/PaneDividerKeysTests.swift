import AppKit
@testable import BrowserCore
import Testing
@testable import FileManagerApp

// 032 T007: View › Move Divider Left / Right (⌥⌘← / ⌥⌘→) next to Grow / Shrink Terminal (⌥⌘↑ / ⌥⌘↓).

@Suite("Panel divider keys", .serialized) @MainActor
struct PaneDividerKeysTests {
    init() { TestApp.start() }

    private let bar = MainMenu.make()

    private func viewItem(_ action: Selector) -> NSMenuItem? {
        bar.items.compactMap(\.submenu).flatMap(\.items).first { $0.action == action }
    }

    @Test func theMenuHasTheSidewaysKeys() throws {
        let left = try #require(viewItem(#selector(CommandLineCommands.moveDividerLeftCommand(_:))))
        let right = try #require(viewItem(#selector(CommandLineCommands.moveDividerRightCommand(_:))))
        #expect(left.keyEquivalent == String(Character(UnicodeScalar(NSLeftArrowFunctionKey)!)))
        #expect(right.keyEquivalent == String(Character(UnicodeScalar(NSRightArrowFunctionKey)!)))
        #expect(left.keyEquivalentModifierMask == [.command, .option])
        #expect(right.keyEquivalentModifierMask == [.command, .option])
        #expect(left.title == CommandLineText.moveDividerLeft)
        #expect(left.menu === right.menu)
        let grow = try #require(viewItem(#selector(CommandLineCommands.shiftPanelsUpCommand(_:))))
        #expect(grow.menu?.title == left.menu?.title)
    }

    @Test func theKeysMoveTheDividerAndItIsSaved() async throws {
        let rig = try AppRig(files: ["a.txt"])
        defer { rig.close() }
        rig.controller.left.activate()
        let start = rig.controller.sessionSnapshot().splitFraction
        let item = NSMenuItem(title: "", action: #selector(CommandLineCommands.moveDividerRightCommand(_:)), keyEquivalent: "")
        #expect(rig.controller.validateMenuItem(item))
        rig.controller.moveDividerRightCommand(nil)
        rig.controller.moveDividerRightCommand(nil)
        let moved = rig.controller.sessionSnapshot().splitFraction
        #expect(abs(moved - start - 2 * PaneSplit.step) < 1e-6)
        let split = try #require(Self.splitView(in: rig.window.contentView))
        let shown = Double(split.arrangedSubviews[0].frame.width) / Double(split.bounds.width - split.dividerThickness)
        #expect(abs(shown - moved) < 0.01)
        rig.controller.moveDividerLeftCommand(nil)
        #expect(abs(rig.controller.sessionSnapshot().splitFraction - start - PaneSplit.step) < 1e-6)
    }

    @Test func dimmedWithOneSideHidden() async throws {
        let rig = try AppRig(files: ["a.txt"])
        defer { rig.close() }
        rig.controller.left.activate()
        rig.controller.toggleOtherPaneCommand(nil)
        let item = NSMenuItem(title: "", action: #selector(CommandLineCommands.moveDividerLeftCommand(_:)), keyEquivalent: "")
        #expect(!rig.controller.validateMenuItem(item))
        let before = rig.controller.sessionSnapshot().splitFraction
        rig.controller.moveDividerLeftCommand(nil)
        #expect(rig.controller.sessionSnapshot().splitFraction == before)
    }

    static func splitView(in view: NSView?) -> NSSplitView? {
        guard let view else { return nil }
        if let split = view as? NSSplitView, split.isVertical { return split }
        for sub in view.subviews { if let found = splitView(in: sub) { return found } }
        return nil
    }
}
