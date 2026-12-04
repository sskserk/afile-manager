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

// MARK: - 029: Found tabs

extension PaneTabsTests {
    func foundList(_ tree: TempTree, masks: String = "*.txt") -> FoundList {
        let roots = FindRoots(roots: [tree.root], displayRoot: tree.root, recursive: true, crossDevices: false)
        let paths = ["A/a1.txt", "A/a2.txt", "B/b1.txt"]
        let items = paths.map { path in
            FoundItem(node: FindNode(path: tree.root.appending(path: path).path, name: (path as NSString).lastPathComponent,
                                     kind: .file, size: 0),
                      displayRoot: tree.root, home: URL(filePath: "/nonexistent-home"))
        }
        return FoundList(query: FindQuery(masks: masks), roots: roots, items: items,
                         summary: FindSummary(state: .complete, filesFound: items.count))
    }

    @Test func panelInsertsAFoundTabAfterTheActiveOneAndReplacesItInPlace() async throws {
        let tree = try tree()
        let tabs = await make(tree.root)
        tabs.newTab()
        tabs.select(tabs.list.tabs[0].id)
        #expect(tabs.showFound(foundList(tree)))
        #expect(tabs.list.count == 3)
        #expect(tabs.list.activeIndex == 1)
        #expect(tabs.active.isFound)
        #expect(!tabs.active.pinned)
        #expect(tabs.model.showsFound)
        #expect(tabs.model.folder == nil)
        #expect(tabs.model.rows.count == 3)
        #expect(!tabs.model.rows.contains { $0.entry == nil })
        #expect(TabText.title(for: tabs.active) == "Found: *.txt")
        // A second Panel replaces it, in its place.
        tabs.select(tabs.list.tabs[2].id)
        await settle(tabs, on: tree.root)
        let second = foundList(tree, masks: "a*")
        #expect(tabs.showFound(second))
        #expect(tabs.list.count == 3)
        #expect(tabs.list.activeIndex == 1)
        #expect(tabs.active.found?.id == second.id)
    }

    @Test func navigationFromAFoundTabOpensANewTab() async throws {
        let tree = try tree()
        let tabs = await make(tree.root)
        tabs.showFound(foundList(tree))
        let foundID = tabs.active.id
        // Return on a file: its folder in a new tab, cursor on it.
        let row = try #require(tabs.model.rows.firstIndex { $0.entry?.name == "b1.txt" })
        tabs.model.moveCursor(to: row)
        tabs.model.openCursorRow()
        let folderB = tree.root.appending(path: "B")
        await settle(tabs, on: folderB)
        #expect(tabs.list.count == 3)
        #expect(tabs.list.index(of: foundID) == 1)
        #expect(tabs.list.activeIndex == 2)
        #expect(tabs.model.folder?.path == folderB.path)
        #expect(tabs.model.cursorName == "b1.txt")
        // Backspace on the Found tab: the search root in a new tab.
        tabs.select(foundID)
        #expect(tabs.model.showsFound)
        tabs.model.goToParent()
        await settle(tabs, on: tree.root)
        #expect(tabs.list.count == 4)
        #expect(tabs.list.tab(foundID)?.isFound == true)
    }

    @Test func navigationFromAFoundTabRefusesAtTheLimit() async throws {
        let tree = try tree()
        let tabs = await make(tree.root)
        for _ in 0..<(TabList.maxTabs - 2) { tabs.newTab() }
        tabs.showFound(foundList(tree))
        #expect(tabs.list.isFull)
        tabs.model.goToParent()
        #expect(tabs.list.count == TabList.maxTabs)
        #expect(tabs.model.showsFound)
        #expect(tabs.model.notice == TabText.limitReached)
    }

    @Test func currentTabsLeaveFoundTabsOut() async throws {
        let tree = try tree()
        let tabs = await make(tree.root)
        tabs.newTab()
        tabs.showFound(foundList(tree))
        #expect(tabs.list.count == 3)
        #expect(tabs.list.activeIndex == 2)
        let current = tabs.currentTabs()
        #expect(current.tabs.count == 2)
        #expect(!current.tabs.contains { $0.isFound })
        #expect(current.activeIndex == 1)
        // The session never holds a Found tab.
        let pane = PaneSession(tabs: current.tabs.map(TabSession.init), activeIndex: current.activeIndex,
                               home: tree.root)
        let data = SessionCodec.encode(SessionState(left: pane, right: pane))
        let text = String(decoding: data, as: UTF8.self)
        #expect(!text.contains("Found"))
        let decoded = try #require(SessionCodec.decode(data, home: tree.root))
        #expect(decoded.left.tabs.count == 2)
    }

    @Test func foundTabsAreNotRememberedPinnedOrMoved() async throws {
        let tree = try tree()
        let tabs = await make(tree.root)
        tabs.showFound(foundList(tree))
        let id = tabs.active.id
        tabs.togglePin(id)
        #expect(tabs.list.tab(id)?.pinned == false)
        let other = await make(tree.root, side: .right)
        #expect(PaneTabs.move(id, from: tabs, to: other) == .refused(.foundTab))
        #expect(TabText.refusal(.foundTab) == nil)
        #expect(tabs.close(id) == .closed)
        await settle(tabs, on: tree.root)
        #expect(!tabs.canReopen)
        #expect(!tabs.model.showsFound)
    }

    @Test func aNewTabFromAFoundTabIsANormalTabOfItsRoot() async throws {
        let tree = try tree()
        let tabs = await make(tree.root)
        tabs.showFound(foundList(tree))
        tabs.newTab()
        await settle(tabs, on: tree.root)
        #expect(!tabs.active.isFound)
        #expect(tabs.active.folder.path == tree.root.path)
        #expect(tabs.model.folder?.path == tree.root.path)
    }

    @Test func switchingBackToAFoundTabKeepsItsCursorByIdentity() async throws {
        let tree = try tree()
        let tabs = await make(tree.root)
        tabs.newTab()
        tabs.showFound(foundList(tree))
        let foundID = tabs.active.id
        let row = try #require(tabs.model.rows.firstIndex { $0.entry?.name == "a2.txt" })
        tabs.model.moveCursor(to: row)
        tabs.select(tabs.list.tabs[0].id)
        await settle(tabs, on: tree.root)
        #expect(!tabs.model.showsFound)
        tabs.select(foundID)
        #expect(tabs.model.cursorRow?.entry?.identity == "A/a2.txt")
    }

    @Test func pruneFoundDropsMissingItems() async throws {
        let tree = try tree()
        let tabs = await make(tree.root)
        tabs.showFound(foundList(tree))
        try FileManager.default.removeItem(at: tree.root.appending(path: "A/a1.txt"))
        tabs.pruneFound()
        #expect(tabs.model.rows.compactMap(\.entry?.name).sorted() == ["a2.txt", "b1.txt"])
        #expect(tabs.active.found?.items.count == 2)
    }
}

// MARK: - 030 remote and Connections tabs (T034, T036)

@MainActor
@Suite struct RemoteTabsTests {
    func make(_ source: FakeRemoteSource) async throws -> (PaneTabs, TempTree) {
        let tree = try TempTree()
        let model = PaneModel(side: .left, startFolder: tree.root, watchFolders: false)
        model.remoteSource = source
        let tabs = PaneTabs(model: model)
        await model.start().value
        return (tabs, tree)
    }

    func source() -> FakeRemoteSource {
        let source = FakeRemoteSource()
        source.folders = ["/": ["srv": .folder], "/srv": ["a.txt": .file]]
        return source
    }

    func settle() async { for _ in 0..<40 { await Task.yield() } }

    @Test func tabStateKnowsRemoteAndConnections() {
        let ref = RemoteRef(connection: ConnectionID(), path: "/srv")
        let remote = TabState(folder: RemoteURL.make(ref), pinned: true)
        #expect(remote.remote == ref)
        #expect(!remote.isConnections)
        let copy = remote.copy()
        #expect(copy.remote == ref && !copy.pinned && copy.id != remote.id)
        let home = URL(filePath: "/Users/u", directoryHint: .isDirectory)
        let connections = TabState(folder: home, pinned: true, isConnections: true)
        #expect(!connections.pinned)
        #expect(connections.remote == nil)
        let copied = connections.copy(home: home)
        #expect(!copied.isConnections && copied.folder == home)
    }

    @Test func oneConnectionsTabPerPane() {
        let home = URL(filePath: "/Users/u", directoryHint: .isDirectory)
        var list = TabList(first: TabState(folder: home))
        let shown = list.showConnections(home: home, sort: .default)
        #expect(shown)
        #expect(list.count == 2 && list.active.isConnections)
        let connectionsID = list.activeID
        list.select(list.tabs[0].id)
        let again = list.showConnections(home: home, sort: .default)
        #expect(again)
        #expect(list.count == 2 && list.activeID == connectionsID)
        // Leaving a server in another tab turns that tab into the list and drops the old one.
        let remote = TabState(folder: RemoteURL.make(RemoteRef(connection: ConnectionID(), path: "/")))
        list.insertAfterActive(remote)
        list.makeConnections(remote.id, home: home)
        #expect(list.tabs.filter(\.isConnections).map(\.id) == [remote.id])
        list.setPinned(remote.id, true)
        #expect(list.tab(remote.id)?.pinned == false)
        // Moving a Connections tab into a pane that has one is refused.
        var other = TabList(first: TabState(folder: home))
        other.showConnections(home: home, sort: .default)
        #expect(TabList.move(remote.id, from: &list, to: &other) == .refused(.connectionsTab))
    }

    @Test func leavingTheServerTurnsTheTabIntoConnections() async throws {
        let source = source()
        let (tabs, tree) = try await make(source)
        defer { withExtendedLifetime(tree) {} }
        await tabs.openRemote(source.ref("/srv"), newTab: false)?.value
        #expect(tabs.active.remote?.path == "/srv")
        #expect(tabs.connectionsInUse == [source.connection])
        await tabs.model.goToParent()?.value
        #expect(tabs.active.remote?.path == "/")
        #expect(tabs.model.goToParent() == nil)
        #expect(tabs.active.isConnections)
        #expect(tabs.model.showsConnections)
        #expect(tabs.connectionsInUse.isEmpty)
        #expect(tabs.list.count == 1)
    }

    @Test func currentTabsKeepRemoteAndConnectionsTabs() async throws {
        let source = source()
        let (tabs, tree) = try await make(source)
        defer { withExtendedLifetime(tree) {} }
        await tabs.openRemote(source.ref("/srv"), newTab: true)?.value
        await settle()
        tabs.model.moveCursor(to: 1)
        tabs.showConnections()
        let (saved, active) = tabs.currentTabs()
        #expect(saved.count == 3)
        #expect(saved[1].remote?.path == "/srv")
        #expect(saved[1].cursorName == "a.txt")
        #expect(saved[2].isConnections)
        #expect(active == 2)
        // A copy of the remote tab (New tab) is the same place, shown without a read.
        tabs.select(saved[1].id)
        await settle()
        let calls = source.calls.count
        tabs.newTab()
        #expect(tabs.active.remote?.path == "/srv")
        #expect(source.calls.count == calls)
    }

    @Test func aConnectFromTheConnectionsTabMakesItRemote() async throws {
        let source = source()
        let (tabs, tree) = try await make(source)
        defer { withExtendedLifetime(tree) {} }
        tabs.showConnections()
        #expect(tabs.active.isConnections)
        await tabs.openRemote(source.ref("/srv"), newTab: false)?.value
        #expect(!tabs.active.isConnections)
        #expect(tabs.active.remote?.path == "/srv")
        #expect(tabs.list.count == 2)
    }

    @Test func remoteAndConnectionsTitles() {
        let id = ConnectionID()
        let names: (ConnectionID) -> String? = { $0 == id ? "prod" : nil }
        let remote = TabState(folder: RemoteURL.make(RemoteRef(connection: id, path: "/var/www/site")))
        #expect(TabText.title(for: remote, connectionName: names) == "site · prod")
        let root = TabState(folder: RemoteURL.make(RemoteRef(connection: id, path: "/")))
        #expect(TabText.title(for: root, connectionName: names) == "/ · prod")
        let home = URL(filePath: "/Users/u", directoryHint: .isDirectory)
        #expect(TabText.title(for: TabState(folder: home, isConnections: true), connectionName: names) == "Connections")
        #expect(TabText.title(for: TabState(folder: home), connectionName: names, home: home) == "u")
        #expect(TabText.accessibilityLabel(for: remote, connectionName: names) == "site on the server prod")
        let connection = Connection(id: id, name: "prod", host: "prod.example.com", user: "deploy")
        #expect(TabText.remoteTooltip(for: RemoteRef(connection: id, path: "/srv"), connection: connection)
            == "deploy@prod.example.com:/srv")
    }
}

// MARK: - 030 US3: deleting a connection in use (T072)

@MainActor
@Suite struct DropConnectionTests {
    func settle() async { for _ in 0..<40 { await Task.yield() } }

    @Test func itsTabsGoToTheHomeFolder() async throws {
        let tree = try TempTree()
        let model = PaneModel(side: .left, startFolder: tree.root, watchFolders: false)
        let source = FakeRemoteSource()
        source.folders = ["/": ["srv": .folder], "/srv": ["a.txt": .file]]
        model.remoteSource = source
        let tabs = PaneTabs(model: model)
        await model.start().value
        await tabs.openRemote(source.ref("/srv"), newTab: true)?.value
        tabs.togglePin(tabs.list.activeID)
        await tabs.openRemote(source.ref("/"), newTab: true)?.value
        await settle()
        #expect(tabs.list.count == 3)
        #expect(tabs.connectionsInUse == [source.connection])
        // Another connection: nothing changes.
        #expect(!tabs.dropConnection(ConnectionID()))
        #expect(tabs.dropConnection(source.connection))
        await settle()
        #expect(tabs.connectionsInUse.isEmpty)
        #expect(tabs.list.count == 3)
        #expect(tabs.list.tabs.allSatisfy { $0.remote == nil })
        #expect(tabs.list.tabs[1].folder.standardizedFileURL == tree.root.standardizedFileURL)
        #expect(tabs.list.tabs[1].pinned)
        #expect(!tabs.model.showsRemote)
        #expect(tabs.model.folder?.standardizedFileURL == tree.root.standardizedFileURL)
    }
}
