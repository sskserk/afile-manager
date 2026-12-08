import Foundation
import Testing
@testable import BrowserCore

/// An in-memory session store: these tests never touch the user's real session file
/// (constitution v2.0.0 VII).
final class MemorySessionStore: SessionStore {
    var data: Data?
    var writes = 0
    var removes = 0
    var failWrites = false

    func read() -> Data? { data }
    func write(_ data: Data) throws {
        if failWrites { throw CocoaError(.fileWriteNoPermission) }
        writes += 1
        self.data = data
    }
    func remove() {
        removes += 1
        data = nil
    }
}

/// 015: the session model, codec, validation, missing-folder fallback, placement, store and saver.
@MainActor
@Suite struct SessionTests {
    let home = URL(filePath: "/Users/someone", directoryHint: .isDirectory)

    func full() -> SessionState {
        var state = SessionState(
            left: PaneSession(tabs: [TabSession(folder: "/a", sort: SortOrder(column: .size, ascending: false),
                                                pinned: true, cursorName: "file.txt", hidden: true),
                                     TabSession(folder: "/b c/é")],
                              activeIndex: 1, home: home),
            right: PaneSession(tabs: [TabSession(folder: "/r", cursorName: "x\ny")], activeIndex: 0, home: home))
        state.activeSide = .right
        state.showHidden = true
        state.splitFraction = 0.33
        state.terminalRows = 8
        state.panesHidden = true
        state.otherPaneHidden = true
        state.panel = PanelSession(side: .left, kind: .quickView)
        state.windowFrame = SessionRect(x: -1200, y: 40.5, width: 1100, height: 680)
        state.functionKeyBar = false
        state.fileViewWrap = true
        state.settingsPane = .terminal
        return state
    }

    func object(_ state: SessionState) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: SessionCodec.encode(state)) as? [String: Any])
    }

    func decode(_ object: [String: Any]) -> SessionState? {
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return nil }
        return SessionCodec.decode(data, home: home)
    }

    // MARK: Codec

    @Test func roundTripsEveryField() {
        let state = full()
        #expect(SessionCodec.decode(SessionCodec.encode(state), home: home) == state)
        let first = SessionState.firstLaunch(home: home)
        #expect(SessionCodec.decode(SessionCodec.encode(first), home: home) == first)
        #expect(first.left.tabs == [TabSession(folder: "/Users/someone")])
        #expect(first.activeSide == .left && first.functionKeyBar && !first.showHidden && first.terminalRows == 1)
        // Stable bytes: the same state encodes the same (no rewrite of an unchanged state).
        #expect(SessionCodec.encode(state) == SessionCodec.encode(state))
    }

    @Test func rejectsWhatCannotBeASession() throws {
        #expect(SessionCodec.decode(Data("not json".utf8), home: home) == nil)
        #expect(SessionCodec.decode(Data("[1,2]".utf8), home: home) == nil)
        #expect(SessionCodec.decode(Data(), home: home) == nil)
        let truncated = SessionCodec.encode(full()).prefix(40)
        #expect(SessionCodec.decode(Data(truncated), home: home) == nil)
        var object = try object(full())
        for version: Any in [0, 2, "1", 1.5, true, NSNull()] {
            object["version"] = version
            #expect(decode(object) == nil)
        }
        object["version"] = nil
        #expect(decode(object) == nil)
        // Oversized: rejected before parsing.
        var big = try self.object(full())
        big["padding"] = String(repeating: "x", count: SessionCodec.maxBytes)
        let data = try JSONSerialization.data(withJSONObject: big)
        #expect(data.count > SessionCodec.maxBytes)
        #expect(SessionCodec.decode(data, home: home) == nil)
    }

    @Test func badFieldsFallBackOneByOne() throws {
        var object = try object(full())
        object["activeSide"] = "middle"
        object["showHidden"] = 1 // a number is not a boolean
        object["splitFraction"] = 7.0
        object["terminalRows"] = 0
        object["panesHidden"] = "yes"
        object["panel"] = ["side": "left", "kind": "thumbnails"]
        object["windowFrame"] = ["x": 0, "y": 0, "width": 50, "height": 600]
        object["functionKeyBar"] = NSNull()
        let state = try #require(decode(object))
        #expect(state.activeSide == .left)
        #expect(!state.showHidden)
        #expect(state.splitFraction == 0.95)
        #expect(state.terminalRows == 1)
        #expect(!state.panesHidden)
        #expect(state.otherPaneHidden) // untouched field kept
        #expect(state.panel == nil)
        #expect(state.windowFrame == nil)
        #expect(state.functionKeyBar)
        #expect(state.left == full().left)

        object["splitFraction"] = -3
        object["terminalRows"] = 2.5
        object["windowFrame"] = ["x": 0, "y": 0, "width": 800]
        let more = try #require(decode(object))
        #expect(more.splitFraction == 0.05)
        #expect(more.terminalRows == 1)
        #expect(more.windowFrame == nil)
    }

    @Test func tabsAreValidatedAndCapped() throws {
        var object = try object(full())
        // 037: tabs without their own `hidden` would take the window-wide value (an old session).
        object["showHidden"] = false
        let tabs: [Any] = [
            ["folder": "relative"],
            ["folder": ""],
            "a string",
            ["folder": "/ok", "sortColumn": "colour", "sortAscending": "no", "pinned": 3,
             "cursorName": "a/b"],
            ["folder": "/sized", "sortColumn": "size"],
            ["folder": "/named", "cursorName": String(repeating: "n", count: 2000)],
        ]
        object["left"] = ["tabs": tabs, "activeTab": 9]
        object["right"] = ["tabs": [], "activeTab": 0]
        let state = try #require(decode(object))
        #expect(state.left.tabs.map(\.folder) == ["/ok", "/sized", "/named"])
        #expect(state.left.tabs[0] == TabSession(folder: "/ok"))
        // A missing direction takes the column's default (Size starts descending).
        #expect(state.left.tabs[1].sort == SortOrder(column: .size, ascending: false))
        #expect(state.left.tabs[2].cursorName == nil)
        #expect(state.left.activeIndex == 0)
        #expect(state.right == .home(home))

        object["left"] = ["tabs": (0..<15).map { ["folder": "/t\($0)"] }, "activeTab": 12]
        object["right"] = "nonsense"
        let capped = try #require(decode(object))
        #expect(capped.left.tabs.count == TabList.maxTabs)
        #expect(capped.left.activeIndex == 0)
        #expect(capped.right == .home(home))
    }

    @Test func pathsWithOddCharactersSurvive() throws {
        var state = SessionState.firstLaunch(home: home)
        state.left = PaneSession(tabs: [TabSession(folder: "/a\nb/\"quoted\"/\\/日本", cursorName: "tab\tname")],
                                 activeIndex: 0, home: home)
        #expect(SessionCodec.decode(SessionCodec.encode(state), home: home) == state)
    }

    // MARK: Missing folders (T004)

    @Test func missingFoldersFallBackToTheNearestParentThenHome() throws {
        let tree = try TempTree()
        let a = try tree.folder("A")
        let deep = a.appending(path: "gone/deeper", directoryHint: .isDirectory)
        #expect(SessionFolders.resolve(a, home: home).path == a.path)
        #expect(SessionFolders.resolve(deep, home: home).path == a.path)
        #expect(SessionFolders.fallback(for: a, home: home).path == tree.root.path)
        // A volume that is gone: home, not /Volumes.
        let volume = URL(filePath: "/Volumes/NoSuchVolume-\(UUID())/work", directoryHint: .isDirectory)
        #expect(SessionFolders.resolve(volume, home: home) == home.standardizedFileURL)
        // A walk that reaches the root: home.
        #expect(SessionFolders.resolve(URL(filePath: "/nonexistent-\(UUID())/x"), home: home) == home.standardizedFileURL)
        // The root and /Volumes themselves stay.
        #expect(SessionFolders.resolve(URL(filePath: "/"), home: home).path == "/")
        #expect(SessionFolders.resolve(URL(filePath: "/Volumes"), home: home).path == "/Volumes")
        // A file where a folder was saved: its folder.
        let file = try tree.file("f.txt", in: "A")
        #expect(SessionFolders.resolve(file, home: home).path == a.path)
        // An injected check (no disk).
        let exists: (URL) -> Bool = { $0.path == "/x" }
        #expect(SessionFolders.resolve(URL(filePath: "/x/y/z"), home: home, isFolder: exists).path == "/x")
    }

    /// 016 FR-006: the active pane's folder, resolved when the shell starts.
    @Test func theShellStartsInTheActivePanesFolder() throws {
        let tree = try TempTree()
        let work = try tree.folder("work")
        #expect(SessionFolders.shellStart(folder: nil, home: home) == home.standardizedFileURL)
        #expect(SessionFolders.shellStart(folder: "relative", home: home) == home.standardizedFileURL)
        #expect(SessionFolders.shellStart(folder: work.path, home: home).path == work.path)
        #expect(SessionFolders.shellStart(folder: work.path + "/gone", home: home).path == work.path)
    }

    /// 016 FR-007: a 015 file with `terminalFolder` loads with every other field; the field is
    /// ignored and not written again.
    @Test func aFileWithTheOldTerminalFolderStillLoads() throws {
        var object = try object(full())
        #expect(object["terminalFolder"] == nil)
        for value: Any in ["/tmp/work dir", "relative/path", 42, NSNull()] {
            object["terminalFolder"] = value
            #expect(decode(object) == full())
        }
        let written = String(decoding: SessionCodec.encode(try #require(decode(object))), as: UTF8.self)
        #expect(!written.contains("terminalFolder"))
        // The exact shape 015 wrote (version 1), as text.
        let old = """
        {"version":1,"left":{"tabs":[{"folder":"/a"}],"activeTab":0},"right":{"tabs":[{"folder":"/r"}],\
        "activeTab":0},"activeSide":"right","terminalFolder":"/tmp/x","terminalRows":4}
        """
        let state = try #require(SessionCodec.decode(Data(old.utf8), home: home))
        #expect(state.activeSide == .right && state.terminalRows == 4)
        #expect(state.left.tabs == [TabSession(folder: "/a")] && state.right.tabs == [TabSession(folder: "/r")])
    }

    // MARK: Window placement

    let main = SessionRect(x: 0, y: 0, width: 1440, height: 875)
    let side = SessionRect(x: 1440, y: 0, width: 1920, height: 1055)

    @Test func framesStayOnAVisibleScreen() throws {
        let on = SessionRect(x: 100, y: 100, width: 1100, height: 680)
        #expect(WindowPlacement.place(on, screens: [main], minWidth: 520, minHeight: 300) == on)
        // A display that is gone: moved onto the main screen, keeping its size.
        let gone = SessionRect(x: 4000, y: 2000, width: 1100, height: 680)
        let moved = try #require(WindowPlacement.place(gone, screens: [main], minWidth: 520, minHeight: 300))
        #expect(moved == SessionRect(x: 340, y: 195, width: 1100, height: 680))
        // Larger than the screen: shrunk to it.
        let huge = SessionRect(x: -50, y: -50, width: 5000, height: 3000)
        #expect(WindowPlacement.place(huge, screens: [main], minWidth: 520, minHeight: 300) == main)
        // Mostly on the second screen: stays there, pulled fully inside.
        let straddle = SessionRect(x: 1300, y: 500, width: 1000, height: 700)
        let kept = try #require(WindowPlacement.place(straddle, screens: [main, side], minWidth: 520, minHeight: 300))
        #expect(kept == SessionRect(x: 1440, y: 355, width: 1000, height: 700))
        // Below the minimum: grown to it.
        let tiny = SessionRect(x: 10, y: 10, width: 100, height: 100)
        #expect(WindowPlacement.place(tiny, screens: [main], minWidth: 520, minHeight: 300)
                == SessionRect(x: 10, y: 10, width: 520, height: 300))
        #expect(WindowPlacement.place(on, screens: [], minWidth: 520, minHeight: 300) == nil)
    }

    // MARK: File store

    // MARK: Column widths (015 extension): AppKit's column autosave, not the session file

    @Test func columnWidthsFromEarlierBuildsAreIgnoredAndNotWrittenBack() throws {
        // Builds of 2026-12-02 wrote `columnWidths` per pane; the widths now live in AppKit's
        // `NSTableView Columns …` defaults, so the field is ignored like any unknown key.
        var object = try object(full())
        for side in ["left", "right"] {
            var pane = try #require(object[side] as? [String: Any])
            pane["columnWidths"] = ["name": 435, "ext": 50, "size": 50, "modified": 42]
            object[side] = pane
        }
        var right = try #require(object["right"] as? [String: Any])
        right["columnWidths"] = "garbage"
        object["right"] = right
        let state = try #require(decode(object))
        #expect(state == full())
        let rewritten = try self.object(state)
        for side in ["left", "right"] {
            let pane = try #require(rewritten[side] as? [String: Any])
            #expect(pane["columnWidths"] == nil)
        }
    }

    @Test func viewerWrapAndSettingsPaneAreOptional() throws {
        var object = try object(full())
        #expect(object["viewerWrap"] as? Bool == true)
        #expect(object["settingsPane"] as? String == "terminal")
        object["viewerWrap"] = nil
        object["settingsPane"] = nil
        let old = try #require(decode(object))
        #expect(!old.fileViewWrap && old.settingsPane == .general)
        object["viewerWrap"] = 1 // a number is not a boolean
        object["settingsPane"] = "Terminal" // case-sensitive
        let bad = try #require(decode(object))
        #expect(!bad.fileViewWrap && bad.settingsPane == .general)
        let first = SessionState.firstLaunch(home: home)
        #expect(!first.fileViewWrap && first.settingsPane == .general)
    }

    @Test func theFileStoreWritesAtomicallyAndPrivately() throws {
        let tree = try TempTree()
        let folder = tree.root.appending(path: "Support/local.test", directoryHint: .isDirectory)
        let store = FileSessionStore(folder: folder)
        #expect(store.read() == nil)
        try store.write(Data("one".utf8))
        try store.write(Data("two".utf8))
        #expect(store.read() == Data("two".utf8))
        let files = FileManager.default
        #expect((try files.attributesOfItem(atPath: folder.path)[.posixPermissions] as? Int) == 0o700)
        #expect((try files.attributesOfItem(atPath: store.file.path)[.posixPermissions] as? Int) == 0o600)
        // Only the session file: no temporary file left beside it.
        #expect(try files.contentsOfDirectory(atPath: folder.path) == [FileSessionStore.fileName])
        // Oversized: not read.
        try Data(count: SessionCodec.maxBytes + 10).write(to: store.file)
        #expect(store.read() == nil)
        store.remove()
        #expect(!files.fileExists(atPath: store.file.path))
        #expect(files.fileExists(atPath: folder.path))
        store.remove() // nothing there: no error

        let support = URL(filePath: "/S", directoryHint: .isDirectory)
        #expect(FileSessionStore.defaultFolder(applicationSupport: support, bundleID: "a.b").path == "/S/a.b")
        #expect(FileSessionStore.defaultFolder(applicationSupport: support, bundleID: nil).lastPathComponent
                == FileSessionStore.fallbackBundleID)
    }

    // MARK: Saver

    func saver(_ store: MemorySessionStore, enabled: Bool = true, state: @escaping () -> SessionState?)
        -> (SessionSaver, PendingLog) {
        let saver = SessionSaver(store: store, enabled: enabled, delay: .milliseconds(40))
        saver.snapshot = state
        let log = PendingLog()
        saver.onPendingChange = { log.events.append($0) }
        return (saver, log)
    }

    final class PendingLog { var events: [Bool] = [] }

    func wait(_ milliseconds: Int = 120) async {
        try? await Task.sleep(for: .milliseconds(milliseconds))
    }

    @Test func aBurstOfChangesWritesOnce() async {
        let store = MemorySessionStore()
        var state = SessionState.firstLaunch(home: home)
        let (saver, log) = saver(store) { state }
        for index in 0..<10 {
            state.terminalRows = index + 1
            saver.changed()
        }
        #expect(saver.isPending && store.writes == 0)
        await wait()
        #expect(store.writes == 1)
        #expect(SessionCodec.decode(store.data ?? Data(), home: home)?.terminalRows == 10)
        #expect(!saver.isPending)
        #expect(log.events == [true, false])
    }

    @Test func cursorMovesDoNotArmButAreFlushed() async {
        let store = MemorySessionStore()
        let (saver, log) = saver(store) { SessionState.firstLaunch(home: self.home) }
        for _ in 0..<50 { saver.changed(arm: false) }
        await wait()
        #expect(store.writes == 0 && !saver.isPending && log.events.isEmpty)
        saver.flush()
        #expect(store.writes == 1)
        // Nothing changed since: a flush writes nothing.
        saver.flush()
        #expect(store.writes == 1)
    }

    @Test func identicalBytesAreNotRewritten() async {
        let store = MemorySessionStore()
        let state = SessionState.firstLaunch(home: home)
        store.data = SessionCodec.encode(state)
        let (saver, _) = saver(store) { state }
        #expect(saver.load(home: home) == state)
        saver.changed()
        await wait()
        #expect(store.writes == 0)
        #expect(!saver.isDirty)
    }

    /// Regression (015 verification): the end of a pending write was reported before the write, so
    /// macOS could end the quitting app with sudden termination re-enabled and nothing on disk.
    @Test func thePendingEndIsReportedAfterTheBytesAreWritten() {
        let store = MemorySessionStore()
        let saver = SessionSaver(store: store, enabled: true, delay: .seconds(60))
        saver.snapshot = { SessionState.firstLaunch(home: self.home) }
        var writtenWhenReported: Bool?
        saver.onPendingChange = { pending in if !pending { writtenWhenReported = store.data != nil } }
        saver.changed()
        saver.flush()
        #expect(writtenWhenReported == true)
    }

    @Test func aFailedWriteStaysDirty() {
        let store = MemorySessionStore()
        store.failWrites = true
        let (saver, _) = saver(store) { SessionState.firstLaunch(home: self.home) }
        saver.changed(arm: false)
        saver.flush()
        #expect(saver.isDirty && store.writes == 0)
        store.failWrites = false
        saver.flush()
        #expect(store.writes == 1 && !saver.isDirty)
    }

    @Test func loadRejectsInvalidAndHonoursOff() {
        let store = MemorySessionStore()
        store.data = Data("{".utf8)
        let (saver, _) = saver(store) { nil }
        #expect(saver.load(home: home) == nil)
        store.data = SessionCodec.encode(full())
        let (off, _) = self.saver(store, enabled: false) { nil }
        #expect(off.load(home: home) == nil)
    }

    // MARK: Clear and off (T022)

    @Test func clearDeletesAndWaitsForTheNextChange() async {
        let store = MemorySessionStore()
        let (saver, log) = saver(store) { SessionState.firstLaunch(home: self.home) }
        saver.changed()
        saver.clear()
        #expect(store.removes == 1 && store.data == nil && !saver.isPending)
        #expect(log.events == [true, false])
        await wait()
        saver.flush() // quit right after Clear: nothing written
        #expect(store.writes == 0)
        saver.changed(arm: false) // the user moved the cursor: saved at quit again
        saver.flush()
        #expect(store.writes == 1)
    }

    @Test func offDeletesAndWritesNothingOnDoesSave() async {
        let store = MemorySessionStore()
        let (saver, log) = saver(store) { SessionState.firstLaunch(home: self.home) }
        saver.changed()
        await wait()
        #expect(store.writes == 1)
        saver.setEnabled(false)
        #expect(store.data == nil && !saver.isEnabled)
        saver.changed()
        saver.changed(arm: false)
        saver.flush()
        await wait()
        #expect(store.writes == 1 && store.data == nil && !saver.isPending)
        saver.setEnabled(true)
        await wait()
        #expect(store.writes == 2 && store.data != nil)
        #expect(log.events == [true, false, true, false])
    }

    // MARK: Settings key and AppKit leftovers (T021)

    @Test func restoreSessionKeyFollowsThePreferenceRules() {
        let defaults = MemoryStore()
        #expect(GeneralSettingsStore.restoreSession(in: defaults))
        GeneralSettingsStore.setRestoreSession(true, in: defaults)
        #expect(defaults.writes == 0 && defaults.values.isEmpty)
        GeneralSettingsStore.setRestoreSession(false, in: defaults)
        #expect(!GeneralSettingsStore.restoreSession(in: defaults))
        #expect(defaults.values[GeneralSettingsStore.restoreSessionKey] as? Bool == false)
        GeneralSettingsStore.setRestoreSession(false, in: defaults)
        #expect(defaults.writes == 1)
        GeneralSettingsStore.setRestoreSession(true, in: defaults)
        #expect(defaults.values.isEmpty)
        // Wrong types read as the default (on).
        defaults.values[GeneralSettingsStore.restoreSessionKey] = 0
        #expect(GeneralSettingsStore.restoreSession(in: defaults))
        defaults.values[GeneralSettingsStore.restoreSessionKey] = "false"
        #expect(GeneralSettingsStore.restoreSession(in: defaults))
    }

    @Test func appKitPanelKeysAreRemoved() {
        let defaults = MemoryStore()
        defaults.values = ["NSOSPLastRootDirectory": Data([1]), "NSNavPanelExpandedSizeForOpenMode": "{880, 448}",
                           "NSNavLastRootDirectory": "~", "TerminalTheme": "pro", "RestoreSession": false]
        let removed = DefaultsLeftovers.clean(defaults, domainKeys: Array(defaults.values.keys))
        #expect(removed == ["NSNavLastRootDirectory", "NSNavPanelExpandedSizeForOpenMode", "NSOSPLastRootDirectory"])
        #expect(Set(defaults.values.keys) == ["TerminalTheme", "RestoreSession"])
    }

    // MARK: Restore and snapshot of tabs and layout (T013)

    @Test func tabListsRestoreClamped() {
        let tabs = (0..<12).map { TabState(folder: URL(filePath: "/t\($0)")) }
        let list = TabList(tabs: tabs, activeIndex: 3, first: TabState(folder: URL(filePath: "/home")))
        #expect(list.count == TabList.maxTabs && list.activeIndex == 3)
        let clamped = TabList(tabs: tabs, activeIndex: 11, first: TabState(folder: URL(filePath: "/home")))
        #expect(clamped.activeIndex == 0)
        let empty = TabList(tabs: [], activeIndex: 0, first: TabState(folder: URL(filePath: "/home")))
        #expect(empty.count == 1 && empty.active.folder.path == "/home")
    }

    @Test func paneTabsRestoreAndSnapshot() async throws {
        let tree = try TempTree()
        let a = try tree.folder("A")
        try tree.file("one.txt", in: "A")
        try tree.file("two.txt", in: "A")
        let b = try tree.folder("B")
        let saved = PaneSession(
            tabs: [TabSession(folder: a.path, sort: SortOrder(column: .name, ascending: false), pinned: true,
                              cursorName: "one.txt"),
                   TabSession(folder: b.path)],
            activeIndex: 0, home: home)
        let model = PaneModel(side: .left, startFolder: tree.root, watchFolders: false)
        let tabs = PaneTabs(model: model, tabs: saved.tabs.map(\.tabState), activeIndex: saved.activeIndex)
        tabs.showRestored()
        for _ in 0..<200 where model.cursorName != "one.txt" { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(model.folder?.path == a.path)
        #expect(model.sort == SortOrder(column: .name, ascending: false))
        #expect(model.cursorName == "one.txt")
        #expect(tabs.list.count == 2 && tabs.active.pinned)
        // The snapshot takes the model's cursor; the list itself is not changed.
        model.moveCursor(to: model.rows.firstIndex { $0.entry?.name == "two.txt" } ?? 0)
        let now = tabs.currentTabs()
        #expect(now.activeIndex == 0 && now.tabs[0].cursorName == "two.txt")
        #expect(tabs.list.tabs[0].cursorName == "one.txt")
        #expect(PaneSession(tabs: now.tabs.map(TabSession.init), activeIndex: now.activeIndex, home: home).tabs
                .map(\.folder) == [a.path, b.path])
    }

    @Test func aRestoredTabOnAMissingFolderFallsBack() async throws {
        let tree = try TempTree()
        let a = try tree.folder("A")
        let gone = a.appending(path: "gone", directoryHint: .isDirectory)
        let model = PaneModel(side: .left, startFolder: tree.root, watchFolders: false)
        let tabs = PaneTabs(model: model, tabs: [TabState(folder: gone)], activeIndex: 0)
        tabs.showRestored()
        for _ in 0..<200 where model.folder == nil { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(model.folder?.path == a.path)
        #expect(model.notice != nil)
        #expect(tabs.active.folder.path == a.path)
    }

    @Test func layoutSplitAndPanelRestore() {
        var layout = PanelLayout()
        layout.restore(terminalRows: 8, panesHidden: true, otherPaneHidden: true)
        #expect(layout.savedTerminalRows == 8 && layout.savedPanesHidden && layout.otherPaneHidden)
        let space = PanelLayout.Space(available: 600, rowHeight: 15, minPaneHeight: 300)
        #expect(layout.terminalRows(in: space) == space.allRows)
        layout.togglePanes()
        #expect(layout.terminalRows(in: space) == 8)
        // Too many rows for the window: clamped when used, kept as saved.
        layout.restore(terminalRows: 500, panesHidden: false, otherPaneHidden: false)
        #expect(layout.terminalRows(in: space) == 1 + space.maxReveal)
        // A full-screen program's hiding is not saved as ⌃O.
        var auto = PanelLayout()
        auto.alternateScreen(true)
        #expect(auto.panesHidden && !auto.savedPanesHidden)

        #expect(PaneSplit(fraction: 0.3).fraction == 0.3)
        #expect(PaneSplit(fraction: 2).fraction == 0.95)
        #expect(PaneSplit(fraction: .nan).fraction == 0.5)
    }
}
