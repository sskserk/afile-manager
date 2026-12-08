import Foundation
import Testing
@testable import BrowserCore

/// 037 T003: Show Hidden Files per tab (spec FR-010 – FR-014): the tab value, its rules, new tabs, the shown model,
/// tab switching and the session.
@MainActor
@Suite struct HiddenPerTabTests {
    let home = URL(filePath: "/Users/someone", directoryHint: .isDirectory)

    func tree() throws -> TempTree {
        let tree = try TempTree()
        try tree.folder("A")
        try tree.file(".secret")
        try tree.file("plain.txt")
        try tree.file(".a-hidden", in: "A")
        try tree.file("a.txt", in: "A")
        return tree
    }

    func make(_ folder: URL, hidden: Bool = false) async -> PaneTabs {
        let model = PaneModel(side: .left, startFolder: folder, showHidden: hidden, watchFolders: false)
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

    func names(_ tabs: PaneTabs) -> [String] { tabs.model.rows.compactMap { $0.entry?.name } }

    // MARK: TabState and rules

    @Test func copiesAndForksCarryTheValue() {
        let on = TabState(folder: home, showsHidden: true)
        #expect(on.copy().showsHidden)
        #expect(!TabState(folder: home).copy().showsHidden)
        // The Connections list has none: its copy takes the default.
        let connections = TabState(folder: home, isConnections: true, showsHidden: true)
        #expect(!connections.showsHidden)
        #expect(connections.copy(home: home, defaultHidden: true).showsHidden)
        #expect(!connections.copy(home: home, defaultHidden: false).showsHidden)
    }

    @Test func rulesAndListRefuseTheConnectionsList() {
        let folder = TabState(folder: home)
        let connections = TabState(folder: home, isConnections: true)
        #expect(HiddenRules.applies(to: folder))
        #expect(!HiddenRules.applies(to: connections))
        #expect(HiddenRules.menuState(for: folder) == ThumbnailMenuState(enabled: true, checked: false))
        #expect(HiddenRules.menuState(for: TabState(folder: home, showsHidden: true)).checked)
        let state = HiddenRules.menuState(for: connections)
        #expect(!state.enabled && !state.checked && state.note == ThumbnailText.notOnConnections)

        var list = TabList(first: folder)
        let changed = list.setHidden(folder.id, true)
        let again = list.setHidden(folder.id, true)
        #expect(changed)
        #expect(!again, "no change")
        #expect(list.active.showsHidden)
        list.insertAfterActive(connections)
        let refused = list.setHidden(connections.id, true)
        #expect(!refused)
        #expect(list.tab(connections.id)?.showsHidden == false)
    }

    // MARK: PaneTabs

    @Test func toggleChangesOnlyThatTabAndTheModelWhenShown() async throws {
        let tree = try tree()
        let tabs = await make(tree.root)
        #expect(!names(tabs).contains(".secret"))
        let first = tabs.active.id
        tabs.newTab()
        let second = tabs.active.id
        var toggled: [Bool] = []
        tabs.onHiddenToggled = { toggled.append($0) }
        var changes = 0
        tabs.onChange = { changes += 1 }

        // A tab not shown: the model is untouched.
        #expect(tabs.toggleHidden(first) == true)
        #expect(tabs.list.tab(first)?.showsHidden == true)
        #expect(!tabs.active.showsHidden)
        #expect(!tabs.model.showHidden)
        #expect(!names(tabs).contains(".secret"))

        // The shown tab re-filters at once.
        #expect(tabs.toggleHidden(second) == true)
        #expect(tabs.model.showHidden)
        #expect(names(tabs).contains(".secret"))
        #expect(toggled == [true, true])
        #expect(changes == 2)

        #expect(tabs.toggleHidden(second) == false)
        #expect(!names(tabs).contains(".secret"))
        #expect(tabs.list.tab(first)?.showsHidden == true)
    }

    @Test func showingATabAppliesItsValue() async throws {
        let tree = try tree()
        let a = tree.root.appending(path: "A", directoryHint: .isDirectory)
        let tabs = await make(tree.root)
        let first = tabs.active.id
        tabs.toggleHidden(first)
        #expect(names(tabs).contains(".secret"))
        tabs.newTab()
        #expect(tabs.active.showsHidden, "a new tab starts with its source's value (FR-012)")
        tabs.toggleHidden(tabs.active.id)
        #expect(!names(tabs).contains(".secret"))
        tabs.model.open(folder: a)
        await settle(tabs, on: a)
        #expect(names(tabs) == ["a.txt"])
        tabs.select(first)
        await settle(tabs, on: tree.root)
        #expect(tabs.model.showHidden)
        #expect(names(tabs).contains(".secret"))
    }

    @Test func aNewTabWithoutASourceTakesTheDefault() async throws {
        let tree = try tree()
        let tabs = await make(tree.root, hidden: true)
        #expect(tabs.defaultShowsHidden)
        #expect(tabs.active.showsHidden, "the first tab takes the window's value")
        tabs.defaultShowsHidden = false
        #expect(tabs.showConnections())
        #expect(!tabs.active.showsHidden)
        #expect(tabs.toggleHidden(tabs.active.id) == nil, "never on the Connections list")
        tabs.newTab()
        #expect(!tabs.active.showsHidden, "a copy of the Connections list takes the default")
    }

    @Test func aPinnedTabsForkKeepsTheValue() async throws {
        let tree = try tree()
        let a = tree.root.appending(path: "A", directoryHint: .isDirectory)
        let tabs = await make(tree.root)
        tabs.toggleHidden(tabs.active.id)
        tabs.togglePin(tabs.active.id)
        tabs.model.open(folder: a)
        await settle(tabs, on: a)
        #expect(tabs.list.count == 2)
        #expect(tabs.active.showsHidden)
        #expect(names(tabs).contains(".a-hidden"))
    }

    // MARK: Session

    @Test func sessionRoundTripsPerTabValues() throws {
        var state = SessionState(
            left: PaneSession(tabs: [TabSession(folder: "/a", hidden: true), TabSession(folder: "/b")],
                              activeIndex: 0, home: home),
            right: PaneSession(tabs: [TabSession(folder: "/r")], activeIndex: 0, home: home))
        state.showHidden = false
        let data = SessionCodec.encode(state)
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let tabs = try #require((object["left"] as? [String: Any])?["tabs"] as? [[String: Any]])
        #expect(tabs[0]["hidden"] as? Bool == true)
        #expect(tabs[1]["hidden"] == nil, "written only when on")
        let decoded = try #require(SessionCodec.decode(data, home: home))
        #expect(decoded == state)
        #expect(decoded.left.tabs.map(\.hidden) == [true, false])
        #expect(decoded.left.tabs[0].tabState.showsHidden)
        #expect(TabSession(TabState(folder: home, showsHidden: true)).hidden)
    }

    @Test func anOldSessionGivesEveryTabTheWindowValue() throws {
        let json = """
        {"version":1,"showHidden":true,
         "left":{"activeTab":0,"tabs":[{"folder":"/a"},{"folder":"/b"}]},
         "right":{"activeTab":0,"tabs":[{"folder":"/r"}]}}
        """
        let decoded = SessionCodec.decode(Data(json.utf8), home: home)
        let state = try #require(decoded)
        #expect(state.showHidden)
        #expect(state.left.tabs.map(\.hidden) == [true, true])
        #expect(state.right.tabs.map(\.hidden) == [true])
        // A new session: the tabs without the key are off.
        let mixed = json.replacingOccurrences(of: #"{"folder":"/r"}"#, with: #"{"folder":"/r","hidden":true}"#)
        let newerState = SessionCodec.decode(Data(mixed.utf8), home: home)
        let newer = try #require(newerState)
        #expect(newer.left.tabs.map(\.hidden) == [false, false])
        #expect(newer.right.tabs.map(\.hidden) == [true])
    }

    /// FR-013: a new file is never read as an old one, even when every saved tab is off.
    @Test func aNewSessionWithEveryTabOffStaysOff() throws {
        let home = URL(filePath: "/tmp", directoryHint: .isDirectory)
        var state = SessionState(left: PaneSession(tabs: [TabSession(folder: "/a")], activeIndex: 0, home: home),
                                 right: PaneSession(tabs: [TabSession(folder: "/b")], activeIndex: 0, home: home))
        state.showHidden = true
        let back = try #require(SessionCodec.decode(SessionCodec.encode(state), home: home))
        #expect(back.showHidden)
        #expect(back.left.tabs.allSatisfy { !$0.hidden } && back.right.tabs.allSatisfy { !$0.hidden })
    }

    /// FR-005: Found results don't follow the option, so it is off there.
    @Test func foundTabsHaveNoHiddenOption() {
        let home = URL(filePath: "/tmp", directoryHint: .isDirectory)
        let roots = FindRoots(roots: [home], displayRoot: home, recursive: true, crossDevices: false)
        let found = TabState(folder: home, found: FoundList(query: FindQuery(masks: "*"), roots: roots, items: [],
                                                            summary: FindSummary(state: .complete, filesFound: 0)))
        #expect(!HiddenRules.applies(to: found))
        #expect(!HiddenRules.menuState(for: found).enabled)
    }
}
