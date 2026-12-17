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

/// How long a pane notice stays (046).
public enum NoticeLifetime: Sendable {
    /// Goes by itself after `PaneModel.noticeLifetime`.
    case timed
    /// Stays until another notice or a navigation replaces it (work still running).
    case untilReplaced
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
    /// A short message under the path bar; cleared by the next navigation, or by itself after
    /// `noticeLifetime` (046) unless it was shown `.untilReplaced`.
    public private(set) var notice: String? {
        didSet { armNoticeTimer() }
    }
    /// 046 FR-001: how long a timed notice stays.
    public var noticeLifetime: Duration = .seconds(5)
    /// The notice being set lasts until replaced (046 FR-003); read once by `armNoticeTimer`.
    private var noticeLasts = false
    private var noticeTimer: Task<Void, Never>?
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
    /// 050: where open archives' entry lists come from (shared by the tabs).
    public var archiveSessions: ArchiveSessions = .shared
    /// 050 FR-008: Return on an archive file opens it in the pane (Settings › Archives).
    public var returnOpensArchives = true
    /// 050 FR-004 / FR-082: an archive needs its password (or the one given didn't work). The app asks, remembers it
    /// in `ArchivePasswords` (memory only) and calls `open(folder:)` with `target` again.
    public var onArchivePassword: ((_ target: URL, _ wrong: Bool) -> Void)?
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

    /// 049 FR-029: the folder a navigation is reading now (nil: none); `onNavigatingChange` tells when it changes.
    public private(set) var navigating: URL?
    public var onNavigatingChange: (() -> Void)?

    private var generation = 0
    private var readInFlight = false
    private var needsReread = false
    private var watcher: FolderWatcher?
    /// 052: the folder watches this pane holds now (its folder's and the tree's), read only by the `objects` debug
    /// action.
    public var watcherCount: Int { (watcher == nil ? 0 : 1) + treeWatchers.count }
    private var watching = true
    /// Hidden behind the viewer or editor (009): no watching until `resume()`.
    public private(set) var isSuspended = false
    /// Counts reads started, so a cursor request only applies to a read started after it.
    private var readSerial = 0
    /// A name to put the cursor on after the next read that started after `pendingCursorSerial`.
    private var pendingCursorName: String?
    private var pendingCursorSerial = 0

    // MARK: 035 tree mode

    /// The tree's open folders and their contents while the shown tab has Show as Tree (nil: a flat list).
    public private(set) var tree: FolderTree?
    /// Per-row tree facts, one per row while `showsTree`.
    public private(set) var treeInfo: [TreeRowInfo] = []
    /// The rows are a tree (the option applies to what is shown: a local folder).
    public private(set) var showsTree = false
    /// Bumped when the tree mode or its open set is replaced: reads started before are dropped.
    private var treeGeneration = 0
    private var treeReads: Set<String> = []
    private var treeRereads: Set<String> = []
    private var treeWatchers: [String: FolderWatcher] = [:]
    private var expandAllTask: Task<Void, Never>?
    /// A restored cursor inside a folder that is still being read (its identity).
    private var pendingTreeCursor: String?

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

    /// The name of the entry under the cursor; `nil` on `..` or with no rows. 035: in a tree, its path relative to
    /// the root (its identity), so a restore finds it again.
    public var cursorName: String? { showsTree ? cursorRow?.entry?.identity : cursorRow?.entry?.name }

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
            case .file where opensAsArchive(entry), .linkToFile where opensAsArchive(entry):
                // 050 FR-001: an archive opens in the pane; a file that only looks like one opens as before.
                return navigate(to: ArchiveURL.top(of: entry.url), placement: .first, notice: nil, fallback: .none,
                                cause: .user, openIfNotFolder: entry.url)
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

    /// 050 FR-001 (⌘↓), FR-009: opens `archive` in the pane, recognised by its contents; `outer` is the archive folder
    /// that holds an inner archive's temporary copy. A file that isn't an archive goes to `onOpenFile` when
    /// `openOtherwise`, else the pane says why.
    @discardableResult
    public func openArchive(_ archive: URL, outer: URL? = nil, openOtherwise: Bool = false) -> Task<Void, Never> {
        navigate(to: ArchiveURL.top(of: archive, outer: outer), placement: .first, notice: nil, fallback: .none,
                 cause: .user, openIfNotFolder: openOtherwise ? archive : nil)
    }

    /// 050 FR-001 / FR-008: Return on this file tries it as an archive.
    private func opensAsArchive(_ entry: Entry) -> Bool {
        returnOpensArchives && found == nil && entry.url.isFileURL && ArchiveFolder.opensOnReturnByName(entry.name)
    }

    /// The open archive's entry list, when the pane shows a folder inside one.
    public var archiveListing: ArchiveListing? {
        guard let listing, let ref = ArchiveURL.ref(of: listing.folder) else { return nil }
        return listing.archive ?? archiveSessions.kept(ref.archive)
    }

    /// The place inside an archive the pane shows, if any.
    public var archiveRef: ArchiveRef? { listing.flatMap { ArchiveURL.ref(of: $0.folder) } }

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
            // 037: each pane keeps its own tab's Show Hidden Files: rebuild when the two differ.
            if let listing = model.listing {
                let rebuilt = model.layoutRows(listing)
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

    /// A short message about an action that could not be completed (002 FR-020), or its result.
    /// 046: it goes by itself after `noticeLifetime`; `.untilReplaced` keeps a line about work still running.
    public func showNotice(_ text: String, lasting: NoticeLifetime = .timed) {
        noticeLasts = lasting == .untilReplaced
        notice = text
        onChange?(.notice)
    }

    /// 046 FR-001/002: every change of the notice drops the old timer; a new timed notice starts its own.
    private func armNoticeTimer() {
        noticeTimer?.cancel()
        noticeTimer = nil
        let lasts = noticeLasts
        noticeLasts = false
        guard notice != nil, !lasts else { return }
        noticeTimer = Task { [weak self, lifetime = noticeLifetime] in
            try? await Task.sleep(for: lifetime)
            guard !Task.isCancelled, let self else { return }
            self.noticeTimer = nil
            self.notice = nil
            self.onChange?(.notice)
        }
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
        // 035 FR-006: the folder left stays open in the parent's tree, with what was open inside it.
        if showsTree, var tree {
            let key = FolderTree.key(listing.folder)
            tree.open(key)
            tree.setChildren(listing.entries, for: key)
            self.tree = tree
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
        rows = layoutRows(listing)
        cursor = CursorRules.afterSort(entryAt: cursor, oldRows: old, newRows: rows)
        onChange?(.rows)
    }

    /// Shows or hides hidden entries without re-reading the disk (FR-029). 037: `rebuild: false` when another tab is
    /// about to be shown anyway (its rows are built with the new value when it lands).
    public func setShowHidden(_ on: Bool, rebuild: Bool = true) {
        guard on != showHidden else { return }
        showHidden = on
        guard rebuild, let listing else { return }
        let old = rows
        rows = layoutRows(listing)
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

    /// Re-reads the shown folder (FR-032). At most one read runs at a time; changes during a read cause exactly one
    /// more read (research.md R9). 035: in a tree, every open folder is read again too (FR-007).
    @discardableResult
    public func refresh() -> Task<Void, Never>? {
        if showsTree, let tree {
            for path in tree.openPaths where tree.isLoaded(path) {
                readTreeFolder(URL(filePath: path, directoryHint: .isDirectory))
            }
        }
        return reread()
    }

    /// Re-reads the shown folder only (its watcher's events).
    @discardableResult
    private func reread() -> Task<Void, Never>? {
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
                : ArchiveURL.isArchive(folder)
                ? await Self.loadArchive(folder, sessions: self.archiveSessions, showHidden: showHidden, sort: sort)
                : await Self.load(folder, showHidden: showHidden, sort: sort)
            guard gen == self.generation else { return }
            self.readInFlight = false
            // A navigation that landed while this read ran shows another folder now: drop the old folder's rows.
            guard self.listing?.folder == folder else { return }
            switch result {
            case .success(let (listing, rows)):
                // Settings may have changed while reading; rebuild if so. 035: a tree is built here.
                let newRows = (self.showHidden == showHidden && self.sort == sort && !self.treeApplies(listing))
                    ? rows : self.layoutRows(listing)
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
                if self.needsReread { self.reread() }
            case .failure(let error):
                if RemoteURL.isRemote(folder) {
                    self.remoteReadFailed(error)
                } else if let ref = ArchiveURL.ref(of: folder) {
                    self.archiveReadFailed(ref, error: error)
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
        stopTreeWatchers()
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
        stopTreeWatchers()
        expandAllTask?.cancel()
        remoteLoad?.cancel()
        remoteLoad = nil
    }

    // MARK: - Selection (006)

    /// The selected entries in list order. 035: in a tree, the covered set (an item inside another marked folder
    /// comes with that folder, FR-011).
    public var selectedEntries: [Entry] {
        showsTree ? TreeRules.covered(selection.entries(in: rows)) : selection.entries(in: rows)
    }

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
        pendingTreeCursor = nil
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
        pendingTreeCursor = nil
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
        pendingTreeCursor = nil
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
        clearTreeRows()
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

    private func setNavigating(_ url: URL?) {
        guard navigating != url else { return }
        navigating = url
        onNavigatingChange?()
    }

    /// 049 FR-029: Stop on a slow folder read: its result is dropped and the pane stays where it was.
    public func cancelNavigation() {
        guard navigating != nil else { return }
        if remoteLoad != nil { return cancelLoading() }
        generation += 1
        setNavigating(nil)
        onChange?(.notice)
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
        setNavigating(nil)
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
        clearTreeRows()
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
        clearTreeRows()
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

    // MARK: - Tree mode (035)

    /// Whether `listing` is shown as a tree now: the option is on and it is a local folder (not a Found list).
    func treeApplies(_ listing: FolderListing) -> Bool {
        tree != nil && found == nil && !RemoteURL.isRemote(listing.folder)
    }

    /// The rows for `listing` in the current mode. In a tree it also starts the reads of open folders that have no
    /// contents yet and keeps the open folders' watchers in step (research R5).
    func layoutRows(_ listing: FolderListing) -> [Row] {
        guard var tree, treeApplies(listing) else {
            clearTreeRows()
            return listing.rows(showHidden: showHidden, sort: sort)
        }
        tree.pruneMissing(root: FolderTree.key(listing.folder), rootEntries: listing.entries)
        self.tree = tree
        let layout = tree.build(root: listing.folder, entries: listing.entries, parent: listing.parent,
                                showHidden: showHidden, sort: sort)
        treeInfo = layout.info
        showsTree = true
        for url in layout.pending { readTreeFolder(url) }
        syncTreeWatchers(layout.shownOpen)
        return layout.rows
    }

    private func clearTreeRows() {
        treeInfo = []
        showsTree = false
        pendingTreeCursor = nil
        stopTreeWatchers()
    }

    /// The open folders the tab keeps (absolute paths, sorted).
    public var treeOpenPaths: [String] { tree?.openPaths ?? [] }

    /// Show as Tree on (`open`: the tab's open folders) or off (nil). `rebuild: false` when a new folder is about to
    /// be shown anyway (a tab shown again): the rows are built when it lands.
    public func setTree(_ open: [String]?, rebuild: Bool = true) {
        treeGeneration += 1
        treeReads = []
        treeRereads = []
        expandAllTask?.cancel()
        expandAllTask = nil
        tree = open.map { FolderTree(open: $0) }
        guard rebuild else {
            if tree == nil { clearTreeRows() }
            return
        }
        guard let listing else {
            clearTreeRows()
            return
        }
        let old = rows
        rows = layoutRows(listing)
        cursor = CursorRules.afterReread(oldRows: old, oldCursor: cursor, newRows: rows)
        selection.retain(rows: rows)
        onChange?(.rows)
    }

    /// Builds the rows again after the open set or a folder's contents changed; the cursor stays on its item, or on
    /// its nearest shown folder when that closed.
    private func rebuildTree() {
        guard let listing, tree != nil else { return }
        let old = rows
        let oldCursor = cursor
        rows = layoutRows(listing)
        cursor = TreeRules.cursorAfterClose(oldRows: old, oldCursor: oldCursor, newRows: rows)
        if let wanted = pendingTreeCursor, let index = rows.firstIndex(where: { $0.entry?.identity == wanted }) {
            cursor = index
            pendingTreeCursor = nil
        }
        selection.retain(rows: rows)
        onChange?(.rows)
    }

    /// The tree facts of the cursor row.
    private var cursorTreeInfo: TreeRowInfo? {
        showsTree && treeInfo.indices.contains(cursor) ? treeInfo[cursor] : nil
    }

    /// → (FR-004): opens the cursor folder, or goes to its first child. Returns whether it did something.
    @discardableResult
    public func treeRightKey() -> Bool {
        guard showsTree else { return false }
        switch TreeRules.rightKey(rows: rows, info: treeInfo, cursor: cursor) {
        case .open(let url): openFolder(url)
        case .moveTo(let index): moveCursor(to: index)
        case .close, .none: return false
        }
        return true
    }

    /// ← (FR-004): closes the cursor folder, or goes to its parent row.
    @discardableResult
    public func treeLeftKey() -> Bool {
        guard showsTree else { return false }
        switch TreeRules.leftKey(rows: rows, info: treeInfo, cursor: cursor) {
        case .close(let path): closeFolder(path)
        case .moveTo(let index): moveCursor(to: index)
        case .open, .none: return false
        }
        return true
    }

    /// Opens `folder` in place; its contents are read off the main thread.
    public func openFolder(_ folder: URL) {
        guard showsTree, var tree else { return }
        tree.open(FolderTree.key(folder))
        self.tree = tree
        rebuildTree()
    }

    /// Closes the open folder `path` (and every open folder inside it); marks inside it go with its rows.
    public func closeFolder(_ path: String) {
        guard showsTree, var tree, tree.isOpen(path) else { return }
        tree.close(path)
        self.tree = tree
        rebuildTree()
    }

    /// ⌥← (FR-005): every folder closes.
    public func collapseAll() {
        guard showsTree, var tree, !tree.open.isEmpty else { return }
        tree.closeAll()
        self.tree = tree
        rebuildTree()
    }

    /// Whether ⌥→ has a folder to open from (the cursor row).
    public var canExpandAll: Bool { cursorTreeInfo?.canOpen ?? false }

    /// A click on a folder row's disclosure arrow (FR-D02, FR-D03): opens or closes that folder without moving the
    /// cursor; with `all`, a closed folder opens with everything inside it. Returns whether the row could toggle.
    @discardableResult
    public func toggleTreeRow(_ index: Int, all: Bool = false) -> Bool {
        guard showsTree, treeInfo.indices.contains(index), rows.indices.contains(index) else { return false }
        let info = treeInfo[index]
        guard info.canOpen, let entry = rows[index].entry else { return false }
        if info.isOpen, let path = info.path {
            closeFolder(path)
        } else if all {
            expandAll(from: entry)
        } else {
            openFolder(entry.url)
        }
        return true
    }

    /// ⌥→ (FR-005, research R4): the cursor folder and everything inside it, read breadth first off the main thread
    /// within the bounds; one rebuild when it lands; a notice when a bound stopped it.
    @discardableResult
    public func expandAllInside() -> Task<Void, Never>? {
        guard showsTree, canExpandAll, let entry = cursorRow?.entry else { return nil }
        return expandAll(from: entry)
    }

    /// ⌥→'s work from any openable row's entry (the cursor's, or a ⌥-clicked arrow's).
    @discardableResult
    func expandAll(from entry: Entry) -> Task<Void, Never>? {
        guard showsTree, let tree else { return nil }
        let known = tree.children
        let showHidden = showHidden
        let gen = treeGeneration
        expandAllTask?.cancel()
        let task = Task { [weak self] in
            let result = await Self.expandAll(entry.url, known: known, showHidden: showHidden)
            guard let self, gen == self.treeGeneration, !Task.isCancelled, var tree = self.tree else { return }
            for (path, entries) in result.loaded {
                tree.open(path)
                tree.setChildren(entries, for: path)
            }
            self.tree = tree
            self.expandAllTask = nil
            self.rebuildTree()
            if result.capped { self.showNotice(TreeText.expandCapped(result.opened)) }
        }
        expandAllTask = task
        return task
    }

    @concurrent
    nonisolated static func expandAll(_ start: URL, known: [String: [Entry]], showHidden: Bool) async
        -> TreeExpandAll.Result
    {
        TreeExpandAll.run(start: start, known: known, showHidden: showHidden, isCancelled: { Task.isCancelled }) { url in
            try? DirectoryReader.readSync(url).entries
        }
    }

    /// Rule 7 (FR-014): the one folder a copy into this tree goes to; nil when there is none (or no tree).
    public var treeCopyTarget: URL? {
        showsTree ? TreeRules.copyTarget(rows: rows, cursor: cursor, selection: selection) : nil
    }

    /// The identities of the rows showing `urls` (a tree deselects by identity after a copy).
    public func identities(of urls: [URL]) -> [String] {
        let wanted = Set(urls.map(FolderTree.key))
        return rows.compactMap { row in
            row.entry.flatMap { wanted.contains(FolderTree.key($0.url)) ? $0.identity : nil }
        }
    }

    /// Reads one open folder off the main thread: one read at a time per folder, one more when it changed meanwhile
    /// (FR-007). A folder that is gone or can't be read closes silently.
    private func readTreeFolder(_ url: URL) {
        let key = FolderTree.key(url)
        if treeReads.contains(key) {
            treeRereads.insert(key)
            return
        }
        treeReads.insert(key)
        let gen = treeGeneration
        Task { [weak self] in
            let entries = await Self.readEntries(url)
            guard let self, gen == self.treeGeneration else { return }
            self.treeReads.remove(key)
            guard var tree = self.tree, tree.isOpen(key) else { return }
            if let entries {
                tree.setChildren(entries, for: key)
            } else {
                tree.forget(key)
            }
            self.tree = tree
            let again = self.treeRereads.remove(key) != nil
            self.rebuildTree()
            if again, entries != nil { self.readTreeFolder(url) }
        }
    }

    @concurrent
    nonisolated static func readEntries(_ url: URL) async -> [Entry]? {
        try? DirectoryReader.readSync(url).entries
    }

    /// Watches the first `TreeRules.maxWatched` open, shown folders; stops the others (research R5).
    private func syncTreeWatchers(_ shownOpen: [URL]) {
        guard watching, !isSuspended else { return stopTreeWatchers() }
        let wanted = Array(shownOpen.prefix(TreeRules.maxWatched))
        let keys = Set(wanted.map(FolderTree.key))
        for (key, watcher) in treeWatchers where !keys.contains(key) {
            watcher.cancel()
            treeWatchers[key] = nil
        }
        for url in wanted {
            let key = FolderTree.key(url)
            guard treeWatchers[key] == nil else { continue }
            treeWatchers[key] = FolderWatcher(folder: url) { [weak self] event in self?.treeFolderEvent(url, event) }
        }
    }

    private func stopTreeWatchers() {
        for watcher in treeWatchers.values { watcher.cancel() }
        treeWatchers = [:]
    }

    /// How many open folders are watched now (tests).
    var treeWatchCount: Int { treeWatchers.count }

    private func treeFolderEvent(_ url: URL, _ event: WatchEvent) {
        switch event {
        case .contentsChanged:
            readTreeFolder(url)
        case .folderGone, .volumeGone:
            guard var tree else { return }
            let key = FolderTree.key(url)
            treeWatchers.removeValue(forKey: key)?.cancel()
            tree.forget(key)
            self.tree = tree
            rebuildTree()
        }
    }

    // MARK: - Watcher events

    func handle(_ event: WatchEvent) {
        switch event {
        case .contentsChanged: reread()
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
        let isArchive = ArchiveURL.isArchive(target)
        let sessions = archiveSessions
        setNavigating(target)
        return Task { [weak self] in
            guard let self else { return }
            let result = isRemote
                ? await self.loadRemote(target, showHidden: showHidden, sort: sort)
                : isArchive
                ? await Self.loadArchive(target, sessions: sessions, showHidden: showHidden, sort: sort)
                : await Self.load(target, showHidden: showHidden, sort: sort)
            guard gen == self.generation else { return }
            self.setNavigating(nil)
            switch result {
            case .success(let (listing, rows)):
                let newRows = (self.showHidden == showHidden && self.sort == sort)
                    ? rows : listing.rows(showHidden: self.showHidden, sort: self.sort)
                self.apply(listing, rows: newRows, placement: placement, notice: notice, cause: cause)
            case .failure(let error) where isRemote:
                self.remoteNavigationFailed(target, error: error, cause: cause, openIfNotFolder: openIfNotFolder)
            case .failure(let error) where isArchive:
                self.archiveNavigationFailed(target, error: error, openIfNotFolder: openIfNotFolder)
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
        // 035 FR-006: a new root keeps the open folders inside it.
        if var tree, treeApplies(listing) {
            tree.keepInside(FolderTree.key(listing.folder))
            self.tree = tree
        }
        self.rows = treeApplies(listing) ? layoutRows(listing) : { clearTreeRows(); return rows }()
        let rows = self.rows
        selection.clear()
        pendingTreeCursor = nil
        switch placement {
        case .first: cursor = 0
        case .child(let child): cursor = CursorRules.afterGoingUp(from: child, newRows: rows)
        case .named(let name):
            // 035: in a tree the name is the identity; a nested one may wait for its folder's read.
            if let index = rows.firstIndex(where: { $0.entry?.identity == name }) {
                cursor = index
            } else {
                cursor = rows.firstIndex { $0.entry?.name == name } ?? 0
                if showsTree, name.contains("/") { pendingTreeCursor = name }
            }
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
        guard watching, !isSuspended, !RemoteURL.isRemote(folder), !ArchiveURL.isArchive(folder) else { return }
        watcher = FolderWatcher(folder: folder) { [weak self] event in
            self?.handle(event)
        }
    }

    /// 050: reads (or reuses) an archive's entry list and lists one of its folders, off the main actor.
    @concurrent
    nonisolated static func loadArchive(_ folder: URL, sessions: ArchiveSessions, showHidden: Bool, sort: SortOrder) async
        -> Result<(FolderListing, [Row]), ListingError>
    {
        ArchiveFolder.load(folder, sessions: sessions).map { ($0, $0.rows(showHidden: showHidden, sort: sort)) }
    }

    /// 050: an archive couldn't be opened. Not an archive: the file opens as before (Return on a look-alike name);
    /// a password: the app asks; anything else: the pane says why and stays.
    private func archiveNavigationFailed(_ target: URL, error: ListingError, openIfNotFolder: URL?) {
        let ref = ArchiveURL.ref(of: target)
        if case .archive(let archiveError) = error {
            switch archiveError {
            case .notArchive, .unsupported where openIfNotFolder != nil:
                if let file = openIfNotFolder { onOpenFile?(file); return }
            case .needsPassword, .wrongPassword:
                if let onArchivePassword {
                    onArchivePassword(target, archiveError == .wrongPassword)
                    return
                }
            default: break
            }
        }
        notice = error.message(folderName: ref?.archiveName ?? target.lastPathComponent)
        onChange?(.notice)
    }

    /// 050: the shown archive changed or went away while open: read again from its top, or leave to its folder.
    private func archiveReadFailed(_ ref: ArchiveRef, error: ListingError) {
        if case .notAFolder = error {
            navigate(to: ArchiveURL.make(ref.with(inner: "")), placement: .first, notice: nil, fallback: .none, cause: .system)
            return
        }
        let message = error.message(folderName: ref.archiveName)
        let holder = ref.outer ?? ref.archive.deletingLastPathComponent()
        navigate(to: holder, placement: .named(ref.archiveName), notice: message, fallback: .nearestAncestor, cause: .system)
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
