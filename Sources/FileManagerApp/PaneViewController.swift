import AppKit
import BrowserCore
import Quartz

/// One pane: tab strip and path row (018), notice line, and the list. It renders a `PaneModel` and forwards input
/// to it; all rules live in `BrowserCore`.
@MainActor
final class PaneViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate, PaneCommands,
    ItemCommands, SelectionCommands, ContextMenuHandler, NSMenuItemValidation, ServerItemCommands, TreeCommands
{
    let model: PaneModel
    /// This pane's tabs; `model` shows the active one (004).
    let tabs: PaneTabs
    let tabBar: TabBarView
    let table = PaneTableView()
    /// Asks the window to make the other pane active.
    var onSwitchPane: ((_ backwards: Bool) -> Void)?
    /// Asks the window to show a folder in the other pane (002 FR-013, FR-019).
    var onOpenInOtherPane: ((URL) -> Void)?
    /// Asks the window to swap the two panes (002 FR-012).
    var onSwapPanes: (() -> Void)?
    /// Asks the window to copy this pane's selection, else its cursor item, to the other pane
    /// (003 FR-001, 006 FR-013).
    var onCopy: (() -> Void)?
    /// Asks the window to copy these items (a context menu's targets, 006 FR-016) to the other pane.
    var onCopyItems: (([URL]) -> Void)?
    /// F6 (007): move the selection, else the cursor item, to the other pane.
    var onMove: (() -> Void)?
    /// Move… in a context menu (007): these items to the other pane.
    var onMoveItems: (([URL]) -> Void)?
    /// ⇧F6 (008): rename this item (007's Move dialog, in its own folder).
    var onRename: ((URL) -> Void)?
    /// 022: delete these items (F8 to the Trash, ⇧F8 permanently), all in this pane's folder.
    var onDelete: (([DeleteItem], DeleteMode) -> Void)?
    /// F3 / F4 (008 slots, 009 / 010): open this file in the app's viewer or editor.
    var onView: ((URL) -> Void)?
    var onEdit: ((URL) -> Void)?
    /// Something the function key bar reads changed: folder, cursor, selection, focus (008).
    var onStateChange: (() -> Void)?
    /// Whether a copy may start now (none is open or running, FR-046).
    var canStartCopy: (() -> Bool)?
    /// "New tab here" in the folder menu (004 FR-028).
    var onNewTab: (() -> Void)?
    /// ⌃Tab / ⌃⇧Tab / ⌥⌘→ / ⌥⌘← from the list (004 FR-030).
    var onCycleTab: ((_ forward: Bool) -> Void)?
    /// A file drag hovers `target` (005, 007): the operation the window accepts, or none.
    var fileDragOver: ((DropTarget, NSDraggingInfo) -> NSDragOperation)?
    /// A file drag is released on `target`: whether the window took it (FR-014).
    var fileDrop: ((DropTarget, NSDraggingInfo) -> Bool)?
    /// A file drag left this pane's list or ended.
    var fileDragLeft: (() -> Void)?
    /// 030 follow-up (FR-109): the pasteboard writer of a server tab's dragged item (a file promise).
    var remoteDragWriter: ((Entry) -> (any NSPasteboardWriting)?)?
    /// 050 FR-026: the pasteboard writer of an open archive's dragged item (a file promise), or nil when the drag
    /// can't start (its password isn't in memory).
    var archiveDragWriter: ((Entry) -> (any NSPasteboardWriting)?)?
    /// 012: the list took the keyboard (this pane is now the active one).
    var onBecameActive: (() -> Void)?
    /// 012: whether something was typed into the command line (the bare selection keys then type).
    var commandLineHasText: (() -> Bool)?
    /// 013: every change the model reports, for a side panel that follows this pane.
    var onModelChange: ((PaneChange) -> Void)?
    /// The tabs changed: one opened, closed, moved, pinned, selected, or a new folder landed (015 saves).
    var onTabsChange: (() -> Void)?
    /// 013: the folder menu's Info panel / Quick view panel (Far Ctrl+L / Ctrl+Q).
    var onPanel: ((PanelKind) -> Void)?
    /// 017: open a favourite in a new tab of this pane (the window opens the tab).
    var onOpenInNewTab: ((URL) -> Void)?
    /// 029 FR-F1: Edit › Find… (⌘F) in this list opens Find File.
    var onFindFile: (() -> Void)?
    /// 018: the path row was redrawn (folder, focus or favourites changed): the window redraws its bar.
    var onHeaderChange: (() -> Void)?
    /// 029: Search again on a Found tab (its info line's button, or View › Refresh).
    var onSearchAgain: ((FoundList) -> Void)?
    /// 029: whether Search again can start now (no sheet, no other search).
    var canSearchAgain: (() -> Bool)?
    /// 031: a server command on these items of this server tab (the window runs it).
    var onServerCommand: ((ServerCommand, [Entry]) -> Void)?
    /// 033: whether the list shows thumbnail rows now (the shown tab's option, where it applies).
    private(set) var showsThumbnails = false
    /// 039: the shown tab is in ribbon mode: the ribbon stands in for the list (internal for the app tests).
    let ribbon = RibbonPaneView()
    private(set) var showsRibbon = false
    /// 039: the ribbon's full screen, while open.
    private(set) var ribbonFullScreen: RibbonFullScreenController?
    /// 035 FR-014: the other pane shows a tree with no single target folder (F5 / F6 towards it are off).
    var otherTreeNeedsFolder: (() -> Bool)?
    /// 035 FR-016: Copy Here / Move Here from Other Panel into `folder` of this tree.
    var onSendHere: ((URL, TransferKind) -> Void)?
    /// 035: whether the other pane has items to send here and a copy may start now.
    var canSendHere: (() -> Bool)?

    /// 017: the favourites both panes share.
    let favorites: FavoritesBook
    let pathBar = PathBarView()
    /// 030: the window's connections (connect, the sheet, F3 on a server file).
    weak var remoteHost: RemoteHost?
    /// 030: the Connections list, shown in place of the file list on the Connections tab.
    let connectionsList = ConnectionsListView()
    /// 047: the Network list, shown over the tab while the user browses the network (FR-010).
    let networkList = NetworkListView()
    /// 047: the list shows; it closes when the tab or its folder changes.
    private(set) var showsNetwork = false
    private var networkTab: TabID?
    private var networkFolder: URL?
    /// 030: "Not connected to ‹name›" with Connect, over the list of a server tab that isn't connected.
    private let placeholder = RemotePlaceholderView()
    /// 030 FR-076: "Connection lost ‹n› min ago…" with Reconnect ⌘R, over the dimmed rows.
    private let lostBar = LostConnectionBar()
    /// 028: the working copies of this pane's tab folders (the strip's branch badges).
    private let gitBranches = GitBranches()
    private let home = FileManager.default.homeDirectoryForCurrentUser

    private let quickLook = QuickLookSource()
    /// The last context menu, kept until the next one so its pick always has a live target.
    private var lastMenu: NSMenu?

    private let noticeLabel = NSTextField(labelWithString: "")
    /// 049: the running work of the window, drawn on the notice line (set by the window).
    weak var activities: ActivityCenter? {
        didSet {
            networkList.activities = activities
            networkList.side = model.side
            renderActivity()
        }
    }
    let activityLine = ActivityLineView() // internal for the app tests
    /// 049 FR-003: "+N more" was clicked.
    var onActivityMore: ((NSView) -> Void)?
    /// 049 FR-029: a read longer than this shows on the activity line (tests shorten it).
    var slowReadDelay: Duration = .seconds(1)
    private var slowReadWait: Task<Void, Never>?
    private var readActivity: ActivityID?
    /// 029: the Found tab's info line (hidden, zero height, on a folder).
    private let foundBar = FoundInfoBar()
    private var foundBarHeight: NSLayoutConstraint?
    /// 023: the commander info line (replaces 006's status text).
    let statusBar = PaneStatusBar() // internal for the app tests (039 FR-R01)
    /// 027: the quick search box over the status bar, and its state (nil: closed) with the folder it searches.
    private let quickSearchBar = QuickSearchBar()
    private(set) var quickSearch: QuickSearch?
    private var quickSearchFolder: URL?
    /// 023: a folder's size, only when an explicit calculation already found it (013); never computes one.
    var knownFolderBytes: ((URL) -> Int64?)?
    /// 025: the Name column shows full file names (Settings › General, View › Show File Extensions).
    /// Set by the window for both panes; a change redraws the list in place (every tab shares it).
    var showsExtensions = false {
        didSet {
            guard showsExtensions != oldValue, isViewLoaded else { return }
            applyExtColumnVisibility()
            reloadTable { table.reloadData() }
        }
    }
    let scrollView = NSScrollView() // internal for the app tests (039 FR-R01)
    /// The open Select files / Deselect files sheet.
    private var patternDialog: SelectPatternDialog?
    private var syncingSelection = false
    private var syncingSort = false
    private(set) var isActive = false
    /// 024: the folder and display paths the path field's editing started with.
    private var editingFolder: URL?
    private var editingDisplay: DisplayPaths?

    init(tabs: PaneTabs, favorites: FavoritesBook) {
        self.tabs = tabs
        self.favorites = favorites
        self.model = tabs.model
        tabBar = TabBarView(side: tabs.side)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func loadView() {
        let root = PaneRootView()
        root.onClick = { [weak self] in self?.activate() }
        root.setAccessibilityRole(.group)
        root.setAccessibilityLabel(L10n.tr(model.side == .left ? "ax.leftPane" : "ax.rightPane"))

        pathBar.translatesAutoresizingMaskIntoConstraints = false
        configurePathBar()

        noticeLabel.lineBreakMode = .byTruncatingTail
        noticeLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        noticeLabel.textColor = .secondaryLabelColor
        noticeLabel.translatesAutoresizingMaskIntoConstraints = false
        noticeLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        noticeLabel.isHidden = true

        configureTable()
        scrollView.documentView = table
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        statusBar.translatesAutoresizingMaskIntoConstraints = false
        statusBar.onConnectionAction = { [weak self] in
            guard let self else { return }
            self.remoteHost?.reconnect(self)
        }

        tabBar.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(tabBar)
        root.addSubview(statusBar)
        root.addSubview(pathBar)
        root.addSubview(noticeLabel)
        activityLine.translatesAutoresizingMaskIntoConstraints = false
        activityLine.onStop = { [weak self] in self?.activities?.stop($0) }
        activityLine.onOpen = { [weak self] in self?.activities?.open($0) }
        activityLine.onMore = { [weak self] in self?.onActivityMore?($0) }
        root.addSubview(activityLine)
        foundBar.translatesAutoresizingMaskIntoConstraints = false
        foundBar.isHidden = true
        foundBar.onSearchAgain = { [weak self] in self?.searchAgain() }
        root.addSubview(foundBar)
        root.addSubview(scrollView)
        configureRibbon()
        for overlay in [connectionsList as NSView, ribbon, placeholder] {
            overlay.translatesAutoresizingMaskIntoConstraints = false
            overlay.isHidden = true
            root.addSubview(overlay)
            NSLayoutConstraint.activate([
                overlay.topAnchor.constraint(equalTo: scrollView.topAnchor),
                overlay.leadingAnchor.constraint(equalTo: scrollView.leadingAnchor),
                overlay.trailingAnchor.constraint(equalTo: scrollView.trailingAnchor),
                overlay.bottomAnchor.constraint(equalTo: scrollView.bottomAnchor),
            ])
        }
        // 047: the Network list over everything in the list's place (it is opaque).
        networkList.translatesAutoresizingMaskIntoConstraints = false
        networkList.isHidden = true
        root.addSubview(networkList)
        NSLayoutConstraint.activate([
            networkList.topAnchor.constraint(equalTo: scrollView.topAnchor),
            networkList.leadingAnchor.constraint(equalTo: scrollView.leadingAnchor),
            networkList.trailingAnchor.constraint(equalTo: scrollView.trailingAnchor),
            networkList.bottomAnchor.constraint(equalTo: scrollView.bottomAnchor),
        ])
        // 030 FR-076: the amber "Connection lost" bar over the top of the dimmed rows.
        lostBar.translatesAutoresizingMaskIntoConstraints = false
        lostBar.isHidden = true
        lostBar.onReconnect = { [weak self] in
            guard let self else { return }
            self.remoteHost?.reconnect(self)
        }
        lostBar.since = { [weak self] in self?.model.disconnectedAt }
        root.addSubview(lostBar)
        NSLayoutConstraint.activate([
            lostBar.topAnchor.constraint(equalTo: scrollView.topAnchor),
            lostBar.leadingAnchor.constraint(equalTo: scrollView.leadingAnchor),
            lostBar.trailingAnchor.constraint(equalTo: scrollView.trailingAnchor),
        ])
        let foundBarHeight = foundBar.heightAnchor.constraint(equalToConstant: 0)
        self.foundBarHeight = foundBarHeight
        quickSearchBar.translatesAutoresizingMaskIntoConstraints = false
        quickSearchBar.isHidden = true
        root.addSubview(quickSearchBar)
        NSLayoutConstraint.activate([
            // 027: the box covers the status bar while open.
            quickSearchBar.leadingAnchor.constraint(equalTo: statusBar.leadingAnchor),
            quickSearchBar.trailingAnchor.constraint(equalTo: statusBar.trailingAnchor),
            quickSearchBar.topAnchor.constraint(equalTo: statusBar.topAnchor),
            quickSearchBar.bottomAnchor.constraint(equalTo: statusBar.bottomAnchor),
            tabBar.topAnchor.constraint(equalTo: root.topAnchor),
            tabBar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            tabBar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            tabBar.heightAnchor.constraint(equalToConstant: TabBarView.height),
            // 017: both header rows have fixed heights (FR-001); nothing in them has an intrinsic width.
            pathBar.topAnchor.constraint(equalTo: tabBar.bottomAnchor),
            pathBar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            pathBar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            pathBar.heightAnchor.constraint(equalToConstant: PathBarView.height),
            noticeLabel.topAnchor.constraint(equalTo: pathBar.bottomAnchor, constant: 2),
            noticeLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 10),
            noticeLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -10),
            noticeLabel.heightAnchor.constraint(greaterThanOrEqualToConstant: 16),
            activityLine.topAnchor.constraint(equalTo: noticeLabel.topAnchor),
            activityLine.bottomAnchor.constraint(equalTo: noticeLabel.bottomAnchor),
            activityLine.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 10),
            activityLine.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -10),
            foundBar.topAnchor.constraint(equalTo: noticeLabel.bottomAnchor, constant: 2),
            foundBar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            foundBar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            foundBarHeight,
            scrollView.topAnchor.constraint(equalTo: foundBar.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            // 023: the list ends where the bar starts, so its last row and scroller are never covered.
            scrollView.bottomAnchor.constraint(equalTo: statusBar.topAnchor),
            statusBar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            statusBar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            statusBar.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            statusBar.heightAnchor.constraint(equalToConstant: PaneStatusBar.height),
        ])
        view = root
    }

    private func configureTable() {
        table.style = .fullWidth
        table.usesAlternatingRowBackgroundColors = true // 036: Finder's zebra rows, in every mode
        table.showsCursor = isActive // 001 FR-C01: no cursor bar until the pane has the keyboard
        table.allowsMultipleSelection = false
        table.allowsEmptySelection = false
        table.allowsColumnReordering = false
        table.allowsColumnSelection = false
        table.allowsTypeSelect = false
        // 015 extension: stock AppKit columns. The user's drags are AppKit's alone (the app never sets
        // a width after launch); uniform autoresizing keeps the columns filling the pane.
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.rowHeight = 20
        table.intercellSpacing = NSSize(width: 6, height: 0)
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(doubleClicked(_:))

        let widths: [ColumnID: CGFloat] = [.name: 220, .ext: 50, .size: 90, .modified: 125]
        for id in ColumnID.listColumns {
            let column = NSTableColumn(identifier: id.identifier)
            column.title = id.title
            column.width = widths[id] ?? 80
            column.minWidth = id == .name ? 80 : 40
            column.resizingMask = [.autoresizingMask, .userResizingMask]
            column.sortDescriptorPrototype = NSSortDescriptor(key: id.rawValue, ascending: id.sortColumn.defaultAscending)
            if id == .size { column.headerCell.alignment = .right }
            column.headerToolTip = L10n.tr("tip.column.sort", id.title)
            table.addTableColumn(column)
        }
        // 015 extension: AppKit saves and restores the widths itself, per pane, in the app's defaults
        // (`NSTableView Columns LeftPaneColumns` / `… RightPaneColumns`). Set after the columns exist.
        // AppKit also restores its saved sort indicator here; the tab's own sort (004, 015) is the
        // truth, so that is not taken as a click, and `syncSortIndicator` puts the tab's back.
        // 029: the Folder column after Name, only on Found tabs, not sortable.
        let folder = NSTableColumn(identifier: ColumnID.folder.identifier)
        folder.title = ColumnID.folder.title
        folder.width = 160
        folder.minWidth = 40
        folder.resizingMask = [.autoresizingMask, .userResizingMask]
        folder.isHidden = true
        table.addTableColumn(folder)
        table.moveColumn(table.numberOfColumns - 1, toColumn: 1)
        // 030: the Rights column at the end, only on remote tabs, not sortable.
        let rights = NSTableColumn(identifier: ColumnID.rights.identifier)
        rights.title = ColumnID.rights.title
        rights.width = 90
        rights.minWidth = 40
        rights.resizingMask = [.autoresizingMask, .userResizingMask]
        rights.isHidden = true
        table.addTableColumn(rights)
        // 050 FR-002: the Compressed column after Size, only inside archives that record it.
        let packed = NSTableColumn(identifier: ColumnID.packed.identifier)
        packed.title = ColumnID.packed.title
        packed.width = 90
        packed.minWidth = 40
        packed.resizingMask = [.autoresizingMask, .userResizingMask]
        packed.headerCell.alignment = .right
        packed.headerCell.setAccessibilityLabel(ArchiveText.compressedColumn)
        packed.isHidden = true
        table.addTableColumn(packed)
        syncingSort = true
        table.autosaveName = model.side == .left ? "LeftPaneColumns" : "RightPaneColumns"
        table.autosaveTableColumns = true
        syncingSort = false
        applyExtColumnVisibility()
        applyFoundMode()
        table.headerView?.menu = sortHeaderMenu()

        table.onOpen = { [weak self] in
            guard let self else { return }
            // 030: Return on a server tab that isn't connected connects again (a user command).
            if self.model.showsRemote, self.model.listing == nil || self.model.isStale {
                self.remoteHost?.reconnect(self)
                return
            }
            self.model.openCursorRow()
        }
        table.onParent = { [weak self] in self?.model.goToParent() }
        table.onDelete = { [weak self] permanently in self?.startDelete(permanently ? .permanent : .trash) }
        table.onBusyKey = { [weak self] in self?.noteBusyIfRunning() ?? false }
        table.onMoveCursor = { [weak self] index in self?.model.moveCursor(to: index) }
        table.onSwitchPane = { [weak self] backwards in self?.onSwitchPane?(backwards) }
        table.onFocusChange = { [weak self] focused in
            if !focused { self?.closeQuickSearch() }
            self?.setActive(focused)
        }
        table.menuForRow = { [weak self] row in self?.contextMenu(forRow: row) }
        table.onMenuKey = { [weak self] in self?.popUpMenuAtCursor() }
        table.onEscape = { [weak self] in
            // 030 US1-8: Esc stops a server listing; the pane stays where it was. FR-068: it cancels a connect.
            guard let self else { return }
            if self.model.loadingRemotePath != nil {
                self.model.cancelLoading()
            } else {
                self.remoteHost?.cancelConnect(self)
            }
            self.remoteHost?.stopServerSize()
            self.quickLook.close()
        }
        table.onCycleTab = { [weak self] forward in self?.onCycleTab?(forward) }
        table.onGoToFolder = { [weak self] in self?.beginPathEditing() }
        table.onOpenInNewTab = { [weak self] in
            guard let self, self.model.showsRemote else { return }
            self.openInNewTabCommand(nil)
        }
        // 027: quick search.
        table.onQuickSearchKey = { [weak self] event in self?.quickSearchKey(event) ?? false }
        table.isQuickSearchOpen = { [weak self] in self?.quickSearch != nil }
        table.onQuickSearchClose = { [weak self] in self?.closeQuickSearch() }
        table.onQuickSearchPaste = { [weak self] in self?.pasteIntoQuickSearch() }
        table.onFind = { [weak self] action in self?.find(action) }
        table.canFind = { [weak self] action in self?.canFind(action) ?? false }

        // Selection (006).
        table.onToggleSelection = { [weak self] advance in self?.model.toggleSelection(advance: advance) }
        table.onMoveSelecting = { [weak self] move in self?.model.move(move, extending: true) }
        table.onSelectAll = { [weak self] in self?.model.selectAll() }
        table.onInvertSelection = { [weak self] in self?.model.invertSelection() }
        table.onSelectSameKind = { [weak self] in self?.model.selectSameKind() }
        table.onSelectFiles = { [weak self] adding in self?.openPatternDialog(adding: adding) }
        table.onPlainClick = { [weak self] row in self?.model.plainClick(row: row) }
        table.onDisclosureClick = { [weak self] row, all in self?.model.toggleTreeRow(row, all: all) ?? false }
        table.onCommandClick = { [weak self] row in self?.model.commandClick(row: row) }
        table.onShiftClick = { [weak self] row in self?.model.shiftClick(row: row) }
        table.onShiftReleased = { [weak self] in self?.model.endSelectionRange() }
        table.isRowMarked = { [weak self] row in
            guard let self, self.model.rows.indices.contains(row) else { return false }
            return self.model.selection.isSelected(self.model.rows[row])
        }
        table.markedItems = { [weak self] in
            guard let self else { return [] }
            // 035: in a tree, each marked folder once (its marked contents come with it).
            let kept = Set(self.model.selectedEntries.map(\.identity))
            return self.model.rows.enumerated().compactMap { index, row in
                guard let entry = row.entry, kept.contains(entry.identity) else { return nil }
                return (index, entry.url)
            }
        }
        // 035: the tree's keys.
        table.onTreeKey = { [weak self] event in self?.treeKey(event) ?? false }

        // Drag and drop (005, 007): Copy or Move inside this app (the drop rule decides), Copy only
        // to other apps, so no other app (or the Trash) can move or remove the original (007
        // Clarifications); the list takes file URLs and draws the standard row / whole-list
        // highlight (005 research R6).
        table.setDraggingSourceOperationMask([.copy, .move], forLocal: true)
        table.setDraggingSourceOperationMask(.copy, forLocal: false)
        table.registerForDraggedTypes(DragSupport.droppedTypes)
        table.pasteboardWriter = { [weak self] url in
            guard let self, RemoteURL.isRemote(url) || ArchiveURL.isArchive(url) else { return nil }
            return self.model.rows.lazy.compactMap(\.entry).first { $0.url == url }.flatMap { self.dragWriter(for: $0) }
        }
        table.draggingDestinationFeedbackStyle = .regular
        table.onFileDragLeft = { [weak self] in self?.fileDragLeft?() }
    }

    /// 039: the ribbon's callbacks: the hidden list's handlers and the model's clicks.
    private func configureRibbon() {
        ribbon.model = model
        ribbon.table = table
        ribbon.onFocusChange = { [weak self] focused in
            if !focused { self?.closeQuickSearch() }
            self?.setActive(focused)
        }
        ribbon.onFullScreen = { [weak self] in self?.toggleRibbonFullScreen() }
        ribbon.onClickTile = { [weak self] index, flags in
            guard let self else { return }
            self.closeQuickSearch()
            if flags.contains(.shift) {
                self.model.shiftClick(row: index)
            } else if flags.contains(.command) {
                self.model.commandClick(row: index)
            } else {
                self.model.plainClick(row: index)
            }
        }
        ribbon.onOpenTile = { [weak self] index in
            guard let self else { return }
            self.model.moveCursor(to: index)
            self.table.onOpen?()
        }
        ribbon.onMenu = { [weak self] index in
            self?.closeQuickSearch()
            return self?.contextMenu(forRow: index)
        }
    }

    /// 039: the shown tab's Ribbon Mode decides whether the ribbon stands in for the list (local folders only). Leaving
    /// it closes its full screen; the keyboard moves with the view that shows.
    private func applyRibbonMode() {
        guard isViewLoaded else { return }
        let shown = RibbonRules.isShown(tabs.active) && !model.showsRemote && !model.showsConnections && !model.showsFound
        guard shown != showsRibbon else { return }
        let focused = view.window.map { ownsList($0.firstResponder) } ?? false
        showsRibbon = shown
        ribbon.isHidden = !shown
        scrollView.isHidden = shown || model.showsConnections
        if shown {
            ribbon.needsLayout = true
            ribbon.layoutSubtreeIfNeeded()
            ribbon.reload()
            ribbon.setActive(isActive)
        } else {
            ribbonFullScreen?.close()
            ribbon.releasePictures()
        }
        if focused { activate() }
    }

    /// View › Ribbon Mode for this pane's shown tab, and its button (no sheet, as the tree button).
    func toggleRibbonHere() {
        guard view.window?.attachedSheet == nil else { return }
        tabs.toggleRibbon(tabs.active.id)
    }

    /// ⌥⌘F, ⤢ or a double-click on the preview: opens (or closes) the full screen (FR-030).
    func toggleRibbonFullScreen() {
        if let ribbonFullScreen {
            ribbonFullScreen.close()
            return
        }
        guard canOpenRibbonFullScreen else { return }
        ribbonFullScreen = RibbonFullScreenController(model: model, over: view.window, sourceTable: table) { [weak self] in
            guard let self else { return }
            self.ribbonFullScreen = nil
            // FR-035: back in the pane, the keyboard in its ribbon.
            self.view.window?.makeKeyAndOrderFront(nil)
            self.activate()
        }
    }

    /// The full screen can open: the ribbon shows something and no sheet is up.
    var canOpenRibbonFullScreen: Bool {
        showsRibbon && !model.rows.isEmpty && view.window?.attachedSheet == nil
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        model.onChange = { [weak self] change in self?.render(change) }
        model.onNavigatingChange = { [weak self] in self?.navigatingChanged() }
        model.onOpenFile = { [weak self] url in
            guard let self else { return }
            // 030: a server file opens in the viewer through a private copy (US1-7), never in another app.
            if RemoteURL.isRemote(url) {
                self.remoteHost?.viewRemoteFile(url, from: self)
                return
            }
            // 050 FR-009: a file inside an archive: an inner archive opens in the pane, another file in its app.
            if ArchiveURL.isArchive(url) {
                self.archives?.openFile(url, from: self)
                return
            }
            ItemActions.open(url, report: self.report)
        }
        connectionsList.onAction = { [weak self] action in
            guard let self else { return }
            self.remoteHost?.connectionsAction(action, in: self)
        }
        connectionsList.onClearLastUsed = { [weak self] in self?.remoteHost?.clearLastUsed() }
        connectionsList.onCursorChange = { [weak self] in self?.onStateChange?() }
        connectionsList.onQuickSearchKey = { [weak self] event in self?.quickSearchKey(event) ?? false }
        connectionsList.onSwitchPane = { [weak self] backwards in self?.onSwitchPane?(backwards) }
        connectionsList.onCycleTab = { [weak self] forward in self?.onCycleTab?(forward) }
        connectionsList.onFocusChange = { [weak self] focused in
            self?.setActive(focused)
            if !focused { self?.closeQuickSearch() }
        }
        configureNetworkList()
        placeholder.onCancel = { [weak self] in
            guard let self else { return }
            self.remoteHost?.cancelConnect(self)
        }
        placeholder.onEdit = { [weak self] in
            guard let self, let id = self.model.remote?.connection else { return }
            self.remoteHost?.editConnection(id, in: self)
        }
        placeholder.onConnect = { [weak self] in
            guard let self else { return }
            self.remoteHost?.reconnect(self)
        }
        quickLook.currentItem = { [weak self] in self?.quickLookItem }
        tabBar.onLocation = { [weak self] in self?.showLocationMenu() }
        tabBar.gitLocation = { [weak self] folder in self?.gitBranches.location(for: folder) }
        tabBar.connectionInfo = { [weak self] id in self?.remoteHost?.connection(id) }
        gitBranches.onChange = { [weak self] in
            guard let self else { return }
            self.tabBar.update(self.tabs.list, paneActive: self.isActive)
        }
        tabs.onChange = { [weak self] in
            self?.renderTabs()
            self?.onTabsChange?()
        }
        syncSortIndicator()
        render(.rows)
        renderTabs()
    }

    /// 033: the shown tab's Show Thumbnails decides the rows' height and the Name cells (FR-002). Leaving thumbnail
    /// rows cancels the requests of the rows on screen. Returns whether the mode changed (the caller reloads).
    @discardableResult
    private func applyThumbnailMode(reload: Bool) -> Bool {
        guard isViewLoaded else { return false }
        let shown = ThumbnailRules.isShown(tabs.active) && !model.showsRemote && !model.showsConnections
        guard shown != showsThumbnails else { return false }
        if !shown { cancelVisibleThumbnails() }
        showsThumbnails = shown
        table.rowHeight = CGFloat(ThumbnailRules.rowHeight(shown))
        if reload {
            reloadTable { table.reloadData() }
            if model.rows.indices.contains(model.cursor) { table.scrollRowToVisible(model.cursor) }
        }
        return true
    }

    private func cancelVisibleThumbnails() {
        guard let column = table.tableColumns.firstIndex(where: { $0.identifier == ColumnID.name.identifier }) else { return }
        table.enumerateAvailableRowViews { rowView, _ in
            EntryCells.cancelThumbnail(in: rowView.view(atColumn: column) as? NSView)
        }
    }

    /// Redraws the tab bar (004).
    func renderTabs() {
        applyThumbnailMode(reload: true)
        applyRibbonMode()
        // 028: check tab folders not seen yet (a new tab, a new folder, the restored session).
        // 030: never a server folder or the Connections list (their `folder` is no local folder).
        let folders = tabs.list.tabs.filter(TabBarView.hasGit).map(\.folder)
        gitBranches.retain(folders)
        gitBranches.check(folders, force: false)
        tabBar.update(tabs.list, paneActive: isActive)
        renderCommands()
        renderLocation()
    }

    /// 028: reads every tab's HEAD again (the window became key, a terminal command ended).
    func refreshGitBranches() {
        gitBranches.check(tabs.list.tabs.filter(TabBarView.hasGit).map(\.folder), force: true)
    }


    // MARK: - Rendering

    private func render(_ change: PaneChange) {
        switch change {
        case .rows:
            // 047: another tab or folder (a navigation, a tab switch) closes the Network list; a re-read keeps it.
            // A tab still loading its first folder when the list opened adopts it.
            if showsNetwork, networkFolder == nil { networkFolder = model.folder }
            if showsNetwork, tabs.list.activeID != networkTab || model.folder != networkFolder || model.showsConnections {
                hideNetwork(refocus: false)
            }
            // 027: the box searches one folder; a re-read of it keeps the box.
            if quickSearch != nil, model.folder != quickSearchFolder { closeQuickSearch() }
            // 028: a landing (new folder, tab shown again) or a watcher re-read: the shown folder's HEAD again.
            if let folder = model.folder { gitBranches.check([folder], force: true) }
            applyFoundMode()
            applyRemoteMode()
            applyThumbnailMode(reload: false)
            let ribbonWasShown = showsRibbon
            applyRibbonMode()
            if showsRibbon, ribbonWasShown { ribbon.reload() }
            renderHeader()
            table.setAccessibilityLabel(model.found.map { FindText.tabLabel(FileMask(parsing: $0.query.masks).displayText) }
                ?? AccessibilityText.pane(model.side, folder: model.folder))
            reloadTable { table.reloadData() }
            syncSortIndicator()
            renderNotice()
            renderStatus()
            syncSelection()
            quickLook.cursorMoved()
        case .cursor:
            syncSelection()
            renderStatusItem()
            quickLook.cursorMoved()
            if showsRibbon { ribbon.cursorChanged() }
        case .notice:
            renderNotice()
            applyRemoteMode()
            renderStatusItem()
        case .selection(let announce):
            renderSelection(announce: announce)
            if showsRibbon { ribbon.marksChanged() }
        }
        ribbonFullScreen?.render(change)
        // 037: Get Info follows the cursor and the marks.
        renderCommands()
        onModelChange?(change)
        onStateChange?()
    }

    /// Redraws the marked look of the visible rows and the status line (006).
    private func renderSelection(announce: String?) {
        let visible = table.rows(in: table.visibleRect)
        if visible.length > 0 {
            for row in visible.location..<(visible.location + visible.length) where model.rows.indices.contains(row) {
                let marked = model.selection.isSelected(model.rows[row])
                if let rowView = table.rowView(atRow: row, makeIfNecessary: false) as? EntryRowView {
                    rowView.marked = marked
                    rowView.setAccessibilityLabel(rowLabel(row, marked: marked))
                }
            }
            reloadTable {
                table.reloadData(forRowIndexes: IndexSet(integersIn: visible.location..<(visible.location + visible.length)),
                             columnIndexes: IndexSet(integersIn: 0..<table.numberOfColumns))
            }
        }
        renderStatus()
        if let announce {
            NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [
                .announcement: announce,
                .priority: NSAccessibilityPriorityLevel.medium.rawValue,
            ])
        }
    }

    /// 023: both parts of the status bar.
    private func renderStatus() {
        renderStatusItem()
        renderStatusTotals()
    }

    /// 023: the left part, the item under the cursor (from the entry already read; no disk access).
    private func renderStatusItem() {
        let row = model.cursorRow
        let icon: NSImage? = switch row {
        case .parent: IconProvider.shared.parentIcon()
        case .entry(let entry): IconProvider.shared.icon(for: entry)
        case nil: nil
        }
        // 029: on a Found tab the item's folder comes first among its details (FR-030).
        let folder = model.showsFound ? row?.entry.map { String($0.identity.dropLast($0.name.count)) } : nil
        statusBar.setItem(StatusLine.item(for: row, folder: folder), icon: icon)
        // 030 FR-028: a server tab's connection item first ("Connected", "Disconnected · Reconnect").
        statusBar.setConnection(StatusLine.connection(model.remoteState, isRemote: model.showsRemote, isStale: model.isStale))
    }

    // MARK: - Found tab (029)

    /// The Folder column and the info line follow whether a Found list is shown. AppKit's column autosave
    /// restores a hidden flag at launch, so this runs after it too.
    private func applyFoundMode() {
        let found = model.found
        if let column = table.tableColumn(withIdentifier: ColumnID.folder.identifier), column.isHidden != (found == nil) {
            column.isHidden = found == nil
        }
        foundBar.isHidden = found == nil
        foundBarHeight?.constant = found == nil ? 0 : FoundInfoBar.height
        if let found {
            foundBar.show(found)
            foundBar.setSearchEnabled(canSearchAgain?() ?? true)
        }
    }

    // MARK: - Remote and Connections tabs (030)

    /// The Rights column, the stale dimming, the not-connected placeholder and the Connections list follow
    /// what the model shows.
    /// 050: Settings › Archives changed (the Compressed column).
    func refreshColumns() { applyRemoteMode() }

    private func applyRemoteMode() {
        guard isViewLoaded else { return }
        let remote = model.showsRemote
        if let column = table.tableColumn(withIdentifier: ColumnID.rights.identifier), column.isHidden == remote {
            column.isHidden = !remote
        }
        // 050 FR-002: Compressed inside archives that record it (Settings › Archives can turn it off).
        let packed = model.archiveListing?.totalPacked != nil
            && ArchiveSettingsStore.load(from: UserDefaults.standard).showCompressed
        if let column = table.tableColumn(withIdentifier: ColumnID.packed.identifier), column.isHidden == packed {
            column.isHidden = !packed
        }
        // FR-032: a lost connection keeps the rows, dimmed and read-only.
        scrollView.alphaValue = model.isStale ? 0.5 : 1
        let showPlaceholder = remote && model.listing == nil
        placeholder.isHidden = !showPlaceholder || showsNetwork
        if showPlaceholder, let ref = model.remote {
            let connection = remoteHost?.connection(ref.connection)
            let place = connection.map { RemoteText.headerText($0, path: ref.path) } ?? ref.path
            switch model.remoteState {
            case .connecting?:
                // FR-068: the host, who signs in with what, Cancel (and Esc).
                placeholder.show(.connecting(title: RemoteText.connectingHost(connection?.host ?? ""),
                                             detail: connection.map {
                                                 RemoteText.signingIn($0, resolvedUser: remoteHost?.resolvedUser(ref.connection))
                                             } ?? ""))
            case .failed(let error)? where error != .cancelled:
                // FR-073: the reason, Edit Connection… and Try Again.
                let text = connection.map { RemoteText.message(error, RemoteErrorContext($0, path: ref.path)) } ?? ""
                placeholder.show(.failed(message: text, place: place))
            default:
                placeholder.show(.notConnected(place: place))
            }
        }
        // FR-076: the lost bar while the rows are stale.
        let showLost = remote && model.isStale && model.listing != nil
        if lostBar.isHidden == showLost { lostBar.isHidden = !showLost }
        if showLost { lostBar.needsDisplay = true }
        let connections = model.showsConnections
        let focused = view.window.map { ownsList($0.firstResponder) } ?? false
        if connectionsList.isHidden == connections {
            connectionsList.isHidden = !connections
            scrollView.isHidden = connections || showsRibbon
            if focused { activate() }
        }
        if connections, let list = remoteHost?.connectionList { connectionsList.show(list) }
    }

    /// The saved connections changed (the Connections list, the header names).
    func connectionsChanged() {
        guard isViewLoaded else { return }
        applyRemoteMode()
        renderHeader()
        renderTabs()
        renderStatusTotals()
    }

    /// The folder this pane stands for: its folder, or a Found tab's search root.
    var shownFolder: URL? { model.folder ?? model.found?.roots.searchRoot }

    private func searchAgain() {
        guard let found = model.found, canSearchAgain?() ?? true else { return }
        onSearchAgain?(found)
    }

    /// 023: the right part: totals, or the marked items. Also called when a size calculation finishes.
    func renderStatusTotals() {
        guard isViewLoaded else { return }
        if showsNetwork {
            statusBar.setTotals(StatusTotals(text: networkList.statusLine, isSelection: false))
            return
        }
        if model.showsConnections, let list = remoteHost?.connectionList {
            statusBar.setTotals(StatusTotals(text: RemoteText.statusCount(connections: list.connections.count,
                                                                          groups: list.groups.count), isSelection: false))
            return
        }
        let known = knownFolderBytes
        // 035 FR-012: "N marked in M folders · size" in a tree.
        if model.showsTree {
            return statusBar.setTotals(TreeRules.totals(rows: model.rows, selection: model.selection) { known?($0) })
        }
        // 050 FR-002 / FR-003: inside an archive, the selection, then the badge and the whole archive's totals.
        if let listing = model.archiveListing, let facts = ArchiveKeyFacts(pane: model) {
            let totals = StatusLine.totals(rows: model.rows, selection: model.selection) { known?($0) }
            let badge = ArchiveCapabilities.badge(format: facts.format, state: facts.state)
            let whole = ArchiveFolder.summary(listing)
            let text = totals.isSelection ? totals.text + " · " + badge : badge + " · " + whole
            return statusBar.setTotals(StatusTotals(text: text, isSelection: totals.isSelection))
        }
        statusBar.setTotals(StatusLine.totals(rows: model.rows, selection: model.selection) { known?($0) })
    }

    /// 049 FR-029: a folder read that takes longer than `slowReadDelay` shows "Reading “X”…" with Stop (a one-shot wait).
    private func navigatingChanged() {
        slowReadWait?.cancel()
        slowReadWait = nil
        if let readActivity { activities?.finish(readActivity, .done(nil)) }
        readActivity = nil
        guard let target = model.navigating, activities != nil else { return }
        slowReadWait = Task { [weak self, delay = slowReadDelay] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self, self.model.navigating == target else { return }
            self.slowReadWait = nil
            self.readActivity = self.activities?.start(.read, text: ActivityText.reading(PathRules.displayName(of: target), items: 0),
                                                       sides: [self.model.side],
                                                       stop: { [weak self] in self?.model.cancelNavigation() })
        }
    }

    /// 049: the window's work changed.
    func renderActivity() {
        guard isViewLoaded else { return }
        renderNotice(announce: false)
    }

    private func renderNotice(announce: Bool = true) {
        // 030: a server listing in progress says so (shown at its start, cleared at its end; no timer).
        let loading = model.loadingRemotePath.map(RemoteText.loading)
        let text = model.notice ?? loading ?? (model.isEmptyFolder ? PanelText.emptyFolder : nil)
        noticeLabel.stringValue = text ?? ""
        // 049 FR-006: a notice shows over running work while it lasts; otherwise the work's line shows.
        let working = model.notice == nil && activities?.line(on: model.side) != nil
        noticeLabel.isHidden = text == nil || working
        activityLine.show(model.notice == nil ? activities?.line(on: model.side) : nil)
        noticeLabel.textColor = model.notice != nil ? .systemOrange : .tertiaryLabelColor
        if announce, let notice = model.notice {
            NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [
                .announcement: notice,
                .priority: NSAccessibilityPriorityLevel.high.rawValue,
            ])
        }
    }

    /// A reload makes the table re-check its selection, which can post a change to row 0; the
    /// model's cursor is the truth, so that change is ignored and `syncSelection` puts it back
    /// (009: the cursor survives a re-read, e.g. after the viewer closes).
    private func reloadTable(_ reload: () -> Void) {
        let wasSyncing = syncingSelection
        syncingSelection = true
        reload()
        syncingSelection = wasSyncing
        if model.rows.indices.contains(model.cursor), table.selectedRow != model.cursor { syncSelection() }
    }

    private func syncSelection() {
        guard model.rows.indices.contains(model.cursor) else { return }
        syncingSelection = true
        table.selectRowIndexes(IndexSet(integer: model.cursor), byExtendingSelection: false)
        syncingSelection = false
        table.scrollRowToVisible(model.cursor)
    }

    private func syncSortIndicator() {
        syncingSort = true
        table.sortDescriptors = [NSSortDescriptor(key: ColumnID(model.sort.column).rawValue, ascending: model.sort.ascending)]
        table.highlightedTableColumn = table.tableColumn(withIdentifier: ColumnID(model.sort.column).identifier)
        syncingSort = false
        showExtSortOnNameHeader()
    }

    // MARK: - Ext column while extensions are in names (025 follow-up)

    /// With full names shown the Ext column is redundant, so it is hidden; sorting by extension stays
    /// available from View › Sort by Ext (⌘2) and the column header's right-click menu.
    private func applyExtColumnVisibility() {
        guard let ext = table.tableColumn(withIdentifier: ColumnID.ext.identifier) else { return }
        let hidden = showsExtensions
        if ext.isHidden != hidden { ext.isHidden = hidden }
        syncSortIndicator()
    }

    /// Sorting by a hidden Ext column: the Name header carries the arrow and says so in its title.
    private func showExtSortOnNameHeader() {
        guard let name = table.tableColumn(withIdentifier: ColumnID.name.identifier) else { return }
        let byHiddenExt = showsExtensions && model.sort.column == .ext
        name.title = byHiddenExt ? L10n.tr("pane.nameByExt", ColumnID.name.title) : ColumnID.name.title
        if byHiddenExt {
            let arrow = NSImage(named: model.sort.ascending ? "NSAscendingSortIndicator" : "NSDescendingSortIndicator")
            table.setIndicatorImage(arrow, in: name)
            table.highlightedTableColumn = name
        } else if model.sort.column != .name {
            table.setIndicatorImage(nil, in: name)
        }
        table.headerView?.needsDisplay = true
    }

    /// Right-click on the column headers: every sort, including Ext when its column is hidden.
    private func sortHeaderMenu() -> NSMenu {
        let menu = NSMenu(title: L10n.tr("pane.sort"))
        menu.autoenablesItems = false
        let items: [(String, Selector, SortColumn)] = [
            (L10n.tr("menu.sortByName"), #selector(sortByName(_:)), .name), (L10n.tr("menu.sortByExt"), #selector(sortByExt(_:)), .ext),
            (L10n.tr("menu.sortBySize"), #selector(sortBySize(_:)), .size), (L10n.tr("menu.sortByModified"), #selector(sortByModified(_:)), .modified),
        ]
        for (title, action, column) in items {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.representedObject = column
            menu.addItem(item)
        }
        menu.delegate = headerMenuDelegate
        return menu
    }

    private lazy var headerMenuDelegate = HeaderSortMenuDelegate { [weak self] in self?.model.sort.column }

    // MARK: - Quick search (027)

    /// Each row's file name for the search; nil for `..`. 030: the Connections list's names there.
    private var searchNames: [String?] {
        if showsNetwork { return networkList.searchNames }
        return model.showsConnections ? connectionsList.searchNames : model.rows.map { $0.entry?.name }
    }

    private var searchCursor: Int {
        showsNetwork ? networkList.cursorIndex : model.showsConnections ? connectionsList.cursorIndex : model.cursor
    }

    private func moveSearchCursor(to row: Int) {
        if showsNetwork { return networkList.moveCursor(to: row) }
        if model.showsConnections { connectionsList.moveCursor(to: row) } else { model.moveCursor(to: row) }
    }

    /// A key from the list: opens the box (⌥ + key), or acts on the open box. `true`: the key was taken.
    private func quickSearchKey(_ event: NSEvent) -> Bool {
        guard let window = view.window, window.attachedSheet == nil else { return false }
        let key = KeyPress(event)
        guard quickSearch != nil else {
            guard let text = QuickSearchKeys.opening(key) else { return false }
            openQuickSearch()
            typeIntoQuickSearch(text)
            return true
        }
        switch QuickSearchKeys.action(key) {
        case .type(let text):
            typeIntoQuickSearch(text)
        case .deleteBackward:
            quickSearch?.deleteBackward()
            renderQuickSearch()
        case .clear:
            quickSearch?.clear()
            renderQuickSearch()
        case .next:
            stepQuickSearch(forward: true)
        case .previous:
            stepQuickSearch(forward: false)
        case .close:
            closeQuickSearch()
        case .closeAndPass:
            closeQuickSearch()
            return false
        case .pass:
            return false
        case .ignore:
            break
        }
        return true
    }

    func openQuickSearch() {
        guard quickSearch == nil else { return }
        quickSearch = QuickSearch()
        quickSearchFolder = model.folder
        quickSearchBar.isHidden = false
        renderQuickSearch()
        announce(QuickSearchText.accessibilityLabel)
    }

    func closeQuickSearch() {
        guard quickSearch != nil else { return }
        quickSearch = nil
        quickSearchFolder = nil
        quickSearchBar.isHidden = true
    }

    func typeIntoQuickSearch(_ text: String) {
        guard var search = quickSearch else { return }
        let row = search.type(text, names: searchNames, cursor: searchCursor)
        quickSearch = search
        if let row { moveSearchCursor(to: row) }
        renderQuickSearch()
        if let rejected = search.rejected { announce(QuickSearchText.noMatch(search.pattern + rejected)) }
    }

    private func stepQuickSearch(forward: Bool) {
        guard var search = quickSearch else { return }
        let row = search.step(forward: forward, names: searchNames, cursor: searchCursor)
        quickSearch = search
        if let row { moveSearchCursor(to: row) }
        renderQuickSearch()
    }

    private func renderQuickSearch() {
        guard let quickSearch else { return }
        quickSearchBar.show(quickSearch)
    }

    /// ⌘V while open: the clipboard's first line, control characters as spaces.
    private func pasteIntoQuickSearch() {
        guard let text = Clipboard.board.string(forType: .string) else { return }
        typeIntoQuickSearch(CommandLineKeys.pasteText(text))
    }

    private func find(_ action: NSTextFinder.Action) {
        switch action {
        case .showFindInterface:
            // 029 FR-F1: ⌘F is Find File here (027 FR-002 replaced); quick search opens with ⌥ + a letter.
            closeQuickSearch()
            onFindFile?()
        case .nextMatch:
            stepQuickSearch(forward: true)
        case .previousMatch:
            stepQuickSearch(forward: false)
        default:
            break
        }
    }

    private func canFind(_ action: NSTextFinder.Action) -> Bool {
        guard let window = view.window, window.attachedSheet == nil, ownsList(window.firstResponder) else { return false }
        switch action {
        case .showFindInterface: return true
        case .nextMatch, .previousMatch: return quickSearch?.pattern.isEmpty == false
        default: return false
        }
    }

    // MARK: - Active pane

    func activate() {
        if showsNetwork {
            view.window?.makeFirstResponder(networkList.table)
            return
        }
        view.window?.makeFirstResponder(model.showsConnections ? connectionsList.table : showsRibbon ? ribbon : table)
    }

    /// 030: whether `responder` is this pane's list (the file list or the Connections list).
    func ownsList(_ responder: NSResponder?) -> Bool {
        responder === table || responder === connectionsList.table || responder === ribbon || responder === networkList.table
    }

    private func setActive(_ active: Bool) {
        // 024: typing into the path field keeps the pane active.
        let active = active || pathBar.isEditing
        isActive = active
        table.showsCursor = active
        ribbon.setActive(active)
        if active { onBecameActive?() }
        renderHeader()
        view.setAccessibilityLabel(L10n.tr(model.side == .left ? (active ? "ax.leftPaneActive" : "ax.leftPane") : (active ? "ax.rightPaneActive" : "ax.rightPane")))
        renderTabs()
        onStateChange?()
    }

    /// What the function key bar and the File menu's validation read (008 FR-011).
    /// 050: the window's archive work, and the other pane's open archive (F5 / F6 add / move in).
    weak var archives: ArchiveCoordinator?
    var otherArchive: (() -> ArchiveKeyFacts?)?

    var functionKeyContext: FunctionKeyContext {
        // 047: no file command acts while the Network list covers the tab.
        if showsNetwork { return .none }
        var context = FunctionKeyContext(pane: model, canStartTransfer: canStartCopy?() ?? false)
        if context.archive == nil { context.otherArchive = otherArchive?() }
        // 035 FR-014: towards a tree with no single folder, F5 / F6 are off.
        context.otherTreeNeedsFolder = !model.showsRemote && (otherTreeNeedsFolder?() ?? false)
        // 031: ⇧F5 and same-server F5 need a shell on the server.
        if model.showsRemote, let facts = remoteHost?.serverFacts(for: self) {
            context.remoteShell = facts.shell
            context.otherSameServer = facts.otherSameServer
        }
        return context
    }

    // MARK: - NSTableViewDataSource / Delegate

    func numberOfRows(in tableView: NSTableView) -> Int {
        model.rows.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let tableColumn, let id = ColumnID(rawValue: tableColumn.identifier.rawValue),
              model.rows.indices.contains(row) else { return nil }
        let entryRow = model.rows[row]
        // 035: a tree row's Name cell draws its guide lines and its item count.
        if model.showsTree, id == .name {
            return EntryCells.treeView(row: entryRow, info: treeInfo(row), marked: model.selection.isSelected(entryRow),
                                       showingExtensions: showsExtensions, thumbnails: showsThumbnails,
                                       showHidden: model.showHidden, in: tableView)
        }
        return EntryCells.view(for: id, row: entryRow, marked: model.selection.isSelected(entryRow),
                               showingExtensions: showsExtensions, thumbnails: showsThumbnails, in: tableView)
    }

    /// 033: a row AppKit no longer shows stops waiting for its preview (FR-005).
    func tableView(_ tableView: NSTableView, didRemove rowView: NSTableRowView, forRow row: Int) {
        guard let column = tableView.tableColumns.firstIndex(where: { $0.identifier == ColumnID.name.identifier }),
              column < rowView.numberOfColumns else { return }
        EntryCells.cancelThumbnail(in: rowView.view(atColumn: column) as? NSView)
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let rowView = (tableView.makeView(withIdentifier: EntryRowView.identifier, owner: nil) as? EntryRowView)
            ?? { let v = EntryRowView(); v.identifier = EntryRowView.identifier; return v }()
        if model.rows.indices.contains(row) {
            let marked = model.selection.isSelected(model.rows[row])
            rowView.marked = marked
            rowView.setAccessibilityLabel(rowLabel(row, marked: marked))
        }
        return rowView
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !syncingSelection, table.selectedRow >= 0 else { return }
        model.moveCursor(to: table.selectedRow)
    }

    func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        guard !syncingSort else { return }
        // AppKit proposes its own toggle; the core decides the real order (research.md R7).
        let key = tableView.sortDescriptors.first?.key ?? oldDescriptors.first?.key
        guard let key, let id = ColumnID(rawValue: key) else { return syncSortIndicator() }
        model.choose(id.sortColumn)
        syncSortIndicator()
    }

    // MARK: - Drag and drop (005)

    /// A row drags its own item as a file URL; `..` never drags (FR-001–FR-003). 030 follow-up (FR-113): a server
    /// tab's item drags as a file promise with the app's own item type.
    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> (any NSPasteboardWriting)? {
        guard model.rows.indices.contains(row), let entry = model.rows[row].entry else { return nil }
        return dragWriter(for: entry)
    }

    /// What a dragged item puts on the pasteboard: a local file its URL; a server's or (050 FR-026) an archive's
    /// item a file promise; nothing for anything else.
    private func dragWriter(for entry: Entry) -> (any NSPasteboardWriting)? {
        if RemoteURL.isRemote(entry.url) { return remoteDragWriter?(entry) }
        if ArchiveURL.isArchive(entry.url) { return archiveDragWriter?(entry) }
        guard entry.url.isFileURL else { return nil }
        return DragSupport.pasteboardItem(for: entry.url)
    }

    // Nothing happens when a drag session ends, whatever the receiver reports (FR-004): no
    // `draggingSession(_:endedAt:operation:)` handler on purpose.

    /// The folder drops on the list go to: the local folder shown, or (030 follow-up) the server folder shown.
    private var dropFolder: URL? {
        if let ref = model.remote { return RemoteURL.make(ref) }
        return model.folder
    }

    /// Hover: the row under the pointer decides the target (FR-005); the window decides the
    /// verdict. Accepted folder rows are highlighted alone, anything else as the whole list.
    func tableView(_ tableView: NSTableView, validateDrop info: any NSDraggingInfo, proposedRow row: Int,
                   proposedDropOperation dropOperation: NSTableView.DropOperation) -> NSDragOperation {
        let pointRow = table.row(at: table.convert(info.draggingLocation, from: nil))
        // 030: nothing is dropped onto the Connections list (FR-025).
        if model.showsConnections { return [] }
        // 035 FR-015: a tree takes a drop only on a folder row (highlighted alone).
        let target = model.showsTree ? TreeRules.dropTarget(rows: model.rows, row: pointRow)
            : DropRules.listTarget(rows: model.rows, row: pointRow, paneFolder: dropFolder)
        guard let target,
              let operation = fileDragOver?(target, info), !operation.isEmpty else { return [] }
        if case .row(let index) = target.place {
            table.setDropRow(index, dropOperation: .on)
        } else {
            table.setDropRow(-1, dropOperation: .on)
        }
        return operation
    }

    /// Release: the row AppKit hands back is the one `validateDrop` set, resolved the same way.
    func tableView(_ tableView: NSTableView, acceptDrop info: any NSDraggingInfo, row: Int,
                   dropOperation: NSTableView.DropOperation) -> Bool {
        if model.showsConnections { return false }
        let target = model.showsTree ? TreeRules.dropTarget(rows: model.rows, row: row)
            : DropRules.listTarget(rows: model.rows, row: row, paneFolder: dropFolder)
        guard let target else { return false }
        return fileDrop?(target, info) ?? false
    }

    @objc private func doubleClicked(_ sender: Any?) {
        let row = table.clickedRow
        guard row >= 0 else { return }
        model.moveCursor(to: row)
        model.openCursorRow()
    }

    // MARK: - Context menus (002)

    /// Right-click on `row` (−1: the empty area). Activates the pane; a row also takes the
    /// cursor. `..` and the empty area get the folder menu (FR-001, FR-002, FR-008).
    private func contextMenu(forRow row: Int) -> NSMenu? {
        activate()
        if model.showsConnections { return nil }
        if model.rows.indices.contains(row) { model.moveCursor(to: row) }
        // 031: a server tab's menus (boards 7.1, 7.2); Finder, Quick Look and Get Info never apply.
        if model.showsRemote {
            lastMenu = serverContextMenu(forRow: row)
            return lastMenu
        }
        if row >= 0, model.rows.indices.contains(row), let entry = model.rows[row].entry {
            // Inside the selection: the menu acts on all of it; outside: on this row only (006 FR-016).
            let targets = model.selection.isSelected(name: entry.identity) ? model.selectedEntries : [entry]
            let favorite = MenuTargets.applies(.addToFavorites, to: entry.kind) ? favorites.contains(entry.url) : nil
            // 035 FR-016: a tree's folder row gets the tree group.
            let info = treeInfo(row)
            let tree = info.flatMap { $0.canOpen ? TreeRowMenu(isOpen: $0.isOpen, canSendHere: canSendHere?() ?? false) : nil }
            lastMenu = ContextMenuBuilder.menu(ContextMenus.rowMenu(for: entry, targets: targets, favorite: favorite,
                                                                    tree: tree),
                                               kind: .row,
                                               target: entry.url, targets: targets.map(\.url), name: entry.name,
                                               sameKind: model.sameKind, tree: tree, handler: self)
        } else {
            lastMenu = folderMenu()
        }
        return lastMenu
    }

    /// 031: the item, folder, several-items, empty-space or lost menu of a server tab. Inside the selection it acts
    /// on all of it; outside, on that row only (006 FR-016).
    private func serverContextMenu(forRow row: Int) -> NSMenu? {
        var targets: [Entry] = []
        var primary: Entry?
        var place = ServerMenuContext.Place.emptySpace
        if row >= 0, model.rows.indices.contains(row), let entry = model.rows[row].entry {
            targets = model.selection.isSelected(name: entry.identity) ? model.selectedEntries : [entry]
            primary = entry
            place = .items(targets.map(\.kind))
        }
        guard let context = remoteHost?.serverMenuContext(for: self, place: place, primary: primary) else { return nil }
        return ServerMenuBuilder.menu(ServerMenus.rows(context), targets: targets)
    }

    private func folderMenu() -> NSMenu? {
        guard let folder = model.folder else { return nil }
        // 033 FR-012: the view group at the end (Show Hidden Files, Show Thumbnails), ticked when on.
        let view = FolderMenuView(showsHidden: tabs.active.showsHidden, thumbnails: ThumbnailRules.menuState(for: tabs.active),
                                  tree: TreeRules.menuState(for: tabs.active))
        return ContextMenuBuilder.menu(ContextMenus.folderMenu(favorite: favorites.contains(folder), view: view),
                                       kind: .folder, target: folder,
                                       name: MenuTargets.folderName(of: folder), view: view, handler: self)
    }

    /// Shift-F10 / menu key: the cursor row's menu at the cursor row (FR-003).
    private func popUpMenuAtCursor() {
        let row = model.cursorRow == nil ? -1 : model.cursor
        guard let menu = contextMenu(forRow: row) else { return }
        // Just below the cursor row (the table is flipped), or the top of the visible area.
        let rect = row >= 0 ? table.rect(ofRow: row) : NSRect(origin: table.visibleRect.origin, size: .zero)
        menu.popUp(positioning: nil, at: NSPoint(x: rect.minX + 24, y: rect.maxY), in: table)
    }

    private var report: ItemActions.Report {
        { [weak self] message in self?.model.showNotice(message) }
    }

    /// The cursor entry Quick Look previews (not `..`, not a broken link).
    private var quickLookItem: URL? {
        guard let entry = model.cursorRow?.entry, MenuTargets.applies(.quickLook, to: entry.kind),
              entry.url.isFileURL else { return nil }
        return entry.url
    }

    func perform(_ item: MenuItem, primary target: URL, targets: [URL], kind: MenuKind) {
        switch item {
        case .open:
            ItemActions.open(target, report: report)
        case .openWith:
            break // a submenu
        case .copy:
            // The menu's items: the selection when the right-click was in it, else that row.
            onCopyItems?(targets)
        case .move:
            onMoveItems?(targets)
        case .rename:
            // The right-clicked item, wherever the cursor is (002 FR-R02).
            onRename?(target)
        case .moveToTrash:
            deleteItems(targets, .trash)
        case .deletePermanently:
            deleteItems(targets, .permanent)
        case .showInFinder:
            ItemActions.showInFinder(target)
        case .openTerminalHere:
            let folder = model.folder ?? target
            let row = kind == .row ? model.rows.first { $0.entry?.url == target } : nil
            ItemActions.openTerminal(in: MenuTargets.terminalFolder(cursor: row, folder: folder), report: report)
        case .share:
            break // the system's own item
        case .copyName:
            ItemActions.copy(MenuTargets.lines(targets, names: true))
        case .copyPath:
            ItemActions.copy(MenuTargets.lines(targets, names: false))
        case .copyFolderName:
            ItemActions.copy(MenuTargets.folderName(of: target))
        case .openInOtherPane, .openFolderInOtherPane:
            onOpenInOtherPane?(target)
        case .getInfo:
            ItemActions.getInfo(target, report: report)
        case .quickLook:
            quickLook.toggle()
        case .swapPanes:
            onSwapPanes?()
        case .newTabHere:
            onNewTab?()
        case .infoPanel:
            onPanel?(.info)
        case .quickViewPanel:
            onPanel?(.quickView)
        case .newFolder:
            model.showsRemote ? newFolderCommand(nil) : newLocalItem(folder: true)
        case .newFile:
            model.showsRemote ? newFileCommand(nil) : newLocalItem(folder: false)
        case .archive:
            NSApp.sendAction(#selector(ArchiveCommands.archiveCommand(_:)), to: nil, from: nil)
        case .quickArchive:
            NSApp.sendAction(#selector(ArchiveCommands.quickArchiveCommand(_:)), to: nil, from: nil)
        case .archiveEach:
            NSApp.sendAction(#selector(ArchiveCommands.archiveEachCommand(_:)), to: nil, from: nil)
        case .extractArchive:
            NSApp.sendAction(#selector(ArchiveCommands.extractCommand(_:)), to: nil, from: nil)
        case .toggleSelection:
            model.toggleSelection(advance: false)
        case .selectAll:
            model.selectAll()
        case .deselectAll:
            model.deselectAll()
        case .selectSameKind:
            model.selectSameKind()
        case .invertSelection:
            model.invertSelection()
        case .selectFiles:
            openPatternDialog(adding: true)
        case .deselectFiles:
            openPatternDialog(adding: false)
        case .addToFavorites:
            addFavorite(target)
        case .removeFromFavorites:
            removeFavorite(target)
        case .showHiddenFiles:
            toggleHiddenHere()
        case .showThumbnails:
            tabs.toggleThumbnails(tabs.active.id)
        case .showTree:
            tabs.toggleTree(tabs.active.id)
        case .treeExpand:
            model.openFolder(target)
        case .treeCollapse:
            model.closeFolder(FolderTree.key(target))
        case .treeExpandAll:
            if let row = model.rows.firstIndex(where: { $0.entry?.url == target }) { model.moveCursor(to: row) }
            model.expandAllInside()
        case .treeMakeRoot:
            model.open(folder: target)
        case .treeCopyHere:
            onSendHere?(target, .copy)
        case .treeMoveHere:
            onSendHere?(target, .move)
        }
    }

    func open(_ targets: [URL], with app: URL) {
        ItemActions.open(targets, with: app, report: report)
    }

    func chooseApp(for targets: [URL]) {
        ItemActions.chooseAppAndOpen(targets, window: view.window, report: report)
    }

    // MARK: - Favorites (017)

    /// How a favourite opens.
    enum FavoriteOpening {
        /// In this pane, under 004's pinned-tab rule.
        case here
        case newTab
        case otherPane
    }

    private func configurePathBar() {
        pathBar.onActivate = { [weak self] in self?.activate() }
        pathBar.folderMenu = { [weak self] in
            guard let self else { return nil }
            self.lastMenu = self.folderMenu()
            return self.lastMenu
        }
        // 024: type a path into the field: Return goes, Tab completes, Esc cancels.
        pathBar.onEditRequest = { [weak self] in self?.beginPathEditing() }
        pathBar.onSubmit = { [weak self] text in self?.goToTypedPath(text) ?? true }
        pathBar.onComplete = { [weak self] text in self?.completePath(text) ?? .noMatch }
        pathBar.onEditingEnd = { [weak self] refocus in self?.pathEditingEnded(refocus: refocus) }
        // 018: the path row's ☆ / ★ adds or removes this folder.
        pathBar.onToggleFavorite = { [weak self] in
            guard let self, let folder = self.model.folder else { return }
            self.toggleFavorite(folder)
        }
        // 037 FR-004: the pane commands act on this pane's shown tab and leave the keyboard where it is.
        pathBar.onToggleThumbnails = { [weak self] in self?.toggleThumbnailsHere() }
        pathBar.onToggleTree = { [weak self] in self?.toggleTreeHere() }
        pathBar.onToggleRibbon = { [weak self] in self?.toggleRibbonHere() }
        pathBar.onGetInfo = { [weak self] in self?.getInfoHere() }
    }

    // MARK: - Pane commands (037)

    /// Show Hidden Files for this pane's shown tab: its menus and (for the active pane) ⇧⌘.
    func toggleHiddenHere() {
        tabs.toggleHidden(tabs.active.id)
    }

    /// FR-H03: the thumbnails button: Show Thumbnails for this pane's shown tab (no sheet, as the tree button).
    func toggleThumbnailsHere() {
        guard view.window?.attachedSheet == nil else { return }
        tabs.toggleThumbnails(tabs.active.id)
    }

    /// The tree button: Show as Tree for this pane's shown tab, with the window command's guards (no sheet; the
    /// viewer / editor covers the panes, so the button can't be reached then).
    func toggleTreeHere() {
        guard view.window?.attachedSheet == nil else { return }
        tabs.toggleTree(tabs.active.id)
    }

    /// The ⓘ button: ⌘I in this pane (Permissions and Info on a server tab), only when it is enabled.
    func getInfoHere() {
        guard commandsState.infoEnabled else { return }
        getInfoCommand(nil)
    }

    /// The address row's buttons for the shown tab now (FR-003, FR-005).
    var commandsState: PaneCommandsState {
        // ⌘I's rule (FR-005): `..` too, as the menu item (it shows the folder's info). Not `commandEntries`, which
        // walks every row: this runs on each cursor move.
        // On a server `..` has no Permissions and Info.
        let hasTargets = !model.selection.isEmpty
            || (model.showsRemote ? model.cursorRow?.entry != nil : model.cursorRow != nil)
        let info = hasTargets && (model.showsRemote ? canChangeOnServer : shownFolder != nil)
        if showsNetwork { return PaneCommandsState.make(for: tabs.active, infoEnabled: networkList.infoAvailable) }
        return PaneCommandsState.make(for: tabs.active, infoEnabled: info && !model.showsConnections)
    }

    /// Redraws the three buttons (cheap when nothing changed).
    func renderCommands() {
        guard isViewLoaded else { return }
        pathBar.update(commands: commandsState)
    }

    /// Redraws the path row (folder, ☆ / ★) and tells the window, whose favourites bar highlights the
    /// focused pane's folder (018).
    func renderHeader() {
        guard isViewLoaded else { return }
        // 024: the folder changed under the editing (a tab closed, a drop): cancel it.
        if pathBar.isEditing, shownFolder.map(PathText.fullPath) != editingFolder.map(PathText.fullPath) {
            pathBar.endEditing(refocus: pathBar.editorHasKeyboard)
        }
        if let ref = model.remote {
            // 030 FR-028: the SFTP badge and `user@host:/path`; no favourite star (local folders only).
            let connection = remoteHost?.connection(ref.connection)
            pathBar.updateRemote(text: remoteHost?.headerText(ref) ?? ref.path,
                                 tooltip: connection.map { RemoteText.headerTooltip($0, path: ref.path) } ?? ref.path,
                                 active: isActive)
        } else if model.showsConnections {
            pathBar.updateRemote(text: RemoteText.connectionsTab, tooltip: RemoteText.connectionsTabLabel, active: isActive,
                                 badge: false)
        } else {
            pathBar.update(folder: shownFolder, home: home, active: isActive,
                           isFavorite: shownFolder.map(favorites.contains))
        }
        renderCommands()
        renderLocation()
        onHeaderChange?()
    }

    // MARK: - Typed path (024)

    /// Turns the path field into a text field holding this folder's display form, all selected.
    func beginPathEditing() {
        guard isViewLoaded, let folder = shownFolder, view.window != nil else { return }
        if !pathBar.isEditing { activate() }
        let display = DisplayPaths.current(including: [folder], home: home)
        editingDisplay = display
        editingFolder = folder
        pathBar.beginEditing(text: display.display(PathText.fullPath(folder)))
        isActive = true
        renderHeader()
    }

    /// Return in the path field: go there (a file: its folder, cursor on it). False when nothing is there.
    private func goToTypedPath(_ text: String) -> Bool {
        let display = editingDisplay ?? DisplayPaths.current(including: [], home: home)
        switch TypedPath.locate(text, base: model.folder, home: home, display: display) {
        case .empty:
            pathBar.endEditing(refocus: true)
        case .notFound:
            return false
        case .folder(let url):
            pathBar.endEditing(refocus: true)
            if model.folder.map(PathText.fullPath) != PathText.fullPath(url) { model.open(folder: url) }
        case .file(let folder, let name):
            pathBar.endEditing(refocus: true)
            if model.folder.map(PathText.fullPath) == PathText.fullPath(folder),
               let row = model.rows.firstIndex(where: { $0.entry?.name == name }) {
                model.moveCursor(to: row)
            } else {
                model.open(folder: folder, placingCursorOn: name)
            }
        }
        return true
    }

    /// Tab in the path field: the shown folder's listing when completing in it, else one read of the
    /// named folder (FR-010).
    private func completePath(_ text: String) -> PathCompletion.Step {
        let display = editingDisplay ?? DisplayPaths.current(including: [], home: home)
        let listing = model.listing
        return PathCompletion.step(for: text, base: model.folder, home: home, display: display,
                                   showHidden: model.showHidden) { folder in
            if let listing, PathText.fullPath(listing.folder) == PathText.fullPath(folder) {
                return PathCompletion.candidates(of: listing)
            }
            return PathCompletion.list(folder)
        }
    }

    private func pathEditingEnded(refocus: Bool) {
        editingFolder = nil
        editingDisplay = nil
        if refocus {
            activate()
        } else {
            setActive(view.window?.firstResponder === table)
        }
    }

    // MARK: - Location menu (020, Far's Change drive)

    /// The startup disk's name, read once (the button's tooltip outside home and the volumes).
    private static let startupName = PathRules.displayName(of: URL(filePath: "/", directoryHint: .isDirectory))

    /// The tab strip's location button follows the folder; from the path alone (nothing is read).
    private func renderLocation() {
        guard isViewLoaded else { return }
        if let ref = model.remote {
            tabBar.updateLocation(kind: .connection(ref.connection), name: remoteHost?.connection(ref.connection)?.name ?? "")
            return
        }
        if showsNetwork {
            tabBar.updateLocation(kind: .network, name: NetworkText.network)
            return
        }
        if model.showsConnections {
            tabBar.updateLocation(kind: .allConnections, name: RemoteText.connectionsTab)
            return
        }
        let folder = model.folder
        tabBar.updateLocation(kind: LocationMenu.buttonKind(for: folder, home: home),
                              name: LocationMenu.buttonName(for: folder, home: home, startupName: Self.startupName))
    }

    /// The location menu for this pane, built now. `tab`: the right-clicked tab it acts on (nil: the
    /// active one); `hotkeys`: the digits 1–9.
    func locationMenu(tab: TabID? = nil, hotkeys: Bool = true) -> NSMenu {
        let menu = NSMenu(title: LocationText.switchLocation)
        menu.autoenablesItems = false
        let shown = tab.flatMap { tabs.list.tab($0) }
        let folder = shown.map(\.folder) ?? model.folder
        let current = shown.map(\.remote?.connection) ?? model.remote?.connection
        LocationMenus.fill(menu, groups: LocationMenus.groups(current: folder.flatMap { $0.isFileURL ? $0 : nil },
                                                              favorites: favorites.items,
                                                              connections: remoteHost?.connectionList,
                                                              currentConnection: current,
                                                              pins: networkList.book?.places.pins ?? []),
                           hotkeys: hotkeys, action: #selector(locationPicked(_:)), target: self, tab: tab)
        return menu
    }

    /// The button, ⌥F1 / ⌥F2 and the Tab menu: the menu under this pane's location button.
    func showLocationMenu() {
        let menu = locationMenu()
        lastMenu = menu
        tabBar.popUpLocationMenu(menu)
    }

    /// A row picked: that pane's active tab (or the right-clicked one) goes there and the pane takes the
    /// keyboard; ⌘ opens a new tab instead (018's ⌘-click on a chip).
    @objc private func locationPicked(_ sender: NSMenuItem) {
        guard let pick = sender.representedObject as? LocationPick else { return }
        let newTab = NSApp.currentEvent?.modifierFlags.contains(.command) == true
        if let tab = pick.tab { tabs.select(tab) }
        let row = pick.row
        // 030: the SFTP section.
        switch row.kind {
        case .connection(let id):
            activate()
            remoteHost?.connect(id, in: self, newTab: newTab)
            return
        case .allConnections:
            activate()
            tabs.showConnections()
            activate()
            return
        case .newConnection:
            activate()
            remoteHost?.newConnection(in: self)
            return
        case .network:
            showNetwork()
            return
        case .networkPin(let pin):
            openNetworkPin(pin)
            return
        default:
            break
        }
        if row.kind.isFavorite {
            openFavorite(path: row.path, newTab ? .newTab : .here)
            return
        }
        activate()
        guard PathRules.isExistingFolder(row.url) else {
            model.showNotice(LocationText.gone(PathRules.displayName(of: row.url)))
            return
        }
        if newTab {
            onOpenInNewTab?(row.url)
        } else if model.folder.flatMap(FavoriteList.key) != row.path {
            model.open(folder: row.url)
        }
    }

    /// Opens the favourite at `path` (FR-009, FR-010). A folder that isn't there is explained first.
    func openFavorite(path: String, _ opening: FavoriteOpening) {
        guard let favorite = favorites.list.favorite(path: path) else { return }
        let status = FavoriteStatus.of(path: path)
        guard status.isAvailable else {
            renderHeader()
            return explainMissing(favorite, status: status)
        }
        switch opening {
        case .here:
            activate()
            guard model.folder.flatMap(FavoriteList.key) != path else { return }
            model.open(folder: favorite.url)
        case .newTab:
            activate()
            onOpenInNewTab?(favorite.url)
        case .otherPane:
            onOpenInOtherPane?(favorite.url)
        }
    }

    /// ★▾ and ⌃D: every favourite (1–9 on the first nine), then Add / Remove for this folder. 018: the
    /// window pops it up under the shared bar's ★▾; its picks open in this pane.
    func favoritesMenu() -> NSMenu {
        let menu = NSMenu(title: FavoriteText.submenu)
        menu.autoenablesItems = false
        if favorites.items.isEmpty {
            let none = NSMenuItem(title: FavoriteText.none, action: nil, keyEquivalent: "")
            none.isEnabled = false
            menu.addItem(none)
        }
        for (index, favorite) in favorites.items.enumerated() {
            let item = FavoriteMenus.item(for: favorite, action: #selector(favoritePicked(_:)), target: self)
            if index < 9 {
                // cmdr: a digit opens that favourite while the menu is open (never in the menu bar).
                item.keyEquivalent = String(index + 1)
                item.keyEquivalentModifierMask = []
            }
            menu.addItem(item)
        }
        // 019: the cloud drives on this Mac (not favourites: found now, never saved); none, no section.
        let cloud = FavoriteMenus.cloudItems(action: #selector(cloudDrivePicked(_:)), target: self)
        if !cloud.isEmpty {
            menu.addItem(.separator())
            menu.addItem(.sectionHeader(title: CloudText.section))
            for item in cloud { menu.addItem(item) }
        }
        if let folder = model.folder {
            menu.addItem(.separator())
            let isFavorite = favorites.contains(folder)
            let name = MenuTargets.folderName(of: folder)
            let toggle = NSMenuItem(title: isFavorite ? FavoriteText.removeNamed(name) : FavoriteText.addNamed(name),
                                    action: #selector(toggleCurrentFolder(_:)), keyEquivalent: "")
            toggle.target = self
            KeyEquivalents.apply(.toggleFavorite, to: toggle)
            menu.addItem(toggle)
        }
        lastMenu = menu
        return menu
    }

    @objc private func cloudDrivePicked(_ sender: NSMenuItem) {
        guard let path = sender.representedObject as? String else { return }
        openCloudDrive(path: path)
    }

    /// 019: opens a cloud drive's root here; one that left since the menu was built is explained.
    func openCloudDrive(path: String) {
        let url = URL(filePath: path, directoryHint: .isDirectory)
        activate()
        guard PathRules.isExistingFolder(url) else {
            model.showNotice(CloudText.driveGone(PathRules.displayName(of: url)))
            return
        }
        guard model.folder.flatMap(FavoriteList.key) != path else { return }
        model.open(folder: url)
    }

    @objc private func favoritePicked(_ sender: NSMenuItem) {
        guard let path = sender.representedObject as? String else { return }
        openFavorite(path: path, .here)
    }

    @objc private func toggleCurrentFolder(_ sender: Any?) {
        guard let folder = model.folder else { return }
        toggleFavorite(folder)
    }

    /// ⌃⌘T and the ★▾ menu's last item: the folder joins or leaves the favourites.
    func toggleFavorite(_ folder: URL) {
        if favorites.contains(folder) { removeFavorite(folder) } else { addFavorite(folder) }
    }

    func addFavorite(_ url: URL) {
        switch favorites.add(url) {
        case .added:
            if favorites.lastSaveFailed { model.showNotice(FavoriteText.saveFailed) }
            announce(FavoriteText.added(favorites.favorite(for: url)?.name ?? url.lastPathComponent))
        case .full:
            model.showNotice(FavoriteText.full)
        case .duplicate, .invalid:
            break
        }
    }

    func removeFavorite(_ url: URL) {
        guard let favorite = favorites.favorite(for: url) else { return }
        remove(favorite)
    }

    private func remove(_ favorite: Favorite) {
        guard favorites.remove(path: favorite.path) else { return }
        if favorites.lastSaveFailed { model.showNotice(FavoriteText.saveFailed) }
        announce(FavoriteText.removed(favorite.name))
    }

    /// 034: a chip dropped at `index`, or Move Left / Right: one save, a notice if it failed, and VoiceOver hears
    /// the new position (spec D12).
    func moveFavorite(path: String, to index: Int) {
        guard let favorite = favorites.list.favorite(path: path), favorites.move(path: path, to: index) else { return }
        if favorites.lastSaveFailed { model.showNotice(FavoriteText.saveFailed) }
        announce(FavoriteText.movedTo(favorite.name, position: index + 1, count: favorites.items.count))
    }

    /// The last VoiceOver announcement this pane sent (tests).
    private(set) var lastAnnouncement: String?

    private func announce(_ text: String) {
        lastAnnouncement = text
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [
            .announcement: text,
            .priority: NSAccessibilityPriorityLevel.medium.rawValue,
        ])
    }

    /// A chip's own menu (017 FR-015); 018: built by the focused pane, so its items act on it.
    func chipMenu(for path: String) -> NSMenu? {
        guard let favorite = favorites.list.favorite(path: path) else { return nil }
        let menu = NSMenu(title: favorite.name)
        menu.autoenablesItems = false
        let header = NSMenuItem(title: favorite.path, action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        menu.addItem(.separator())
        func add(_ title: String, _ action: Selector, enabled: Bool = true) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.representedObject = path
            item.isEnabled = enabled
            menu.addItem(item)
        }
        add(FavoriteText.open, #selector(chipOpen(_:)))
        add(FavoriteText.openInNewTab, #selector(chipOpenInNewTab(_:)))
        add(FavoriteText.openInOtherPane, #selector(chipOpenInOtherPane(_:)))
        menu.addItem(.separator())
        add(FavoriteText.rename, #selector(chipRename(_:)))
        add(FavoriteText.moveLeft, #selector(chipMoveLeft(_:)), enabled: favorites.list.canMove(path: path, by: -1))
        add(FavoriteText.moveRight, #selector(chipMoveRight(_:)), enabled: favorites.list.canMove(path: path, by: 1))
        menu.addItem(.separator())
        add(FavoriteText.remove, #selector(chipRemove(_:)))
        lastMenu = menu
        return menu
    }

    @objc private func chipOpen(_ sender: NSMenuItem) {
        if let path = sender.representedObject as? String { openFavorite(path: path, .here) }
    }

    @objc private func chipOpenInNewTab(_ sender: NSMenuItem) {
        if let path = sender.representedObject as? String { openFavorite(path: path, .newTab) }
    }

    @objc private func chipOpenInOtherPane(_ sender: NSMenuItem) {
        if let path = sender.representedObject as? String { openFavorite(path: path, .otherPane) }
    }

    @objc private func chipMoveLeft(_ sender: NSMenuItem) {
        chipMove(sender, by: -1)
    }

    @objc private func chipMoveRight(_ sender: NSMenuItem) {
        chipMove(sender, by: 1)
    }

    /// Move Left / Right: one step, the same as a short drag (034 keeps them as the keyboard/VoiceOver path).
    private func chipMove(_ sender: NSMenuItem, by step: Int) {
        guard let path = sender.representedObject as? String, favorites.list.canMove(path: path, by: step),
              let index = favorites.list.index(ofPath: path) else { return }
        moveFavorite(path: path, to: index + step)
    }

    @objc private func chipRemove(_ sender: NSMenuItem) {
        guard let path = sender.representedObject as? String, let favorite = favorites.list.favorite(path: path) else { return }
        remove(favorite)
    }

    /// Rename… (FR-016): the label only; an empty one goes back to the folder's name.
    @objc private func chipRename(_ sender: NSMenuItem) {
        guard let path = sender.representedObject as? String, let favorite = favorites.list.favorite(path: path),
              let window = view.window, window.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.messageText = FavoriteText.renameTitle
        alert.informativeText = FavoriteText.renameDetail
        alert.addButton(withTitle: FavoriteText.renameButton)
        alert.addButton(withTitle: FavoriteText.cancel)
        let field = NSTextField(string: favorite.name)
        field.frame = NSRect(x: 0, y: 0, width: 260, height: 22)
        field.placeholderString = Favorite.folderName(path)
        field.setAccessibilityLabel(L10n.tr("fav.nameField"))
        field.toolTip = L10n.tr("tip.fav.nameField")
        alert.setTips(L10n.tr("tip.fav.rename"))
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { [weak self] response in
            MainActor.assumeIsolated {
                guard response == .alertFirstButtonReturn, let self else { return }
                self.favorites.rename(path: path, to: field.stringValue)
                if self.favorites.lastSaveFailed { self.model.showNotice(FavoriteText.saveFailed) }
                self.activate()
            }
        }
    }

    /// FR-019: a favourite whose folder isn't there is explained, and kept unless the user removes it.
    private func explainMissing(_ favorite: Favorite, status: FavoriteStatus) {
        guard let window = view.window, window.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.messageText = FavoriteText.missingTitle(favorite.name)
        alert.informativeText = FavoriteText.missingDetail(path: favorite.path, status: status)
        alert.addButton(withTitle: FavoriteText.keep)
        alert.addButton(withTitle: FavoriteText.remove)
        alert.setTips(L10n.tr("tip.fav.keep"), L10n.tr("tip.fav.remove"))
        alert.beginSheetModal(for: window) { [weak self] response in
            MainActor.assumeIsolated {
                guard let self else { return }
                if response == .alertSecondButtonReturn { self.remove(favorite) }
                self.activate()
            }
        }
    }

    // MARK: - Selection commands (006, Select menu)

    /// `+` / `-`: the pattern sheet; applied to this pane on Return.
    func openPatternDialog(adding: Bool) {
        guard let window = view.window, window.attachedSheet == nil, patternDialog == nil,
              canStartCopy?() ?? true else { return }
        let dialog = SelectPatternDialog(adding: adding, countMatches: { [weak self] pattern in
            self?.model.matchCount(pattern: pattern) ?? 0
        }) { [weak self] pattern in
            guard let self else { return }
            self.patternDialog = nil
            if let pattern { self.model.apply(pattern: pattern, adding: adding) }
            self.activate()
        }
        patternDialog = dialog
        dialog.present(on: window)
    }

    @objc func deselectAllCommand(_ sender: Any?) { model.deselectAll() }
    @objc func invertSelectionCommand(_ sender: Any?) { model.invertSelection() }
    @objc func selectSameKindCommand(_ sender: Any?) { model.selectSameKind() }
    @objc func selectFilesCommand(_ sender: Any?) { openPatternDialog(adding: true) }
    @objc func deselectFilesCommand(_ sender: Any?) { openPatternDialog(adding: false) }

    /// Bare-key items (`*`, `+`, `-`, ⌥⇧=) act only while this list has the keyboard and no sheet
    /// is up, so those characters still reach a dialog's text field (research R5).
    private var listHasKeyboard: Bool {
        guard let window = view.window else { return false }
        return window.attachedSheet == nil && (window.firstResponder === table || window.firstResponder === ribbon)
            && commandLineHasText?() != true
    }

    // MARK: - Quick Look panel control (responder chain)

    // The panel calls these on the main thread; they are imported without isolation.
    override nonisolated func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool {
        true
    }

    override nonisolated func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated {
            QLPreviewPanel.shared().dataSource = quickLook
            QLPreviewPanel.shared().reloadData()
        }
    }

    override nonisolated func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated {
            QLPreviewPanel.shared().dataSource = nil
        }
    }

    // MARK: - Item commands (menu bar, 002 FR-021)

    /// The cursor row's item, or the folder on `..`.
    private var commandTarget: URL? {
        shownFolder.map { MenuTargets.pathTarget(cursor: model.cursorRow, folder: $0) }
    }

    @objc func openItem(_ sender: Any?) { model.openCursorRow() }

    /// F5 / File > Copy… (003 FR-001, 006 FR-013): the selection, else the cursor item, to the
    /// other pane; nothing on `..` with nothing selected.
    @objc func copyCommand(_ sender: Any?) {
        // 031: a server menu's Download to “x” / Copy to “x” acts on its targets.
        if let targets = ServerMenuTargets.of(sender) {
            guard FunctionKeyBar.isEnabled(.copy, in: functionKeyContext), !targets.isEmpty else { return }
            return onCopyItems?(targets.map(\.url)) ?? ()
        }
        guard !model.commandEntries.isEmpty else { return }
        onCopy?()
    }

    /// F6 / File > Move… (007 FR-001): the selection, else the cursor item, to the other pane.
    @objc func moveCommand(_ sender: Any?) {
        if let targets = ServerMenuTargets.of(sender) {
            guard FunctionKeyBar.isEnabled(.move, in: functionKeyContext), !targets.isEmpty else { return }
            return onMoveItems?(targets.map(\.url)) ?? ()
        }
        guard !model.commandEntries.isEmpty else { return }
        onMove?()
    }

    /// 022: F8 / ⌦ / File › Move to Trash, ⇧F8 / ⇧⌦ / File › Delete Permanently…: the selection, else
    /// the cursor item; nothing on `..`. Only while this list has the keyboard (spec FR-003). 031: on a server
    /// both delete permanently (no Trash), and a server menu's Delete Permanently… acts on its targets.
    @objc func moveToTrashCommand(_ sender: Any?) { startDelete(.trash) }
    @objc func deletePermanentlyCommand(_ sender: Any?) {
        if let targets = ServerMenuTargets.of(sender) {
            guard canDelete(.permanent), !targets.isEmpty else { return }
            return onServerCommand?(.delete, targets) ?? ()
        }
        startDelete(.permanent)
    }

    /// 049 FR-030: a key whose command waits for the running file operation says which one.
    var isFileOperationBusy: (() -> Bool)?
    var onFileOperationBusy: ((PaneViewController) -> Void)?

    @discardableResult
    private func noteBusyIfRunning() -> Bool {
        guard isFileOperationBusy?() == true, view.window?.attachedSheet == nil else { return false }
        onFileOperationBusy?(self)
        return true
    }

    private func startDelete(_ mode: DeleteMode) {
        guard canDelete(mode) else {
            if !model.commandEntries.isEmpty { noteBusyIfRunning() }
            return
        }
        guard let window = view.window, window.attachedSheet == nil,
              window.firstResponder === table else { return }
        if model.showsRemote { return onServerCommand?(.delete, model.commandEntries) ?? () }
        onDelete?(model.commandEntries.map(DeleteItem.init(entry:)), mode)
    }

    private func canDelete(_ mode: DeleteMode) -> Bool {
        FunctionKeyBar.isEnabled(mode == .trash ? .delete : .deletePermanently, in: functionKeyContext)
    }

    /// A context menu's targets (the selection when the right-click was in it, else that row).
    private func deleteItems(_ urls: [URL], _ mode: DeleteMode) {
        guard canStartCopy?() == true else { return }
        let entries = Dictionary(model.rows.compactMap(\.entry).map { ($0.url, $0) }, uniquingKeysWith: { a, _ in a })
        let items = urls.compactMap { url in
            entries[url].map(DeleteItem.init(entry:)) ?? CopyTarget.kind(of: url).map { DeleteItem(url: url, kind: $0) }
        }
        onDelete?(items, mode)
    }

    /// F3 / File > View (009): the cursor file in the app's own viewer.
    @objc func viewCommand(_ sender: Any?) {
        guard FunctionKeyBar.isEnabled(.view, in: functionKeyContext), let url = model.cursorRow?.entry?.url else { return }
        onView?(url)
    }

    /// F4 / File > Edit (010): the cursor file in the app's own editor.
    @objc func editCommand(_ sender: Any?) {
        guard FunctionKeyBar.isEnabled(.edit, in: functionKeyContext),
              let url = ServerMenuTargets.of(sender)?.first?.url ?? model.cursorRow?.entry?.url else { return }
        onEdit?(url)
    }

    /// ⇧F6 / File > Rename… (008 FR-013): the cursor item only, as in cmdr, even with a
    /// selection; nothing on `..`.
    @objc func renameCommand(_ sender: Any?) {
        // 031: on a server, the rename sheet of the cursor item (or the menu's item).
        if model.showsRemote {
            guard FunctionKeyBar.isEnabled(.rename, in: functionKeyContext),
                  let entry = ServerMenuTargets.of(sender)?.first ?? model.cursorRow?.entry else { return }
            return onServerCommand?(.rename, [entry]) ?? ()
        }
        guard FunctionKeyBar.isEnabled(.rename, in: functionKeyContext), let url = model.cursorRow?.entry?.url else { return }
        onRename?(url)
    }

    // MARK: - Server commands (031)

    /// The menu's targets, else the selection, else the cursor item.
    private func serverTargets(_ sender: Any?) -> [Entry] {
        ServerMenuTargets.of(sender) ?? model.commandEntries
    }

    /// Whether a file-changing server command may start (connected, nothing running, no sheet).
    private var canChangeOnServer: Bool {
        model.showsRemote && model.remoteConnected && (canStartCopy?() ?? false)
    }

    @objc func duplicateOnServerCommand(_ sender: Any?) {
        let targets = serverTargets(sender)
        guard canChangeOnServer, !targets.isEmpty else { return }
        onServerCommand?(.duplicate, targets)
    }

    @objc func newFolderCommand(_ sender: Any?) {
        // 050: F7 in an open archive makes the folder inside it.
        if model.archiveRef != nil {
            guard FunctionKeyBar.isEnabled(.newFolder, in: functionKeyContext) else { return }
            return archives?.newFolder(in: self) ?? ()
        }
        // 049 FR-040: a local tab makes the folder itself.
        guard model.showsRemote else { return newLocalItem(folder: true) }
        guard canChangeOnServer else { return }
        onServerCommand?(.newFolder, [])
    }

    @objc func newFileCommand(_ sender: Any?) {
        guard model.showsRemote else { return newLocalItem(folder: false) }
        guard canChangeOnServer else { return }
        onServerCommand?(.newFile, [])
    }

    // MARK: 049 New Folder / New File on local tabs (FR-040–FR-045)

    /// Tests: the open name sheet.
    private(set) var newItemPrompt: NamePrompt?

    /// The folder a new item goes into: the shown folder; in a tree, the folder under the cursor or the cursor
    /// file's folder.
    var newItemFolder: URL? {
        guard !model.showsRemote, !showsNetwork, let folder = model.folder else { return nil }
        if model.showsTree, let target = model.treeCopyTarget { return target }
        return folder
    }

    /// F7 / ⇧F4: asks for a name, makes the item, puts the cursor on it. A failed write asks again, saying why.
    func newLocalItem(folder isFolder: Bool, name: String = "", problem: String? = nil) {
        guard model.archiveRef == nil else { return }
        guard FunctionKeyBar.isEnabled(isFolder ? .newFolder : .newFile, in: functionKeyContext),
              let parent = newItemFolder, let window = view.window, window.attachedSheet == nil else { return }
        let existing = Set((try? FileManager.default.contentsOfDirectory(atPath: parent.path(percentEncoded: false))) ?? [])
        let caseSensitive = (try? parent.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]))?
            .volumeSupportsCaseSensitiveNames ?? false
        let place = parent.path(percentEncoded: false) == "/" ? "/" : parent.lastPathComponent
        let prompt = NamePrompt(title: LocalNames.title(folder: isFolder, in: place),
                                detail: DisplayHome.abbreviate(parent.path(percentEncoded: false)), name: name,
                                button: L10n.tr("srv.create"), note: problem) {
            LocalNames.problem($0, existing: existing, caseSensitive: caseSensitive)
        }
        newItemPrompt = prompt
        prompt.present(on: window) { [weak self] typed in
            guard let self else { return }
            self.newItemPrompt = nil
            guard let typed else { return self.activate() }
            let url = parent.appending(path: typed, directoryHint: isFolder ? .isDirectory : .notDirectory)
            if let failure = Self.create(url, folder: isFolder) {
                // FR-042: the sheet comes back with the name and the system's reason; nothing was overwritten.
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        self.newLocalItem(folder: isFolder, name: typed, problem: L10n.tr("new.failed", typed, failure))
                    }
                }
                return
            }
            self.landOnNewItem(url, in: parent)
        }
    }

    /// Makes the folder or the empty file; never replaces anything (O_EXCL). Returns the reason it failed.
    nonisolated static func create(_ url: URL, folder: Bool) -> String? {
        let path = url.path(percentEncoded: false)
        if folder {
            guard mkdir(path, 0o777) == 0 else { return String(cString: strerror(errno)) }
            return nil
        }
        let fd = Darwin.open(path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o666)
        guard fd >= 0 else { return String(cString: strerror(errno)) }
        Darwin.close(fd)
        return nil
    }

    /// FR-044: the list re-reads at once with the cursor on the new item (in a tree, its folder opens).
    private func landOnNewItem(_ url: URL, in parent: URL) {
        activate()
        let name = url.lastPathComponent
        guard model.showsTree, let root = model.folder,
              parent.standardizedFileURL.path != root.standardizedFileURL.path else {
            model.refresh(placingCursorOn: name)
            return
        }
        let rootPath = root.standardizedFileURL.path
        let relative = String(parent.standardizedFileURL.path.dropFirst(rootPath.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        model.openFolder(parent)
        model.refresh(placingCursorOn: relative.isEmpty ? name : relative + "/" + name)
    }

    /// ⌥F6: a link to the cursor item (or the menu's item).
    @objc func newLinkCommand(_ sender: Any?) {
        guard canChangeOnServer, let entry = ServerMenuTargets.of(sender)?.first ?? model.cursorRow?.entry else { return }
        onServerCommand?(.newLink, [entry])
    }

    @objc func downloadToCommand(_ sender: Any?) {
        let targets = serverTargets(sender)
        guard canChangeOnServer, !targets.isEmpty else { return }
        onServerCommand?(.downloadTo, targets)
    }

    @objc func copyAddressCommand(_ sender: Any?) {
        guard model.showsRemote else { return }
        onServerCommand?(.copyAddress, ServerMenuTargets.of(sender) ?? model.commandEntries)
    }

    /// ⌘↩ on a server folder (and the folder menu's Open in New Tab): that folder in a new tab of this pane.
    @objc func openInNewTabCommand(_ sender: Any?) {
        guard let entry = ServerMenuTargets.of(sender)?.first ?? model.cursorRow?.entry, entry.kind == .folder,
              let ref = RemoteURL.ref(of: entry.url) else { return }
        tabs.openRemote(ref, newTab: true)
    }

    @objc func showInFinderCommand(_ sender: Any?) {
        if let target = commandTarget { ItemActions.showInFinder(target) }
    }

    @objc func openTerminalHereCommand(_ sender: Any?) {
        guard let folder = model.folder else { return }
        ItemActions.openTerminal(in: MenuTargets.terminalFolder(cursor: model.cursorRow, folder: folder), report: report)
    }

    @objc func getInfoCommand(_ sender: Any?) {
        // 047 FR-053: the row's properties popover.
        if showsNetwork { return networkList.showProperties() }
        // 031: ⌘I on a server tab is Permissions and Info.
        if model.showsRemote {
            let targets = serverTargets(sender)
            guard canChangeOnServer, !targets.isEmpty else { return }
            return onServerCommand?(.permissions, targets) ?? ()
        }
        if let target = commandTarget { ItemActions.getInfo(target, report: report) }
    }

    @objc func quickLookCommand(_ sender: Any?) { quickLook.toggle() }

    /// Edit › Copy Path (006 FR-015): every selected item, one per line; else the cursor item.
    @objc func copyPathCommand(_ sender: Any?) {
        if let ref = model.remote {
            // 030 FR-030: `sftp://user@host[:port]/path`, never a secret.
            guard let connection = remoteHost?.connection(ref.connection) else { return }
            // 031: a server menu's targets (none: Copy Folder Path).
            let entries = ServerMenuTargets.of(sender)
                ?? (model.selectedEntries.isEmpty ? (model.cursorRow?.entry).map { [$0] } ?? [] : model.selectedEntries)
            let paths = entries.isEmpty ? [ref.path] : entries.compactMap { RemoteURL.ref(of: $0.url)?.path }
            return ItemActions.copy(paths.map { connection.sftpAddress(path: $0).url }.joined(separator: "\n"))
        }
        let selected = model.selectedEntries
        if !selected.isEmpty { return ItemActions.copy(MenuTargets.lines(selected.map(\.url), names: false)) }
        if let target = commandTarget { ItemActions.copy(target.path) }
    }

    @objc func copyFilenameCommand(_ sender: Any?) {
        let selected = model.selectedEntries
        if model.showsRemote {
            let names = ServerMenuTargets.of(sender)?.map(\.name)
                ?? (selected.isEmpty ? (model.cursorRow?.entry).map { [$0.name] } ?? [] : selected.map(\.name))
            if !names.isEmpty { ItemActions.copy(names.joined(separator: "\n")) }
            return
        }
        if !selected.isEmpty { return ItemActions.copy(MenuTargets.lines(selected.map(\.url), names: true)) }
        guard let folder = shownFolder else { return }
        ItemActions.copy(MenuTargets.nameTarget(cursor: model.cursorRow, folder: folder))
    }

    @objc func swapPanesCommand(_ sender: Any?) { onSwapPanes?() }

    @objc func clonePaneCommand(_ sender: Any?) {
        if let folder = model.folder { onOpenInOtherPane?(folder) }
    }

    // MARK: - Menu commands (responder chain)

    @objc func sortByName(_ sender: Any?) { model.choose(.name) }
    @objc func sortByExt(_ sender: Any?) { model.choose(.ext) }
    @objc func sortBySize(_ sender: Any?) { model.choose(.size) }
    @objc func sortByModified(_ sender: Any?) { model.choose(.modified) }
    /// ⌘R; on a Found tab it means Search again (029 FR-023, research R10).
    @objc func refresh(_ sender: Any?) {
        if model.showsFound { return searchAgain() }
        if model.showsConnections {
            if let list = remoteHost?.connectionList { connectionsList.show(list) }
            return
        }
        // 030: ⌘R on a server tab re-lists it; not connected, it connects again (a user command).
        if model.showsRemote {
            if model.remoteConnected, model.listing != nil { model.refresh() } else { remoteHost?.reconnect(self) }
            return
        }
        model.refresh()
    }
    @objc func goToEnclosingFolder(_ sender: Any?) { model.goToParent() }

    // MARK: - Tree (035)

    @objc func expandAllInsideCommand(_ sender: Any?) { model.expandAllInside() }
    @objc func collapseAllCommand(_ sender: Any?) { model.collapseAll() }

    /// The tree facts of `row`, when the list is a tree.
    func treeInfo(_ row: Int) -> TreeRowInfo? {
        model.showsTree && model.treeInfo.indices.contains(row) ? model.treeInfo[row] : nil
    }

    /// The row's VoiceOver phrase (001), with a tree folder's state.
    private func rowLabel(_ row: Int, marked: Bool) -> String {
        guard model.rows.indices.contains(row) else { return "" }
        guard let info = treeInfo(row) else { return AccessibilityText.row(model.rows[row], selected: marked) }
        return EntryCells.treeLabel(model.rows[row], info: info, marked: marked, count: info.count.map(TreeText.items))
    }

    /// → ← ⌥→ ⌥← in a tree (FR-004, FR-005; research R2): only without other modifiers; flat lists keep today's keys.
    private func treeKey(_ event: NSEvent) -> Bool {
        guard model.showsTree else { return false }
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        switch (event.keyCode, mods) {
        case (124, []): model.treeRightKey()
        case (123, []): model.treeLeftKey()
        case (124, [.option]): model.expandAllInside()
        case (123, [.option]): model.collapseAll()
        default: return false
        }
        return true
    }

    /// Where a copy into this pane goes: a tree's one folder (FR-014), else the folder shown.
    var transferFolder: URL? {
        model.showsTree ? model.treeCopyTarget : shownFolder
    }

    @objc func switchPane(_ sender: Any?) { onSwitchPane?(false) }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        // 024: while the path field is typed into, the pane's commands (Tab's Switch Pane, the F keys,
        // sorting, selection) wait, so their keys reach the field.
        if pathBar.editorHasKeyboard { return false }
        // 047: over the Network list only ⌘I (FR-051) and the pane switch act; no file command.
        if showsNetwork {
            if menuItem.action == #selector(getInfoCommand(_:)) {
                menuItem.title = L10n.tr("menu.getInfo")
                return networkList.infoAvailable
            }
            return menuItem.action == #selector(PaneCommands.switchPane(_:))
        }
        let column: SortColumn? = switch menuItem.action {
        case #selector(sortByName(_:)): .name
        case #selector(sortByExt(_:)): .ext
        case #selector(sortBySize(_:)): .size
        case #selector(sortByModified(_:)): .modified
        default: nil
        }
        if let column {
            menuItem.state = model.sort.column == column ? .on : .off
        }
        switch menuItem.action {
        case #selector(goToEnclosingFolder(_:)):
            return model.listing?.parent != nil || model.showsFound
        case #selector(refresh(_:)):
            return !model.showsFound || (canSearchAgain?() ?? true)
        case #selector(goToEnclosingFolder(_:)) where model.showsConnections:
            return false
        case #selector(openItem(_:)):
            guard let row = model.cursorRow else { return false }
            return row.entry.map { $0.kind != .brokenLink } ?? true
        // The function key bar's rule (008 FR-011): a cell and its menu item always agree.
        case #selector(copyCommand(_:)), #selector(moveCommand(_:)):
            let context = functionKeyContext
            // 035: the reason, when the other pane is a tree with no single folder.
            menuItem.toolTip = context.otherTreeNeedsFolder ? TreeText.chooseOneFolder : nil
            return FunctionKeyBar.isEnabled(menuItem.action == #selector(copyCommand(_:)) ? .copy : .move, in: context)
        case #selector(expandAllInsideCommand(_:)):
            return listHasKeyboard && model.showsTree && model.canExpandAll
        case #selector(collapseAllCommand(_:)):
            return listHasKeyboard && model.showsTree && !(model.tree?.open.isEmpty ?? true)
        case #selector(renameCommand(_:)):
            return FunctionKeyBar.isEnabled(.rename, in: functionKeyContext)
        // 022: ⌘⌫ / ⌥⌘⌫ only while this list has the keyboard and the command line is empty, so a
        // text field, the terminal, the viewer or the editor keeps the key.
        case #selector(moveToTrashCommand(_:)):
            return listHasKeyboard && canDelete(.trash)
        case #selector(deletePermanentlyCommand(_:)):
            return listHasKeyboard && canDelete(.permanent)
        case #selector(openTerminalHereCommand(_:)):
            return FunctionKeyBar.isEnabled(.openTerminal, in: functionKeyContext)
        case #selector(viewCommand(_:)):
            return FunctionKeyBar.isEnabled(.view, in: functionKeyContext)
        case #selector(editCommand(_:)):
            return FunctionKeyBar.isEnabled(.edit, in: functionKeyContext)
        case #selector(selectSameKindCommand(_:)):
            menuItem.title = SelectionText.sameKindLabel(model.sameKind)
            return listHasKeyboard && model.sameKind != nil
        case #selector(invertSelectionCommand(_:)), #selector(selectFilesCommand(_:)), #selector(deselectFilesCommand(_:)):
            return listHasKeyboard && !model.rows.isEmpty
        case #selector(deselectAllCommand(_:)):
            return view.window?.attachedSheet == nil && !model.selection.isEmpty
        case #selector(quickLookCommand(_:)):
            // ⇧Space types a space once something is in the command line (012).
            if commandLineHasText?() == true, !QuickLookSource.isVisible { return false }
            return QuickLookSource.isVisible || quickLookItem != nil
        case #selector(copyPathCommand(_:)) where model.showsRemote:
            return model.remote != nil
        // 031: servers have no Trash; F8 there deletes permanently after its own confirmation.
        case #selector(moveToTrashCommand(_:)) where model.showsRemote:
            return false
        // 031: the server commands (File, Edit) and ⌘I on a server tab.
        case #selector(getInfoCommand(_:)) where model.showsRemote:
            menuItem.title = L10n.tr("srv.menu.permissions")
            return canChangeOnServer && !model.commandEntries.isEmpty
        case #selector(getInfoCommand(_:)):
            menuItem.title = L10n.tr("menu.getInfo")
            return shownFolder != nil
        case #selector(duplicateOnServerCommand(_:)):
            return FunctionKeyBar.isEnabled(.duplicateOnServer, in: functionKeyContext) && functionKeyContext.isRemote
        case #selector(newFolderCommand(_:)), #selector(newFileCommand(_:)):
            // 049 FR-043: local tabs through the one enabled rule.
            if !model.showsRemote {
                let isFolder = menuItem.action == #selector(newFolderCommand(_:))
                return FunctionKeyBar.isEnabled(isFolder ? .newFolder : .newFile, in: functionKeyContext)
            }
            return canChangeOnServer
        case #selector(newLinkCommand(_:)):
            return canChangeOnServer && model.cursorRow?.entry != nil
        case #selector(downloadToCommand(_:)):
            return canChangeOnServer && !model.commandEntries.isEmpty
        case #selector(copyAddressCommand(_:)):
            return model.showsRemote && model.remote != nil
        case #selector(openInNewTabCommand(_:)):
            return model.showsRemote && model.cursorRow?.entry?.kind == .folder
        case #selector(copyFilenameCommand(_:)) where model.showsRemote:
            return model.cursorRow?.entry != nil || !model.selectedEntries.isEmpty
        case #selector(showInFinderCommand(_:)), #selector(getInfoCommand(_:)),
             #selector(copyPathCommand(_:)), #selector(copyFilenameCommand(_:)):
            return shownFolder != nil
        case #selector(clonePaneCommand(_:)):
            return model.folder != nil
        default:
            return true
        }
    }
}

/// The pane's root view: a click anywhere outside the table activates the pane (FR-004).
@MainActor
final class PaneRootView: NSView {
    var onClick: (() -> Void)?

    override func mouseDown(with event: NSEvent) {
        onClick?()
        super.mouseDown(with: event)
    }
}


/// Ticks the header menu's current sort when it opens (025 follow-up).
@MainActor
final class HeaderSortMenuDelegate: NSObject, NSMenuDelegate {
    private let current: () -> SortColumn?
    init(current: @escaping () -> SortColumn?) { self.current = current }
    func menuNeedsUpdate(_ menu: NSMenu) {
        let column = current()
        for item in menu.items { item.state = (item.representedObject as? SortColumn) == column ? .on : .off }
    }
}

/// 030: what a pane asks of the window about connections.
@MainActor
protocol RemoteHost: AnyObject {
    var connectionList: ConnectionList { get }
    func connection(_ id: ConnectionID) -> Connection?
    /// `user@host:/path` with the resolved user when known.
    func headerText(_ ref: RemoteRef) -> String?
    /// Connect (a user command) and show the start folder in `pane`'s active tab, or a new tab.
    func connect(_ id: ConnectionID, in pane: PaneViewController, newTab: Bool)
    /// The New Connection sheet for `pane`.
    func newConnection(in pane: PaneViewController)
    /// 030 US3: a Connections tab's key or menu action (edit, duplicate, rename, delete…).
    func connectionsAction(_ action: ConnectionsAction, in pane: PaneViewController)
    /// Clear Last Used Dates (every connection).
    func clearLastUsed()
    /// Reconnect / Connect on a server tab that isn't connected, then list it again.
    func reconnect(_ pane: PaneViewController)
    /// F3 / Return on a server file: a private copy in the viewer.
    func viewRemoteFile(_ url: URL, from pane: PaneViewController)
    /// FR-068: Cancel / Esc while the pane's connect runs.
    func cancelConnect(_ pane: PaneViewController)
    /// FR-073: Edit Connection… from a failed tab.
    func editConnection(_ id: ConnectionID, in pane: PaneViewController)
    /// The user `ssh` signs in as, once resolved.
    func resolvedUser(_ id: ConnectionID) -> String?
    /// 031: the facts a server right-click menu is built from (the window knows the other pane, the shell, the
    /// clipboard and whether an operation runs).
    func serverMenuContext(for pane: PaneViewController, place: ServerMenuContext.Place, primary: Entry?) -> ServerMenuContext?
    /// 031: the server's shell and whether the other pane is a tab of the same server (the F-key rules).
    func serverFacts(for pane: PaneViewController) -> (shell: Bool, otherSameServer: Bool)
    /// 031: Esc stops a server's Calculate Size.
    func stopServerSize()
}

/// 031: the server commands a pane asks the window to run.
enum ServerCommand {
    case delete, rename, duplicate, newFolder, newFile, newLink, downloadTo, copyAddress, permissions
}

/// 030: a server tab without rows: "Not connected" with Connect ↩ (FR-077), "Connecting to ‹host›…" with Cancel
/// (FR-068), or the failure with Edit Connection… and Try Again (FR-073).
@MainActor
final class RemotePlaceholderView: NSView {
    enum Mode: Equatable {
        case notConnected(place: String)
        case connecting(title: String, detail: String)
        case failed(message: String, place: String)
    }

    var onConnect: (() -> Void)?
    var onCancel: (() -> Void)?
    var onEdit: (() -> Void)?
    private let title = NSTextField(wrappingLabelWithString: "")
    private let detail = NSTextField(labelWithString: "")
    private let primary = NSButton(title: "", target: nil, action: nil)
    private let secondary = NSButton(title: "", target: nil, action: nil)
    private let hint = NSTextField(labelWithString: "")
    private var mode: Mode?

    override init(frame: NSRect) {
        super.init(frame: frame)
        title.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        title.alignment = .center
        title.preferredMaxLayoutWidth = 360
        detail.textColor = .secondaryLabelColor
        detail.lineBreakMode = .byTruncatingMiddle
        detail.alignment = .center
        hint.textColor = .tertiaryLabelColor
        hint.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        primary.target = self
        primary.action = #selector(primaryPressed(_:))
        secondary.target = self
        secondary.action = #selector(secondaryPressed(_:))
        let buttons = NSStackView(views: [secondary, primary, hint])
        buttons.spacing = 8
        let stack = NSStackView(views: [title, detail, buttons])
        stack.orientation = .vertical
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -16),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    func show(_ mode: Mode) {
        guard mode != self.mode else { return }
        self.mode = mode
        switch mode {
        case .notConnected(let place):
            title.stringValue = L10n.tr("sftp.state.notConnected")
            detail.stringValue = place
            primary.title = RemoteText.connectButton
            primary.toolTip = TooltipText.with(L10n.tr("tip.conn.connect"), key: TooltipText.returnKey)
            hint.stringValue = "↩"
            secondary.isHidden = true
        case .connecting(let text, let line):
            title.stringValue = text
            detail.stringValue = line
            primary.title = L10n.tr("common.cancel")
            primary.toolTip = TooltipText.with(primary.title, key: TooltipText.escapeKey)
            hint.stringValue = "esc"
            secondary.isHidden = true
        case .failed(let message, let place):
            title.stringValue = message
            detail.stringValue = place
            primary.title = L10n.tr("sftp.edit.tryAgain")
            primary.toolTip = TooltipText.with(L10n.tr("tip.conn.tryAgain"), key: TooltipText.returnKey)
            hint.stringValue = "↩"
            secondary.title = RemoteText.menuEdit
            secondary.toolTip = L10n.tr("tip.conn.edit")
            secondary.isHidden = false
        }
        detail.toolTip = detail.stringValue
        primary.setAccessibilityLabel(primary.title)
        setAccessibilityLabel(title.stringValue + ", " + detail.stringValue)
    }

    @objc private func primaryPressed(_ sender: Any?) {
        if case .connecting? = mode { onCancel?() } else { onConnect?() }
    }

    @objc private func secondaryPressed(_ sender: Any?) { onEdit?() }
}

/// 030 FR-076: the amber bar of a lost connection. Its minutes are counted each time it is drawn (no timer).
@MainActor
final class LostConnectionBar: NSView {
    var onReconnect: (() -> Void)?
    var since: (() -> Date?)?
    private let label = NSTextField(labelWithString: "")
    private let button = NSButton(title: RemoteText.reconnectButton, target: nil, action: nil)
    private let shortcut = NSTextField(labelWithString: "⌘R")

    override init(frame: NSRect) {
        super.init(frame: frame)
        // 045 FR-006: a layer for the bar's tint (shown only while a server connection is lost).
        wantsLayer = true
        layer?.backgroundColor = NSColor.systemOrange.withAlphaComponent(0.22).cgColor
        label.lineBreakMode = .byTruncatingTail
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        shortcut.textColor = .secondaryLabelColor
        shortcut.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        button.controlSize = .small
        button.bezelStyle = .rounded
        button.target = self
        button.action = #selector(reconnect(_:))
        button.toolTip = TooltipText.with(L10n.tr("tip.conn.reconnect"), key: TooltipText.reconnectKey)
        let stack = NSStackView(views: [label, NSView(), button, shortcut])
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 3, left: 10, bottom: 3, right: 10)
        stack.translatesAutoresizingMaskIntoConstraints = false
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func viewWillDraw() {
        label.stringValue = RemoteText.lostBar(since: since?() ?? Date(), now: Date())
        setAccessibilityLabel(label.stringValue)
        super.viewWillDraw()
    }

    @objc private func reconnect(_ sender: Any?) { onReconnect?() }
}

// MARK: - 047 Network list

extension PaneViewController {
    fileprivate func configureNetworkList() {
        networkList.onOpenFolder = { [weak self] folder in
            guard let self else { return }
            // The share's folder opens in the tab like any folder; the list closes first.
            self.hideNetwork(refocus: true)
            self.model.open(folder: folder)
        }
        networkList.onClose = { [weak self] in self?.hideNetwork(refocus: true) }
        networkList.onNotice = { [weak self] text in self?.model.showNotice(text) }
        networkList.onFailure = { [weak self] text in self?.model.showNotice(text, lasting: .untilReplaced) }
        networkList.onConnectToServer = { [weak self] in self?.askForServerAddress() }
        networkList.onCursorChange = { [weak self] in
            guard let self else { return }
            self.renderStatusTotals()
            self.renderCommands()
            // FR-050: the Info panel follows the list's cursor.
            self.onModelChange?(.cursor)
            self.onStateChange?()
        }
        networkList.onInfoChange = { [weak self] in self?.onModelChange?(.cursor) }
        networkList.onQuickSearchKey = { [weak self] event in self?.quickSearchKey(event) ?? false }
        networkList.onSwitchPane = { [weak self] backwards in self?.onSwitchPane?(backwards) }
        networkList.onCycleTab = { [weak self] forward in self?.onCycleTab?(forward) }
        networkList.onFocusChange = { [weak self] focused in
            self?.setActive(focused)
            if !focused { self?.closeQuickSearch() }
        }
    }

    /// FR-010: the Network list over the active tab; discovery starts now and only now (constitution 4.0.0).
    /// `discover` false (048 FR-051): a pinned computer opens; the search waits until the list shows the computers.
    func showNetwork(discover: Bool = true) {
        guard isViewLoaded else { return }
        closeQuickSearch()
        if !showsNetwork {
            showsNetwork = true
            networkTab = tabs.list.activeID
            networkFolder = model.folder
            networkList.isHidden = false
            // FR-052: what is under the list is hidden (its tooltips and clicks don't reach through).
            scrollView.isHidden = true
            ribbon.isHidden = true
            connectionsList.isHidden = true
            placeholder.isHidden = true
            networkList.start(discover: discover)
        }
        renderLocation()
        renderStatusTotals()
        renderCommands()
        onModelChange?(.cursor)
        onStateChange?()
        activate()
    }

    /// 048 FR-051: a pinned computer opens in the list, a pinned share in the tab; nothing is searched for.
    func openNetworkPin(_ pin: NetworkPin) {
        guard isViewLoaded else { return }
        activate()
        if let share = pin.share { return networkList.openPinned(share: share, of: pin.computer) }
        showNetwork(discover: false)
        networkList.openPinned(computer: pin.computer)
    }

    /// The list closes: discovery and any work stop, what it showed is forgotten, the tab shows again.
    func hideNetwork(refocus: Bool) {
        guard showsNetwork else { return }
        let focused = view.window.map { $0.firstResponder === networkList.table } ?? false
        showsNetwork = false
        networkTab = nil
        networkFolder = nil
        networkList.stop()
        networkList.isHidden = true
        scrollView.isHidden = showsRibbon || model.showsConnections
        ribbon.isHidden = !showsRibbon
        connectionsList.isHidden = !model.showsConnections
        applyRemoteMode()
        closeQuickSearch()
        renderLocation()
        renderStatusTotals()
        renderCommands()
        onModelChange?(.cursor)
        onStateChange?()
        if refocus || focused { activate() }
    }

    /// FR-030: an address typed by hand. A password in it is refused (macOS asks for it).
    func askForServerAddress() {
        guard let window = view.window, window.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.messageText = NetworkText.connectTitle
        alert.informativeText = NetworkText.connectMessage
        alert.addButton(withTitle: NetworkText.connectButton)
        alert.addButton(withTitle: L10n.tr("common.cancel"))
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        field.placeholderString = "smb://"
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self else { return }
            guard response == .alertFirstButtonReturn else { return self.activate() }
            self.connect(to: field.stringValue)
        }
    }

    /// Mounts or lists the server at `text` (FR-030).
    func connect(to text: String) {
        activate()
        switch ServerAddress.parse(text) {
        case .failure(let problem):
            model.showNotice(NetworkText.addressProblem(problem))
        case .success(let address):
            if let share = address.share {
                // A user name in the address: macOS's sign-in at once (it asks for the password).
                networkList.mount(address.url, name: share, signInTried: address.user != nil)
            } else {
                let computer = NetworkComputer(typed: address.endpoint)
                networkList.list(address.endpoint, name: address.endpoint.host, computer: computer)
            }
        }
    }
}
