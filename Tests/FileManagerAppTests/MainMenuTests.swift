import AppKit
@testable import BrowserCore
import Testing
@testable import FileManagerApp

// 031 follow-up FT-007, FT-008 (T034): the menu bar and the local right-click menu.

@Suite("Menu bar and local menus", .serialized) @MainActor
struct MainMenuTests {
    init() { TestApp.start() }

    /// No dead selectors: every item's action is implemented by a class that is in the app's responder chain.
    @Test func everyMenuBarItemHasAnImplementer() {
        var dead: [String] = []
        for (path, item) in allItems(MainMenu.make()) {
            guard let action = item.action, item.submenu == nil else { continue }
            if let target = item.target as? NSObject {
                if !target.responds(to: action) { dead.append("\(path): target \(type(of: target)) lacks \(action)") }
            } else if Responders.implementers(of: action).isEmpty {
                dead.append("\(path): nobody implements \(action)")
            }
        }
        #expect(dead == [])
    }

    /// Keys two menu bar items share on purpose: each pair must never be enabled at once (the menu then gives the
    /// key to the one that is), see `sharedKeysAreNeverEnabledTogether`.
    static let sharedOnPurpose: [Set<Selector>] = [
        // 011: F6 is Move… with the panes shown, and View ↔ Edit with a file view shown (Move… dimmed there).
        [#selector(ItemCommands.moveCommand(_:)), #selector(ViewerCommands.switchViewEditCommand(_:))],
        // 024: ⇧⌘G is Go to Folder in the panes and Find Previous in the viewer / an open quick search.
        [#selector(NSResponder.performTextFinderAction(_:)), #selector(GoToFolderCommands.goToFolderCommand(_:))],
    ]

    /// AppKit gives a key equivalent to the first enabled item that has it; two items with the same key would
    /// swallow one another (the ⌘F lesson of 027). Function keys too. Only the documented pairs share a key.
    @Test func noTwoMenuBarItemsShareAKey() {
        var seen: [KeyCombo: (path: String, action: Selector?)] = [:]
        var clashes: [String] = []
        for (path, item) in allItems(MainMenu.make()) {
            guard let combo = KeyCombo(item), !item.isSeparatorItem else { continue }
            if let first = seen[combo] {
                let pair: Set<Selector> = Set([first.action, item.action].compactMap { $0 })
                if !Self.sharedOnPurpose.contains(pair) { clashes.append("\(combo): “\(first.path)” and “\(path)”") }
            } else {
                seen[combo] = (path, item.action)
            }
        }
        #expect(clashes == [])
    }

    /// The documented shared keys, in the panes' state: at most one of each pair is enabled.
    @Test func sharedKeysAreNeverEnabledTogether() async throws {
        let rig = try AppRig(files: ["a.txt"])
        defer { rig.close() }
        let pane = rig.controller.left
        pane.model.refresh()
        await rig.wait { !pane.model.rows.isEmpty }
        pane.activate()
        let byKey = Dictionary(grouping: allItems(MainMenu.make()).map(\.item).filter { KeyCombo($0) != nil }) { KeyCombo($0)! }
        for (combo, items) in byKey where items.count > 1 {
            let enabled = items.filter { item in
                guard let handler = Responders.handler(for: item, in: rig.window) else { return false }
                return Responders.validates(item, handler: handler)
            }
            #expect(enabled.count <= 1, "\(combo): \(enabled.map(\.title)) are enabled together")
        }
        #expect(byKey.values.contains { $0.count > 1 }, "the shared keys are still there to check")
    }

    /// Items with a submenu and nothing else are not dead ends: every leaf item does something.
    @Test func everyLeafItemHasAnAction() {
        let leaves = allItems(MainMenu.make()).filter { $0.item.submenu == nil && !$0.item.isSeparatorItem }
        let silent = leaves.filter { $0.item.action == nil && $0.item.isEnabled && $0.item.view == nil }
        // Headers in dynamic menus are disabled; an enabled item without an action would do nothing.
        #expect(silent.map(\.path) == [])
    }

    /// In a real (offscreen) window: each menu bar item finds its handler or is one that belongs to another state
    /// (the viewer, the terminal), and asking the handler whether it can run never traps.
    @Test func theWindowValidatesTheMenuBar() async throws {
        let rig = try AppRig(files: ["a.txt", "b.txt"])
        defer { rig.close() }
        rig.controller.left.activate()
        var handled = 0
        for (_, item) in allItems(MainMenu.make()) where item.action != nil {
            await Task.yield()
            guard let handler = Responders.handler(for: item, in: rig.window) else { continue }
            _ = Responders.validates(item, handler: handler)
            handled += 1
        }
        #expect(handled > 40)
        ScreenGuard.expectNothingOnScreen()
    }

    /// The local right-click menus (a file, a folder, empty space): every item reaches its handler, and the menu
    /// keeps its builder (the items' target) alive after the code that made it is gone.
    @Test func localContextMenus() async throws {
        let rig = try AppRig(files: ["a.txt"])
        defer { rig.close() }
        let pane = rig.controller.left
        try FileManager.default.createDirectory(at: rig.folder.appending(path: "start/docs"), withIntermediateDirectories: true)
        pane.model.refresh()
        await rig.wait { pane.model.rows.count >= 2 }
        pane.activate()
        #expect(pane.model.rows.compactMap(\.entry).map(\.name).sorted() == ["a.txt", "docs"])
        var problems: [String] = []
        for row in [-1] + Array(0..<pane.model.rows.count) {
            let menu: NSMenu? = autoreleasepool { pane.table.menuForRow?(row) }
            let items = try #require(menu, "no menu for row \(row)").items
            #expect(items.contains { $0.action != nil })
            for item in items where item.action != nil && item.submenu == nil {
                if Responders.handler(for: item, in: rig.window) == nil {
                    problems.append("row \(row) “\(item.title)”: \(item.action!) reaches nobody (target \(String(describing: item.target)))")
                }
            }
        }
        #expect(problems == [])
    }

    /// The function key bar's cells (local and server tab): every enabled cell's action reaches a handler.
    @Test(arguments: [false, true])
    func functionKeyBarCells(server: Bool) async throws {
        let rig = try AppRig(files: ["a.txt"])
        defer { rig.close() }
        let pane = rig.controller.left
        if server {
            await rig.serverTab(in: pane, entries: [AppRig.file("a.txt"), AppRig.folder("docs")])
        } else {
            pane.model.refresh()
            await rig.wait { !pane.model.rows.isEmpty }
        }
        pane.activate()
        let cells = SheetDriver.views(FunctionKeyCellButton.self, in: rig.window.contentView)
        #expect(cells.count >= 6)
        let enabled = cells.filter { $0.isEnabled && $0.action != nil }
        #expect(!enabled.isEmpty)
        var dead: [String] = []
        for cell in enabled {
            let item = NSMenuItem(title: cell.title, action: cell.action, keyEquivalent: "")
            item.tag = cell.tag
            if Responders.handler(for: item, in: rig.window) == nil {
                dead.append("“\(cell.accessibilityLabel() ?? cell.title)” → \(cell.action!)")
            }
        }
        #expect(dead == [])
    }
}
