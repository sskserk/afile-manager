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

// MARK: - 030 remote mode (T033)

/// A server for panes: folders by path, errors by path, optionally held until the test delivers.
@MainActor
final class FakeRemoteSource: RemoteFolderSource {
    final class Handle: Cancellable {
        var cancelled = false
        var onCancel: (() -> Void)?
        func cancel() {
            guard !cancelled else { return }
            cancelled = true
            onCancel?()
        }
    }

    let connection: ConnectionID
    var folders: [String: [String: EntryKind]] = [:]
    var errors: [String: RemoteError] = [:]
    var hold = false
    var held: [(RemoteRef, @MainActor (Result<FolderListing, ListingError>) -> Void)] = []
    var calls: [String] = []
    var handles: [Handle] = []

    init(connection: ConnectionID = ConnectionID()) { self.connection = connection }

    func ref(_ path: String) -> RemoteRef { RemoteRef(connection: connection, path: path) }

    func result(for ref: RemoteRef) -> Result<FolderListing, ListingError> {
        if let error = errors[ref.path] {
            return .failure(.remote(error, RemoteErrorContext(name: "prod", host: "h", path: ref.path)))
        }
        guard let names = folders[ref.path] else {
            return .failure(.remote(.notFound(ref.path), RemoteErrorContext(name: "prod", host: "h", path: ref.path)))
        }
        let entries = names.map { name, kind in
            Entry(url: RemoteURL.make(ref.with(path: RemotePath.appending(name, to: ref.path))), name: name, kind: kind,
                  size: kind == .file ? 10 : nil, modified: nil, isHidden: name.hasPrefix("."))
        }
        return .success(FolderListing(folder: RemoteURL.make(ref), entries: entries))
    }

    func list(_ ref: RemoteRef, completion: @escaping @MainActor (Result<FolderListing, ListingError>) -> Void)
        -> Cancellable {
        calls.append(ref.path)
        let handle = Handle()
        handles.append(handle)
        handle.onCancel = {
            completion(.failure(.remote(.cancelled, RemoteErrorContext(name: "prod", host: "h", path: ref.path))))
        }
        if hold {
            held.append((ref, completion))
        } else {
            let result = result(for: ref)
            DispatchQueue.main.async { MainActor.assumeIsolated { if !handle.cancelled { completion(result) } } }
        }
        return handle
    }

    func deliverHeld() {
        let all = held
        held = []
        for (ref, completion) in all { completion(result(for: ref)) }
    }
}

@MainActor
@Suite struct PaneModelRemoteTests {
    func make(_ source: FakeRemoteSource) async throws -> (PaneModel, TempTree) {
        let tree = try TempTree()
        let model = PaneModel(side: .left, startFolder: tree.root, watchFolders: true)
        model.remoteSource = source
        await model.start().value
        return (model, tree)
    }

    func server() -> FakeRemoteSource {
        let source = FakeRemoteSource()
        source.folders = [
            "/": ["home": .folder, "etc": .folder],
            "/home": ["deploy": .folder, "notes.txt": .file, "current": .linkToFile, "data": .linkToFile],
            "/home/deploy": ["a.txt": .file, "b.txt": .file],
            "/home/current": ["inside.txt": .file],
        ]
        source.errors = ["/home/data": .notADirectory("/home/data")]
        return source
    }

    @Test func navigatesOnTheServerWithoutAFolderOrWatcher() async throws {
        let source = server()
        let (model, tree) = try await make(source)
        #expect(model.isWatching)
        await model.open(folder: RemoteURL.make(source.ref("/home"))).value
        #expect(model.folder == nil)
        #expect(model.location == RemoteURL.make(source.ref("/home")))
        #expect(model.remote == source.ref("/home"))
        #expect(model.showsRemote)
        #expect(!model.isWatching)
        #expect(model.rows.names == ["..", "deploy", "current", "data", "notes.txt"])
        model.moveCursor(to: 1)
        await model.openCursorRow()?.value
        #expect(model.remote?.path == "/home/deploy")
        await model.goToParent()?.value
        #expect(model.remote?.path == "/home")
        #expect(model.cursorName == "deploy")
        // Back to a local folder: remote mode ends.
        await model.open(folder: tree.root).value
        #expect(model.remote == nil)
        #expect(model.folder?.path == tree.root.path)
        #expect(model.isWatching)
    }

    @Test func parentAtTheRootLeavesTheServer() async throws {
        let source = server()
        let (model, tree) = try await make(source)
        defer { withExtendedLifetime(tree) {} }
        var left = 0
        model.onLeaveServer = { left += 1 }
        await model.open(folder: RemoteURL.make(source.ref("/"))).value
        #expect(model.rows.names == ["..", "etc", "home"])
        #expect(model.goToParent() == nil)
        model.moveCursor(to: 0)
        #expect(model.openCursorRow() == nil)
        #expect(left == 2)
    }

    @Test func aLinkTriesTheFolderThenTheFile() async throws {
        let source = server()
        let (model, tree) = try await make(source)
        defer { withExtendedLifetime(tree) {} }
        var opened: [URL] = []
        model.onOpenFile = { opened.append($0) }
        await model.open(folder: RemoteURL.make(source.ref("/home"))).value
        model.moveCursor(to: model.rows.firstIndex { $0.entry?.name == "current" }!)
        await model.openCursorRow()?.value
        #expect(model.remote?.path == "/home/current")
        await model.goToParent()?.value
        model.moveCursor(to: model.rows.firstIndex { $0.entry?.name == "data" }!)
        await model.openCursorRow()?.value
        #expect(model.remote?.path == "/home")
        #expect(opened == [RemoteURL.make(source.ref("/home/data"))])
        #expect(model.notice == nil)
        // A plain file goes to onOpenFile at once.
        model.moveCursor(to: model.rows.firstIndex { $0.entry?.name == "notes.txt" }!)
        #expect(model.openCursorRow() == nil)
        #expect(opened.last == RemoteURL.make(source.ref("/home/notes.txt")))
    }

    @Test func cancelLoadingKeepsTheOldRows() async throws {
        let source = server()
        let (model, tree) = try await make(source)
        defer { withExtendedLifetime(tree) {} }
        await model.open(folder: RemoteURL.make(source.ref("/home"))).value
        let before = model.rows
        source.hold = true
        let task = model.open(folder: RemoteURL.make(source.ref("/home/deploy")))
        for _ in 0..<20 { await Task.yield() }
        #expect(model.loadingRemotePath == "/home/deploy")
        model.cancelLoading()
        #expect(model.loadingRemotePath == nil)
        #expect(source.handles.last?.cancelled == true)
        await task.value
        source.deliverHeld()
        #expect(model.rows == before)
        #expect(model.remote?.path == "/home")
        #expect(model.notice == nil)
    }

    @Test func disconnectedKeepsRowsReadOnly() async throws {
        let source = server()
        let (model, tree) = try await make(source)
        defer { withExtendedLifetime(tree) {} }
        await model.open(folder: RemoteURL.make(source.ref("/home/deploy"))).value
        model.setRemoteState(.connected(home: "/home/deploy", capabilities: ServerCapabilities()))
        #expect(model.remoteConnected)
        let rows = model.rows
        model.markDisconnected(.connectionLost)
        #expect(model.rows == rows)
        #expect(model.isStale)
        #expect(!model.remoteConnected)
        #expect(model.remoteState == .disconnected(.connectionLost))
        let context = FunctionKeyContext(pane: model, canStartTransfer: true)
        #expect(!FunctionKeyBar.isEnabled(.view, in: context))
        // A re-list that works ends the stale state.
        model.setRemoteState(.connected(home: "/", capabilities: ServerCapabilities()))
        await model.reloadRemote()?.value
        #expect(!model.isStale)
        #expect(model.remoteConnected)
    }

    @Test func aLostConnectionDuringReReadMarksStale() async throws {
        let source = server()
        let (model, tree) = try await make(source)
        defer { withExtendedLifetime(tree) {} }
        await model.open(folder: RemoteURL.make(source.ref("/home/deploy"))).value
        source.errors["/home/deploy"] = .connectionLost
        await model.refresh()?.value
        #expect(model.isStale)
        #expect(model.rows.names == ["..", "a.txt", "b.txt"])
    }

    @Test func cursorIsRestoredAfterAReList() async throws {
        let source = server()
        let (model, tree) = try await make(source)
        defer { withExtendedLifetime(tree) {} }
        await model.open(folder: RemoteURL.make(source.ref("/home/deploy"))).value
        model.moveCursor(to: 2)
        #expect(model.cursorName == "b.txt")
        source.folders["/home/deploy"] = ["0.txt": .file, "a.txt": .file, "b.txt": .file]
        await model.refresh()?.value
        #expect(model.cursorName == "b.txt")
        await model.refresh(placingCursorOn: "0.txt")?.value
        #expect(model.cursorName == "0.txt")
    }

    @Test func placeholderAndConnectionsList() async throws {
        let source = server()
        let (model, tree) = try await make(source)
        defer { withExtendedLifetime(tree) {} }
        model.showRemotePlaceholder(source.ref("/srv"), state: .notConnected)
        #expect(model.rows.isEmpty)
        #expect(model.showsRemote)
        #expect(model.folder == nil && model.location == nil)
        #expect(!model.remoteConnected)
        source.folders["/srv"] = ["x": .file]
        await model.reloadRemote()?.value
        #expect(model.rows.names == ["..", "x"])
        model.showConnectionsList()
        #expect(model.showsConnections)
        #expect(model.remote == nil && model.rows.isEmpty && model.folder == nil)
    }

    @Test func aFailedUserNavigationStaysWithANotice() async throws {
        let source = server()
        let (model, tree) = try await make(source)
        defer { withExtendedLifetime(tree) {} }
        await model.open(folder: RemoteURL.make(source.ref("/home"))).value
        source.errors["/home/deploy"] = .permissionDenied("/home/deploy")
        model.moveCursor(to: 1)
        await model.openCursorRow()?.value
        #expect(model.remote?.path == "/home")
        #expect(model.notice == "Permission denied on the server: /home/deploy.")
    }
}
