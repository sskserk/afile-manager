import Foundation

/// A tab's identity; stays the same through moves and reopen (data-model.md `TabState.id`).
public struct TabID: Hashable, Sendable, CustomStringConvertible {
    let raw: UUID
    public init() { raw = UUID() }
    public var description: String { raw.uuidString }
}

/// One place in a pane (spec FR-002). A plain value: background tabs hold no listing, no
/// watcher, nothing that runs (FR-005).
public struct TabState: Sendable, Equatable {
    public let id: TabID
    public var folder: URL
    public var sort: SortOrder
    /// The entry under the cursor, restored by name; `nil` means the first row.
    public var cursorName: String?
    public var pinned: Bool
    /// 029: a Found tab's results (nil for every normal tab). `folder` then holds the search root, the
    /// cursor is kept by `Entry.identity`, and the tab is never pinned, moved or saved (FR-029).
    public var found: FoundList?
    /// 030: the pane's Connections list (one per pane, never pinned). `folder` then holds home, unused.
    public var isConnections: Bool
    /// 033: Show Thumbnails (FR-001). Off for a new tab; applied only while the tab shows a local folder or a Found
    /// list (`ThumbnailRules.isShown`).
    public var showsThumbnails: Bool
    /// 035: Show as Tree (FR-001). Off for a new tab; applied only while the tab shows a local folder
    /// (`TreeRules.isShown`).
    public var showsTree: Bool
    /// 035: the tree's open folders, absolute standardised paths, sorted (FR-022 saves them relative).
    public var treeOpen: [String]
    /// 037: Show Hidden Files (FR-010). A new tab takes it from the tab it came from (FR-012); always off for the
    /// Connections list (FR-014).
    public var showsHidden: Bool
    /// 039: Ribbon Mode (FR-001). Off for a new tab; applied only while the tab shows a local folder
    /// (`RibbonRules.isShown`). While on, Show as Tree and Show Thumbnails are off (FR-004).
    public var showsRibbon: Bool

    public init(id: TabID = TabID(), folder: URL, sort: SortOrder = .default, cursorName: String? = nil,
                pinned: Bool = false, found: FoundList? = nil, isConnections: Bool = false,
                showsThumbnails: Bool = false, showsTree: Bool = false, treeOpen: [String] = [],
                showsHidden: Bool = false, showsRibbon: Bool = false) {
        self.id = id
        self.folder = folder
        self.sort = sort
        self.cursorName = cursorName
        self.pinned = found == nil && !isConnections ? pinned : false
        self.found = found
        self.isConnections = isConnections
        self.showsThumbnails = isConnections ? false : showsThumbnails
        self.showsTree = isConnections || found != nil ? false : showsTree
        self.treeOpen = isConnections || found != nil ? [] : treeOpen
        self.showsHidden = isConnections ? false : showsHidden
        let ribbon = isConnections || found != nil ? false : showsRibbon
        self.showsRibbon = ribbon
        // 039 FR-004: never with the tree or thumbnails (a hand-edited session may say both).
        if ribbon {
            self.showsTree = false
            self.showsThumbnails = false
        }
    }

    public var isFound: Bool { found != nil }

    /// 030: a server folder tab: `folder` is the internal `RemoteURL`.
    public var remote: RemoteRef? { isConnections ? nil : RemoteURL.ref(of: folder) }

    /// The same place as a new, unpinned tab (New tab, FR-014). A Found tab gives a normal tab of its
    /// search root; 030: a remote tab a remote tab of the same place (not connected until shown); the
    /// Connections list (one per pane) a tab of home. 033: a new tab starts with Show Thumbnails off (FR-015).
    /// 035: and flat (FR-021). 037: with this tab's Show Hidden Files (FR-012); a copy of the Connections list (which
    /// has none) takes `defaultHidden`, the window's last-used value.
    public func copy(home: URL? = nil, defaultHidden: Bool = false) -> TabState {
        if isConnections { return TabState(folder: home ?? folder, sort: sort, showsHidden: defaultHidden) }
        // 039 FR-001: and its Ribbon Mode.
        return TabState(folder: folder, sort: sort, cursorName: found == nil ? cursorName : nil, pinned: false,
                        showsHidden: showsHidden, showsRibbon: showsRibbon)
    }
}

/// 037: Show Hidden Files per tab (spec FR-010 – FR-014).
public enum HiddenRules {
    /// The option can apply to the tab: anything but the Connections list (FR-014) and a Found tab, whose results
    /// don't follow it (FR-005).
    public static func applies(to tab: TabState) -> Bool {
        !tab.isConnections && !tab.isFound
    }

    /// The menu items' and the eye button's state for `tab`.
    public static func menuState(for tab: TabState) -> ThumbnailMenuState {
        if tab.isConnections { return ThumbnailMenuState(enabled: false, checked: false, note: ThumbnailText.notOnConnections) }
        if tab.isFound { return ThumbnailMenuState(enabled: false, checked: false) }
        return ThumbnailMenuState(enabled: true, checked: tab.showsHidden)
    }
}

/// A tab as it was when closed, and where it was (FR-018).
public struct ClosedTab: Sendable, Equatable {
    public let tab: TabState
    public let index: Int
}

/// Why a tab operation did nothing.
public enum TabRefusal: Sendable, Equatable {
    case pinned
    case onlyTab
    case full
    case notFound
    /// 029: a Found tab can't be pinned or moved to the other pane.
    case foundTab
    /// 030: the other pane already has its Connections tab.
    case connectionsTab
}

public enum CloseResult: Sendable, Equatable {
    /// `activeChanged`: the closed tab was the active one, so another tab is shown now.
    case closed(activeChanged: Bool)
    /// The pane's only tab: not closed (FR-016 closes the window instead).
    case lastTab
    case notFound
}

public enum ReopenResult: Sendable, Equatable {
    case reopened(TabID)
    case empty
    case full
}

public enum MoveResult: Sendable, Equatable {
    /// `toIndex` is where the tab is now; `wasActive` whether it was its pane's active tab.
    case moved(toIndex: Int, wasActive: Bool)
    case unchanged
    case refused(TabRefusal)
}

/// A pane's tabs and every rule about them (data-model.md `TabList`), following FileManager's
/// `tab-state-manager.svelte.ts`. Pure value; nothing here reads the disk.
public struct TabList: Sendable, Equatable {
    public static let maxTabs = 10
    public static let closedLimit = 10

    public private(set) var tabs: [TabState]
    public private(set) var activeID: TabID
    /// Oldest first; the last one is reopened first.
    public private(set) var closed: [ClosedTab] = []

    public init(first: TabState) {
        tabs = [first]
        activeID = first.id
    }

    /// Restored tabs (015): at most `maxTabs`, `first` when empty; the index clamped to the first.
    public init(tabs restored: [TabState], activeIndex: Int, first: @autoclosure () -> TabState) {
        let kept = restored.isEmpty ? [first()] : Array(restored.prefix(Self.maxTabs))
        tabs = kept
        activeID = kept[kept.indices.contains(activeIndex) ? activeIndex : 0].id
    }

    public var activeIndex: Int { tabs.firstIndex { $0.id == activeID } ?? 0 }
    public var active: TabState { tabs[activeIndex] }
    public var count: Int { tabs.count }
    public var isFull: Bool { tabs.count >= Self.maxTabs }
    public func index(of id: TabID) -> Int? { tabs.firstIndex { $0.id == id } }
    public func tab(_ id: TabID) -> TabState? { index(of: id).map { tabs[$0] } }

    /// Whether some unpinned tab other than `id` exists (Close other tabs enabled).
    public func hasOtherUnpinned(than id: TabID) -> Bool {
        tabs.contains { $0.id != id && !$0.pinned }
    }

    /// Changes one tab's fields.
    public mutating func update(_ id: TabID, _ change: (inout TabState) -> Void) {
        guard let index = index(of: id) else { return }
        change(&tabs[index])
    }

    /// Inserts `tab` right after the active tab and makes it active (New tab, the pinned-tab
    /// fork). `false` at the limit.
    @discardableResult
    public mutating func insertAfterActive(_ tab: TabState) -> Bool {
        guard !isFull else { return false }
        tabs.insert(tab, at: activeIndex + 1)
        activeID = tab.id
        return true
    }

    /// 029 Panel: shows `list` in the pane's Found tab, replacing an existing one in place, else in a new
    /// tab right after the active one; either becomes active. `false` at the limit.
    @discardableResult
    public mutating func showFound(_ list: FoundList, sort: SortOrder, showsHidden: Bool = false) -> Bool {
        if let index = tabs.firstIndex(where: \.isFound) {
            tabs[index].found = list
            tabs[index].folder = list.roots.searchRoot
            tabs[index].cursorName = nil
            activeID = tabs[index].id
            return true
        }
        return insertAfterActive(TabState(folder: list.roots.searchRoot, sort: sort, found: list, showsHidden: showsHidden))
    }

    /// 030: the pane's Connections tab becomes active: the existing one, else a new one right after the
    /// active tab. `false` at the limit.
    @discardableResult
    public mutating func showConnections(home: URL, sort: SortOrder) -> Bool {
        if let index = tabs.firstIndex(where: \.isConnections) {
            activeID = tabs[index].id
            return true
        }
        return insertAfterActive(TabState(folder: home, sort: sort, isConnections: true))
    }

    /// 030: `..` at a server's `/` turns tab `id` into the pane's Connections list (Far NetBox). Another
    /// Connections tab of the pane is removed (one per pane; it holds nothing).
    public mutating func makeConnections(_ id: TabID, home: URL) {
        guard index(of: id) != nil else { return }
        tabs.removeAll { $0.isConnections && $0.id != id }
        update(id) { tab in
            tab = TabState(id: tab.id, folder: home, sort: tab.sort, isConnections: true)
        }
    }

    /// Makes `id` the active tab.
    @discardableResult
    public mutating func select(_ id: TabID) -> Bool {
        guard index(of: id) != nil else { return false }
        activeID = id
        return true
    }

    /// The tab after (or before) the active one, wrapping; `nil` with one tab (FR-015).
    public func neighbor(forward: Bool) -> TabID? {
        guard tabs.count > 1 else { return nil }
        let step = forward ? 1 : tabs.count - 1
        return tabs[(activeIndex + step) % tabs.count].id
    }

    /// Closes `id` and remembers it. The active tab hands on to its right neighbor, or the
    /// left one when it was last (FR-016, FR-018).
    public mutating func close(_ id: TabID) -> CloseResult {
        guard let index = index(of: id) else { return .notFound }
        guard tabs.count > 1 else { return .lastTab }
        let wasActive = activeID == id
        let tab = spliceOut(at: index)
        remember(ClosedTab(tab: tab, index: index))
        return .closed(activeChanged: wasActive)
    }

    /// Closes every unpinned tab except `id`, which becomes active. Recorded right to left,
    /// so reopening one by one rebuilds the old order (FR-017).
    public mutating func closeOthers(keeping id: TabID) {
        guard index(of: id) != nil else { return }
        let closing = tabs.enumerated().filter { $0.element.id != id && !$0.element.pinned }
        tabs.removeAll { $0.id != id && !$0.pinned }
        activeID = id
        for (index, tab) in closing.reversed() {
            remember(ClosedTab(tab: tab, index: index))
        }
    }

    /// Brings back the most recently closed tab at its old place, active (FR-019).
    public mutating func reopen() -> ReopenResult {
        guard let last = closed.last else { return .empty }
        guard !isFull else { return .full }
        closed.removeLast()
        tabs.insert(last.tab, at: min(last.index, tabs.count))
        activeID = last.tab.id
        return .reopened(last.tab.id)
    }

    public mutating func setPinned(_ id: TabID, _ pinned: Bool) {
        update(id) { $0.pinned = pinned && !$0.isFound && !$0.isConnections }
    }

    /// 033: Show Thumbnails on or off; refused (nothing changes) where the option doesn't apply. Returns whether
    /// the tab changed.
    @discardableResult
    public mutating func setThumbnails(_ id: TabID, _ on: Bool) -> Bool {
        guard let tab = tab(id), ThumbnailRules.applies(to: tab), tab.showsThumbnails != on else { return false }
        // 041 FR-010: turning it on leaves Ribbon Mode.
        update(id) {
            $0.showsThumbnails = on
            if on { $0.showsRibbon = false }
        }
        return true
    }

    /// 035: Show as Tree on or off; refused where the option doesn't apply. Returns whether the tab changed.
    @discardableResult
    public mutating func setTree(_ id: TabID, _ on: Bool) -> Bool {
        guard let tab = tab(id), TreeRules.applies(to: tab), tab.showsTree != on else { return false }
        // 041 FR-010: turning it on leaves Ribbon Mode.
        update(id) {
            $0.showsTree = on
            if on { $0.showsRibbon = false }
        }
        return true
    }

    /// 039: Ribbon Mode on or off; refused where the option doesn't apply. Turning it on turns Show as Tree and Show
    /// Thumbnails off (FR-004); turning it off leaves them off. Returns whether the tab changed.
    @discardableResult
    public mutating func setRibbon(_ id: TabID, _ on: Bool) -> Bool {
        guard let tab = tab(id), RibbonRules.applies(to: tab), tab.showsRibbon != on else { return false }
        update(id) {
            $0.showsRibbon = on
            if on {
                $0.showsTree = false
                $0.showsThumbnails = false
            }
        }
        return true
    }

    /// 037: Show Hidden Files on or off; refused where the option doesn't apply (the Connections list). Returns
    /// whether the tab changed.
    @discardableResult
    public mutating func setHidden(_ id: TabID, _ on: Bool) -> Bool {
        guard let tab = tab(id), HiddenRules.applies(to: tab), tab.showsHidden != on else { return false }
        update(id) { $0.showsHidden = on }
        return true
    }

    /// 035: the tab's open folders (absolute paths).
    public mutating func setTreeOpen(_ id: TabID, _ paths: [String]) {
        update(id) { $0.treeOpen = paths.sorted() }
    }

    /// Moves `id` within this pane so it ends at `toIndex` (clamped). A pinned tab stays; the
    /// active tab stays active (FR-024, FR-026).
    public mutating func reorder(_ id: TabID, to toIndex: Int) -> MoveResult {
        guard let from = index(of: id) else { return .refused(.notFound) }
        if tabs[from].pinned { return .refused(.pinned) }
        let target = min(max(toIndex, 0), tabs.count - 1)
        if target == from { return .unchanged }
        let tab = tabs.remove(at: from)
        tabs.insert(tab, at: target)
        return .moved(toIndex: target, wasActive: id == activeID)
    }

    /// Moves `id` from `source` into `target` at `toIndex` (the end when `nil`, clamped). Refuses
    /// a pinned tab, a pane's only tab, and a full target. The tab is never activated where it
    /// lands; an active tab leaving hands on as a close does; nothing is remembered as closed.
    public static func move(_ id: TabID, from source: inout TabList, to target: inout TabList,
                            at toIndex: Int? = nil) -> MoveResult {
        guard let from = source.index(of: id) else { return .refused(.notFound) }
        if source.tabs[from].pinned { return .refused(.pinned) }
        if source.tabs[from].isFound { return .refused(.foundTab) }
        if source.tabs[from].isConnections, target.tabs.contains(where: \.isConnections) { return .refused(.connectionsTab) }
        if source.tabs.count <= 1 { return .refused(.onlyTab) }
        if target.isFull { return .refused(.full) }
        let wasActive = source.activeID == id
        let tab = source.spliceOut(at: from)
        let index = min(max(toIndex ?? target.tabs.count, 0), target.tabs.count)
        target.tabs.insert(tab, at: index)
        return .moved(toIndex: index, wasActive: wasActive)
    }

    // MARK: - Private

    /// Removes the tab at `index`, handing the active slot on when needed. Needs ≥ 2 tabs.
    private mutating func spliceOut(at index: Int) -> TabState {
        let tab = tabs.remove(at: index)
        if tab.id == activeID {
            activeID = tabs[min(index, tabs.count - 1)].id
        }
        return tab
    }

    private mutating func remember(_ entry: ClosedTab) {
        // 029: a Found tab is not offered by Reopen Closed Tab; its results are freed.
        guard !entry.tab.isFound else { return }
        closed.append(entry)
        if closed.count > Self.closedLimit { closed.removeFirst(closed.count - Self.closedLimit) }
    }
}
