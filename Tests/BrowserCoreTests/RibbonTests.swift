import Foundation
import Testing
@testable import BrowserCore

/// 039 T002: Ribbon Mode per tab (spec FR-001 – FR-005): the tab value and its rules, the toggles, the session, the
/// keys, the tile maths and the info texts.
@MainActor
@Suite struct RibbonTests {
    let home = URL(filePath: "/Users/someone", directoryHint: .isDirectory)
    let folder = URL(filePath: "/tmp/photos", directoryHint: .isDirectory)

    var foundList: FoundList {
        FoundList(query: FindQuery(masks: "*"), roots: FindRoots(roots: [folder], displayRoot: folder, recursive: true,
                                                                 crossDevices: false),
                  items: [], summary: FindSummary(state: .complete, filesFound: 0))
    }

    var remoteTab: TabState {
        TabState(folder: RemoteURL.make(RemoteRef(connection: ConnectionID(), path: "/srv")), showsRibbon: true)
    }

    func entry(_ name: String, _ kind: EntryKind = .file, size: Int64? = 2_100_000) -> Entry {
        Entry(url: folder.appending(path: name), name: name, kind: kind, size: kind.isFolderLike ? nil : size,
              modified: Date(timeIntervalSince1970: 1_700_000_000), isHidden: name.hasPrefix("."))
    }

    func make(_ folder: URL) async -> PaneTabs {
        let model = PaneModel(side: .left, startFolder: folder, showHidden: false, watchFolders: false)
        let tabs = PaneTabs(model: model)
        await model.start().value
        return tabs
    }

    func settle(_ tabs: PaneTabs, on folder: URL) async {
        for _ in 0..<400 {
            if tabs.model.folder?.standardizedFileURL.path == folder.standardizedFileURL.path,
               !tabs.model.rows.isEmpty { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    // MARK: Tab and rules

    @Test func appliesToLocalFolderTabsOnly() {
        var local = TabState(folder: folder)
        #expect(RibbonRules.applies(to: local) && !RibbonRules.isShown(local))
        local.showsRibbon = true
        #expect(RibbonRules.isShown(local))
        #expect(!RibbonRules.applies(to: remoteTab) && !RibbonRules.isShown(remoteTab))
        let connections = TabState(folder: folder, isConnections: true, showsRibbon: true)
        #expect(!connections.showsRibbon && !RibbonRules.applies(to: connections))
        let found = TabState(folder: folder, found: foundList,
                             showsRibbon: true)
        #expect(!found.showsRibbon && !RibbonRules.applies(to: found))
    }

    @Test func menuStateGivesTheReasonWhenDimmed() {
        var local = TabState(folder: folder)
        #expect(RibbonRules.menuState(for: local) == ThumbnailMenuState(enabled: true, checked: false))
        local.showsRibbon = true
        #expect(RibbonRules.menuState(for: local) == ThumbnailMenuState(enabled: true, checked: true))
        #expect(RibbonRules.menuState(for: remoteTab).note == "Not on server tabs")
        #expect(RibbonRules.menuState(for: TabState(folder: folder, isConnections: true)).note == "Not on the Connections tab")
        let found = TabState(folder: folder, found: foundList)
        #expect(RibbonRules.menuState(for: found) == ThumbnailMenuState(enabled: false, checked: false, note: "Not on Found tabs"))
    }

    /// 039 FR-004 (first half) and 041 FR-010: the ribbon turns tree and thumbnails off; turning either on leaves the
    /// ribbon. Nothing is dimmed.
    @Test func ribbonTurnsTreeAndThumbnailsOffAndTheyTurnItOff() {
        let tab = TabState(folder: folder, showsThumbnails: true, showsTree: true)
        var list = TabList(first: tab)
        let turnedOn = list.setRibbon(tab.id, true)
        #expect(turnedOn)
        let on = list.active
        #expect(on.showsRibbon && !on.showsTree && !on.showsThumbnails)
        #expect(TreeRules.menuState(for: on) == ThumbnailMenuState(enabled: true, checked: false))
        #expect(ThumbnailRules.menuState(for: on) == ThumbnailMenuState(enabled: true, checked: false))
        let treeOn = list.setTree(tab.id, true)
        #expect(treeOn && list.active.showsTree && !list.active.showsRibbon, "the tree leaves the ribbon (041)")
        _ = list.setRibbon(tab.id, true)
        let thumbsOn = list.setThumbnails(tab.id, true)
        #expect(thumbsOn && list.active.showsThumbnails && !list.active.showsRibbon, "thumbnails leave the ribbon (041)")
        _ = list.setRibbon(tab.id, true)
        let turnedOff = list.setRibbon(tab.id, false)
        #expect(turnedOff)
        #expect(!list.active.showsTree && !list.active.showsThumbnails, "turning it off leaves them off")
        // Turning tree or thumbnails off never touches the ribbon.
        _ = list.setRibbon(tab.id, true)
        #expect(!list.setTree(tab.id, false) && list.active.showsRibbon)
        // A hand-made tab with both: the ribbon wins.
        let both = TabState(folder: folder, showsThumbnails: true, showsTree: true, showsRibbon: true)
        #expect(both.showsRibbon && !both.showsTree && !both.showsThumbnails)
        var remote = TabList(first: remoteTab)
        let remoteOn = remote.setRibbon(remote.active.id, true)
        #expect(!remoteOn)
    }

    @Test func copiesCarryTheValue() {
        let tab = TabState(folder: folder, showsRibbon: true)
        #expect(tab.copy().showsRibbon, "a new tab made from this one (FR-001)")
        #expect(!TabState(folder: folder).copy().showsRibbon)
    }

    @Test func commandsStateFollowsTheTab() {
        var tab = TabState(folder: folder)
        var state = PaneCommandsState.make(for: tab, infoEnabled: true)
        #expect(state.ribbonEnabled && !state.ribbonOn && state.treeEnabled && state.thumbnailsEnabled)
        tab.showsRibbon = true
        state = PaneCommandsState.make(for: tab, infoEnabled: true)
        #expect(state.ribbonOn && state.treeEnabled && state.thumbnailsEnabled, "041 FR-010: not dimmed")
        state = PaneCommandsState.make(for: remoteTab, infoEnabled: true)
        #expect(!state.ribbonEnabled && state.ribbonNote == "Not on server tabs")
        #expect(PaneCommandText.ribbonTooltip == "Ribbon Mode ⌃⇧⌘P")
        #expect(PaneCommandText.tooltip("Ribbon Mode ⌃⇧⌘P", note: "Not on server tabs") == "Ribbon Mode ⌃⇧⌘P — Not on server tabs")
        #expect(PaneCommandText.tooltip("Show as Tree ⌃⇧⌘L", note: nil) == "Show as Tree ⌃⇧⌘L")
    }

    @Test func tabLabelSaysRibbon() {
        let tab = TabState(folder: folder, showsRibbon: true)
        #expect(TabText.accessibilityLabel(for: tab) == "photos, shown as a ribbon")
        #expect(RibbonText.tabMarkTooltip == "Shown as a ribbon")
    }

    // MARK: Toggles through the pane's tabs

    @Test func toggleFlattensTheShownTreeAndKeepsItsOpenFolders() async throws {
        let tree = try TempTree()
        try tree.folder("A")
        try tree.file("a.txt", in: "A")
        try tree.file("b.txt")
        let tabs = await make(tree.root)
        let id = tabs.active.id
        tabs.toggleTree(id)
        #expect(tabs.model.showsTree)
        let a = try #require(tabs.model.rows.firstIndex { $0.entry?.name == "A" })
        _ = tabs.model.toggleTreeRow(a, all: false)
        for _ in 0..<200 where !tabs.model.rows.contains(where: { $0.entry?.name == "a.txt" }) {
            try? await Task.sleep(for: .milliseconds(5))
        }
        let open = tabs.model.treeOpenPaths
        #expect(!open.isEmpty)
        var changes = 0
        tabs.onChange = { changes += 1 }
        tabs.toggleRibbon(id)
        #expect(tabs.active.showsRibbon && !tabs.active.showsTree)
        #expect(!tabs.model.showsTree, "the list is flat at once")
        #expect(tabs.active.treeOpen == open, "the open folders stay with the tab")
        #expect(changes == 1)
        // 041 FR-010: the tree leaves the ribbon and opens its folders again.
        tabs.toggleTree(id)
        #expect(tabs.active.showsTree && !tabs.active.showsRibbon)
        #expect(tabs.model.showsTree && tabs.model.treeOpenPaths == open)
        tabs.toggleRibbon(id)
        #expect(tabs.active.showsRibbon && !tabs.active.showsTree)
        tabs.toggleThumbnails(id)
        #expect(tabs.active.showsThumbnails && !tabs.active.showsRibbon)
    }

    @Test func aPinnedTabsForkKeepsTheRibbon() async throws {
        let tree = try TempTree()
        try tree.folder("A")
        try tree.file("a.txt", in: "A")
        let a = tree.root.appending(path: "A", directoryHint: .isDirectory)
        let tabs = await make(tree.root)
        tabs.toggleRibbon(tabs.active.id)
        tabs.togglePin(tabs.active.id)
        tabs.model.open(folder: a)
        await settle(tabs, on: a)
        #expect(tabs.list.count == 2)
        #expect(tabs.active.showsRibbon)
    }

    // MARK: Session

    @Test func sessionRoundTripsTheRibbon() throws {
        let state = SessionState(
            left: PaneSession(tabs: [TabSession(folder: "/a", ribbon: true), TabSession(folder: "/b")], activeIndex: 0, home: home),
            right: PaneSession(tabs: [TabSession(folder: "/r")], activeIndex: 0, home: home))
        let data = SessionCodec.encode(state)
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let tabs = try #require((object["left"] as? [String: Any])?["tabs"] as? [[String: Any]])
        #expect(tabs[0]["ribbon"] as? Bool == true)
        #expect(tabs[1]["ribbon"] == nil, "written only when on; absent = off")
        let decoded = try #require(SessionCodec.decode(data, home: home))
        #expect(decoded == state)
        #expect(decoded.left.tabs.map(\.ribbon) == [true, false])
        #expect(decoded.left.tabs[0].tabState.showsRibbon)
        #expect(TabSession(TabState(folder: home, showsRibbon: true)).ribbon)
    }

    // MARK: Keys

    @Test func shortcutsAreFreeAndShownAsMenusShowThem() {
        #expect(Shortcut.ribbonMode.displayText == "⌃⇧⌘P")
        #expect(Shortcut.ribbonFullScreen.displayText == "⌥⌘F")
        let names = Shortcut.all.map(\.name)
        #expect(names.contains("ribbonMode") && names.contains("ribbonFullScreen"))
        for (name, shortcut) in Shortcut.all where name != "ribbonMode" && name != "ribbonFullScreen" {
            #expect(shortcut != Shortcut.ribbonMode && shortcut != Shortcut.ribbonFullScreen, "\(name)")
        }
    }

    func key(_ code: UInt16, _ characters: String = "", _ modifiers: KeyModifiers = []) -> KeyPress {
        KeyPress(keyCode: code, characters: characters, modifiers: modifiers, baseCharacters: characters)
    }

    @Test func paneKeysMoveOneItem() {
        #expect(RibbonKey.pane(key(123)) == .previous)
        #expect(RibbonKey.pane(key(126)) == .previous)
        #expect(RibbonKey.pane(key(124)) == .next)
        #expect(RibbonKey.pane(key(125)) == .next)
        #expect(RibbonKey.pane(key(115)) == .home)
        #expect(RibbonKey.pane(key(119)) == .end)
        #expect(RibbonKey.pane(key(124, "", [.shift])) == nil)
        #expect(RibbonKey.pane(key(124, "", [.command, .option])) == nil)
        #expect(RibbonKey.pane(key(36)) == nil)
        #expect(RibbonRules.cursor(after: .next, cursor: 3, count: 5) == 4)
        #expect(RibbonRules.cursor(after: .next, cursor: 4, count: 5) == 4)
        #expect(RibbonRules.cursor(after: .previous, cursor: 0, count: 5) == 0)
        #expect(RibbonRules.cursor(after: .end, cursor: 0, count: 5) == 4)
        #expect(RibbonRules.cursor(after: .home, cursor: 3, count: 5) == 0)
        #expect(RibbonRules.cursor(after: .pageOn, cursor: 1, count: 50, page: 7) == 8)
        #expect(RibbonRules.cursor(after: .pageBack, cursor: 3, count: 50, page: 7) == 0)
        #expect(RibbonRules.cursor(after: .next, cursor: 0, count: 0) == nil)
    }

    @Test func fullScreenKeys() {
        #expect(RibbonFullScreenAction.action(for: key(53)) == .exit)
        #expect(RibbonFullScreenAction.action(for: key(3, "ƒ", [.command, .option]).withBase("f")) == .exit)
        #expect(RibbonFullScreenAction.action(for: key(123)) == .move(.previous))
        #expect(RibbonFullScreenAction.action(for: key(124)) == .move(.next))
        #expect(RibbonFullScreenAction.action(for: key(115)) == .move(.home))
        #expect(RibbonFullScreenAction.action(for: key(119)) == .move(.end))
        #expect(RibbonFullScreenAction.action(for: key(49, " ")) == .toggleMark)
        #expect(RibbonFullScreenAction.action(for: key(29, "0")) == .fit)
        #expect(RibbonFullScreenAction.action(for: key(18, "1")) == .actualSize)
        #expect(RibbonFullScreenAction.action(for: key(15, "r")) == .toggleRibbon)
        #expect(RibbonFullScreenAction.action(for: key(15, "R", [.shift])) == .toggleRibbon)
        #expect(RibbonFullScreenAction.action(for: key(15, "r", [.command])) == nil)
        #expect(RibbonFullScreenAction.action(for: key(0, "a")) == nil)
    }

    // MARK: Tiles and pictures

    @Test func tileMaths() {
        let w = RibbonRules.tileWidth
        #expect(RibbonRules.visibleTiles(offset: 0, width: w * 3.5, count: 100) == 0..<4)
        #expect(RibbonRules.visibleTiles(offset: w * 10, width: w * 2, count: 100) == 10..<12)
        #expect(RibbonRules.visibleTiles(offset: w * 99, width: w * 5, count: 100) == 99..<100)
        #expect(RibbonRules.visibleTiles(offset: 0, width: 300, count: 0).isEmpty)
        #expect(RibbonRules.tile(at: w * 2 + 1, count: 5) == 2)
        #expect(RibbonRules.tile(at: w * 9, count: 5) == nil)
        #expect(RibbonRules.tile(at: -1, count: 5) == nil)
        #expect(RibbonRules.scrollOffset(toShow: 2, offset: 0, width: w * 5) == nil)
        #expect(RibbonRules.scrollOffset(toShow: 10, offset: 0, width: w * 5) == w * 6)
        #expect(RibbonRules.scrollOffset(toShow: 1, offset: w * 4, width: w * 5) == w)
        #expect(RibbonRules.page(width: w * 5.5) == 5)
        #expect(RibbonRules.page(width: 10) == 1)
    }

    @Test func picturesFitInTheirShapeAndAreNeverUpscaled() {
        // A large landscape picture fills the box's width.
        let landscape = RibbonRules.fitted(width: 4000, height: 3000, box: (800, 800))
        #expect(landscape.width == 800 && landscape.height == 600)
        // A portrait one the box's height.
        let portrait = RibbonRules.fitted(width: 3000, height: 4000, box: (800, 400))
        #expect(portrait.width == 300 && portrait.height == 400)
        // A small one stays at 100%.
        let small = RibbonRules.fitted(width: 120, height: 80, box: (800, 600))
        #expect(small.width == 120 && small.height == 80)
        #expect(RibbonRules.fitted(width: 0, height: 10, box: (10, 10)) == (0, 0))
        #expect(RibbonRules.previewPixels(side: 600, scale: 2) == 1_536)
        #expect(RibbonRules.previewPixels(side: 600, scale: 2, imagePixels: 1_000) == 1_000)
        #expect(RibbonRules.previewPixels(side: 100_000, scale: 2) == RibbonRules.maxPreviewPixels)
    }

    @Test func imageFactsComeFromTheProperties() {
        let facts = RibbonImageFacts(properties: [
            "PixelWidth": NSNumber(value: 4032), "PixelHeight": NSNumber(value: 3024), "Orientation": NSNumber(value: 6),
            "{TIFF}": ["Model": "  Example Camera X100 \u{0}"] as [String: Any],
            "{Exif}": ["FocalLength": NSNumber(value: 23.0), "FNumber": NSNumber(value: 2.8)] as [String: Any],
        ])
        #expect(facts.pixelWidth == 3024 && facts.pixelHeight == 4032, "orientation 6 is a quarter turn")
        #expect(facts.cameraModel == "Example Camera X100")
        #expect(facts.focalLength == 23 && facts.aperture == 2.8)
        let bare = RibbonImageFacts(properties: ["PixelWidth": 10, "PixelHeight": 0])
        #expect(bare.pixels == nil && bare.cameraModel == nil && bare.focalLength == nil)
    }

    @Test func infoTexts() {
        let utc = TimeZone(identifier: "UTC")!
        let photo = Row.entry(entry("IMG_0042.jpg"))
        let facts = RibbonImageFacts(pixelWidth: 4032, pixelHeight: 3024, cameraModel: "Example X", focalLength: 50,
                                     aperture: 1.8)
        #expect(RibbonInfo.label(for: photo, facts: facts, index: 5, count: 16, timeZone: utc)
            == "IMG_0042.jpg · 4,032 × 3,024 · 2.10 MB · 2023-11-14 22:13 · 6 / 16")
        #expect(RibbonInfo.details(for: photo, facts: facts, timeZone: utc)
            == ["4,032 × 3,024", "2.10 MB", "2023-11-14 22:13", "Example X", "50 mm", "ƒ/1.8"])
        let docs = Row.entry(entry("docs", .folder))
        #expect(RibbonInfo.label(for: docs, facts: nil, index: 0, count: 3, timeZone: utc) == "docs · 2023-11-14 22:13 · 1 / 3")
        #expect(RibbonInfo.label(for: .parent(folder), facts: nil, index: 0, count: 3) == ".. · 1 / 3")
        #expect(RibbonInfo.label(for: nil, facts: nil, index: 0, count: 0) == "")
        #expect(RibbonInfo.position(20, of: 3) == "3 / 3")
        #expect(RibbonInfo.folder(of: .entry(Entry(url: home.appending(path: "Pictures/a.jpg"), name: "a.jpg", kind: .file,
                                                   size: 1, modified: nil, isHidden: false)), home: home) == "~/Pictures")
        #expect(RibbonInfo.folder(of: photo, home: home) == "/tmp/photos")
    }

    @Test(arguments: LanguageSettings.ids)
    func textsResolveInEveryLanguage(_ lang: String) {
        for key in ["ribbon.menu", "ribbon.fullScreenMenu", "ribbon.tabMark", "ribbon.exit",
                    "tip.ribbon.fullScreen", "tip.ribbon.strip"] {
            #expect(L10n.tr(key, language: lang) != key, "\(lang): \(key)")
        }
        #expect(L10n.tr("ribbon.position", language: lang, "6", "16").contains("16"))
    }

    /// FR-R03: a PDF's page count in the info line (033's text), no pixel size.
    @Test func aDocumentsInfoHasItsPageCount() {
        let book = Row.entry(entry("book.pdf"))
        let label = RibbonInfo.label(for: book, facts: RibbonImageFacts(pageCount: 412), index: 7, count: 15)
        #expect(label.contains("412 pages") && label.hasPrefix("book.pdf") && label.hasSuffix("8 / 15"))
        #expect(!RibbonInfo.label(for: book, facts: RibbonImageFacts(pageCount: 0), index: 7, count: 15).contains("pages"))
    }
}

private extension KeyPress {
    func withBase(_ base: String) -> KeyPress {
        KeyPress(keyCode: keyCode, characters: characters, modifiers: modifiers, baseCharacters: base)
    }
}
