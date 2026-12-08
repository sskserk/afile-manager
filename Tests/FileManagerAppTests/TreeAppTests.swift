import AppKit
@testable import BrowserCore
import Testing
@testable import FileManagerApp

// 035 T017: Show as Tree in the app, offscreen (spec SC-002): the menus, keys and validation; the columns hidden and
// restored; → ← ⌥→ ⌥← through the list; the cells; the folder row menu; F5 / F6 into a tree; a copy out of a tree
// with "Keep their folders"; the session restore of open folders.

@Suite("Show as Tree", .serialized) @MainActor
struct TreeAppTests {
    init() { TestApp.start() }

    // MARK: Helpers

    /// A rig whose start folder holds a small project: src/core (2 files), src/ui, src/main.swift, docs (guide.md),
    /// backup/, README.md.
    func projectRig(session: SessionState? = nil, state: URL? = nil) async throws -> AppRig {
        let rig = try AppRig(files: ["README.md"], session: session, state: state)
        let fm = FileManager.default
        for folder in ["src/core", "src/ui", "docs", "backup"] {
            try fm.createDirectory(at: rig.start.appending(path: folder), withIntermediateDirectories: true)
        }
        for file in ["src/core/parser.swift", "src/core/lexer.swift", "src/main.swift", "docs/guide.md"] {
            fm.createFile(atPath: rig.start.appending(path: file).path, contents: Data("x".utf8))
        }
        for pane in [rig.controller.left, rig.controller.right] {
            pane.model.refresh()
            await rig.wait { pane.model.rows.contains { $0.entry?.name == "src" } }
        }
        rig.controller.left.activate()
        return rig
    }

    func menuItem(_ action: Selector) throws -> NSMenuItem {
        try #require(allItems(MainMenu.make()).map(\.item).first { $0.action == action })
    }

    func row(_ pane: PaneViewController, _ identity: String) -> Int? {
        pane.model.rows.firstIndex { $0.entry?.identity == identity }
    }

    func cursor(_ pane: PaneViewController, on identity: String) throws {
        pane.model.moveCursor(to: try #require(row(pane, identity)))
    }

    /// An arrow key as AppKit delivers it to the list (in-process, never posted to the system).
    func arrow(_ right: Bool, option: Bool = false) throws -> NSEvent {
        let character = String(Character(UnicodeScalar(right ? NSRightArrowFunctionKey : NSLeftArrowFunctionKey)!))
        var flags: NSEvent.ModifierFlags = [.numericPad, .function]
        if option { flags.insert(.option) }
        return try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                             windowNumber: 0, context: nil, characters: character,
                                             charactersIgnoringModifiers: character, isARepeat: false,
                                             keyCode: right ? 124 : 123))
    }

    func fire(_ item: NSMenuItem) {
        guard let action = item.action, let target = item.target as? NSObject else {
            Issue.record("“\(item.title)” has no target")
            return
        }
        _ = target.perform(action, with: item)
    }

    func column(_ pane: PaneViewController, _ id: ColumnID) -> NSTableColumn? {
        pane.table.tableColumn(withIdentifier: id.identifier)
    }

    func nameCell(_ pane: PaneViewController, _ identity: String) throws -> EntryCellView {
        let name = try #require(pane.table.tableColumns.firstIndex { $0.identifier == ColumnID.name.identifier })
        let index = try #require(row(pane, identity))
        return try #require(pane.table.view(atColumn: name, row: index, makeIfNecessary: true) as? EntryCellView)
    }

    // MARK: Menus and keys

    @Test func theViewMenuHasTheOptionAndItsCommands() throws {
        let item = try menuItem(#selector(WindowCommands.toggleTreeCommand(_:)))
        let menu = try #require(item.menu)
        let index = menu.index(of: item)
        #expect(menu.items[index - 1].action == #selector(WindowCommands.toggleThumbnailsCommand(_:)))
        #expect(item.title == "Show as Tree")
        #expect(item.keyEquivalent == "l" && item.keyEquivalentModifierMask == [.command, .shift, .control])
        let expand = menu.items[index + 1]
        let collapse = menu.items[index + 2]
        #expect(expand.action == #selector(TreeCommands.expandAllInsideCommand(_:)) && expand.title == "Expand All Inside")
        #expect(expand.keyEquivalentModifierMask == [.option])
        #expect(expand.keyEquivalent == String(Character(UnicodeScalar(NSRightArrowFunctionKey)!)))
        #expect(collapse.action == #selector(TreeCommands.collapseAllCommand(_:)) && collapse.title == "Collapse All")
        #expect(collapse.keyEquivalent == String(Character(UnicodeScalar(NSLeftArrowFunctionKey)!)))
    }

    @Test func toggleKeepsTheListsColumnsAndWidths() async throws {
        let rig = try await projectRig()
        defer { rig.close() }
        let pane = rig.controller.left
        let widths = Dictionary(uniqueKeysWithValues: pane.table.tableColumns.map { ($0.identifier.rawValue, $0.width) })
        let visible = { pane.table.tableColumns.filter { !$0.isHidden }.map(\.identifier.rawValue) }
        let flat = visible()
        let item = try menuItem(#selector(WindowCommands.toggleTreeCommand(_:)))
        #expect(rig.controller.validateMenuItem(item) && item.state == .off)
        rig.controller.toggleTreeCommand(nil)
        #expect(pane.tabs.active.showsTree && pane.model.showsTree)
        // 035 FR-K01: the same columns as the list, at the same widths, autosave on.
        #expect(visible() == flat)
        #expect(column(pane, .size)?.isHidden == false && column(pane, .modified)?.isHidden == false)
        #expect(pane.table.autosaveTableColumns)
        #expect(rig.controller.validateMenuItem(item) && item.state == .on)
        // The tab's mark and label.
        let tab = try #require(SheetDriver.views(TabItemView.self, in: pane.tabBar).first { $0.tab.id == pane.tabs.active.id })
        #expect(!tab.treeMark.isHidden && tab.treeMark.toolTip == "Shown as a tree")
        #expect(tab.accessibilityLabel()?.hasSuffix(", shown as a tree") == true)
        // The other pane is untouched.
        #expect(column(rig.controller.right, .size)?.isHidden == false)
        rig.controller.toggleTreeCommand(nil)
        #expect(!pane.model.showsTree)
        #expect(visible() == flat)
        #expect(pane.table.autosaveTableColumns)
        for id in [ColumnID.name, .ext, .size, .modified] {
            #expect(column(pane, id)?.width == widths[id.rawValue], "\(id) keeps its width")
        }
        #expect(tab.treeMark.isHidden)
        ScreenGuard.expectNothingOnScreen()
    }

    @Test func theTabAndEmptySpaceMenusHaveIt() async throws {
        let rig = try await projectRig()
        defer { rig.close() }
        let pane = rig.controller.left
        let first = pane.tabs.active.id
        pane.tabs.newTab()
        let menu = try #require(pane.tabBar.menuForTab?(first))
        let item = try #require(menu.items.first { $0.identifier?.rawValue == "tab.showTree" })
        #expect(menu.items[menu.index(of: item) - 1].identifier?.rawValue == "tab.showThumbnails")
        #expect(item.isEnabled && item.state == .off && item.keyEquivalentModifierMask == [.command, .shift, .control])
        fire(item)
        #expect(pane.tabs.list.tab(first)?.showsTree == true)
        #expect(!pane.model.showsTree, "the shown tab is another one")
        pane.tabs.select(first)
        await rig.wait { pane.model.showsTree }
        #expect(pane.model.showsTree)
        // The empty-space menu ends with it, ticked.
        let empty = try #require(pane.table.menuForRow?(-1))
        let last = try #require(empty.items.last)
        #expect(last.title == "Show as Tree" && last.state == .on && last.isEnabled)
        fire(last)
        #expect(!pane.model.showsTree)
    }

    @Test func dimmedOnServerConnectionsAndFoundTabs() async throws {
        let rig = try AppRig(files: ["a.txt"])
        defer { rig.close() }
        let pane = rig.controller.left
        pane.activate()
        await rig.serverTab(in: pane, entries: [AppRig.file("a.png"), AppRig.folder("docs")])
        let item = try menuItem(#selector(WindowCommands.toggleTreeCommand(_:)))
        #expect(!rig.controller.validateMenuItem(item) && item.toolTip == "Not on server tabs")
        rig.controller.toggleTreeCommand(nil)
        #expect(!pane.tabs.active.showsTree && !pane.model.showsTree)
        let tab = try #require(pane.tabBar.menuForTab?(pane.tabs.active.id)?.items.first { $0.identifier?.rawValue == "tab.showTree" })
        #expect(!tab.isEnabled && tab.toolTip == "Not on server tabs")
        let empty = try #require(pane.table.menuForRow?(-1))
        let server = try #require(empty.items.first { $0.identifier == ServerMenuBuilder.identifier(.showTree) })
        #expect(!server.isEnabled && server.toolTip == "Not on server tabs")
        #expect(empty.items[empty.index(of: server) - 1].identifier == ServerMenuBuilder.identifier(.showThumbnails))
        _ = pane.tabs.showConnections()
        #expect(!rig.controller.validateMenuItem(item) && item.toolTip == "Not on the Connections tab")
    }

    @Test func arrowKeysOpenAndCloseThroughTheList() async throws {
        let rig = try await projectRig()
        defer { rig.close() }
        let pane = rig.controller.left
        // A flat list: → and ← change nothing.
        try cursor(pane, on: "src")
        let flat = pane.model.rows
        pane.table.keyDown(with: try arrow(true))
        #expect(pane.model.rows == flat)
        rig.controller.toggleTreeCommand(nil)
        try cursor(pane, on: "src")
        pane.table.keyDown(with: try arrow(true))
        await rig.wait { row(pane, "src/core") != nil }
        #expect(row(pane, "src/main.swift") != nil)
        pane.table.keyDown(with: try arrow(true))
        #expect(pane.model.cursorRow?.entry?.identity == "src/core", "→ on an open folder: its first child")
        pane.table.keyDown(with: try arrow(false))
        #expect(pane.model.cursorRow?.entry?.identity == "src")
        pane.table.keyDown(with: try arrow(false))
        #expect(pane.model.cursor == 0 && row(pane, "src/core") != nil, "← climbs to the top, nothing closes (FR-P01)")
        pane.model.collapseAll()
        try cursor(pane, on: "src")
        // ⌥→ everything inside, ⌥← everything closed.
        pane.table.keyDown(with: try arrow(true, option: true))
        await rig.wait { row(pane, "src/core/parser.swift") != nil }
        #expect(row(pane, "src/core/lexer.swift") != nil)
        // View › Expand All Inside / Collapse All are enabled while the list has the keyboard.
        let collapse = try menuItem(#selector(TreeCommands.collapseAllCommand(_:)))
        #expect(pane.validateMenuItem(collapse))
        pane.table.keyDown(with: try arrow(false, option: true))
        #expect(pane.model.treeOpenPaths.isEmpty)
        #expect(!pane.validateMenuItem(collapse), "nothing open")
        #expect(pane.model.rows.compactMap(\.entry).allSatisfy { !$0.identity.contains("/") })
    }

    /// 035 FR-K01: a row inside an open folder fills Size and Modified as the list does.
    @Test func nestedRowsShowSizeAndDate() async throws {
        let rig = try await projectRig()
        defer { rig.close() }
        let pane = rig.controller.left
        rig.controller.toggleTreeCommand(nil)
        try cursor(pane, on: "src")
        pane.model.treeRightKey()
        await rig.wait { row(pane, "src/main.swift") != nil }
        let index = try #require(row(pane, "src/main.swift"))
        for id in [ColumnID.size, .modified] {
            let col = try #require(pane.table.tableColumns.firstIndex { $0.identifier == id.identifier })
            let cell = pane.table.view(atColumn: col, row: index, makeIfNecessary: true) as? NSTableCellView
            #expect(cell?.textField?.stringValue.isEmpty == false, "\(id) is filled")
        }
        ScreenGuard.expectNothingOnScreen()
    }

    @Test func cellsDrawGuidesAndCounts() async throws {
        let rig = try await projectRig()
        defer { rig.close() }
        let pane = rig.controller.left
        rig.controller.toggleTreeCommand(nil)
        try cursor(pane, on: "src")
        pane.model.treeRightKey()
        await rig.wait { row(pane, "src/core") != nil }
        let src = try nameCell(pane, "src")
        #expect(src.identifier == EntryCells.treeNameID)
        #expect(src.countField?.stringValue == "3 items", "an open folder counts its rows")
        #expect(src.accessibilityLabel()?.contains("expanded") == true)
        let core = try nameCell(pane, "src/core")
        await rig.wait { core.countField?.stringValue == "2 items" }
        #expect(core.countField?.stringValue == "2 items", "a closed folder's count is read lazily")
        #expect(core.guidesView?.guides == TreeGuides(continues: [true], isLast: false, disclosure: true))
        #expect(core.iconLeading?.constant == 44)
        // FR-D01: › on a closed folder, ⌄ on an open one, none on a file; the slot is the click zone.
        #expect(core.disclosureView?.isHidden == false && core.disclosureView?.image === EntryCells.closedArrow)
        #expect(core.disclosureLeading?.constant == CGFloat(TreeGuideLayout.disclosureX(depth: 1)))
        #expect(core.disclosureZone == 22...44)
        #expect(src.disclosureView?.image === EntryCells.openArrow)
        let readme = try nameCell(pane, "README.md")
        #expect(readme.countField?.stringValue == "", "files show nothing")
        #expect(readme.disclosureView?.isHidden == true && readme.disclosureZone == nil)
        // With thumbnails too: 48 pt rows, the 40 pt square, the same guides.
        rig.controller.toggleThumbnailsCommand(nil)
        #expect(pane.table.rowHeight == 48)
        let thumb = try nameCell(pane, "src/core")
        #expect(thumb.identifier == EntryCells.treeThumbnailNameID)
        #expect(thumb.guidesView?.iconSide == 40)
        let lines = TreeGuideLayout.lines(thumb.guidesView!.guides, rowHeight: 48, iconSide: 40)
        #expect(lines.contains(GuideLine(x1: 30, y1: 0, x2: 30, y2: 48)), "├ runs the full 48 pt")
        rig.controller.toggleThumbnailsCommand(nil)
    }

    /// A mouse-down at `x` in the Name cell of `identity` (in-process, never posted to the system).
    func press(_ pane: PaneViewController, _ identity: String, x: CGFloat, option: Bool = false) throws -> NSEvent {
        let name = try #require(pane.table.tableColumns.firstIndex { $0.identifier == ColumnID.name.identifier })
        let rect = pane.table.frameOfCell(atColumn: name, row: try #require(row(pane, identity)))
        let point = pane.table.convert(NSPoint(x: rect.minX + x, y: rect.midY), to: nil)
        return try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: point,
                                               modifierFlags: option ? [.option] : [], timestamp: 0,
                                               windowNumber: pane.table.window?.windowNumber ?? 0, context: nil,
                                               eventNumber: 0, clickCount: 1, pressure: 1))
    }

    /// FR-D02, FR-D04: a click in a folder's slot toggles it through the list; the name and file rows don't.
    @Test func aClickOnTheArrowTogglesTheFolder() async throws {
        let rig = try await projectRig()
        defer { rig.close() }
        let pane = rig.controller.left
        rig.controller.toggleTreeCommand(nil)
        try cursor(pane, on: "README.md")
        pane.table.layoutSubtreeIfNeeded()
        _ = try nameCell(pane, "src")
        let src = try #require(row(pane, "src"))
        #expect(pane.table.disclosureHit(try press(pane, "src", x: 12), row: src))
        #expect(!pane.table.disclosureHit(try press(pane, "src", x: 60), row: src), "the name is an ordinary click")
        _ = try nameCell(pane, "README.md")
        #expect(!pane.table.disclosureHit(try press(pane, "README.md", x: 12), row: try #require(row(pane, "README.md"))))
        // The whole mouse-down path: it toggles and returns before AppKit's own click handling.
        pane.table.mouseDown(with: try press(pane, "src", x: 12))
        await rig.wait { row(pane, "src/core") != nil }
        #expect(pane.model.cursorRow?.entry?.identity == "README.md", "the cursor stays")
        pane.table.layoutSubtreeIfNeeded()
        _ = try nameCell(pane, "src")
        pane.table.mouseDown(with: try press(pane, "src", x: 12))
        #expect(row(pane, "src/core") == nil)
        pane.table.layoutSubtreeIfNeeded()
        _ = try nameCell(pane, "src")
        pane.table.mouseDown(with: try press(pane, "src", x: 12, option: true))
        await rig.wait { row(pane, "src/core/parser.swift") != nil }
        #expect(row(pane, "src/core/parser.swift") != nil, "⌥-click opens everything inside")
    }

    @Test func theFolderRowMenuHasTheTreeGroup() async throws {
        let rig = try await projectRig()
        defer { rig.close() }
        let pane = rig.controller.left
        rig.controller.toggleTreeCommand(nil)
        let right = rig.controller.right
        right.model.moveCursor(to: try #require(right.model.rows.firstIndex { $0.entry?.name == "README.md" }))
        let src = try #require(row(pane, "src"))
        let menu = try #require(pane.table.menuForRow?(src))
        func item(_ menuItem: MenuItem) -> NSMenuItem? {
            menu.items.first { $0.identifier?.rawValue == "ctx.\(menuItem)" }
        }
        #expect(item(.treeExpand) != nil && item(.treeCollapse) == nil)
        #expect(item(.treeExpandAll)?.title == "Expand All Inside")
        #expect(item(.treeMakeRoot) != nil)
        #expect(item(.treeCopyHere)?.isEnabled == true, "the other pane's cursor item can come here")
        #expect(item(.treeMoveHere)?.title == "Move Here from Other Panel")
        fire(try #require(item(.treeExpandAll)))
        await rig.wait { row(pane, "src/core/parser.swift") != nil }
        #expect(row(pane, "src/core/parser.swift") != nil)
        let srcAgain = try #require(row(pane, "src"))
        let again = try #require(pane.table.menuForRow?(srcAgain))
        #expect(again.items.contains { $0.identifier?.rawValue == "ctx.treeCollapse" })
        // A file row: no tree group.
        let readme = try #require(row(pane, "README.md"))
        let file = try #require(pane.table.menuForRow?(readme))
        #expect(!file.items.contains { $0.identifier?.rawValue == "ctx.treeExpandAll" })
        // Make This the Root.
        let coreRow = try #require(row(pane, "src/core"))
        let core = try #require(pane.table.menuForRow?(coreRow))
        fire(try #require(core.items.first { $0.identifier?.rawValue == "ctx.treeMakeRoot" }))
        await rig.wait { pane.model.folder?.lastPathComponent == "core" }
        #expect(pane.model.folder?.lastPathComponent == "core")
    }

    // MARK: Copy into and out of a tree

    @Test func f5IntoATreeNeedsOneFolder() async throws {
        let rig = try await projectRig()
        defer { rig.close() }
        let tree = rig.controller.left
        let flat = rig.controller.right
        rig.controller.toggleTreeCommand(nil)
        try cursor(tree, on: "src")
        tree.model.treeRightKey()
        await rig.wait { row(tree, "src/ui") != nil }
        flat.activate()
        try cursor(flat, on: "README.md")
        let copy = try menuItem(#selector(ItemCommands.copyCommand(_:)))
        let move = try menuItem(#selector(ItemCommands.moveCommand(_:)))
        // The tree's cursor on a folder: that is the target.
        try cursor(tree, on: "src/ui")
        #expect(flat.validateMenuItem(copy) && copy.toolTip == nil)
        #expect(tree.transferFolder?.lastPathComponent == "ui")
        // Two folders marked: no single folder.
        try cursor(tree, on: "src/core")
        tree.model.toggleSelection(advance: false)
        try cursor(tree, on: "src/ui")
        tree.model.toggleSelection(advance: false)
        #expect(!flat.validateMenuItem(copy) && copy.toolTip == "Choose one folder in the tree")
        #expect(!flat.validateMenuItem(move))
        let bar = try #require(SheetDriver.views(FunctionKeyBarView.self, in: rig.window.contentView).first)
        flat.activate()
        let f5 = bar.cells.first { $0.number == 5 && !$0.shift }
        #expect(f5?.enabled == false && f5?.note == "Choose one folder in the tree")
        // A file under the cursor, nothing marked: none either.
        tree.model.deselectAll()
        try cursor(tree, on: "src/main.swift")
        #expect(!flat.validateMenuItem(copy))
        // One folder marked: it is the target wherever the cursor is.
        try cursor(tree, on: "docs")
        tree.model.toggleSelection(advance: false)
        try cursor(tree, on: "README.md")
        #expect(flat.validateMenuItem(copy))
        flat.copyCommand(nil)
        let dialog = try #require(rig.controller.copier.dialog)
        #expect(dialog.currentTargets?.first?.deletingLastPathComponent().lastPathComponent == "docs")
        rig.sheets.endAll()
    }

    @Test func f5OutOfATreeCanKeepTheFolders() async throws {
        let rig = try await projectRig()
        defer { rig.close() }
        let tree = rig.controller.left
        let flat = rig.controller.right
        let backup = rig.start.appending(path: "backup")
        flat.model.open(folder: backup)
        await rig.wait { flat.model.folder?.lastPathComponent == "backup" }
        rig.controller.toggleTreeCommand(nil)
        try cursor(tree, on: "src")
        await tree.model.expandAllInside()?.value
        try cursor(tree, on: "docs")
        tree.model.treeRightKey()
        await rig.wait { row(tree, "docs/guide.md") != nil }
        for identity in ["src/core/parser.swift", "src/core/lexer.swift", "docs/guide.md"] {
            try cursor(tree, on: identity)
            tree.model.toggleSelection(advance: false)
        }
        #expect(tree.model.commandEntries.count == 3)
        tree.activate()
        tree.copyCommand(nil)
        let dialog = try #require(rig.controller.copier.dialog)
        let sheet = try rig.sheets.requireSheet()
        let labels = rig.sheets.labels(in: sheet)
        #expect(labels.contains { $0.hasPrefix("3 items from 2 folders in") }, "\(labels)")
        let radios = rig.sheets.buttons(in: sheet).filter { $0.title.hasPrefix("Put them") || $0.title.hasPrefix("Keep their") }
        #expect(radios.map(\.title) == ["Put them side by side", "Keep their folders (docs/, src/core/)"])
        #expect(dialog.currentTargets?.map(\.lastPathComponent) == ["guide.md", "lexer.swift", "parser.swift"]
            || dialog.currentTargets?.allSatisfy { $0.deletingLastPathComponent().lastPathComponent == "backup" } == true)
        SheetDriver.press(try #require(radios.last))
        #expect(dialog.keepFolders)
        #expect(dialog.currentTargets?.contains { $0.path.hasSuffix("backup/src/core/parser.swift") } == true)
        dialog.confirmForTesting()
        let fm = FileManager.default
        await rig.wait(10) {
            fm.fileExists(atPath: backup.appending(path: "src/core/parser.swift").path)
                && fm.fileExists(atPath: backup.appending(path: "docs/guide.md").path)
                && !rig.controller.copier.isBusy
        }
        #expect(fm.fileExists(atPath: backup.appending(path: "src/core/lexer.swift").path))
        #expect(fm.fileExists(atPath: backup.appending(path: "docs/guide.md").path))
        #expect(!fm.fileExists(atPath: backup.appending(path: "guide.md").path))
        await rig.wait { tree.model.selection.isEmpty }
        #expect(tree.model.selection.isEmpty, "the copied items are unmarked")
        rig.sheets.endAll()
    }

    // MARK: Session

    @Test func theSessionRestoresOpenFolders() async throws {
        let rig = try await projectRig()
        defer { rig.close() }
        let pane = rig.controller.left
        rig.controller.toggleTreeCommand(nil)
        try cursor(pane, on: "src")
        await pane.model.expandAllInside()?.value
        try cursor(pane, on: "docs")
        pane.model.treeRightKey()
        await rig.wait { row(pane, "docs/guide.md") != nil }
        try cursor(pane, on: "src/core/lexer.swift")
        let snapshot = rig.controller.sessionSnapshot()
        let saved = try #require(snapshot.left.tabs.first)
        #expect(saved.tree)
        #expect(Set(saved.treeOpen) == ["src", "src/core", "src/ui", "docs"])
        #expect(saved.cursorName == "src/core/lexer.swift")
        #expect(snapshot.right.tabs.first?.tree == false)
        // docs goes away before the relaunch: it is dropped silently.
        try FileManager.default.removeItem(at: rig.start.appending(path: "docs"))
        let home = FileManager.default.homeDirectoryForCurrentUser
        let decoded = try #require(SessionCodec.decode(SessionCodec.encode(snapshot), home: home))
        let again = try AppRig(files: [], session: decoded)
        defer { again.close() }
        let restored = again.controller.left
        await again.wait { row(restored, "src/core/lexer.swift") != nil }
        #expect(restored.model.showsTree && restored.tabs.active.showsTree)
        #expect(row(restored, "src/ui") != nil)
        #expect(restored.model.cursorRow?.entry?.identity == "src/core/lexer.swift", "the cursor waits for its folder")
        #expect(!restored.model.treeOpenPaths.contains { $0.hasSuffix("/docs") })
        #expect(column(restored, .size)?.isHidden == false)
        #expect(!again.controller.right.model.showsTree)
    }
}
