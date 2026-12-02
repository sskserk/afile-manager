import Foundation
import Testing
@testable import BrowserCore

@MainActor
@Suite struct PaneModelTests {
    func make(_ tree: TempTree, watch: Bool = false) async -> PaneModel {
        let model = PaneModel(side: .left, startFolder: tree.root, watchFolders: watch)
        await model.start().value
        return model
    }

    func cursorName(_ model: PaneModel) -> String? { model.rows.names[model.cursor] }

    @Test func navigationIntoAndOutOfFolders() async throws {
        let tree = try TempTree()
        try tree.folder("Music")
        try tree.folder("Docs")
        try tree.file("Docs/inner.txt")
        try tree.file("zfile.txt")
        let model = await make(tree)
        #expect(model.folder?.path == tree.root.path)
        #expect(model.rows.names == ["..", "Docs", "Music", "zfile.txt"])
        #expect(model.cursor == 0)

        model.moveCursor(to: 2) // Music
        await model.openCursorRow()?.value
        #expect(model.folder?.lastPathComponent == "Music")
        #expect(model.rows.names == [".."])
        #expect(model.isEmptyFolder)
        #expect(model.cursor == 0)

        await model.goToParent()?.value
        #expect(model.folder?.path == tree.root.path)
        #expect(cursorName(model) == "Music")

        model.moveCursor(to: 3) // a file: nothing happens
        #expect(model.openCursorRow() == nil)
        #expect(model.folder?.path == tree.root.path)

        model.moveCursor(to: 1) // Docs
        await model.openCursorRow()?.value
        #expect(model.rows.names == ["..", "inner.txt"])
        model.moveCursor(to: 0) // `..` opens the parent
        await model.openCursorRow()?.value
        #expect(model.folder?.path == tree.root.path)
        #expect(cursorName(model) == "Docs")
    }

    @Test func rootHasNoParentRow() async throws {
        let model = PaneModel(side: .right, startFolder: URL(filePath: "/"), watchFolders: false)
        await model.start().value
        #expect(model.rows.first?.entry != nil)
        #expect(model.goToParent() == nil)
    }

    @Test func unreadableFolderKeepsTheCurrentOne() async throws {
        let tree = try TempTree()
        let locked = try tree.folder("locked")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
        let model = await make(tree)
        model.moveCursor(to: 1)
        await model.openCursorRow()?.value
        #expect(model.folder?.path == tree.root.path)
        #expect(model.notice == "Can’t open “locked”: no permission.")
    }

    @Test func unreadableStartFolderFallsBackToRoot() async throws {
        let model = PaneModel(side: .left, startFolder: URL(filePath: "/no/such/folder"), watchFolders: false)
        await model.start().value
        // The fallback navigation is chained; wait for it.
        try await waitUntil { model.folder != nil }
        #expect(model.folder?.path == "/")
        #expect(model.notice?.contains("no longer exists") == true)
    }

    @Test func staleReadsAreDropped() async throws {
        let tree = try TempTree()
        try tree.folder("start/child")
        let model = PaneModel(side: .left, startFolder: tree.root.appending(path: "start"), watchFolders: false)
        await model.start().value
        model.moveCursor(to: 1) // child
        let first = model.openCursorRow()
        let second = model.goToParent()
        await first?.value
        await second?.value
        #expect(model.folder?.path == tree.root.path)
        #expect(cursorName(model) == "start")
    }

    @Test func sortKeepsTheCursorOnItsEntry() async throws {
        let tree = try TempTree()
        try tree.file("a.txt", bytes: 1)
        try tree.file("b.txt", bytes: 3)
        try tree.file("c.txt", bytes: 2)
        let model = await make(tree)
        model.moveCursor(to: 1) // a.txt
        model.choose(.size)
        #expect(model.sort == SortOrder(column: .size, ascending: false))
        #expect(model.rows.names == ["..", "b.txt", "c.txt", "a.txt"])
        #expect(cursorName(model) == "a.txt")
        model.choose(.size)
        #expect(model.rows.names == ["..", "a.txt", "c.txt", "b.txt"])
        #expect(cursorName(model) == "a.txt")
    }

    @Test func sortSurvivesNavigation() async throws {
        let tree = try TempTree()
        try tree.folder("sub")
        let model = await make(tree)
        model.choose(.modified)
        model.moveCursor(to: 1)
        await model.openCursorRow()?.value
        #expect(model.sort == SortOrder(column: .modified, ascending: false))
    }

    @Test func hiddenToggle() async throws {
        let tree = try TempTree()
        try tree.file(".config")
        try tree.file("notes.txt")
        let model = await make(tree)
        #expect(model.rows.names == ["..", "notes.txt"])
        model.setShowHidden(true)
        #expect(model.rows.names == ["..", ".config", "notes.txt"])
        model.moveCursor(to: 1)
        model.setShowHidden(false)
        #expect(model.rows.names == ["..", "notes.txt"])
        #expect(cursorName(model) == "notes.txt")
    }

    @Test func refreshPicksUpChanges() async throws {
        let tree = try TempTree()
        try tree.file("a.txt")
        let model = await make(tree)
        model.moveCursor(to: 1)
        try tree.file("0-first.txt")
        await model.refresh()?.value
        #expect(model.rows.names == ["..", "0-first.txt", "a.txt"])
        #expect(cursorName(model) == "a.txt")
    }

    @Test func refreshCanPlaceTheCursorOnANewItem() async throws {
        let tree = try TempTree()
        try tree.file("a.txt")
        try tree.file("c.txt")
        let model = await make(tree)
        #expect(model.cursor == 0)
        try tree.file("b.txt")
        await model.refresh(placingCursorOn: "b.txt")?.value
        #expect(cursorName(model) == "b.txt")
        // The request is used once: a later refresh keeps the cursor where it is.
        model.moveCursor(to: 1)
        await model.refresh()?.value
        #expect(cursorName(model) == "a.txt")
        // A name that is not there leaves the cursor alone.
        await model.refresh(placingCursorOn: "missing")?.value
        #expect(cursorName(model) == "a.txt")
    }
}

/// Polls a condition in tests only (the app itself never polls).
@MainActor
func waitUntil(timeout: Duration = .seconds(3), _ condition: () -> Bool) async throws {
    let clock = ContinuousClock()
    let deadline = clock.now + timeout
    while !condition() {
        if clock.now > deadline { Issue.record("timed out"); return }
        try await Task.sleep(for: .milliseconds(10))
    }
}
