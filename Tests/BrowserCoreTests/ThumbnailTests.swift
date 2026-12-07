import Foundation
import Testing
@testable import BrowserCore

// 033: Show Thumbnails, one option per tab (spec SC-001): the rules, the texts, the cache, the waiters, the tab and
// session rules, and the menus.

@Suite struct ThumbnailRulesTests {
    let folder = URL(filePath: "/tmp/photos", directoryHint: .isDirectory)

    func entry(_ name: String, _ kind: EntryKind = .file, onlineOnly: Bool = false, url: URL? = nil,
               hidden: Bool = false) -> Entry {
        Entry(url: url ?? folder.appending(path: name), name: name, kind: kind, size: kind.isFolderLike ? nil : 10,
              modified: Date(timeIntervalSince1970: 1_000), isHidden: hidden, isOnlineOnly: onlineOnly)
    }

    var remoteTab: TabState {
        TabState(folder: RemoteURL.make(RemoteRef(connection: ConnectionID(), path: "/srv")), showsThumbnails: true)
    }

    @Test func appliesToLocalAndFoundTabsOnly() {
        var local = TabState(folder: folder)
        #expect(ThumbnailRules.applies(to: local))
        #expect(!ThumbnailRules.isShown(local))
        local.showsThumbnails = true
        #expect(ThumbnailRules.isShown(local))
        #expect(ThumbnailRules.applies(to: remoteTab) == false)
        #expect(!ThumbnailRules.isShown(remoteTab))
        let connections = TabState(folder: folder, isConnections: true, showsThumbnails: true)
        #expect(!connections.showsThumbnails, "the Connections list never holds the option")
        #expect(!ThumbnailRules.applies(to: connections))
    }

    @Test func rowHeights() {
        #expect(ThumbnailRules.rowHeight(false) == 20)
        #expect(ThumbnailRules.rowHeight(true) == 48)
        #expect(ThumbnailRules.previewSide == 40)
        #expect(ThumbnailRules.previewSide < ThumbnailRules.thumbnailRowHeight)
    }

    @Test func whatEachRowShows() {
        #expect(ThumbnailRules.content(for: .parent(folder)) == .folderIcon)
        #expect(ThumbnailRules.content(for: .entry(entry("docs", .folder))) == .folderIcon)
        #expect(ThumbnailRules.content(for: .entry(entry("docs link", .linkToFolder))) == .folderIcon)
        #expect(ThumbnailRules.content(for: .entry(entry("Example.app", .package))) == .iconOnly)
        #expect(ThumbnailRules.content(for: .entry(entry("gone", .brokenLink))) == .iconOnly)
        #expect(ThumbnailRules.content(for: .entry(entry("photo.jpg"))) == .preview)
        #expect(ThumbnailRules.content(for: .entry(entry("photo link.jpg", .linkToFile))) == .preview)
        #expect(ThumbnailRules.content(for: .entry(entry(".hidden.png", hidden: true))) == .preview)
        // FR-006: an online-only file never gets a preview request.
        #expect(ThumbnailRules.content(for: .entry(entry("cloud.jpg", onlineOnly: true))) == .iconOnly)
        // A server item never does either.
        let remote = RemoteURL.make(RemoteRef(connection: ConnectionID(), path: "/srv/a.jpg"))
        #expect(ThumbnailRules.content(for: .entry(entry("a.jpg", url: remote))) == .iconOnly)
    }

    @Test func menuState() {
        var local = TabState(folder: folder)
        #expect(ThumbnailRules.menuState(for: local) == ThumbnailMenuState(enabled: true, checked: false))
        local.showsThumbnails = true
        #expect(ThumbnailRules.menuState(for: local) == ThumbnailMenuState(enabled: true, checked: true))
        #expect(ThumbnailRules.menuState(for: remoteTab) == ThumbnailMenuState(enabled: false, checked: false,
                                                                                note: "Not on server tabs"))
        let connections = TabState(folder: folder, isConnections: true)
        #expect(ThumbnailRules.menuState(for: connections) == ThumbnailMenuState(enabled: false, checked: false,
                                                                                  note: "Not on the Connections tab"))
    }

    @Test func keysChangeWithTheFile() {
        let a = entry("a.png")
        #expect(ThumbnailKey(entry: a) == ThumbnailKey(path: "/tmp/photos/a.png", modified: Date(timeIntervalSince1970: 1_000), size: 10))
        let touched = Entry(url: a.url, name: a.name, kind: .file, size: 10, modified: Date(timeIntervalSince1970: 2_000),
                            isHidden: false)
        let grown = Entry(url: a.url, name: a.name, kind: .file, size: 11, modified: a.modified, isHidden: false)
        #expect(ThumbnailKey(entry: touched) != ThumbnailKey(entry: a))
        #expect(ThumbnailKey(entry: grown) != ThumbnailKey(entry: a))
    }
}

@Suite struct ThumbnailDetailTests {
    @Test func imageSizeFollowsTheOrientation() {
        #expect(ThumbnailDetail.imageSize(width: 1206, height: 924) == .pixels(width: 1206, height: 924))
        #expect(ThumbnailDetail.imageSize(width: 1206, height: 924, orientation: 1) == .pixels(width: 1206, height: 924))
        #expect(ThumbnailDetail.imageSize(width: 1206, height: 924, orientation: 4) == .pixels(width: 1206, height: 924))
        for turned in 5...8 {
            #expect(ThumbnailDetail.imageSize(width: 4032, height: 3024, orientation: turned) == .pixels(width: 3024, height: 4032))
        }
        #expect(ThumbnailDetail.imageSize(width: 0, height: 10) == nil)
        #expect(ThumbnailDetail.imageSize(width: 10, height: -1) == nil)
    }

    @Test func invalidCountsAndDurations() {
        #expect(ThumbnailDetail.pageCount(0) == nil)
        #expect(ThumbnailDetail.pageCount(2) == .pages(2))
        #expect(ThumbnailDetail.duration(0) == nil)
        #expect(ThumbnailDetail.duration(.nan) == nil)
        #expect(ThumbnailDetail.duration(.infinity) == nil)
        #expect(ThumbnailDetail.duration(102) == .duration(seconds: 102))
    }

    @Test func englishTexts() {
        #expect(ThumbnailText.detail(.pixels(width: 1206, height: 924)) == "1,206 × 924")
        #expect(ThumbnailText.detail(.pages(1)) == "1 page")
        #expect(ThumbnailText.detail(.pages(2)) == "2 pages")
        #expect(ThumbnailText.detail(.pages(1200)) == "1,200 pages")
        #expect(ThumbnailText.detail(.duration(seconds: 102)) == "1:42")
        #expect(ThumbnailText.menuTitle == "Show Thumbnails")
        #expect(ThumbnailText.tabMarkTooltip == "Thumbnails shown")
        #expect(ThumbnailText.tabLabel("photos") == "photos, thumbnails shown")
    }

    @Test func durations() {
        #expect(ThumbnailText.duration(0.4) == "0:00")
        #expect(ThumbnailText.duration(0.6) == "0:01")
        #expect(ThumbnailText.duration(59.4) == "0:59")
        #expect(ThumbnailText.duration(59.6) == "1:00")
        #expect(ThumbnailText.duration(101.6) == "1:42")
        #expect(ThumbnailText.duration(3599.4) == "59:59")
        #expect(ThumbnailText.duration(3600) == "1:00:00")
        #expect(ThumbnailText.duration(3723) == "1:02:03")
        #expect(ThumbnailText.duration(36_000 + 61) == "10:01:01")
        #expect(ThumbnailText.duration(-5) == "0:00")
    }

    @Test func otherLanguages() {
        L10n.$languageOverride.withValue("de") {
            #expect(ThumbnailText.detail(.pixels(width: 1206, height: 924)) == "1.206 × 924")
            #expect(ThumbnailText.detail(.pages(1)) == "1 Seite")
            #expect(ThumbnailText.menuTitle == "Miniaturen einblenden")
        }
        L10n.$languageOverride.withValue("ru") {
            #expect(ThumbnailText.detail(.pages(1)) == "1 страница")
            #expect(ThumbnailText.detail(.pages(3)) == "3 страницы")
            #expect(ThumbnailText.detail(.pages(5)) == "5 страниц")
        }
        L10n.$languageOverride.withValue("fr") {
            #expect(ThumbnailText.detail(.pages(2)) == "2 pages")
        }
    }
}

@Suite struct ThumbnailCacheTests {
    @Test func dropsTheLeastRecentlyUsed() {
        var cache = LRUCache<String, Int>(limit: 3)
        cache.set(1, for: "a")
        cache.set(2, for: "b")
        cache.set(3, for: "c")
        #expect(cache.count == 3)
        let a = cache.value(for: "a") // a is now the most recent
        #expect(a == 1)
        cache.set(4, for: "d")              // drops b
        #expect(cache.count == 3)
        #expect(!cache.contains("b"))
        #expect(cache.contains("a") && cache.contains("c") && cache.contains("d"))
        cache.set(5, for: "c")              // overwrite: c most recent, nothing dropped
        #expect(cache.count == 3)
        #expect(cache.peek("c") == 5)
        cache.set(6, for: "e")              // drops a (a < d < c in use order)
        #expect(!cache.contains("a"))
        #expect(cache.contains("d"))
    }

    @Test func staysBoundedUnderManyWrites() {
        var cache = LRUCache<Int, Int>(limit: 50)
        for index in 0..<10_000 {
            cache.set(index, for: index % 120)
            _ = cache.value(for: 3)
        }
        #expect(cache.count == 50)
        #expect(cache.peek(3) != nil, "a key in constant use is never dropped")
        cache.removeAll()
        #expect(cache.count == 0)
    }

    @Test func aMissIsNotAnEntry() {
        var cache = LRUCache<String, Int?>(limit: 2)
        cache.set(nil, for: "none")  // "no preview" is cached
        #expect(cache.contains("none"))
        #expect(cache.peek("none") == .some(nil))
        #expect(cache.peek("other") == nil)
    }

    @Test func waiters() {
        var waiters = ThumbnailWaiters<String>()
        let r1 = waiters.add(1, for: "a")
        #expect(r1)
        let r2 = waiters.add(2, for: "a")
        #expect(!r2, "a second row for the same file doesn't start new work")
        let r3 = waiters.add(3, for: "b")
        #expect(r3)
        #expect(waiters.tickets(for: "a") == [1, 2])
        let r4 = waiters.remove(1)
        #expect(r4 == nil, "row 2 still waits")
        let r5 = waiters.remove(2)
        #expect(r5 == "a", "the last one leaves: cancel")
        #expect(!waiters.isWaiting("a"))
        let r6 = waiters.remove(2)
        #expect(r6 == nil, "a second cancel is harmless")
        let r7 = waiters.finish("b")
        #expect(r7 == [3])
        let r8 = waiters.remove(3)
        #expect(r8 == nil, "finished tickets are gone")
        #expect(waiters.isEmpty)
    }
}

@Suite struct ThumbnailMenuTests {
    @Test func theKeyIsFreeAndUnique() {
        #expect(Shortcut.showThumbnails == Shortcut(.character("t"), command: true, shift: true, control: true))
        #expect(Shortcut.showThumbnails != Shortcut.toggleFavorite)
        let all = Shortcut.all.map(\.shortcut)
        #expect(all.filter { $0 == .showThumbnails }.count == 1)
        #expect(Set(all).count == all.count, "no two named shortcuts collide")
    }

    @Test func theFolderMenuEndsWithTheViewGroup() {
        let view = FolderMenuView(showsHidden: true, thumbnails: ThumbnailMenuState(enabled: true, checked: false))
        let rows = ContextMenus.folderMenu(favorite: false, view: view)
        // 035: Show as Tree ends the group.
        #expect(Array(rows.suffix(4)) == [.separator, .item(.showHiddenFiles), .item(.showThumbnails), .item(.showTree)])
        #expect(ContextMenus.folderMenu(favorite: false).count + 4 == rows.count)
        #expect(!ContextMenus.folderMenu().contains(.item(.showThumbnails)), "no view group without a view")
        #expect(MenuItem.showThumbnails.label() == "Show Thumbnails")
        #expect(MenuItem.showHiddenFiles.label() == "Show Hidden Files")
        #expect(MenuItem.showThumbnails.shortcutHint(in: .folder) == .showThumbnails)
        #expect(MenuItem.showHiddenFiles.shortcutHint(in: .folder) == .showHiddenFiles)
        #expect(MenuItem.showThumbnails.shortcutHint(in: .row) == nil)
        #expect(ContextMenus.state(of: .showHiddenFiles, view: view) == ThumbnailMenuState(enabled: true, checked: true))
        #expect(ContextMenus.state(of: .showThumbnails, view: view) == view.thumbnails)
        #expect(ContextMenus.state(of: .copyPath, view: view) == nil)
        for kind in [EntryKind.file, .folder, .linkToFile] {
            #expect(!MenuTargets.applies(.showThumbnails, to: kind), "never in a row menu")
        }
    }

    @Test func theServerEmptySpaceMenuShowsItDimmed() {
        let context = ServerMenuContext(place: .emptySpace, folderPath: "/srv", connected: true, shell: .available,
                                        other: .unavailable, canChange: true, showsHidden: true)
        let rows = ServerMenus.rows(context)
        let items = rows.compactMap(\.item)
        let hidden = items.firstIndex(of: .showHiddenFiles)
        #expect(hidden.map { items[$0 + 1] } == .showThumbnails)
        guard case .item(let entry)? = rows.first(where: { $0.item == .showThumbnails }) else {
            Issue.record("no Show Thumbnails row")
            return
        }
        #expect(!entry.enabled)
        #expect(!entry.checked)
        #expect(entry.title == "Show Thumbnails")
        #expect(entry.shortcut == .showThumbnails)
        #expect(entry.note == "Not on server tabs")
    }
}

@MainActor
@Suite struct ThumbnailTabTests {
    func make(_ folder: URL) async -> PaneTabs {
        let model = PaneModel(side: .left, startFolder: folder, watchFolders: false)
        let tabs = PaneTabs(model: model)
        await model.start().value
        return tabs
    }

    func settle(_ tabs: PaneTabs, on folder: URL) async {
        for _ in 0..<200 {
            if tabs.model.folder?.standardizedFileURL.path == folder.standardizedFileURL.path { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    func tree() throws -> TempTree {
        let tree = try TempTree()
        try tree.folder("A")
        try tree.file("a1.txt", in: "A")
        try tree.file("b.txt")
        return tree
    }

    @Test func toggleAndNewTabs() async throws {
        let tree = try tree()
        let tabs = await make(tree.root)
        var changes = 0
        tabs.onChange = { changes += 1 }
        #expect(!tabs.active.showsThumbnails)
        tabs.toggleThumbnails(tabs.active.id)
        #expect(tabs.active.showsThumbnails)
        #expect(changes == 1, "a toggle redraws the bar and arms a session save")
        // FR-015: New Tab starts off; the first tab keeps it.
        let first = tabs.active.id
        tabs.newTab()
        #expect(!tabs.active.showsThumbnails)
        #expect(tabs.list.tab(first)?.showsThumbnails == true)
        // A toggle of a tab that isn't shown.
        tabs.toggleThumbnails(first)
        #expect(tabs.list.tab(first)?.showsThumbnails == false)
        tabs.toggleThumbnails(first)
        #expect(TabText.accessibilityLabel(for: tabs.list.tab(first)!).hasSuffix(", thumbnails shown"))
        #expect(!TabText.accessibilityLabel(for: tabs.active).contains("thumbnails"))
    }

    @Test func closeReopenAndMoveKeepIt() async throws {
        let tree = try tree()
        let left = await make(tree.root)
        let right = await make(tree.root)
        left.newTab()
        let id = left.active.id
        left.toggleThumbnails(id)
        #expect(left.close(id) == .closed)
        left.reopen()
        #expect(left.active.id == id)
        #expect(left.active.showsThumbnails)
        #expect(PaneTabs.move(id, from: left, to: right) == .moved(toIndex: 1, wasActive: true))
        #expect(right.list.tab(id)?.showsThumbnails == true)
    }

    @Test func thePinnedForkKeepsIt() async throws {
        let tree = try tree()
        let tabs = await make(tree.root)
        tabs.togglePin(tabs.active.id)
        tabs.toggleThumbnails(tabs.active.id)
        let row = try #require(tabs.model.rows.firstIndex { $0.entry?.name == "A" })
        tabs.model.moveCursor(to: row)
        await tabs.model.openCursorRow()?.value
        #expect(tabs.list.count == 2)
        #expect(!tabs.active.pinned)
        #expect(tabs.active.showsThumbnails, "the fork continues the pinned tab")
    }

    @Test func foundTabsWorkLikeNormalTabs() async throws {
        let tree = try tree()
        let tabs = await make(tree.root)
        let roots = FindRoots(roots: [tree.root], displayRoot: tree.root, recursive: true, crossDevices: false)
        let item = FoundItem(node: FindNode(path: tree.root.appending(path: "A/a1.txt").path, name: "a1.txt", kind: .file, size: 0),
                             displayRoot: tree.root, home: URL(filePath: "/nonexistent-home"))
        let found = FoundList(query: FindQuery(masks: "*.txt"), roots: roots, items: [item],
                              summary: FindSummary(state: .complete, filesFound: 1))
        #expect(tabs.showFound(found))
        #expect(!tabs.active.showsThumbnails, "a new Found tab starts off")
        #expect(ThumbnailRules.applies(to: tabs.active))
        tabs.toggleThumbnails(tabs.active.id)
        #expect(tabs.active.showsThumbnails)
        // A navigation from the Found tab opens a tab that continues it.
        tabs.model.moveCursor(to: 0)
        tabs.model.openCursorRow()
        await settle(tabs, on: tree.root.appending(path: "A"))
        #expect(!tabs.active.isFound)
        #expect(tabs.active.showsThumbnails)
    }

    @Test func serverAndConnectionsTabsRefuse() {
        var list = TabList(first: TabState(folder: URL(filePath: "/tmp")))
        let remote = TabState(folder: RemoteURL.make(RemoteRef(connection: ConnectionID(), path: "/srv")))
        list.insertAfterActive(remote)
        let r9 = list.setThumbnails(remote.id, true)
        #expect(!r9)
        #expect(list.tab(remote.id)?.showsThumbnails == false)
        let r10 = list.showConnections(home: URL(filePath: "/tmp"), sort: .default)
        #expect(r10)
        let r11 = list.setThumbnails(list.activeID, true)
        #expect(!r11)
        // A tab that becomes the Connections list loses the option.
        let first = list.tabs[0].id
        let r12 = list.setThumbnails(first, true)
        #expect(r12)
        list.makeConnections(first, home: URL(filePath: "/tmp"))
        #expect(list.tab(first)?.showsThumbnails == false)
        // New Tab's copy starts off.
        #expect(!TabState(folder: URL(filePath: "/tmp"), showsThumbnails: true).copy().showsThumbnails)
    }
}

@Suite struct ThumbnailSessionTests {
    let home = URL(filePath: "/Users/someone", directoryHint: .isDirectory)

    @Test func roundTrip() throws {
        let tabs = [TabSession(folder: "/a", thumbnails: true), TabSession(folder: "/b")]
        let state = SessionState(left: PaneSession(tabs: tabs, activeIndex: 0, home: home), right: .home(home))
        let data = SessionCodec.encode(state)
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let left = try #require(object["left"] as? [String: Any])
        let saved = try #require(left["tabs"] as? [[String: Any]])
        #expect(saved[0]["thumbnails"] as? Bool == true)
        #expect(saved[1]["thumbnails"] as? Bool == false)
        let back = try #require(SessionCodec.decode(data, home: home))
        #expect(back.left.tabs == tabs)
        #expect(back == state)
    }

    @Test func oldAndInvalidValuesLoadOff() throws {
        let json = """
        {"version":1,"left":{"activeTab":0,"tabs":[{"folder":"/a"},{"folder":"/b","thumbnails":1},
         {"folder":"/c","thumbnails":"yes"},{"folder":"/d","thumbnails":true}]},
         "right":{"activeTab":0,"tabs":[{"folder":"/r","pinned":true}]}}
        """
        let state = try #require(SessionCodec.decode(Data(json.utf8), home: home))
        #expect(state.left.tabs.map(\.thumbnails) == [false, false, false, true])
        #expect(state.right.tabs.map(\.thumbnails) == [false])
    }

    @Test func tabStatesCarryIt() {
        var tab = TabState(folder: URL(filePath: "/a", directoryHint: .isDirectory))
        tab.showsThumbnails = true
        let saved = TabSession(tab)
        #expect(saved.thumbnails)
        #expect(saved.tabState.showsThumbnails)
        #expect(!TabSession(folder: "/a").tabState.showsThumbnails)
    }
}
