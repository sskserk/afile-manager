import Foundation

/// One pane's tabs joined to the pane's single `PaneModel` (004 data-model.md `PaneTabs`).
///
/// The model shows the active tab and is the only thing that reads or watches a folder; other
/// tabs are plain values (FR-005). Switching saves the model's state into the old tab and asks
/// the model to `restore` the new one (FileManager's cold load, research R2).
@MainActor
public final class PaneTabs {
    public let model: PaneModel
    public private(set) var list: TabList
    /// Called whenever the tabs change (the bar redraws).
    public var onChange: (() -> Void)?
    /// 037: the window's last-used Show Hidden Files: the value of a tab that has no tab to take it from (FR-012).
    public var defaultShowsHidden: Bool
    /// 037: a tab's Show Hidden Files was toggled to this value (the window keeps it as the default, FR-013). Called
    /// before `onChange`.
    public var onHiddenToggled: ((Bool) -> Void)?
    /// True from asking the model to show the active tab until it lands; meanwhile the model
    /// still shows the previous tab, so its state must not be saved into this one.
    private var restoring = false

    public enum CloseOutcome: Sendable, Equatable {
        case closed
        /// The pane's only tab: the caller closes the window (FR-016).
        case lastTab
        /// A pinned tab: ask first, then call again with `confirmed: true` (FR-022).
        case needsConfirmation
        case notFound
    }

    /// `model.showHidden` is the window's default (FR-012) and the first tab's value.
    public init(model: PaneModel) {
        self.model = model
        defaultShowsHidden = model.showHidden
        list = TabList(first: TabState(folder: model.folder ?? model.homeFolder, sort: model.sort,
                                       showsHidden: model.showHidden))
        model.onLanding = { [weak self] landing in self?.landed(landing) }
        model.onNavigateFromFound = { [weak self] folder, name in self?.openFromFound(folder, cursorName: name) ?? false }
        model.onLeaveServer = { [weak self] in self?.leaveServer() }
    }

    /// Tabs restored from the session (015). Nothing is read until `showRestored()`.
    public init(model: PaneModel, tabs: [TabState], activeIndex: Int) {
        self.model = model
        defaultShowsHidden = model.showHidden
        list = TabList(tabs: tabs, activeIndex: activeIndex,
                       first: TabState(folder: model.homeFolder, sort: model.sort, showsHidden: model.showHidden))
        model.onLanding = { [weak self] landing in self?.landed(landing) }
        model.onNavigateFromFound = { [weak self] folder, name in self?.openFromFound(folder, cursorName: name) ?? false }
        model.onLeaveServer = { [weak self] in self?.leaveServer() }
    }

    /// Shows the active tab as 004 shows a tab again: its sort, its folder (falling back when gone,
    /// FR-004 / 015 FR-011) and the cursor on its saved entry.
    public func showRestored() {
        showActive()
    }

    /// The tabs as they are now, with the shown tab's folder, sort and cursor taken from the model
    /// (the session's snapshot, 015). Changes nothing.
    /// 029: Found tabs are left out (FR-029); when one is active, the tab before it counts as active.
    public func currentTabs() -> (tabs: [TabState], activeIndex: Int) {
        var tabs = list.tabs
        let index = list.activeIndex
        // 030: remote and Connections tabs are kept (their saving is the session's business).
        if !restoring, tabs.indices.contains(index), !tabs[index].isFound, !tabs[index].isConnections {
            if let folder = model.location { tabs[index].folder = folder }
            tabs[index].sort = model.sort
            tabs[index].cursorName = model.cursorName
            // 035: the shown tab's open folders.
            if model.tree != nil { tabs[index].treeOpen = model.treeOpenPaths }
        }
        let kept = tabs.enumerated().filter { !$0.element.isFound }
        guard kept.count != tabs.count else { return (tabs, index) }
        // The active tab, or the nearest normal tab before it (after it when none is before).
        let mapped = kept.lastIndex { $0.offset <= index } ?? 0
        return (kept.map(\.element), mapped)
    }

    public var side: Side { model.side }
    public var active: TabState { list.active }

    // MARK: - Commands

    /// New tab: a copy of the shown tab right after it, active; nothing is read (FR-014).
    @discardableResult
    public func newTab() -> Bool {
        saveActive()
        let fromFound = list.active.isFound || list.active.isConnections
        guard list.insertAfterActive(list.active.copy(home: model.homeFolder, defaultHidden: defaultShowsHidden)) else {
            model.showNotice(TabText.limitReached)
            return false
        }
        // 029: a copy of a Found tab is a normal tab of its search root, so it is read (030: a copy of the
        // Connections tab is a tab of home).
        // 035: the new tab is flat (FR-021); the model shows the same folder, so only its rows change.
        if fromFound { showActive() } else {
            model.setShowHidden(list.active.showsHidden)
            model.setTree(nil)
            changed()
        }
        return true
    }

    /// Shows `id` (FR-013).
    public func select(_ id: TabID) {
        guard id != list.activeID, list.index(of: id) != nil else { return }
        saveActive()
        list.select(id)
        showActive()
    }

    /// Next / previous tab, wrapping (FR-015).
    public func cycle(forward: Bool) {
        guard let id = list.neighbor(forward: forward) else { return }
        select(id)
    }

    /// Close tab (FR-016, FR-022).
    @discardableResult
    public func close(_ id: TabID, confirmed: Bool = false) -> CloseOutcome {
        guard let tab = list.tab(id) else { return .notFound }
        if list.count <= 1 { return .lastTab }
        if tab.pinned, !confirmed { return .needsConfirmation }
        if id == list.activeID { saveActive() }
        switch list.close(id) {
        case .closed(let activeChanged):
            if activeChanged { showActive() } else { changed() }
            return .closed
        case .lastTab: return .lastTab
        case .notFound: return .notFound
        }
    }

    /// Close other tabs: keeps `id` and the pinned tabs; `id` becomes active (FR-017).
    public func closeOthers(keeping id: TabID) {
        guard list.index(of: id) != nil else { return }
        saveActive()
        let wasActive = id == list.activeID
        list.closeOthers(keeping: id)
        if wasActive { changed() } else { showActive() }
    }

    /// Reopen closed tab (FR-019).
    public func reopen() {
        saveActive()
        switch list.reopen() {
        case .reopened: showActive()
        case .empty: model.showNotice(TabText.noClosedTabs)
        case .full: model.showNotice(TabText.limitReached)
        }
    }

    public var canReopen: Bool { !list.closed.isEmpty }

    /// 029 Panel: the results in this pane's Found tab (a new one after the active tab, or the existing one
    /// replaced in place), shown at once. At the limit the pane says so and nothing changes.
    @discardableResult
    public func showFound(_ found: FoundList) -> Bool {
        saveActive()
        // 037: the Found tab continues the tab the search started from.
        let hidden = list.active.isConnections ? defaultShowsHidden : list.active.showsHidden
        guard list.showFound(found, sort: model.sort, showsHidden: hidden) else {
            model.showNotice(TabText.limitReached)
            return false
        }
        showActive()
        return true
    }

    /// 029 FR-028: the Found tab drops items that are gone (after an operation started from it).
    public func pruneFound() {
        guard list.active.isFound, model.showsFound else { return }
        model.pruneFound()
        saveActive()
        changed()
    }

    /// 029 FR-024: a navigation from the Found tab opens a new normal tab right after it; at the limit
    /// nothing opens and the pane says so.
    private func openFromFound(_ folder: URL, cursorName: String?) -> Bool {
        guard list.active.isFound else { return false }
        saveActive()
        // 033 FR-015: the new tab continues the Found tab, so it keeps its Show Thumbnails.
        // 037 FR-012: and its Show Hidden Files.
        if list.insertAfterActive(TabState(folder: folder, sort: model.sort, cursorName: cursorName,
                                           showsThumbnails: list.active.showsThumbnails,
                                           showsHidden: list.active.showsHidden)) {
            showActive()
        } else {
            model.showNotice(TabText.limitReached)
        }
        return true
    }

    // MARK: 030 Connections and servers

    /// The pane's Connections tab: the existing one, else a new one after the active tab (All Connections…).
    @discardableResult
    public func showConnections() -> Bool {
        saveActive()
        guard list.showConnections(home: model.homeFolder, sort: model.sort) else {
            model.showNotice(TabText.limitReached)
            return false
        }
        showActive()
        return true
    }

    /// `..` at a server's `/`: this tab becomes the Connections list (Far NetBox); the connection is released
    /// by the app when no tab uses it any more.
    public func leaveServer() {
        guard list.active.remote != nil else { return }
        list.makeConnections(list.activeID, home: model.homeFolder)
        showActive()
    }

    /// Shows `ref` in the active tab as a user navigation (a pinned tab forks a new tab, 004), or in a new
    /// tab after it. At the limit the pane says so.
    @discardableResult
    public func openRemote(_ ref: RemoteRef, newTab: Bool) -> Task<Void, Never>? {
        if newTab {
            saveActive()
            // 037 FR-012: the tab it was opened from, else (the Connections list) the window's default.
            let hidden = list.active.isConnections ? defaultShowsHidden : list.active.showsHidden
            guard list.insertAfterActive(TabState(folder: RemoteURL.make(ref), sort: model.sort,
                                                  showsHidden: hidden)) else {
                model.showNotice(TabText.limitReached)
                return nil
            }
            restoring = true
            model.setTree(nil, rebuild: false)
            model.setShowHidden(hidden, rebuild: false)
            changed()
            return model.restore(folder: RemoteURL.make(ref), sort: model.sort, cursorName: nil)
        }
        return model.open(folder: RemoteURL.make(ref))
    }

    /// 030 US3-8: a deleted connection's tabs ("Disconnect and Delete") show the home folder instead, in place;
    /// the shown one is read at once. Returns whether a tab changed.
    @discardableResult
    public func dropConnection(_ id: ConnectionID) -> Bool {
        let affected = list.tabs.filter { $0.remote?.connection == id }
        guard !affected.isEmpty else { return false }
        let activeAffected = list.active.remote?.connection == id
        if !activeAffected { saveActive() }
        for tab in affected {
            list.update(tab.id) {
                $0 = TabState(id: $0.id, folder: model.homeFolder, sort: $0.sort, pinned: $0.pinned,
                              showsThumbnails: $0.showsThumbnails, showsHidden: $0.showsHidden)
            }
        }
        if activeAffected { showActive() } else { changed() }
        return true
    }

    /// The connections the tabs of this pane show (the app keeps those connections open).
    public var connectionsInUse: Set<ConnectionID> {
        var used = Set(list.tabs.compactMap(\.remote?.connection))
        if let ref = model.remote { used.insert(ref.connection) }
        return used
    }

    /// Pin tab / Unpin tab (FR-020).
    public func togglePin(_ id: TabID) {
        guard let tab = list.tab(id), !tab.isFound, !tab.isConnections else { return }
        list.setPinned(id, !tab.pinned)
        changed()
    }

    /// 033: Show Thumbnails on / off for `id` (any tab of the pane, shown or not). Nothing happens where the
    /// option doesn't apply (server tabs, the Connections tab).
    public func toggleThumbnails(_ id: TabID) {
        // 039 FR-004: not while the ribbon is shown.
        guard let tab = list.tab(id), ThumbnailRules.applies(to: tab), !RibbonRules.isShown(tab) else { return }
        if list.setThumbnails(id, !tab.showsThumbnails) { changed() }
    }

    /// 035: Show as Tree on / off for `id` (any tab of the pane). Nothing happens where the option doesn't apply
    /// (server, Connections and Found tabs). The shown tab's list changes at once; its open folders are kept with
    /// the tab when the option goes off, so turning it on again opens them again.
    public func toggleTree(_ id: TabID) {
        // 039 FR-004: not while the ribbon is shown.
        guard let tab = list.tab(id), TreeRules.applies(to: tab), !RibbonRules.isShown(tab) else { return }
        let on = !tab.showsTree
        let shown = id == list.activeID
        if shown, !on, model.tree != nil { list.setTreeOpen(id, model.treeOpenPaths) }
        guard list.setTree(id, on) else { return }
        if shown { model.setTree(on ? list.tab(id)?.treeOpen ?? [] : nil) }
        changed()
    }

    /// 039: Ribbon Mode on / off for `id` (any tab of the pane). Nothing happens where the option doesn't apply (server,
    /// Connections and Found tabs, FR-003). Turning it on turns Show as Tree and Show Thumbnails off (FR-004): the shown
    /// tab's list goes flat at once, its open folders kept with the tab (as Show as Tree off does).
    public func toggleRibbon(_ id: TabID) {
        guard let tab = list.tab(id), RibbonRules.applies(to: tab) else { return }
        let on = !tab.showsRibbon
        let shown = id == list.activeID
        if shown, on, model.tree != nil { list.setTreeOpen(id, model.treeOpenPaths) }
        guard list.setRibbon(id, on) else { return }
        if shown, on, model.tree != nil { model.setTree(nil) }
        changed()
    }

    /// 037: Show Hidden Files on / off for `id` (any tab of the pane). Nothing happens on the Connections list
    /// (FR-014). The shown tab's list re-filters at once (FR-011). Returns the new value, nil when nothing changed.
    @discardableResult
    public func toggleHidden(_ id: TabID) -> Bool? {
        guard let tab = list.tab(id), HiddenRules.applies(to: tab) else { return nil }
        let on = !tab.showsHidden
        guard list.setHidden(id, on) else { return nil }
        if id == list.activeID { model.setShowHidden(on) }
        onHiddenToggled?(on)
        changed()
        return on
    }

    /// Move tab left / right (FR-024): quiet at either end; a pinned tab says why.
    public func moveActive(by step: Int) {
        let from = list.activeIndex
        let to = from + step
        guard to >= 0, to < list.count else { return }
        report(list.reorder(list.activeID, to: to))
    }

    /// A drop within this bar (FR-023).
    public func reorder(_ id: TabID, to index: Int) {
        report(list.reorder(id, to: index))
    }

    /// Moves `id` from `source` to `target` (a drop on the other bar, or Move tab to other
    /// pane). The tab keeps everything; it is not shown where it lands; its old pane shows its
    /// neighbor if it was active (FR-026). Refusals are said in the source pane.
    @discardableResult
    public static func move(_ id: TabID, from source: PaneTabs, to target: PaneTabs,
                            at index: Int? = nil) -> MoveResult {
        guard source !== target else {
            if let index { source.reorder(id, to: index) }
            return .unchanged
        }
        if id == source.list.activeID { source.saveActive() }
        var from = source.list
        var into = target.list
        let result = TabList.move(id, from: &from, to: &into, at: index)
        if case .moved(_, let wasActive) = result {
            source.list = from
            target.list = into
            if wasActive { source.showActive() } else { source.changed() }
            target.changed()
        } else {
            source.report(result)
        }
        return result
    }

    /// Swap panes (FR-032): the two shown tabs exchange folder, sort, and cursor; tab lists and
    /// pins stay. The models' landings record each tab's new folder.
    public static func swapActive(_ left: PaneTabs, _ right: PaneTabs) {
        // 029: not while either pane shows a Found tab (its results belong to that tab).
        guard !left.active.isFound, !right.active.isFound else { return }
        left.model.exchange(with: right.model)
    }

    // MARK: - Keeping the active tab in step with the model

    /// Copies the model's sort and cursor into the active tab (before it stops being shown).
    func saveActive() {
        guard !restoring else { return }
        let model = self.model
        if list.active.isFound {
            // The model shows this tab's results: keep the pruned list, the sort and the cursor's identity.
            guard let found = model.found else { return }
            list.update(list.activeID) { tab in
                tab.found = found
                tab.sort = model.sort
                tab.cursorName = model.cursorRow?.entry?.identity
            }
            return
        }
        // 030: the Connections list keeps nothing of the model.
        if list.active.isConnections { return }
        list.update(list.activeID) { tab in
            if let folder = model.location { tab.folder = folder }
            tab.sort = model.sort
            tab.cursorName = model.cursorName
            // 035: the tree's open folders go with the tab.
            if model.tree != nil { tab.treeOpen = model.treeOpenPaths }
        }
    }

    private func showActive() {
        let tab = list.active
        // 035: the model takes the tab's tree (or none) before its folder lands; the rows are built then.
        model.setTree(TreeRules.isShown(tab) ? tab.treeOpen : nil, rebuild: false)
        // 037: and its Show Hidden Files (the Connections list has none: a connect from it lists with the default).
        model.setShowHidden(tab.isConnections ? defaultShowsHidden : tab.showsHidden, rebuild: false)
        if tab.isConnections {
            restoring = false
            model.showConnectionsList()
            changed()
            return
        }
        if let found = tab.found {
            restoring = false
            model.show(found: found, sort: tab.sort, cursorKey: tab.cursorName)
            changed()
            return
        }
        restoring = true
        model.restore(folder: tab.folder, sort: tab.sort, cursorName: tab.cursorName)
        changed()
    }

    /// A new folder is shown. A user navigation away from a pinned tab's folder opens a new
    /// unpinned tab after it instead (FR-021); at the limit it navigates in place.
    private func landed(_ landing: Landing) {
        restoring = false
        let tab = list.active
        // 029: a Found tab is never navigated in place (its navigations open new tabs).
        guard !tab.isFound else { return }
        // 030: a navigation from the Connections list (a connect, a typed path) makes it a normal tab.
        if tab.isConnections {
            // 037 FR-012: no tab to take Show Hidden Files from: the window's default (the model listed with it).
            list.update(tab.id) {
                $0 = TabState(id: $0.id, folder: landing.folder, sort: $0.sort, cursorName: nil,
                              showsHidden: model.showHidden)
            }
            changed()
            return
        }
        let moved = landing.folder.standardizedFileURL != tab.folder.standardizedFileURL
        if landing.cause == .user, tab.pinned, moved {
            if list.isFull {
                model.showNotice(TabText.limitReached)
            } else {
                list.update(tab.id) { $0.cursorName = landing.previousCursorName }
                // 033 FR-015: the fork continues the pinned tab, so it keeps its Show Thumbnails.
                // 035 FR-021: and its tree with the open folders.
                list.insertAfterActive(TabState(folder: landing.folder, sort: model.sort,
                                                cursorName: model.cursorName, showsThumbnails: tab.showsThumbnails,
                                                showsTree: tab.showsTree, treeOpen: model.treeOpenPaths,
                                                showsHidden: tab.showsHidden, showsRibbon: tab.showsRibbon))
                changed()
                return
            }
        }
        list.update(tab.id) { $0.folder = landing.folder }
        changed()
    }

    private func report(_ result: MoveResult) {
        switch result {
        case .moved: changed()
        case .unchanged: break
        case .refused(let refusal):
            if let text = TabText.refusal(refusal) { model.showNotice(text) }
        }
    }

    private func changed() {
        onChange?()
    }
}
