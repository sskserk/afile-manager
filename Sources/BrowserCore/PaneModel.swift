import Foundation

/// What changed in a pane, so the view knows what to redraw.
public enum PaneChange: Sendable, Equatable {
    /// The rows (and possibly folder, cursor and notice) changed.
    case rows
    /// Only the cursor moved.
    case cursor
    /// Only the notice changed.
    case notice
    /// Only the selection changed (006); `announce` is what VoiceOver should say, if anything.
    case selection(announce: String?)
}

/// Why a pane shows a new folder (004 research R4).
public enum LandingCause: Sendable, Equatable {
    /// The user navigated: opened a folder row or `..`, went up, or a folder was opened in
    /// this pane from the other one.
    case user
    /// Anything else: a tab shown again, a removal or ejection fallback, Swap panes.
    case system
}

/// A new folder has just been shown (004 data-model.md `Landing`).
public struct Landing: Sendable, Equatable {
    public let folder: URL
    public let previousFolder: URL?
    /// The entry the cursor was on in the previous folder.
    public let previousCursorName: String?
    public let cause: LandingCause
}

/// 030: lists server folders for a pane (the app's ConnectionManager). Never connects: a connection that
/// isn't open fails with its state's error, and the pane shows its placeholder.
@MainActor
public protocol RemoteFolderSource: AnyObject {
    /// Lists `ref`; `completion` runs once on the main actor. `cancel()` on the result stops the client
    /// (the completion then gets `.remote(.cancelled, …)`).
    func list(_ ref: RemoteRef, completion: @escaping @MainActor (Result<FolderListing, ListingError>) -> Void)
        -> Cancellable
}

/// The non-UI state machine of one pane (data-model.md `PaneModel`). The AppKit layer renders
/// it and forwards input. Nothing here is persisted (FR-005).
@MainActor
public final class PaneModel {
    public let side: Side
    public private(set) var listing: FolderListing?
    public private(set) var rows: [Row] = []
    public private(set) var cursor = 0
    public private(set) var sort = SortOrder.default
    public private(set) var showHidden: Bool
    /// The marked items (006); cleared whenever another folder is shown.
    public private(set) var selection = Selection()
    /// A short message under the path bar; cleared by the next navigation.
    public private(set) var notice: String?
    public var onChange: ((PaneChange) -> Void)?
    /// Asked to open a file (or link to a file) in its default app (002 FR-022). The core never
    /// opens files itself.
    public var onOpenFile: ((URL) -> Void)?
    /// Told after every navigation that shows a new folder (not after a re-read of the same
    /// folder). Tabs use it to keep the active tab's folder and to fork pinned tabs (004).
    public var onLanding: ((Landing) -> Void)?
    /// 029: the results a Found tab shows instead of a folder (nil: a folder is shown). While set there is
    /// no folder, no watcher and no `..` row.
    public private(set) var found: FoundList?
    /// 029: a user navigation from a Found tab (Return on a found folder or file, Backspace, ⌘↑, a typed
    /// path, a favourite): the folder to show and the entry to put the cursor on. The Found tab never
    /// navigates in place; the tabs open a new tab instead (FR-024). Returns false when the tabs did not
    /// take it (the Found tab is already being left), and the pane then navigates as usual.
    public var onNavigateFromFound: ((URL, String?) -> Bool)?

    /// Where the pane starts, and where it falls back to when a volume goes away.
    public let homeFolder: URL

    // MARK: 030 remote mode

    /// Lists server folders; set by the app.
    public var remoteSource: RemoteFolderSource?
    /// The server folder shown (or the place a not-connected placeholder stands for). While set there is no
    /// local `folder`, no watcher, and F9, the shell follow, drops and git are off (research R16).
    public private(set) var remote: RemoteRef?
    /// The connection's state as the app last reported it for this pane.
    public private(set) var remoteState: ConnectionState?
    /// The connection ended: the last rows stay, dimmed and read-only, until Reconnect (FR-032).
    public private(set) var isStale = false
    /// When the connection was lost (FR-076's "‹n› min ago", counted when the bar is drawn).
    public private(set) var disconnectedAt: Date?
    /// A server listing is running (the pane notice "Listing …", Esc stops it).
    public private(set) var loadingRemotePath: String?
    /// `..` at a server's `/`: the tabs turn this tab into the Connections list.
    public var onLeaveServer: (() -> Void)?
    /// The pane shows its Connections list (no folder, no rows of its own; the app draws the list).
    public private(set) var showsConnections = false
    private var remoteLoad: Cancellable?

    private var generation = 0
    private var readInFlight = false
    private var needsReread = false
    private var watcher: FolderWatcher?
    private var watching = true
    /// Hidden behind the viewer or editor (009): no watching until `resume()`.
    public private(set) var isSuspended = false
    /// Counts reads started, so a cursor request only applies to a read started after it.
    private var readSerial = 0
    /// A name to put the cursor on after the next read that started after `pendingCursorSerial`.
    private var pendingCursorName: String?
    private var pendingCursorSerial = 0

    public init(side: Side, startFolder: URL, showHidden: Bool = false, watchFolders: Bool = true) {
        self.side = side
        self.homeFolder = startFolder
        self.showHidden = showHidden
        self.watching = watchFolders
    }

    /// The local folder shown; nil on a server, a Found list or the Connections list.
    public var folder: URL? { remote == nil ? listing?.folder : nil }

    /// The place shown, local or a server's internal URL (tabs keep it).
    public var location: URL? { listing?.folder }

    /// 030: a server folder or a not-connected placeholder is shown.
    public var showsRemote: Bool { remote != nil }

    /// 030: on a server and its connection is up (commands may run).
    public var remoteConnected: Bool { remote != nil && !isStale && remoteState?.isConnected == true }

    /// 029: whether a Found list is shown.
    public var showsFound: Bool { found != nil }

    /// True when the shown folder has no visible entries.
    public var isEmptyFolder: Bool {
        listing != nil && !rows.contains { $0.entry != nil }
    }

    public var cursorRow: Row? {
        rows.indices.contains(cursor) ? rows[cursor] : nil
    }

    /// The name of the entry under the cursor; `nil` on `..` or with no rows.
    public var cursorName: String? { cursorRow?.entry?.name }

    // MARK: - Commands

    /// Reads the start folder; falls back to `/` if it cannot be read.
    @discardableResult
    public func start() -> Task<Void, Never> {
        navigate(to: homeFolder, placement: .first, notice: nil, fallback: .root, cause: .system)
    }

    public func moveCursor(to index: Int) {
        guard !rows.isEmpty else { return }
        let clamped = min(max(index, 0), rows.count - 1)
        guard clamped != cursor else { return }
        cursor = clamped
        onChange?(.cursor)
    }

    /// Folder-like row or `..`: navigate. File or link to a file: hand it to `onOpenFile`
    /// (002 FR-022). Broken link: nothing.
    @discardableResult
    public func openCursorRow() -> Task<Void, Never>? {
        guard let row = cursorRow else { return nil }
        switch row {
        case .parent:
            return goToParent()
        case .entry(let entry):
            switch entry.kind {
            case .folder, .package, .linkToFolder:
                return navigate(to: entry.url, placement: .first, notice: nil, fallback: .none, cause: .user)
            case .linkToFile where RemoteURL.isRemote(entry.url):
                // 030 (research R5): a server link's target is unknown; try it as a folder, else view it.
                return navigate(to: entry.url, placement: .first, notice: nil, fallback: .none, cause: .user,
                                openIfNotFolder: entry.url)
            case .file, .linkToFile:
                // 029: on a Found tab, Return on a file opens its folder with the cursor on it (FR-024).
                if found != nil {
                    _ = onNavigateFromFound?(entry.url.deletingLastPathComponent(), entry.name)
                    return nil
                }
                onOpenFile?(entry.url)
                return nil
            case .brokenLink:
                return nil
            }
        }
    }

    /// Shows `folder` with the cursor on the first row (Open in the other pane, Clone pane).
    @discardableResult
    public func open(folder: URL) -> Task<Void, Never> {
        navigate(to: folder, placement: .first, notice: nil, fallback: .none, cause: .user)
    }

    /// 024: shows `folder` with the cursor on the entry `name` (a typed path to a file), else the first
    /// row. A user navigation, so 004's pinned-tab rule applies.
    @discardableResult
    public func open(folder: URL, placingCursorOn name: String?) -> Task<Void, Never> {
        navigate(to: folder, placement: name.map(Placement.named) ?? .first, notice: nil, fallback: .none,
                 cause: .user)
    }

    /// Shows a tab again (004 FR-003): applies its sort, reads `folder`, and puts the cursor on
    /// `cursorName` (the first row if that entry is gone). A folder that can no longer be read
    /// falls back to its nearest readable ancestor, then home, then `/`, with a notice (FR-004).
    @discardableResult
    public func restore(folder: URL, sort: SortOrder, cursorName: String?) -> Task<Void, Never> {
        self.sort = sort
        return navigate(to: folder, placement: cursorName.map(Placement.named) ?? .first, notice: nil,
                        fallback: .nearestAncestor, cause: .system)
    }

    /// Swaps folder, rows, cursor, sort and notice with `other` (Swap panes, 002 FR-012).
    /// In-flight reads of both panes are dropped; each pane watches its new folder.
    public func exchange(with other: PaneModel) {
        // 029: a Found list belongs to its tab; Swap panes waits until both panes show folders.
        // 030: likewise a Connections list.
        guard other !== self, found == nil, other.found == nil, !showsConnections, !other.showsConnections else { return }
        swap(&remote, &other.remote)
        swap(&remoteState, &other.remoteState)
        swap(&isStale, &other.isStale)
        swap(&disconnectedAt, &other.disconnectedAt)
        let before = [(listing?.folder, cursorName), (other.listing?.folder, other.cursorName)]
        swap(&listing, &other.listing)
        swap(&rows, &other.rows)
        swap(&cursor, &other.cursor)
        swap(&sort, &other.sort)
        swap(&notice, &other.notice)
        for model in [self, other] {
            model.selection.clear()
            model.generation += 1
            model.readInFlight = false
            model.needsReread = false
            if let folder = model.listing?.folder { model.watch(folder) } else { model.watcher?.cancel(); model.watcher = nil }
            // Hidden setting is shared app-wide, but rebuild defensively if the two differed.
            if let listing = model.listing {
                let rebuilt = listing.rows(showHidden: model.showHidden, sort: model.sort)
                if rebuilt != model.rows {
                    let old = model.rows
                    model.rows = rebuilt
                    model.cursor = CursorRules.afterReread(oldRows: old, oldCursor: model.cursor, newRows: rebuilt)
                }
            }
            model.onChange?(.rows)
        }
        for (model, previous) in zip([self, other], before) {
            if let folder = model.listing?.folder {
                model.onLanding?(Landing(folder: folder, previousFolder: previous.0,
                                         previousCursorName: previous.1, cause: .system))
            }
        }
    }

    /// A short message about an action that could not be completed (002 FR-020).
    public func showNotice(_ text: String) {
        notice = text
        onChange?(.notice)
    }

    /// Opens the parent with the cursor on the folder just left (FR-018). Nothing at `/`.
    @discardableResult
    public func goToParent() -> Task<Void, Never>? {
        if let found {
            _ = onNavigateFromFound?(found.roots.searchRoot, nil)
            return nil
        }
        guard let listing, let parent = listing.parent else { return nil }
        if RemoteURL.isConnectionsList(parent) {
            onLeaveServer?()
            return nil
        }
        return navigate(to: parent, placement: .child(listing.folder), notice: nil, fallback: .none, cause: .user)
    }

    /// Sorts by `column`, keeping the cursor on the same entry (FR-023, FR-027).
    public func choose(_ column: SortColumn) {
        sort = sort.choosing(column)
        if found != nil {
            let old = rows
            rows = foundRows()
            cursor = CursorRules.afterSort(entryAt: cursor, oldRows: old, newRows: rows)
            onChange?(.rows)
            return
        }
        guard let listing else { onChange?(.rows); return }
        let old = rows
        rows = listing.rows(showHidden: showHidden, sort: sort)
        cursor = CursorRules.afterSort(entryAt: cursor, oldRows: old, newRows: rows)
        onChange?(.rows)
    }

    /// Shows or hides hidden entries without re-reading the disk (FR-029).
    public func setShowHidden(_ on: Bool) {
        guard on != showHidden else { return }
        showHidden = on
        guard let listing else { return }
        let old = rows
        rows = listing.rows(showHidden: on, sort: sort)
        cursor = on
            ? CursorRules.afterReread(oldRows: old, oldCursor: cursor, newRows: rows)
            : CursorRules.afterHidingHidden(oldRows: old, oldCursor: cursor, newRows: rows)
        selection.retain(rows: rows)
        onChange?(.rows)
    }

    /// Re-reads the shown folder and puts the cursor on `name` if the new listing has it
    /// (003 FR-042: the cursor lands on the copied item). A read already running when this is
    /// called does not count; the next one does.
    @discardableResult
    public func refresh(placingCursorOn name: String?) -> Task<Void, Never>? {
        pendingCursorName = name
        pendingCursorSerial = readSerial
        if readInFlight { needsReread = true }
        return refresh()
    }

    /// Re-reads the shown folder (FR-032, and watcher events). At most one read runs at a
    /// time; changes during a read cause exactly one more read (research.md R9).
    @discardableResult
    public func refresh() -> Task<Void, Never>? {
        guard let folder = listing?.folder else { return nil }
        if readInFlight {
            needsReread = true
            return nil
        }
        readInFlight = true
        needsReread = false
        readSerial += 1
        let serial = readSerial
        let gen = generation
        let showHidden = showHidden
        let sort = sort
        return Task { [weak self] in
            guard let self else { return }
            let result = RemoteURL.isRemote(folder)
                ? await self.loadRemote(folder, showHidden: showHidden, sort: sort)
                : await Self.load(folder, showHidden: showHidden, sort: sort)
            guard gen == self.generation else { return }
            self.readInFlight = false
            switch result {
            case .success(let (listing, rows)):
                // Settings may have changed while reading; rebuild if so.
                let newRows = (self.showHidden == showHidden && self.sort == sort)
                    ? rows : listing.rows(showHidden: self.showHidden, sort: self.sort)
                let old = self.rows
                self.listing = listing
                self.rows = newRows
                self.cursor = CursorRules.afterReread(oldRows: old, oldCursor: self.cursor, newRows: newRows)
                self.selection.retain(rows: newRows)
                if let name = self.pendingCursorName, serial > self.pendingCursorSerial {
                    self.pendingCursorName = nil
                    if let index = newRows.firstIndex(where: { $0.entry?.name == name }) { self.cursor = index }
                }
                self.isStale = false
                self.disconnectedAt = nil
                self.onChange?(.rows)
                if self.needsReread { self.refresh() }
            case .failure(let error):
                if RemoteURL.isRemote(folder) {
                    self.remoteReadFailed(error)
                } else {
                    self.folderGone()
                }
            }
        }
    }

    /// The pane is hidden behind the viewer or editor (009, Constitution II: only visible folders
    /// are watched): its watch stops; folder, cursor, selection and sort stay as they are.
    public func suspend() {
        isSuspended = true
        watcher?.cancel()
        watcher = nil
    }

    /// Back on screen: watch again and re-read the folder, keeping the cursor and the selection by
    /// name (as any re-read does).
    public func resume() {
        guard isSuspended else { return }
        isSuspended = false
        if let folder = listing?.folder { watch(folder) }
        // 030: a server folder is not re-listed for this (only on landing, ⌘R and after the app's own work).
        if remote == nil { refresh() }
    }

    /// Whether the shown folder is being watched (tests).
    var isWatching: Bool { watcher != nil }

    /// Stops watching (window closing).
    public func stop() {
        generation += 1
        watcher?.cancel()
        watcher = nil
        remoteLoad?.cancel()
        remoteLoad = nil
    }

    // MARK: - Selection (006)

    /// The selected entries in list order.
    public var selectedEntries: [Entry] { selection.entries(in: rows) }

    /// What a command acts on: the selection, else the cursor entry (FileManager's rule). Empty on
    /// `..` with nothing selected.
    public var commandEntries: [Entry] {
        let selected = selectedEntries
        if !selected.isEmpty { return selected }
        return cursorRow?.entry.map { [$0] } ?? []
    }

    public var summary: SelectionSummary { SelectionSummary(rows: rows, selection: selection) }

    /// What ⌥⇧= would add, from the cursor row.
    public var sameKind: SameKind? { SameKind.of(cursorRow) }

    private func selectionChanged(_ announce: String? = nil) {
        onChange?(.selection(announce: announce))
    }

    private var statusAnnouncement: String? { SelectionText.status(summary) }

    /// Space (`advance == false`) or Insert (`advance == true`).
    public func toggleSelection(advance: Bool) {
        let name = cursorRow?.entry?.name
        let state = selection.toggle(at: cursor, rows: rows)
        if advance, cursor < rows.count - 1 {
            cursor += 1
            onChange?(.cursor)
        }
        if let state, let name { selectionChanged(SelectionText.toggled(name: name, selected: state)) }
    }

    /// A movement key; with Shift, FileManager's toggle-and-fill.
    public func move(_ move: CursorMove, extending: Bool) {
        guard !rows.isEmpty else { return }
        let (index, overflow) = move.resolve(cursor: cursor, count: rows.count)
        if extending {
            selection.fill(from: cursor, to: index, overflow: overflow, rows: rows)
        }
        if index != cursor {
            cursor = index
            onChange?(.cursor)
        }
        if extending { selectionChanged(statusAnnouncement) }
    }

    /// A plain click on `row`: the cursor moves; the selection stays; a ⇧ range ends.
    public func plainClick(row: Int) {
        selection.plainClick()
        moveCursor(to: row)
    }

    /// ⌘-click on `row`.
    public func commandClick(row: Int) {
        guard rows.indices.contains(row) else { return }
        let before = selection
        selection.commandClick(at: row, cursor: cursor, rows: rows)
        moveCursor(to: row)
        if selection != before {
            let entry = rows[row].entry
            let state = entry.map { selection.isSelected(name: $0.identity) }
            selectionChanged(entry.flatMap { e in state.map { SelectionText.toggled(name: e.name, selected: $0) } })
        }
    }

    /// ⇧-click on `row`.
    public func shiftClick(row: Int) {
        guard rows.indices.contains(row) else { return }
        selection.extendRange(to: row, cursor: cursor, rows: rows)
        moveCursor(to: row)
        selectionChanged(statusAnnouncement)
    }

    /// ⇧ released: the ⇧-click range ends.
    public func endSelectionRange() {
        selection.endRange()
    }

    public func selectAll() {
        selection.selectAll(rows: rows)
        selectionChanged(statusAnnouncement)
    }

    public func deselectAll() {
        selection.deselectAll()
        selectionChanged(statusAnnouncement)
    }

    public func invertSelection() {
        selection.invert(rows: rows)
        selectionChanged(statusAnnouncement)
    }

    /// ⌥⇧=: adds every entry of the cursor entry's kind; the cursor goes to the first one newly
    /// added (FileManager's `applyIndices`).
    public func selectSameKind() {
        guard let kind = sameKind else { return }
        add(rows.compactMap { row in row.entry.flatMap { kind.matches($0) ? $0.identity : nil } })
    }

    /// How many entries `pattern` matches now (the dialog's live count).
    public func matchCount(pattern: String) -> Int {
        SelectionPattern.matchingNames(in: rows, pattern: pattern).count
    }

    /// Select files… (`adding`) / Deselect files…: returns how many entries matched.
    @discardableResult
    public func apply(pattern: String, adding: Bool) -> Int {
        let matched = SelectionPattern.matchingNames(in: rows, pattern: pattern)
        if adding {
            add(matched)
        } else {
            selection.remove(matched)
            selectionChanged(statusAnnouncement)
        }
        return matched.count
    }

    private func add(_ names: [String]) {
        let fresh = Set(names).subtracting(selection.names)
        selection.add(names)
        if let first = rows.firstIndex(where: { $0.entry.map { fresh.contains($0.identity) } ?? false }),
           first != cursor {
            cursor = first
            onChange?(.cursor)
        }
        selectionChanged(statusAnnouncement)
    }

    /// Deselects these names (after a copy, 006 FR-014).
    public func deselect(names: [String]) {
        guard !names.isEmpty else { return }
        let before = selection
        selection.remove(names)
        if selection != before { selectionChanged() }
    }

    // MARK: - Found list (029)

    /// Shows a Found tab's results (research R8): no folder, no watcher, no `..`; the cursor on the entry
    /// whose identity is `cursorKey` (else the first row). In-flight reads are dropped.
    public func show(found list: FoundList, sort: SortOrder, cursorKey: String?) {
        leaveRemoteModes()
        generation += 1
        readInFlight = false
        needsReread = false
        pendingCursorName = nil
        watcher?.cancel()
        watcher = nil
        found = list
        listing = nil
        self.sort = sort
        rows = foundRows()
        selection.clear()
        cursor = cursorKey.flatMap { key in rows.firstIndex { $0.entry?.identity == key } } ?? 0
        notice = nil
        onChange?(.rows)
    }

    /// FR-028: after an operation started here, items that are gone leave the list and the rest are
    /// re-read (one metadata read each, never the contents).
    public func pruneFound(read: (URL) -> Entry? = FoundList.liveEntry) {
        guard let found else { return }
        let next = found.removingMissing(read: read)
        guard next != found else { return }
        self.found = next
        let old = rows
        rows = foundRows()
        cursor = CursorRules.afterHidingHidden(oldRows: old, oldCursor: cursor, newRows: rows)
        selection.retain(rows: rows)
        onChange?(.rows)
    }

    /// The Found list's entries in the pane's sort; never a `..` row.
    private func foundRows() -> [Row] {
        guard let found else { return [] }
        return Sorting.sorted(found.entries, by: sort).map(Row.entry)
    }

    // MARK: - Remote mode (030)

    /// Lists a server folder through the source (no source: not connected).
    private func loadRemote(_ target: URL, showHidden: Bool, sort: SortOrder) async
        -> Result<(FolderListing, [Row]), ListingError>
    {
        guard let ref = RemoteURL.ref(of: target) else { return .failure(.notFound) }
        guard let remoteSource else {
            return .failure(.remote(.connectionLost, RemoteErrorContext(name: "", host: "", path: ref.path)))
        }
        loadingRemotePath = ref.path
        onChange?(.notice)
        var handle: Cancellable?
        let result: Result<FolderListing, ListingError> = await withCheckedContinuation { continuation in
            var finished = false
            handle = remoteSource.list(ref) { result in
                guard !finished else { return }
                finished = true
                continuation.resume(returning: result)
            }
            if !finished { remoteLoad = handle }
        }
        if let handle, remoteLoad === handle { remoteLoad = nil }
        if loadingRemotePath == ref.path {
            loadingRemotePath = nil
            onChange?(.notice)
        }
        return result.map { listing in (listing, listing.rows(showHidden: showHidden, sort: sort)) }
    }

    /// Esc while a server listing runs: it stops and the pane stays where it was (US1-8).
    public func cancelLoading() {
        guard let remoteLoad else { return }
        generation += 1
        readInFlight = false
        needsReread = false
        self.remoteLoad = nil
        remoteLoad.cancel()
        loadingRemotePath = nil
        onChange?(.notice)
    }

    /// ⌘R / Reconnect on a server tab: re-lists the folder, or lists the placeholder's place.
    @discardableResult
    public func reloadRemote() -> Task<Void, Never>? {
        guard let remote else { return nil }
        if listing == nil {
            return navigate(to: RemoteURL.make(remote), placement: .first, notice: nil, fallback: .none, cause: .system)
        }
        return refresh()
    }

    /// The app reports the connection's state for this pane's server.
    public func setRemoteState(_ state: ConnectionState?) {
        guard remote != nil || state == nil, state != remoteState else { return }
        remoteState = state
        onChange?(.notice)
    }

    /// The connection ended: keep the rows, dimmed and read-only (FR-032).
    public func markDisconnected(_ error: RemoteError, at date: Date = Date()) {
        guard remote != nil else { return }
        cancelLoading()
        remoteState = .disconnected(error)
        if !isStale { disconnectedAt = date }
        isStale = true
        onChange?(.rows)
    }

    /// FR-079 Disconnect: the tab stays, as the "Not connected" placeholder of its place (FR-077).
    public func markNotConnected() {
        guard let remote else { return }
        showRemotePlaceholder(remote, state: .notConnected)
    }

    /// A not-connected placeholder for `ref`: no rows, the connection's state, and `notice` when given.
    public func showRemotePlaceholder(_ ref: RemoteRef, state: ConnectionState?, notice: String? = nil) {
        generation += 1
        remoteLoad?.cancel()
        remoteLoad = nil
        loadingRemotePath = nil
        watcher?.cancel()
        watcher = nil
        found = nil
        showsConnections = false
        listing = nil
        remote = ref
        remoteState = state
        isStale = false
        disconnectedAt = nil
        rows = []
        cursor = 0
        selection.clear()
        self.notice = notice
        readInFlight = false
        needsReread = false
        onChange?(.rows)
    }

    /// Shows the pane's Connections list: no folder, no rows (the app draws the list).
    public func showConnectionsList() {
        generation += 1
        remoteLoad?.cancel()
        remoteLoad = nil
        loadingRemotePath = nil
        watcher?.cancel()
        watcher = nil
        found = nil
        listing = nil
        remote = nil
        remoteState = nil
        isStale = false
        disconnectedAt = nil
        showsConnections = true
        rows = []
        cursor = 0
        selection.clear()
        notice = nil
        readInFlight = false
        needsReread = false
        onChange?(.rows)
    }

    private func leaveRemoteModes() {
        remoteLoad?.cancel()
        remoteLoad = nil
        loadingRemotePath = nil
        remote = nil
        remoteState = nil
        isStale = false
        disconnectedAt = nil
        showsConnections = false
    }

    /// A server navigation failed. A link that isn't a folder opens as a file (R5); a cancel says nothing; a
    /// user navigation stays where it was with the reason; a tab shown again becomes the placeholder.
    private func remoteNavigationFailed(_ target: URL, error: ListingError, cause: LandingCause, openIfNotFolder: URL?) {
        if case .remote(let remoteError, _) = error {
            if case .notADirectory = remoteError, let file = openIfNotFolder {
                onOpenFile?(file)
                return
            }
            if remoteError == .cancelled { return }
        }
        let message = error.message(folderName: RemoteURL.ref(of: target)?.path ?? "/")
        if cause == .user, listing != nil || showsConnections {
            notice = message
            onChange?(.notice)
            return
        }
        guard let ref = RemoteURL.ref(of: target) else { return }
        showRemotePlaceholder(ref, state: remoteState, notice: Self.isConnectionError(error) ? nil : message)
    }

    /// A re-read of the shown server folder failed: a lost connection keeps the rows (stale), anything else
    /// says why.
    private func remoteReadFailed(_ error: ListingError) {
        if case .remote(let remoteError, _) = error {
            if remoteError == .cancelled { return }
            if Self.isConnectionError(error) {
                markDisconnected(remoteError)
                return
            }
        }
        notice = error.message(folderName: remote?.path ?? "/")
        onChange?(.notice)
    }

    static func isConnectionError(_ error: ListingError) -> Bool {
        guard case .remote(let remoteError, _) = error else { return false }
        switch remoteError {
        case .connectionLost, .connection, .noSFTP, .signInRefused, .timeout, .refused, .noRoute, .unknownHost: return true
        default: return false
        }
    }

    // MARK: - Watcher events

    func handle(_ event: WatchEvent) {
        switch event {
        case .contentsChanged: refresh()
        case .folderGone: folderGone()
        case .volumeGone: volumeGone()
        }
    }

    private func folderGone() {
        guard let folder = listing?.folder, !RemoteURL.isRemote(folder) else { return }
        let target = PathRules.nearestExistingAncestor(of: folder) { PathRules.isExistingFolder($0) }
        let message = L10n.tr("pane.folderGone", folder.lastPathComponent, PathRules.displayName(of: target))
        navigate(to: target, placement: .first, notice: message, fallback: .root, cause: .system)
    }

    private func volumeGone() {
        let name = listing.map { PathRules.displayName(of: $0.folder) } ?? "?"
        let message = L10n.tr("pane.volumeGone", name)
        navigate(to: homeFolder, placement: .first, notice: message, fallback: .root, cause: .system)
    }

    // MARK: - Navigation

    enum Placement {
        case first
        case child(URL)
        /// On the entry with this name, else the first row (a tab shown again).
        case named(String)
    }

    /// What to show when the target folder cannot be read.
    enum Fallback {
        /// Stay where the pane is and say why.
        case none
        /// `/`, with the reason.
        case root
        /// The nearest readable ancestor, then home, then `/` (a tab shown again, 004 FR-004).
        case nearestAncestor
    }

    @discardableResult
    private func navigate(to target: URL, placement: Placement, notice: String?,
                          fallback: Fallback, cause: LandingCause, openIfNotFolder: URL? = nil) -> Task<Void, Never> {
        if found != nil, cause == .user {
            let name: String? = if case .named(let name) = placement { name } else { nil }
            if onNavigateFromFound?(target, name) == true { return Task {} }
        }
        generation += 1
        pendingCursorName = nil
        remoteLoad?.cancel()
        remoteLoad = nil
        let gen = generation
        let showHidden = showHidden
        let sort = sort
        let isRemote = RemoteURL.isRemote(target)
        return Task { [weak self] in
            guard let self else { return }
            let result = isRemote
                ? await self.loadRemote(target, showHidden: showHidden, sort: sort)
                : await Self.load(target, showHidden: showHidden, sort: sort)
            guard gen == self.generation else { return }
            switch result {
            case .success(let (listing, rows)):
                let newRows = (self.showHidden == showHidden && self.sort == sort)
                    ? rows : listing.rows(showHidden: self.showHidden, sort: self.sort)
                self.apply(listing, rows: newRows, placement: placement, notice: notice, cause: cause)
            case .failure(let error) where isRemote:
                self.remoteNavigationFailed(target, error: error, cause: cause, openIfNotFolder: openIfNotFolder)
            case .failure(let error):
                let message = notice ?? error.message(folderName: PathRules.displayName(of: target))
                switch fallback {
                case .root where target.standardizedFileURL.path != "/":
                    let root = URL(filePath: "/", directoryHint: .isDirectory)
                    self.navigate(to: root, placement: .first, notice: message, fallback: .none, cause: cause)
                case .nearestAncestor:
                    let next = Self.readableFallback(for: target, home: self.homeFolder)
                    self.navigate(to: next, placement: .first, notice: message,
                                  fallback: next == self.homeFolder.standardizedFileURL ? .root : .nearestAncestor,
                                  cause: cause)
                default:
                    self.notice = message
                    self.onChange?(.notice)
                }
            }
        }
    }

    private func apply(_ listing: FolderListing, rows: [Row], placement: Placement, notice: String?,
                       cause: LandingCause) {
        let previousFolder = self.listing?.folder
        let previousCursorName = cursorName
        found = nil
        showsConnections = false
        remote = RemoteURL.ref(of: listing.folder)
        if remote == nil { remoteState = nil }
        isStale = false
        disconnectedAt = nil
        loadingRemotePath = nil
        self.listing = listing
        self.rows = rows
        selection.clear()
        switch placement {
        case .first: cursor = 0
        case .child(let child): cursor = CursorRules.afterGoingUp(from: child, newRows: rows)
        case .named(let name): cursor = rows.firstIndex { $0.entry?.name == name } ?? 0
        }
        self.notice = notice
        readInFlight = false
        needsReread = false
        watch(listing.folder)
        onChange?(.rows)
        onLanding?(Landing(folder: listing.folder, previousFolder: previousFolder,
                           previousCursorName: previousCursorName, cause: cause))
    }

    /// Where a tab whose folder can't be read goes: the nearest existing ancestor that is not
    /// the folder itself; home instead of `/` or `/Volumes` (004 research R6, 015 research R5).
    nonisolated static func readableFallback(for target: URL, home: URL) -> URL {
        SessionFolders.fallback(for: target, home: home)
    }

    private func watch(_ folder: URL) {
        watcher?.cancel()
        watcher = nil
        guard watching, !isSuspended, !RemoteURL.isRemote(folder) else { return }
        watcher = FolderWatcher(folder: folder) { [weak self] event in
            self?.handle(event)
        }
    }

    /// Reads and orders a folder off the main actor.
    @concurrent
    nonisolated static func load(_ folder: URL, showHidden: Bool, sort: SortOrder) async
        -> Result<(FolderListing, [Row]), ListingError>
    {
        do {
            let listing = try DirectoryReader.readSync(folder)
            return .success((listing, listing.rows(showHidden: showHidden, sort: sort)))
        } catch {
            return .failure(error)
        }
    }
}
