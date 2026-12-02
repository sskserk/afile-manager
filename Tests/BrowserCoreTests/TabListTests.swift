import Foundation
import Testing
@testable import BrowserCore

@Suite struct TabListTests {
    static func tab(_ name: String, pinned: Bool = false) -> TabState {
        TabState(folder: URL(filePath: "/t/\(name)", directoryHint: .isDirectory), pinned: pinned)
    }

    /// A list of tabs named by `names`, the first active.
    static func list(_ names: [String], pinned: Set<String> = []) -> TabList {
        var list = TabList(first: tab(names[0], pinned: pinned.contains(names[0])))
        for name in names.dropFirst() {
            list.insertAfterActive(tab(name, pinned: pinned.contains(name)))
        }
        list.select(list.tabs[0].id)
        return list
    }

    func names(_ list: TabList) -> [String] { list.tabs.map { TabText.title(for: $0.folder) } }
    func activeName(_ list: TabList) -> String { TabText.title(for: list.active.folder) }
    func id(_ list: TabList, _ name: String) -> TabID { list.tabs.first { TabText.title(for: $0.folder) == name }!.id }

    @Test func insertAfterActiveActivatesAndRespectsTheLimit() {
        var list = Self.list(["a", "b"])
        do { let r = list.insertAfterActive(Self.tab("n")); #expect(r) }
        #expect(names(list) == ["a", "n", "b"])
        #expect(activeName(list) == "n")
        for i in 0..<7 { let r = list.insertAfterActive(Self.tab("x\(i)")); #expect(r) }
        #expect(list.count == TabList.maxTabs)
        #expect(list.isFull)
        do { let r = list.insertAfterActive(Self.tab("over")); #expect(!r) }
        #expect(list.count == 10)
    }

    @Test func copyIsUnpinnedWithANewIdentity() {
        let original = TabState(folder: URL(filePath: "/a"), sort: SortOrder(column: .size, ascending: false),
                                cursorName: "x", pinned: true)
        let copy = original.copy()
        #expect(copy.id != original.id)
        #expect(!copy.pinned)
        #expect(copy.folder == original.folder && copy.sort == original.sort && copy.cursorName == "x")
    }

    @Test func neighborWrapsAndIsNilWithOneTab() {
        var list = Self.list(["a", "b", "c"])
        #expect(list.neighbor(forward: false) == id(list, "c"))
        #expect(list.neighbor(forward: true) == id(list, "b"))
        list.select(id(list, "c"))
        #expect(list.neighbor(forward: true) == id(list, "a"))
        #expect(Self.list(["solo"]).neighbor(forward: true) == nil)
    }

    @Test func closingActiveHandsOnRightThenLeft() {
        var list = Self.list(["a", "b", "c"])
        list.select(id(list, "b"))
        do { let r = list.close(id(list, "b")); #expect(r == .closed(activeChanged: true)) }
        #expect(activeName(list) == "c")
        do { let r = list.close(id(list, "c")); #expect(r == .closed(activeChanged: true)) }
        #expect(activeName(list) == "a")
        do { let r = list.close(id(list, "a")); #expect(r == .lastTab) }
        #expect(list.count == 1)
    }

    @Test func closingABackgroundTabKeepsTheActiveOne() {
        var list = Self.list(["a", "b", "c"])
        do { let r = list.close(id(list, "c")); #expect(r == .closed(activeChanged: false)) }
        #expect(activeName(list) == "a")
        do { let r = list.close(TabID()); #expect(r == .notFound) }
    }

    @Test func closeOthersKeepsPinnedAndRecordsRightToLeft() {
        var list = Self.list(["a", "p", "b", "c"], pinned: ["p"])
        list.closeOthers(keeping: id(list, "b"))
        #expect(names(list) == ["p", "b"])
        #expect(activeName(list) == "b")
        // Reopening one by one rebuilds the original arrangement.
        while case .reopened = list.reopen() {}
        #expect(names(list) == ["a", "p", "b", "c"])
    }

    @Test func reopenRestoresPlaceActiveAndFields() {
        var list = Self.list(["a", "b", "c"])
        list.update(id(list, "b")) { $0.cursorName = "file.txt"; $0.pinned = true
            $0.sort = SortOrder(column: .modified, ascending: false) }
        let closedID = id(list, "b")
        _ = list.close(closedID)
        do { let r = list.reopen(); #expect(r == .reopened(closedID)) }
        #expect(names(list) == ["a", "b", "c"])
        #expect(list.activeID == closedID)
        #expect(list.active.cursorName == "file.txt" && list.active.pinned)
        #expect(list.active.sort == SortOrder(column: .modified, ascending: false))
        do { let r = list.reopen(); #expect(r == .empty) }
    }

    @Test func reopenAtTheEndWhenThePaneShrankAndRefusesWhenFull() {
        var list = Self.list(["a", "b", "c", "d"])
        _ = list.close(id(list, "d"))
        _ = list.close(id(list, "c"))
        _ = list.close(id(list, "b"))
        // Last closed is b (index 1) → index 1; then c (index 2) → 2; d (index 3) → 3.
        _ = list.reopen()
        _ = list.reopen()
        _ = list.reopen()
        #expect(names(list) == ["a", "b", "c", "d"])

        // The old position is past the end now: the tab goes last.
        var shrunk = Self.list(["a", "b", "c"])
        _ = shrunk.close(id(shrunk, "c"))
        var other = Self.list(["o"])
        _ = TabList.move(id(shrunk, "b"), from: &shrunk, to: &other)
        _ = shrunk.reopen()
        #expect(names(shrunk) == ["a", "c"])

        var full = Self.list((0..<10).map { "t\($0)" })
        _ = full.close(id(full, "t3"))
        full.insertAfterActive(Self.tab("fill"))
        do { let r = full.reopen(); #expect(r == .full) }
        #expect(full.closed.count == 1)
    }

    @Test func closedListKeepsTheLastTen() {
        var list = Self.list(["keep"])
        for i in 0..<12 {
            list.insertAfterActive(Self.tab("c\(i)"))
            _ = list.close(list.activeID)
        }
        #expect(list.closed.count == TabList.closedLimit)
        #expect(TabText.title(for: list.closed.first!.tab.folder) == "c2")
        #expect(TabText.title(for: list.closed.last!.tab.folder) == "c11")
    }

    @Test func reorderRules() {
        var list = Self.list(["a", "b", "c", "p"], pinned: ["p"])
        do { let r = list.reorder(id(list, "a"), to: 2); #expect(r == .moved(toIndex: 2, wasActive: true)) }
        #expect(names(list) == ["b", "c", "a", "p"])
        #expect(activeName(list) == "a")
        do { let r = list.reorder(id(list, "a"), to: 2); #expect(r == .unchanged) }
        do { let r = list.reorder(id(list, "b"), to: 99); #expect(r == .moved(toIndex: 3, wasActive: false)) }
        #expect(names(list) == ["c", "a", "p", "b"])
        do { let r = list.reorder(id(list, "p"), to: 0); #expect(r == .refused(.pinned)) }
        do { let r = list.reorder(TabID(), to: 0); #expect(r == .refused(.notFound)) }
        // An unpinned tab may land before a pinned one.
        do { let r = list.reorder(id(list, "b"), to: 0); #expect(r == .moved(toIndex: 0, wasActive: false)) }
    }

    @Test func moveAcrossPanes() {
        var left = Self.list(["a", "b", "p"], pinned: ["p"])
        var right = Self.list(["x", "y"])
        let a = id(left, "a")
        do { let r = TabList.move(a, from: &left, to: &right, at: 1); #expect(r == .moved(toIndex: 1, wasActive: true)) }
        #expect(names(left) == ["b", "p"])
        #expect(activeName(left) == "b")
        #expect(names(right) == ["x", "a", "y"])
        #expect(activeName(right) == "x") // never activated where it lands
        #expect(right.tab(a)?.id == a)
        #expect(left.closed.isEmpty && right.closed.isEmpty) // a move is not a close

        do { let r = TabList.move(id(left, "p"), from: &left, to: &right); #expect(r == .refused(.pinned)) }
        var solo = Self.list(["s"])
        do { let r = TabList.move(id(solo, "s"), from: &solo, to: &right); #expect(r == .refused(.onlyTab)) }
        // Appends by default.
        do { let r = TabList.move(id(left, "b"), from: &left, to: &right, at: nil); #expect(r == .moved(toIndex: 3, wasActive: true)) }
        #expect(names(left) == ["p"])
        var more = Self.list(["m", "n"])
        do { let r = TabList.move(id(more, "n"), from: &more, to: &right); #expect(r == .moved(toIndex: 4, wasActive: false)) }
        var full = Self.list((0..<10).map { "f\($0)" })
        do { let r = TabList.move(id(right, "y"), from: &right, to: &full); #expect(r == .refused(.full)) }
    }

    @Test func otherUnpinned() {
        let list = Self.list(["a", "p"], pinned: ["p"])
        #expect(!list.hasOtherUnpinned(than: id(list, "a")))
        #expect(list.hasOtherUnpinned(than: id(list, "p")))
    }

    // MARK: TabDrop

    let spans = [TabSpan(minX: 0, maxX: 100), TabSpan(minX: 105, maxX: 205), TabSpan(minX: 210, maxX: 310)]

    @Test func dropSlots() {
        #expect(TabDrop.slot(at: 10, in: spans) == 0)
        #expect(TabDrop.slot(at: 50, in: spans) == 0)
        #expect(TabDrop.slot(at: 51, in: spans) == 1)
        #expect(TabDrop.slot(at: 200, in: spans) == 2)
        #expect(TabDrop.slot(at: 400, in: spans) == 3)
        #expect(TabDrop.slot(at: 5, in: []) == 0)
    }

    @Test func dropLines() {
        #expect(TabDrop.lineX(slot: 0, in: spans, barMinX: 0) == 0)
        #expect(TabDrop.lineX(slot: 1, in: spans, barMinX: 0) == 102.5)
        #expect(TabDrop.lineX(slot: 3, in: spans, barMinX: 0) == 310)
        #expect(TabDrop.lineX(slot: 0, in: [], barMinX: 7) == 7)
    }

    @Test func dropResolution() {
        // Same pane: the two slots touching the tab mean "stay".
        #expect(TabDrop.resolve(slot: 1, sourceIndex: 1, targetCount: 3, samePane: true) == .unchanged)
        #expect(TabDrop.resolve(slot: 2, sourceIndex: 1, targetCount: 3, samePane: true) == .unchanged)
        #expect(TabDrop.resolve(slot: 3, sourceIndex: 1, targetCount: 3, samePane: true) == .move(toIndex: 2))
        #expect(TabDrop.resolve(slot: 0, sourceIndex: 1, targetCount: 3, samePane: true) == .move(toIndex: 0))
        // Other pane.
        #expect(TabDrop.resolve(slot: 2, sourceIndex: 0, targetCount: 3, samePane: false) == .move(toIndex: 2))
        #expect(TabDrop.resolve(slot: 2, sourceIndex: 0, targetCount: 10, samePane: false) == .refused)
    }

    // MARK: TabText

    @Test func texts() {
        #expect(TabText.title(for: URL(filePath: "/")) == "/")
        #expect(TabText.title(for: URL(filePath: "/Users/me/Documents/", directoryHint: .isDirectory)) == "Documents")
        #expect(TabText.title(for: URL(filePath: "/Volumes/USB")) == "USB")
        #expect(TabText.tooltip(for: URL(filePath: "/Users/me/Docs")) == "/Users/me/Docs")
        let pinned = TabState(folder: URL(filePath: "/a/Work"), pinned: true)
        #expect(TabText.accessibilityLabel(for: pinned) == "Work, pinned")
        #expect(TabText.barLabel(.left) == "Left pane tabs")
        #expect(TabText.barLabel(.right) == "Right pane tabs")
        #expect(TabText.pinLabel(pinned: false) == "Pin tab")
        #expect(TabText.pinLabel(pinned: true) == "Unpin tab")
        #expect(TabText.refusal(.full) == "Tab limit reached")
        #expect(TabText.refusal(.pinned) == "Pinned tabs stay in place. Unpin this one to move it.")
        #expect(TabText.refusal(.onlyTab) == "This is the only tab in this pane, so it stays.")
        #expect(TabText.refusal(.notFound) == nil)
    }
}
