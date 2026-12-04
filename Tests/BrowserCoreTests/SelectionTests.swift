import Foundation
import Testing
@testable import BrowserCore
@testable import SSHTestSupport

/// 006: FileManager's selection rules (spec Clarifications, research R2).
@Suite struct SelectionTests {
    /// `..` then the named entries; names ending in `/` are folders.
    func rows(_ names: [String], parent: Bool = true) -> [Row] {
        var out: [Row] = parent ? [.parent(URL(filePath: "/x"))] : []
        for name in names {
            if name.hasSuffix("/") {
                out.append(.entry(entry(String(name.dropLast()), .folder)))
            } else {
                out.append(.entry(entry(name, size: 100)))
            }
        }
        return out
    }

    func selected(_ s: Selection, _ rows: [Row]) -> [String] {
        s.entries(in: rows).map(\.name)
    }

    // MARK: Keyboard

    @Test func toggleFlipsAndSkipsParent() {
        let r = rows(["a", "b"])
        var s = Selection()
        #expect(s.toggle(at: 0, rows: r) == nil)
        #expect(s.isEmpty)
        #expect(s.toggle(at: 1, rows: r) == true)
        #expect(selected(s, r) == ["a"])
        #expect(s.toggle(at: 1, rows: r) == false)
        #expect(s.isEmpty)
        #expect(s.toggle(at: 9, rows: r) == nil)
    }

    @Test func fillDownSelectsPassedRowsNotTheLanding() {
        let r = rows(["a", "b", "c", "d"]) // .. a b c d at 0...4
        var s = Selection()
        s.fill(from: 2, to: 3, overflow: false, rows: r) // Shift+↓ on b
        #expect(selected(s, r) == ["b"])
        s.fill(from: 3, to: 4, overflow: false, rows: r) // Shift+↓ on c
        #expect(selected(s, r) == ["b", "c"])
    }

    @Test func fillAtTheBoundaryIncludesTheLandingRow() {
        let r = rows(["a", "b", "c"])
        var s = Selection()
        // Shift+End from a: always overflow, so c is included.
        let (index, overflow) = CursorMove.end.resolve(cursor: 1, count: r.count)
        s.fill(from: 1, to: index, overflow: overflow, rows: r)
        #expect(selected(s, r) == ["a", "b", "c"])
        // Shift+↓ on the last row: no move, overflow; toggles it.
        var t = Selection()
        let down = CursorMove.down.resolve(cursor: 3, count: r.count)
        #expect(down == (3, true))
        t.fill(from: 3, to: down.index, overflow: down.overflow, rows: r)
        #expect(selected(t, r) == ["c"])
    }

    @Test func fillTakesTheToggledStateOfTheOldRow() {
        let r = rows(["a", "b", "c", "d"])
        var s = Selection()
        s.selectAll(rows: r)
        s.fill(from: 1, to: 3, overflow: false, rows: r) // a was selected → deselect a, b
        #expect(selected(s, r) == ["c", "d"])
    }

    @Test func fillFromParentSelectsAndSkipsParent() {
        let r = rows(["a", "b"])
        var s = Selection()
        s.fill(from: 0, to: 2, overflow: true, rows: r) // Shift+End from ..
        #expect(selected(s, r) == ["a", "b"])
        s.fill(from: 2, to: 0, overflow: true, rows: r) // Shift+Home from b (selected → deselect)
        #expect(selected(s, r) == [])
    }

    @Test func shiftDownThenUpIsNotSymmetric() {
        // FileManager: each press toggles the cursor's item independently.
        let r = rows(["a", "b", "c", "d"])
        var s = Selection()
        var cursor = 1
        for _ in 0..<3 {
            let (i, o) = CursorMove.down.resolve(cursor: cursor, count: r.count)
            s.fill(from: cursor, to: i, overflow: o, rows: r); cursor = i
        }
        #expect(selected(s, r) == ["a", "b", "c"])
        for _ in 0..<3 {
            let (i, o) = CursorMove.up.resolve(cursor: cursor, count: r.count)
            s.fill(from: cursor, to: i, overflow: o, rows: r); cursor = i
        }
        #expect(selected(s, r) == ["a", "d"])
    }

    @Test func cursorMoves() {
        #expect(CursorMove.up.resolve(cursor: 0, count: 5) == (0, true))
        #expect(CursorMove.up.resolve(cursor: 3, count: 5) == (2, false))
        #expect(CursorMove.pageDown(3).resolve(cursor: 1, count: 5) == (4, false))
        #expect(CursorMove.pageDown(3).resolve(cursor: 2, count: 5) == (4, true))
        #expect(CursorMove.pageUp(3).resolve(cursor: 3, count: 5) == (0, false))
        #expect(CursorMove.pageUp(3).resolve(cursor: 2, count: 5) == (0, true))
        #expect(CursorMove.home.resolve(cursor: 0, count: 5) == (0, true))
        #expect(CursorMove.end.resolve(cursor: 4, count: 5) == (4, true))
        #expect(CursorMove.down.resolve(cursor: 0, count: 0) == (0, false))
    }

    // MARK: Mouse

    @Test func shiftClickRangeSelectsAndShrinks() {
        let r = rows(["a", "b", "c", "d"])
        var s = Selection()
        s.extendRange(to: 3, cursor: 1, rows: r) // anchor a, to c
        #expect(selected(s, r) == ["a", "b", "c"])
        s.extendRange(to: 2, cursor: 3, rows: r) // back to b: c leaves
        #expect(selected(s, r) == ["a", "b"])
        s.extendRange(to: 1, cursor: 2, rows: r) // back to the anchor: empty range
        #expect(selected(s, r) == [])
        s.extendRange(to: 4, cursor: 1, rows: r)
        #expect(selected(s, r) == ["a", "b", "c", "d"])
    }

    @Test func shiftClickFromASelectedAnchorDeselects() {
        let r = rows(["a", "b", "c", "d"])
        var s = Selection()
        s.selectAll(rows: r)
        s.extendRange(to: 3, cursor: 1, rows: r)
        #expect(selected(s, r) == ["d"])
    }

    @Test func shiftClickNeverSelectsParentAndEndRangeRestarts() {
        let r = rows(["a", "b"])
        var s = Selection()
        s.extendRange(to: 0, cursor: 2, rows: r) // from b up to ..
        #expect(selected(s, r) == ["a", "b"])
        s.endRange()
        #expect(s.anchor == nil)
        s.extendRange(to: 1, cursor: 1, rows: r) // new anchor a, empty range
        #expect(selected(s, r) == ["a", "b"])
    }

    @Test func commandClickWithNothingSelectedTakesTheCursorRow() {
        let r = rows(["a", "b", "c"])
        var s = Selection()
        s.commandClick(at: 3, cursor: 1, rows: r)
        #expect(selected(s, r) == ["a", "c"])
        s.commandClick(at: 3, cursor: 3, rows: r)
        #expect(selected(s, r) == ["a"])
    }

    @Test func commandClickCursorRowExceptions() {
        let r = rows(["a", "b", "c"])
        // Cursor on `..`: it never joins.
        var s = Selection()
        s.commandClick(at: 2, cursor: 0, rows: r)
        #expect(selected(s, r) == ["b"])
        // ⌘-click A off, then ⌘-click B: only B (Finder).
        var t = Selection()
        t.commandClick(at: 1, cursor: 1, rows: r) // a on
        t.commandClick(at: 1, cursor: 1, rows: r) // a off, cursor stays on a
        t.commandClick(at: 2, cursor: 1, rows: r)
        #expect(selected(t, r) == ["b"])
        // After a plain click the memory is gone.
        var u = Selection()
        u.commandClick(at: 1, cursor: 1, rows: r)
        u.commandClick(at: 1, cursor: 1, rows: r)
        u.plainClick()
        u.commandClick(at: 2, cursor: 1, rows: r)
        #expect(selected(u, r) == ["a", "b"])
        // ⌘-click on `..`: nothing.
        var v = Selection()
        v.commandClick(at: 0, cursor: 0, rows: r)
        #expect(v.isEmpty)
    }

    // MARK: Bulk

    @Test func bulkOperations() {
        let r = rows(["a", "b", "F/"])
        var s = Selection()
        s.selectAll(rows: r)
        #expect(selected(s, r) == ["a", "b", "F"])
        s.toggle(at: 1, rows: r)
        s.invert(rows: r)
        #expect(selected(s, r) == ["a"])
        s.add(["b"])
        s.remove(["a"])
        #expect(selected(s, r) == ["b"])
        s.deselectAll()
        #expect(s.isEmpty)
    }

    @Test func retainDropsVanishedNames() {
        var s = Selection()
        s.selectAll(rows: rows(["a", "b", "c"]))
        let after = rows(["a", "c", "d"])
        s.retain(rows: after)
        #expect(selected(s, after) == ["a", "c"])
    }

    @Test func sameKind() {
        let png = Row.entry(entry("x.PNG", size: 1))
        let readme = Row.entry(entry("README", size: 1))
        let folder = Row.entry(entry("F.d", .folder))
        #expect(SameKind.of(png) == .fileExtension("png"))
        #expect(SameKind.of(readme) == .noExtension)
        #expect(SameKind.of(folder) == .folders)
        #expect(SameKind.of(.parent(URL(filePath: "/"))) == nil)
        #expect(SameKind.fileExtension("png").matches(entry("y.png")))
        #expect(!SameKind.fileExtension("png").matches(entry("y.png.txt")))
        #expect(!SameKind.folders.matches(entry("y.png")))
        #expect(SameKind.folders.matches(entry("App.app", .package)))
        #expect(SameKind.noExtension.matches(entry(".gitignore")))
        #expect(!SameKind.noExtension.matches(entry("G", .folder)))
    }

    @Test func globPatterns() {
        #expect(SelectionPattern.matches("photo.JPG", pattern: "*.jpg"))
        #expect(SelectionPattern.matches("a.txt", pattern: "?.txt"))
        #expect(!SelectionPattern.matches("ab.txt", pattern: "?.txt"))
        #expect(SelectionPattern.matches("anything", pattern: "*"))
        #expect(SelectionPattern.matches("a.b.c", pattern: "a*c"))
        #expect(!SelectionPattern.matches("a.txt", pattern: ""))
        #expect(!SelectionPattern.matches("a.txt", pattern: "*.jpg"))
        #expect(SelectionPattern.matches("[x].txt", pattern: "[x]*"))
        #expect(SelectionPattern.matches("Ünï.txt", pattern: "ün*"))
        let r = rows(["a.txt", "b.jpg", "c.TXT"])
        #expect(SelectionPattern.matchingNames(in: r, pattern: "*.txt") == ["a.txt", "c.TXT"])
        #expect(SelectionPattern.matchingNames(in: r, pattern: "*") == ["a.txt", "b.jpg", "c.TXT"])
    }

    // MARK: Text

    @Test func statusLine() {
        #expect(SelectionText.status(SelectionSummary()) == nil)
        #expect(SelectionText.status(SelectionSummary(totalFiles: 10, totalDirs: 2, totalBytes: 5_000_000))
                == "No selection, 10 files and 2 dirs.")
        #expect(SelectionText.status(SelectionSummary(totalFiles: 1)) == "No selection, 1 file.")
        #expect(SelectionText.status(SelectionSummary(totalDirs: 2)) == "No selection, 0 files and 2 dirs.")
        let some = SelectionSummary(selectedFiles: 3, totalFiles: 10, selectedDirs: 1, totalDirs: 2,
                                    selectedBytes: 1_200_000, totalBytes: 5_000_000)
        #expect(SelectionText.status(some)
                == "1.20 MB of 5.00 MB (24%) selected in 3 of 10 files and 1 of 2 dirs.")
        let filesOnly = SelectionSummary(selectedFiles: 1, totalFiles: 1, selectedBytes: 0, totalBytes: 0)
        #expect(SelectionText.status(filesOnly) == "0 bytes of 0 bytes (0%) selected in 1 of 1 file.")
        #expect(SelectionText.status(SelectionSummary(selectedDirs: 1, totalDirs: 2)) == "1 of 2 dirs selected.")
        #expect(SelectionText.percent(part: 1, total: 3) == 33)
        #expect(SelectionText.percent(part: 5, total: 0) == 0)
    }

    @Test func summaryCountsRows() {
        var r = rows(["a", "b", "F/"])
        r.append(.entry(entry("L", .linkToFile, size: 7)))
        var s = Selection()
        s.toggle(at: 1, rows: r)
        s.toggle(at: 3, rows: r)
        let sum = SelectionSummary(rows: r, selection: s)
        #expect(sum == SelectionSummary(selectedFiles: 1, totalFiles: 3, selectedDirs: 1, totalDirs: 1,
                                        selectedBytes: 100, totalBytes: 207))
    }

    @Test func menuHeaderAndLabels() {
        #expect(SelectionText.menuHeader(entries: [entry("a", size: 1000), entry("b", size: 200)]) == "2 items · 1.20 kB")
        #expect(SelectionText.menuHeader(entries: [entry("a", size: 1), entry("F", .folder)]) == "2 items")
        #expect(SelectionText.toggled(name: "a.txt", selected: true) == "a.txt selected")
        #expect(SelectionText.sameKindLabel(.fileExtension("png")) == "Select all with extension *.png")
        #expect(SelectionText.sameKindLabel(nil) == "Select all of the same kind")
        #expect(SelectionText.matchCount(0) == "No matches")
        #expect(SelectionText.matchCount(1) == "1 match")
        #expect(SelectionText.matchCount(1234) == "1,234 matches")
    }
}

/// 006: the pane keeps, clears and uses the selection (temp folders only).
@MainActor
@Suite struct PaneSelectionTests {
    func make(_ tree: TempTree) async -> PaneModel {
        let model = PaneModel(side: .left, startFolder: tree.root, watchFolders: false)
        await model.start().value
        return model
    }

    func names(_ model: PaneModel) -> [String] { model.selectedEntries.map(\.name) }

    @Test func spaceAndInsert() async throws {
        let tree = try TempTree()
        for n in ["a", "b", "c"] { try tree.file(n) }
        let model = await make(tree)
        #expect(model.rows.names == ["..", "a", "b", "c"])
        model.toggleSelection(advance: false) // on ..
        #expect(model.selection.isEmpty)
        model.toggleSelection(advance: true) // .. → a, nothing selected
        #expect(model.cursor == 1 && model.selection.isEmpty)
        model.toggleSelection(advance: true)
        model.toggleSelection(advance: true)
        #expect(names(model) == ["a", "b"])
        #expect(model.cursor == 3)
        model.toggleSelection(advance: true) // last row: toggles, stays
        #expect(names(model) == ["a", "b", "c"] && model.cursor == 3)
        model.toggleSelection(advance: false)
        #expect(names(model) == ["a", "b"] && model.cursor == 3)
    }

    @Test func commandEntriesFallBackToTheCursor() async throws {
        let tree = try TempTree()
        try tree.file("a")
        try tree.file("b")
        let model = await make(tree)
        #expect(model.commandEntries.isEmpty) // on ..
        model.moveCursor(to: 2)
        #expect(model.commandEntries.map(\.name) == ["b"])
        model.commandClick(row: 1)
        #expect(model.commandEntries.map(\.name) == ["a", "b"])
        #expect(model.cursor == 1)
    }

    @Test func navigationClearsRefreshKeepsSortKeeps() async throws {
        let tree = try TempTree()
        try tree.folder("Sub")
        try tree.file("a", bytes: 3)
        try tree.file("b", bytes: 1)
        let model = await make(tree)
        model.selectAll()
        #expect(names(model) == ["Sub", "a", "b"])
        model.choose(.size)
        #expect(Set(names(model)) == ["Sub", "a", "b"])
        try FileManager.default.removeItem(at: tree.root.appending(path: "b"))
        await model.refresh()?.value
        #expect(Set(names(model)) == ["Sub", "a"])
        model.moveCursor(to: model.rows.names.firstIndex(of: "Sub")!)
        await model.openCursorRow()?.value
        #expect(model.selection.isEmpty)
        model.selectAll() // only `..`: nothing
        #expect(model.selection.isEmpty)
        await model.goToParent()?.value
        #expect(model.selection.isEmpty)
    }

    @Test func hidingHiddenDropsThem() async throws {
        let tree = try TempTree()
        try tree.file(".h")
        try tree.file("v")
        let model = PaneModel(side: .left, startFolder: tree.root, showHidden: true, watchFolders: false)
        await model.start().value
        model.selectAll()
        #expect(names(model) == [".h", "v"])
        model.setShowHidden(false)
        #expect(names(model) == ["v"])
    }

    @Test func patternsSameKindAndCursorJump() async throws {
        let tree = try TempTree()
        for n in ["a.txt", "b.png", "c.TXT", "d.png"] { try tree.file(n) }
        try tree.folder("F")
        let model = await make(tree)
        #expect(model.matchCount(pattern: "*.txt") == 2)
        model.moveCursor(to: 0)
        #expect(model.apply(pattern: "*.txt", adding: true) == 2)
        #expect(names(model) == ["a.txt", "c.TXT"])
        #expect(model.cursorName == "a.txt") // first newly selected
        model.moveCursor(to: model.rows.names.firstIndex(of: "b.png")!)
        model.selectSameKind()
        #expect(names(model) == ["a.txt", "b.png", "c.TXT", "d.png"])
        model.apply(pattern: "*.TXT", adding: false)
        #expect(names(model) == ["b.png", "d.png"])
        model.moveCursor(to: model.rows.names.firstIndex(of: "F")!)
        model.selectSameKind()
        #expect(names(model) == ["F", "b.png", "d.png"])
        model.invertSelection()
        #expect(names(model) == ["a.txt", "c.TXT"])
        model.deselect(names: ["a.txt"])
        #expect(names(model) == ["c.TXT"])
        model.deselectAll()
        #expect(model.selection.isEmpty)
    }

    @Test func shiftMovesAndClicks() async throws {
        let tree = try TempTree()
        for n in ["a", "b", "c", "d"] { try tree.file(n) }
        let model = await make(tree)
        model.moveCursor(to: 2)
        model.move(.down, extending: true)
        model.move(.down, extending: true)
        #expect(names(model) == ["b", "c"] && model.cursor == 4)
        model.move(.home, extending: false)
        #expect(model.cursor == 0 && names(model) == ["b", "c"])
        model.deselectAll()
        model.moveCursor(to: 1)
        model.shiftClick(row: 3)
        #expect(names(model) == ["a", "b", "c"] && model.cursor == 3)
        model.shiftClick(row: 2)
        #expect(names(model) == ["a", "b"])
        model.endSelectionRange()
        model.plainClick(row: 4)
        #expect(names(model) == ["a", "b"] && model.cursor == 4)
    }

    @Test func swapPanesClearsBoth() async throws {
        let one = try TempTree()
        let two = try TempTree()
        try one.file("x")
        try two.file("y")
        let left = await make(one)
        let right = await make(two)
        left.selectAll()
        right.selectAll()
        left.exchange(with: right)
        #expect(left.selection.isEmpty && right.selection.isEmpty)
    }

    @Test func selectAllOfTenThousandIsFast() async throws {
        let tree = try TempTree()
        // Off the main actor: 10,000 files take seconds on a busy machine and would stall every other main-actor test.
        await LocalSSHServer.makeFiles(tree.root.path, count: 10_000) { "f\($0)" }
        let model = await make(tree)
        let clock = ContinuousClock()
        let took = clock.measure {
            model.selectAll()
            _ = SelectionText.status(model.summary)
        }
        #expect(model.selection.count == 10_000)
        #expect(took < .milliseconds(100))
    }
}

// MARK: - 029: identities in a Found list

extension SelectionTests {
    func found(_ relative: String) -> Entry {
        let name = (relative as NSString).lastPathComponent
        return Entry(url: URL(filePath: "/r/\(relative)"), name: name, kind: .file, size: 1, modified: nil,
                     isHidden: false, identity: relative)
    }

    @Test func sameNamesInAFoundListAreSelectedApart() {
        let rows: [Row] = [.entry(found("a/x.txt")), .entry(found("b/x.txt")), .entry(found("y.txt"))]
        var selection = Selection()
        selection.toggle(at: 0, rows: rows)
        #expect(selection.isSelected(rows[0]))
        #expect(!selection.isSelected(rows[1]))
        #expect(selection.entries(in: rows).map(\.url.path) == ["/r/a/x.txt"])
        selection.selectAll(rows: rows)
        #expect(selection.count == 3)
        #expect(SelectionPattern.matchingNames(in: rows, pattern: "x.*") == ["a/x.txt", "b/x.txt"])
    }

    @Test func folderListingsStillKeyByName() {
        let plain = entry("x.txt")
        #expect(plain.identity == "x.txt")
        var selection = Selection()
        selection.toggle(at: 0, rows: [.entry(plain)])
        #expect(selection.isSelected(name: "x.txt"))
        let rows: [Row] = [.entry(entry("a")), .entry(entry("b"))]
        #expect(CursorRules.afterSort(entryAt: 1, oldRows: rows, newRows: rows.reversed()) == 0)
    }
}
