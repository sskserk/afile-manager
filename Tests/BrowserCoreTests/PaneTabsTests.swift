import Foundation
import Testing
@testable import BrowserCore

@MainActor
@Suite struct PaneTabsTests {
    /// A pane on `folder` with tabs, started and settled.
    func make(_ folder: URL, side: Side = .left) async -> PaneTabs {
        let model = PaneModel(side: side, startFolder: folder, watchFolders: false)
        let tabs = PaneTabs(model: model)
        await model.start().value
        return tabs
    }

    /// Waits until the model shows `folder` (restores run as tasks the tabs do not return).
    func settle(_ tabs: PaneTabs, on folder: URL) async {
        for _ in 0..<200 {
            if tabs.model.folder?.standardizedFileURL.path == folder.standardizedFileURL.path { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    func names(_ tabs: PaneTabs) -> [String] { tabs.list.tabs.map { TabText.title(for: $0.folder) } }

    func tree() throws -> TempTree {
        let tree = try TempTree()
        try tree.folder("A")
        try tree.folder("B")
        try tree.file("a1.txt", in: "A")
        try tree.file("a2.txt", in: "A")
        try tree.file("b1.txt", in: "B")
        try tree.file("b2.txt", in: "B")
        return tree
    }

    @Test func startsWithOneTabOnTheStartFolder() async throws {
        let tree = try tree()
        let tabs = await make(tree.root)
        #expect(tabs.list.count == 1)
        #expect(tabs.active.folder.path == tree.root.path)
        #expect(!tabs.canReopen)
    }

    @Test func newTabCopiesTheShownTabWithoutReading() async throws {
        let tree = try tree()
        let a = tree.root.appending(path: "A", directoryHint: .isDirectory)
        let tabs = await make(a)
        tabs.model.choose(.size)
        tabs.model.moveCursor(to: 2)
        let name = tabs.model.cursorName
        var changes = 0
        tabs.onChange = { changes += 1 }
        #expect(tabs.newTab())
        #expect(tabs.list.count == 2)
        #expect(tabs.list.activeIndex == 1)
        #expect(tabs.active.folder == tabs.list.tabs[0].folder)
        #expect(tabs.list.tabs[0].cursorName == name)
        #expect(tabs.model.cursorName == name) // the shown listing is unchanged
        #expect(changes == 1)
    }

    @Test func switchingRestoresEachTabsFolderSortAndCursor() async throws {
        let tree = try tree()
        let a = tree.root.appending(path: "A", directoryHint: .isDirectory)
        let b = tree.root.appending(path: "B", directoryHint: .isDirectory)
        let tabs = await make(a)
        tabs.model.moveCursor(to: 2) // a2.txt
        tabs.newTab()
        await tabs.model.open(folder: b).value
        tabs.model.choose(.name) // Name descending
        tabs.model.moveCursor(to: 1)
        let bCursor = tabs.model.cursorName
        #expect(names(tabs) == ["A", "B"])

        tabs.cycle(forward: true) // wraps to A
        await settle(tabs, on: a)
        #expect(tabs.list.activeIndex == 0)
        #expect(tabs.model.cursorName == "a2.txt")
        #expect(tabs.model.sort == .default)

        tabs.cycle(forward: false) // wraps back to B
        await settle(tabs, on: b)
        #expect(tabs.model.cursorName == bCursor)
        #expect(tabs.model.sort == SortOrder(column: .name, ascending: false))
    }

    @Test func rapidSwitchingKeepsEveryTabsFolder() async throws {
        let tree = try tree()
        let a = tree.root.appending(path: "A", directoryHint: .isDirectory)
        let b = tree.root.appending(path: "B", directoryHint: .isDirectory)
        let tabs = await make(a)
        tabs.newTab()
        await tabs.model.open(folder: b).value
        tabs.newTab()
        await tabs.model.goToParent()?.value
        #expect(names(tabs) == ["A", "B", PaneTabsTests.title(tree.root)])
        // Several switches before any read lands: no tab may take another tab's folder.
        tabs.cycle(forward: true) // → A
        tabs.cycle(forward: true) // → B, before A landed
        await settle(tabs, on: b)
        #expect(names(tabs) == ["A", "B", PaneTabsTests.title(tree.root)])
        #expect(tabs.list.activeIndex == 1)
    }

    static func title(_ url: URL) -> String { TabText.title(for: url) }

    @Test func aGoneCursorEntryFallsBackToTheFirstRow() async throws {
        let tree = try tree()
        let a = tree.root.appending(path: "A", directoryHint: .isDirectory)
        let tabs = await make(a)
        tabs.model.moveCursor(to: 2) // a2.txt
        tabs.newTab()
        await tabs.model.goToParent()?.value
        try FileManager.default.removeItem(at: a.appending(path: "a2.txt"))
        tabs.select(tabs.list.tabs[0].id)
        await settle(tabs, on: a)
        #expect(tabs.model.cursor == 0)
    }

    @Test func aGoneFolderFallsBackToItsParentWithANotice() async throws {
        let tree = try tree()
        let a = tree.root.appending(path: "A", directoryHint: .isDirectory)
        let tabs = await make(a)
        tabs.newTab()
        await tabs.model.goToParent()?.value
        try FileManager.default.removeItem(at: a)
        tabs.select(tabs.list.tabs[0].id)
        for _ in 0..<200 where tabs.model.notice == nil { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(tabs.model.folder?.path == tree.root.path)
        #expect(tabs.model.notice?.contains("“A”") == true)
        #expect(tabs.active.folder.path == tree.root.path) // the tab follows
    }

    @Test func closingTheActiveTabShowsItsNeighbor() async throws {
        let tree = try tree()
        let a = tree.root.appending(path: "A", directoryHint: .isDirectory)
        let b = tree.root.appending(path: "B", directoryHint: .isDirectory)
        let tabs = await make(a)
        tabs.newTab()
        await tabs.model.open(folder: b).value
        tabs.select(tabs.list.tabs[0].id)
        await settle(tabs, on: a)
        #expect(tabs.close(tabs.active.id) == .closed)
        await settle(tabs, on: b)
        #expect(tabs.model.folder?.lastPathComponent == "B")
        #expect(tabs.close(tabs.active.id) == .lastTab)
        #expect(tabs.canReopen)

        tabs.reopen()
        await settle(tabs, on: a)
        #expect(names(tabs) == ["A", "B"])
        #expect(tabs.list.activeIndex == 0)
    }

    @Test func pinnedTabsAskBeforeClosing() async throws {
        let tree = try tree()
        let tabs = await make(tree.root)
        tabs.newTab()
        tabs.togglePin(tabs.active.id)
        #expect(tabs.active.pinned)
        #expect(tabs.close(tabs.active.id) == .needsConfirmation)
        #expect(tabs.list.count == 2)
        #expect(tabs.close(tabs.active.id, confirmed: true) == .closed)
        #expect(tabs.list.count == 1)
    }

    @Test func navigatingAPinnedTabOpensANewTab() async throws {
        let tree = try tree()
        let tabs = await make(tree.root)
        tabs.togglePin(tabs.active.id)
        tabs.model.moveCursor(to: 1) // A
        await tabs.model.openCursorRow()?.value
        #expect(names(tabs).count == 2)
        #expect(tabs.list.tabs[0].pinned && tabs.list.tabs[0].folder.path == tree.root.path)
        #expect(tabs.list.tabs[0].cursorName == "A")
        #expect(!tabs.active.pinned)
        #expect(tabs.active.folder.lastPathComponent == "A")
        #expect(tabs.list.activeIndex == 1)

        // Going up from a pinned tab forks too.
        tabs.togglePin(tabs.active.id) // the tab on A
        await tabs.model.goToParent()?.value
        #expect(tabs.list.count == 3)
        #expect(tabs.list.activeIndex == 2)
        #expect(tabs.list.tabs[1].pinned && tabs.list.tabs[1].folder.lastPathComponent == "A")
        #expect(tabs.active.folder.path == tree.root.path)
    }

    @Test func aPinnedTabAtTheLimitNavigatesInPlace() async throws {
        let tree = try tree()
        let tabs = await make(tree.root)
        for _ in 1..<TabList.maxTabs { tabs.newTab() }
        tabs.togglePin(tabs.active.id)
        tabs.model.moveCursor(to: 1) // A
        await tabs.model.openCursorRow()?.value
        #expect(tabs.list.count == TabList.maxTabs)
        #expect(tabs.active.pinned)
        #expect(tabs.active.folder.lastPathComponent == "A")
        #expect(tabs.model.notice == TabText.limitReached)
        #expect(!tabs.newTab())
    }

    @Test func swapExchangesOnlyTheShownTabs() async throws {
        let tree = try tree()
        let a = tree.root.appending(path: "A", directoryHint: .isDirectory)
        let b = tree.root.appending(path: "B", directoryHint: .isDirectory)
        let left = await make(a)
        let right = await make(b, side: .right)
        left.newTab()
        left.togglePin(left.active.id) // swap never forks
        left.model.choose(.size)
        PaneTabs.swapActive(left, right)
        #expect(left.list.count == 2 && right.list.count == 1)
        #expect(left.active.folder.lastPathComponent == "B")
        #expect(right.active.folder.lastPathComponent == "A")
        #expect(left.active.pinned)
        #expect(right.model.sort.column == .size)
    }

    @Test func movingTheActiveTabAcrossShowsTheNeighbor() async throws {
        let tree = try tree()
        let a = tree.root.appending(path: "A", directoryHint: .isDirectory)
        let b = tree.root.appending(path: "B", directoryHint: .isDirectory)
        let left = await make(a)
        let right = await make(b, side: .right)
        left.model.moveCursor(to: 2)
        left.newTab()
        await left.model.goToParent()?.value
        left.select(left.list.tabs[0].id)
        await settle(left, on: a)
        let moving = left.active.id
        let result = PaneTabs.move(moving, from: left, to: right)
        #expect(result == .moved(toIndex: 1, wasActive: true))
        await settle(left, on: tree.root)
        #expect(left.list.count == 1)
        #expect(right.list.count == 2)
        #expect(right.list.activeIndex == 0) // not shown where it lands
        #expect(right.list.tabs[1].cursorName == "a2.txt") // carried along
        #expect(right.model.folder?.lastPathComponent == "B")

        // The only tab can't leave; a pinned tab can't move.
        #expect(PaneTabs.move(left.active.id, from: left, to: right) == .refused(.onlyTab))
        #expect(left.model.notice == TabText.moveOnlyTabRefused)
        right.togglePin(right.active.id)
        right.moveActive(by: 1)
        #expect(right.model.notice == TabText.movePinnedRefused)
    }

    @Test func moveActiveStepsAndIsQuietAtTheEnds() async throws {
        let tree = try tree()
        let tabs = await make(tree.root)
        tabs.newTab()
        let id = tabs.active.id
        tabs.moveActive(by: 1) // already last
        #expect(tabs.list.activeIndex == 1)
        tabs.moveActive(by: -1)
        #expect(tabs.list.activeIndex == 0)
        #expect(tabs.active.id == id)
        #expect(tabs.model.notice == nil)
    }

    @Test func closeOthersShowsTheKeptTab() async throws {
        let tree = try tree()
        let a = tree.root.appending(path: "A", directoryHint: .isDirectory)
        let tabs = await make(tree.root)
        tabs.newTab()
        await tabs.model.open(folder: a).value
        let kept = tabs.list.tabs[0].id
        tabs.closeOthers(keeping: kept)
        await settle(tabs, on: tree.root)
        #expect(tabs.list.count == 1)
        #expect(tabs.active.id == kept)
        #expect(tabs.model.folder?.path == tree.root.path)
    }

    @Test func reopenOnAnEmptyListSaysSo() async throws {
        let tree = try tree()
        let tabs = await make(tree.root)
        tabs.reopen()
        #expect(tabs.model.notice == TabText.noClosedTabs)
    }

    @Test func landingsReportTheirCause() async throws {
        let tree = try tree()
        let model = PaneModel(side: .left, startFolder: tree.root, watchFolders: false)
        var landings: [Landing] = []
        model.onLanding = { landings.append($0) }
        await model.start().value
        model.moveCursor(to: 1)
        await model.openCursorRow()?.value
        await model.restore(folder: tree.root, sort: .default, cursorName: "B").value
        #expect(landings.map(\.cause) == [.system, .user, .system])
        #expect(landings[1].previousCursorName == "A")
        #expect(landings[1].previousFolder?.path == tree.root.path)
        #expect(model.cursorName == "B")
        await model.refresh()?.value
        #expect(landings.count == 3) // a re-read is not a landing
    }

    @Test func readableFallbackSkipsTheFolderAndUsesHomeAtTheRoot() throws {
        let tree = try tree()
        let gone = tree.root.appending(path: "A/missing/deeper", directoryHint: .isDirectory)
        #expect(PaneModel.readableFallback(for: gone, home: tree.root).lastPathComponent == "A")
        let a = tree.root.appending(path: "A", directoryHint: .isDirectory)
        #expect(PaneModel.readableFallback(for: a, home: tree.root).path == tree.root.path)
        let home = URL(filePath: "/Users")
        #expect(PaneModel.readableFallback(for: URL(filePath: "/nonexistent-\(UUID())"), home: home).path == "/Users")
    }
}
