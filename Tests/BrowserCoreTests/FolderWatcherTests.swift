import Foundation
import Testing
@testable import BrowserCore

@MainActor
final class EventBox {
    var events: [WatchEvent] = []
}

@MainActor
@Suite struct FolderWatcherTests {
    @Test func reportsCreateRenameDelete() async throws {
        let tree = try TempTree()
        let box = EventBox()
        let watcher = try #require(FolderWatcher(folder: tree.root) { box.events.append($0) })
        defer { watcher.cancel() }

        let file = try tree.file("new.txt")
        try await waitUntil { !box.events.isEmpty }
        #expect(box.events.allSatisfy { $0 == .contentsChanged })

        box.events.removeAll()
        try FileManager.default.moveItem(at: file, to: tree.root.appending(path: "renamed.txt"))
        try await waitUntil { !box.events.isEmpty }
        #expect(box.events.first == .contentsChanged)

        box.events.removeAll()
        try FileManager.default.removeItem(at: tree.root.appending(path: "renamed.txt"))
        try await waitUntil { !box.events.isEmpty }
        #expect(box.events.first == .contentsChanged)
    }

    @Test func reportsFolderGone() async throws {
        let tree = try TempTree()
        let sub = try tree.folder("sub")
        let box = EventBox()
        let watcher = try #require(FolderWatcher(folder: sub) { box.events.append($0) })
        defer { watcher.cancel() }
        try FileManager.default.removeItem(at: sub)
        try await waitUntil { box.events.contains(.folderGone) }
    }

    @Test func cancelledWatcherIsSilent() async throws {
        let tree = try TempTree()
        let box = EventBox()
        let watcher = try #require(FolderWatcher(folder: tree.root) { box.events.append($0) })
        watcher.cancel()
        try tree.file("x.txt")
        try await Task.sleep(for: .milliseconds(200))
        #expect(box.events.isEmpty)
    }

    @Test func paneFollowsChangesInTheShownFolder() async throws {
        let tree = try TempTree()
        try tree.file("b.txt")
        let model = PaneModel(side: .left, startFolder: tree.root)
        await model.start().value
        model.moveCursor(to: 1)
        try tree.file("a.txt")
        try await waitUntil { model.rows.names == ["..", "a.txt", "b.txt"] }
        #expect(model.rows.names[model.cursor] == "b.txt")
        try FileManager.default.removeItem(at: tree.root.appending(path: "b.txt"))
        try await waitUntil { model.rows.names == ["..", "a.txt"] }
        #expect(model.cursor == 1)
        model.stop()
    }

    @Test func paneMovesUpWhenItsFolderIsDeleted() async throws {
        let tree = try TempTree()
        try tree.folder("sub/deeper")
        let model = PaneModel(side: .left, startFolder: tree.root.appending(path: "sub/deeper", directoryHint: .isDirectory))
        await model.start().value
        try FileManager.default.removeItem(at: tree.root.appending(path: "sub"))
        try await waitUntil { model.folder?.path == tree.root.path }
        #expect(model.notice?.contains("was removed") == true)
        model.stop()
    }
}
