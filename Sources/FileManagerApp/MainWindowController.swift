import AppKit
import BrowserCore
import SystemConfiguration

/// The main window: two equal panes side by side (FR-001), each with its own tabs (004). Holds
/// the last-used "show hidden entries" (037: each tab has its own; this is a new tab's default). 015: built from the saved session when
/// there is one, and reports every change that matters to the `SessionSaver`.
@MainActor
final class MainWindowController: NSWindowController, NSWindowDelegate, WindowCommands, TabCommands,
    CommandLineCommands, PanelCommands, FavoriteCommands, LocationCommands, GoToFolderCommands, FindCommands,
    NSMenuItemValidation,
    NSSplitViewDelegate
{
    // Internal (not private) for the app-level tests.
    let left: PaneViewController
    let right: PaneViewController
    private let splitView = NSSplitView()
    /// 037: the last-used Show Hidden Files (FR-013): the value of a new tab with no tab to take it from (FR-012).
    private(set) var showHidden = false
    /// Runs F5 copies, one at a time (003).
    let copier = CopyCoordinator()
    /// 022: F8 / ⇧F8. One file operation at a time: copy, move and delete share the busy gate.
    let deleter = DeleteCoordinator()
    /// 049: the window's running work, drawn on the panes' top lines.
    let activities = ActivityCenter()
    /// 050: archives (open, extract, archive, change); its work is a file operation (FR-116).
    lazy var archives = ArchiveCoordinator(activities: activities)
    /// 049 FR-003: the "+N more" list while it shows.
    private(set) var activityList: ActivityListPopover?
    /// The function key bar under both panes (008), and its in-memory state: shown at each
    /// launch, never remembered (FR-015); the Shift row while Shift is held in this window.
    private let functionKeyBar = FunctionKeyBarView()
    private var showFunctionKeyBar = true
    private var shiftHeld = false
    private var splitToBar: NSLayoutConstraint?
    private var splitToBottom: NSLayoutConstraint?
    /// The `flagsChanged` monitor (008 research R2): events only, no timer.
    private var modifierMonitor: Any?
    /// Holds the two panes and the terminal under them, or the viewer / editor in their place (009).
    private let mainArea = LayoutReportingView()
    /// 012: the shell and its terminal under the panes, started on first use.
    let shell = ShellSession()
    private var layout = PanelLayout()
    private var splitToTerminal: NSLayoutConstraint?
    private var splitToAreaBottom: NSLayoutConstraint?
    private var terminalHeight: NSLayoutConstraint?
    private var terminalToTop: NSLayoutConstraint?
    /// 012: drag to resize the terminal in whole rows; double-click: one row ⇄ half the window.
    private let divider = TerminalDivider()
    /// The pane that last had the keyboard (the active pane while the terminal has it).
    private var lastActivePane: PaneViewController?
    /// The folder last told to the shell, so a re-render of the same folder sends nothing (016).
    private var toldFolder: String?
    /// Keys typed into the terminal itself (012): ⌃O at the prompt, the follow's "typed" mark, and
    /// Return for bash's command mark.
    private var terminalKeyMonitor: Any?
    /// The least height the panes keep: 018's favourites bar, tab strip, path, about eight list rows,
    /// status.
    private static let minPaneHeight: CGFloat = 280
    /// The viewer or editor shown instead of the panes, and the pane that had the keyboard.
    private(set) var fileView: ViewerViewController?
    private var paneBeforeFileView: PaneViewController?
    /// 013: which side shows Far's Info or Quick View panel, and that panel.
    private var modes = PanelModes()
    /// Read by tests (what the panel shows).
    private(set) var sidePanel: SidePanelController?
    private let leftSlot = NSView()
    private let rightSlot = NSView()
    /// 013 fix: the divider's place as a share of the width. Only the user's divider drag (through
    /// the delegate) changes it; toggles and swaps put the divider back to it.
    private var split = PaneSplit()
    /// 013: coalesces the file pane's changes; one one-shot dispatch per settle, never a timer.
    private let panelGate = SettleGate<PanelKey>()
    /// The key last computed from the file pane, and how many times it re-read its rows.
    private var panelKey: PanelKey?
    private var rereadCount = 0
    /// Drops background reads that finished after a newer one started.
    private var panelToken = 0
    /// A change came while the panel was hidden (⌃O, ⌃P): refresh when it shows again.
    private var panelStale = false
    /// The Info panel's last facts, so a size update redraws without reading again.
    private var lastInfo: InfoSnapshot?
    /// Quick View's folder facts shown last (redrawn on size updates).
    private var lastFolderDetails: ItemDetails?
    /// The description file the Info panel shows (F3 / F4 open it).
    private var descriptionURL: URL?
    /// ⌥F3: the running calculation, the targets it measures, and results kept while the panel shows.
    private var sizeCancel: SizeCancel?
    private var sizeRunning: String?
    /// 049 FR-027: the running size's activity item (after 1 s) and its name.
    private var sizeActivity: ActivityID?
    private var sizeLineWait: Task<Void, Never>?
    private var sizeName = ""
    private var sizeResults: [String: SizeState] = [:]
    private lazy var computerName: String? = SCDynamicStoreCopyComputerName(nil, nil) as String?
    /// 014: observes Settings changes (UserDefaults notifications; no timer).
    private var settingsObserver: NSObjectProtocol?
    /// 015: writes the session, coalesced; this window only reports changes to it.
    private let saver: SessionSaver
    /// While the window is built from the saved session, its changes are not news.
    private var restoringSession = true
    /// 015 extension: word wrap for the next fresh viewer or editor (F2 / ⌥⌘W in either sets it).
    private var fileViewWrap = false
    /// The frame to save: the last one outside full screen.
    private var normalFrame: NSRect?
    /// The sort each side showed when last noted, so only a sort change arms a save.
    private var notedSorts: [Side: BrowserCore.SortOrder] = [:]
    /// 035: the open folders last noted per side (opening or closing one arms a save, FR-023).
    private var notedTreeOpen: [Side: [String]] = [:]
    private var notedActiveSide: Side?

    /// 017: the favourites both panes show, and the observers that redraw their headers.
    let favorites: FavoritesBook
    private var favoritesToken: Int?
    private var volumeObservers: [NSObjectProtocol] = []
    /// 018: the one favourites bar above both panes; it acts on the focused pane.
    private let favoritesBar = FavoritesBarView()
    /// 029: Find File (⌥F7): the sheet, its one search and the last query (in memory only).
    private lazy var finder = makeFinder()
    /// 030: the saved connections and the ones in use (owned by the app delegate, closed at quit).
    let connections: ConnectionManager
    /// 030: the sheets that answer `ssh`'s questions.
    private lazy var prompts = ConnectionPrompts(window: window)
    /// 030: F3 on server files (temporary copies).
    private lazy var remoteFiles = RemoteCoordinator(connections: connections)
    /// 030 US2: F5 / F6 to and from servers.
    private lazy var transfers: RemoteTransferCoordinator = {
        let coordinator = RemoteTransferCoordinator(connections: connections)
        coordinator.onBusyChange = { [weak self] in self?.refreshFunctionKeyBar() }
        return coordinator
    }()
    /// 031: the server commands behind the right-click menu and its keys.
    private lazy var servers: ServerActions = {
        let actions = ServerActions(connections: connections)
        actions.window = { [weak self] in self?.window }
        actions.otherPane = { [weak self] pane in self?.other(than: pane) }
        actions.onBusyChange = { [weak self] in self?.refreshFunctionKeyBar() }
        actions.edit = { [weak self] url, pane in self?.editRemoteFile(url, from: pane) }
        return actions
    }()
    /// 031: an F4 upload is running (a save while it runs uploads again after it).
    private var editUploads: Set<URL> = []
    /// Copies saved again while their upload ran: uploaded once more when it ends (else that save never reached
    /// the server; 030 follow-up).
    private var editUploadsAgain: Set<URL> = []
    /// 030 follow-up (FR-109): the file promises of server tabs' drags to other apps.
    private lazy var promises: RemoteFilePromises = {
        let promises = RemoteFilePromises()
        promises.run = { [weak self] entries, folder, finished in
            guard let self else { return finished(L10n.tr("sftp.error.failed", entries.first?.name ?? "")) }
            self.runPromisedDownload(entries, into: folder, finished: finished)
        }
        return promises
    }()
    /// 050 FR-026: the file promises of open archives' drags to other apps (extracted only when one asks).
    lazy var archivePromises: ArchiveFilePromises = {
        let promises = ArchiveFilePromises()
        promises.run = { [weak self] items, folder, finished in
            guard let self else { return finished(L10n.tr("arc.error.cantRead", items.first?.lastPathComponent ?? "")) }
            self.archives.extractPromised(items, into: folder, finished: finished)
        }
        return promises
    }()
    /// 050: the mouse-down event of the last drag refused at its start (one beep per drag, not per item).
    var lastRefusedDragEvent: NSEvent?
    /// 050: the archive file a drop last hovered and what its first bytes said (one read per row, not per move).
    var lastDropArchive: (url: URL, facts: ArchiveKeyFacts?)?
    /// 030 follow-up (FR-112): the refusal notice already shown during this hover.
    var lastDropNotice: String?
    /// 030: the open connection sheet.
    private(set) var connectionSheet: ConnectionSheet?
    /// 030 FR-068: the connect each pane started and still waits for (Esc cancels it).
    fileprivate var pendingConnects: [ObjectIdentifier: ConnectionID] = [:]
    private var connectionsToken: Int?
    /// 037 FR-030: the title bar's Settings gear.
    let settingsAccessory = MainWindowController.makeSettingsAccessory()

    /// `session`: what to restore (nil: the first-launch state of 001 FR-005 / 004 FR-006).
    /// `window`: the window to use (the app-level tests pass one that is never shown); nil makes the usual one.
    /// 045: every main window, so the pictures any of them shows are kept (tests run several at once).
    static let live = NSHashTable<MainWindowController>.weakObjects()

    /// 045 FR-005: the folders whose pictures are still shown.
    private var pictureFolders: Set<String>?

    init(session: SessionState?, saver: SessionSaver, favorites: FavoritesBook, connections: ConnectionManager,
         window givenWindow: NSWindow? = nil) {
        self.saver = saver
        self.favorites = favorites
        self.connections = connections
        let home = FileManager.default.homeDirectoryForCurrentUser
        showHidden = session?.showHidden ?? false
        fileViewWrap = session?.fileViewWrap ?? false
        func pane(_ side: Side) -> PaneViewController {
            let model = PaneModel(side: side, startFolder: home, showHidden: session?.showHidden ?? false)
            guard let saved = session?.pane(side) else {
                return PaneViewController(tabs: PaneTabs(model: model), favorites: favorites)
            }
            return PaneViewController(tabs: PaneTabs(model: model, tabs: saved.tabs.map(\.tabState),
                                                     activeIndex: saved.activeIndex), favorites: favorites)
        }
        left = pane(.left)
        right = pane(.right)
        if let session { split = PaneSplit(fraction: session.splitFraction) }

        let window = givenWindow ?? NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1100, height: 680),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false)
        window.title = "AFile Manager"
        window.minSize = NSSize(width: 520, height: 300)
        // 015 restores the frame from its own session file: no AppKit autosave or state restoration.
        window.isRestorable = false
        // Tabs are per pane and drawn by the app (004 research R1), not system window tabs.
        window.tabbingMode = .disallowed
        super.init(window: window)
        Self.live.add(self)
        window.delegate = self
        // 037 FR-030: the Settings gear at the title bar's trailing end (also in full screen's title bar).
        window.addTitlebarAccessoryViewController(settingsAccessory)

        splitView.isVertical = true
        splitView.dividerStyle = .thin
        // 013: each side is a fixed slot; a panel is shown inside its side's slot over the pane,
        // so the split view's arrangement (and its divider) never changes.
        for (slot, pane) in [(leftSlot, left), (rightSlot, right)] {
            Self.pin(pane.view, in: slot)
            splitView.addArrangedSubview(slot)
        }
        // Above the labels' compression resistance (250): a long path or a panel's content never
        // moves the divider; equal on both sides, so a window resize keeps the proportion.
        splitView.setHoldingPriority(.defaultLow + 10, forSubviewAt: 0)
        splitView.setHoldingPriority(.defaultLow + 10, forSubviewAt: 1)
        splitView.delegate = self
        applySplit()
        window.contentView = makeContent()

        // 048: one set of network records for both panes; the file is read on first use.
        let places = SavedPlacesBook(folder: connections.book.folder)
        for pane in [left, right] {
            pane.networkList.book = places
            pane.onSwitchPane = { [weak self, unowned pane] _ in self?.switchPane(from: pane) }
            pane.onOpenInOtherPane = { [weak self, unowned pane] folder in
                self?.other(than: pane).model.open(folder: folder)
            }
            pane.onSwapPanes = { [weak self] in self?.swapPanes() }
            pane.onFindFile = { [weak self] in self?.findFileCommand(nil) }
            pane.onCopy = { [weak self, unowned pane] in self?.copy(from: pane) }
            pane.onCopyItems = { [weak self, unowned pane] items in self?.copy(items, from: pane) }
            pane.onMove = { [weak self, unowned pane] in self?.copy(pane.model.commandEntries.map(\.url), from: pane, kind: .move) }
            pane.onMoveItems = { [weak self, unowned pane] items in self?.copy(items, from: pane, kind: .move) }
            pane.onRename = { [weak self, unowned pane] url in self?.rename(url, in: pane) }
            pane.onDelete = { [weak self, unowned pane] items, mode in self?.delete(items, mode: mode, from: pane) }
            pane.onServerCommand = { [weak self, unowned pane] command, entries in
                self?.serverCommand(command, entries, in: pane)
            }
            pane.onView = { [weak self] url in self?.openViewer(url) }
            pane.onEdit = { [weak self] url in self?.openEditor(url) }
            pane.canStartCopy = { [weak self] in
                guard let self else { return false }
                return !self.fileOperationBusy && self.window?.attachedSheet == nil
            }
            // 016 (Far): the shell follows the active pane's folder and Tab / click / ⌘U.
            pane.onStateChange = { [weak self, unowned pane] in
                self?.refreshFunctionKeyBar()
                self?.tellShell(about: pane)
            }
            pane.onBecameActive = { [weak self, unowned pane] in
                self?.lastActivePane = pane
                self?.noteActiveSide(pane.model.side)
                self?.tellShell(about: pane)
            }
            pane.onTabsChange = { [weak self] in
                self?.noteSessionChange()
                // 045: pictures no tab shows any more go.
                self?.relieveMemory()
                // 030: a connection stays open while a tab shows it, and ends with the last one (FR-003).
                self?.syncConnections()
            }
            pane.commandLineHasText = { [weak self] in self?.shell.lineHasText ?? false }
            pane.table.onCommandLineKey = { [weak self, unowned pane] event in
                self?.commandLineKey(event, in: pane) ?? false
            }
            pane.table.onPaste = { [weak self] in self?.pasteIntoCommandLine() }
            pane.onNewTab = { [weak self, unowned pane] in self?.newTab(in: pane) }
            // 037: a tab's Show Hidden Files is remembered as the window's default for new tabs (FR-012, FR-013).
            pane.tabs.onHiddenToggled = { [weak self] on in self?.noteHiddenUsed(on) }
            // 035: the other pane as a tree target (FR-014, FR-016).
            pane.otherTreeNeedsFolder = { [weak self, unowned pane] in
                guard let self else { return false }
                let other = self.other(than: pane).model
                return other.showsTree && other.treeCopyTarget == nil
            }
            pane.onSendHere = { [weak self, unowned pane] folder, kind in self?.sendHere(into: folder, in: pane, kind: kind) }
            pane.canSendHere = { [weak self, unowned pane] in
                guard let self else { return false }
                let other = self.other(than: pane)
                return !other.model.commandEntries.isEmpty && !other.model.showsRemote && (pane.canStartCopy?() ?? false)
            }
            pane.onModelChange = { [weak self, unowned pane] change in
                self?.paneChanged(pane, change)
                self?.noteModelChange(pane, change)
            }
            pane.onPanel = { [weak self] kind in self?.togglePanel(kind) }
            // 023: the status bar adds a folder's size only when ⌥F3 / the Info panel already found it.
            pane.knownFolderBytes = { [weak self] url in self?.knownFolderBytes(url) }
            pane.onHeaderChange = { [weak self] in self?.renderFavoritesBar() }
            // 029: Search again on a Found tab (its info line, or ⌘R).
            pane.onSearchAgain = { [weak self] list in self?.finder.searchAgain(list) }
            pane.canSearchAgain = { [weak self] in
                guard let self, let window = self.window else { return false }
                return window.attachedSheet == nil && self.fileView == nil && !self.finder.isActive
            }
            // 017: a favourite in a new tab (004's limit: nothing opens when the pane is full).
            pane.onOpenInNewTab = { [unowned pane] folder in
                if pane.tabs.newTab() { pane.model.open(folder: folder) }
            }
            pane.onCycleTab = { [weak self, unowned pane] forward in
                guard self?.fileOperationBusy == false else { return }
                pane.tabs.cycle(forward: forward)
            }
            configureTabBar(of: pane)
            configureDrops(of: pane)
            // 030: server folders come from the connections; the pane asks the window to connect.
            pane.model.remoteSource = connections
            pane.remoteHost = self
        }
        left.table.nextKeyView = right.table
        right.table.nextKeyView = left.table
        window.initialFirstResponder = left.table

        copier.onBusyChange = { [weak self] in self?.refreshFunctionKeyBar() }
        configureArchives()
        deleter.onBusyChange = { [weak self] in self?.refreshFunctionKeyBar() }
        configureActivities()
        configureFavoritesBar()
        observeFavorites()
        observeConnections()
        watchModifiers()
        configureShell()
        observeSettings()
        applyNameSettings()

        window.center()
        if let frame = session?.windowFrame { placeWindow(frame) }
        normalFrame = window.frame
        window.contentView?.layoutSubtreeIfNeeded()
        applySplit()

        if let session {
            // Each pane shows its active tab as 004 shows a tab again (fallback, cursor by name).
            left.tabs.showRestored()
            right.tabs.showRestored()
            restoreLayout(session)
        } else {
            left.model.start()
            right.model.start()
        }
        for pane in [left, right] { notedSorts[pane.model.side] = pane.model.sort }
        notedActiveSide = activePane.model.side
        restoringSession = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        restoreFocus()
    }

    /// The keyboard at launch: the active pane, or the terminal when the panes were saved hidden
    /// (⌃O). No shell starts until a key is typed there (012: nothing runs on launch).
    func restoreFocus() {
        if layout.panesHidden {
            window?.makeFirstResponder(shell.terminal)
        } else {
            activePane.activate()
        }
    }

    func windowWillClose(_ notification: Notification) {
        // 015: the session is written before anything is torn down.
        saver.flush()
        // 029: a running search is cancelled without asking.
        cancelFind()
        stopSizeCalculation(record: false)
        panelGate.reset()
        left.model.stop()
        right.model.stop()
        if let modifierMonitor { NSEvent.removeMonitor(modifierMonitor) }
        modifierMonitor = nil
        if let terminalKeyMonitor { NSEvent.removeMonitor(terminalKeyMonitor) }
        terminalKeyMonitor = nil
        if let settingsObserver { NotificationCenter.default.removeObserver(settingsObserver) }
        settingsObserver = nil
        if let favoritesToken { favorites.removeObserver(favoritesToken) }
        favoritesToken = nil
        for observer in volumeObservers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        volumeObservers = []
        shell.stop()
        // 030: open prompts answer Cancel, the download stops, copies go, and every connection ends.
        prompts.cancelAll()
        remoteFiles.cancelAll()
        transfers.stop()
        servers.stopSize()
        SSHTerminalWindow.closeAll()
        if let connectionsToken { connections.book.removeObserver(connectionsToken) }
        connectionsToken = nil
        connections.closeAll()
    }

    // MARK: Settings (014)

    /// Every in-process defaults write posts `didChangeNotification`; the settings are read again and
    /// the terminal applies only what changed. A new row height re-lays out the same number of rows.
    private func observeSettings() {
        settingsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.applySettings() }
        }
    }

    private func applySettings() {
        // 043: Settings › Appearance (a no-op unless its keys changed).
        Theme.apply()
        applyNameSettings()
        let settings = TerminalSettingsStore.load(from: UserDefaults.standard)
        guard shell.terminal.apply(settings) else { return }
        applyLayout()
    }

    /// 025: Show file extensions in names, for both panes (and so every tab); a no-op when unchanged.
    private func applyNameSettings() {
        let on = GeneralSettingsStore.showFileExtensions(in: UserDefaults.standard)
        left.showsExtensions = on
        right.showsExtensions = on
    }

    /// View › Show File Extensions (025): flips the same preference Settings › General shows; the
    /// defaults notification then redraws both panes and the Settings checkbox.
    @objc func toggleFileExtensions(_ sender: Any?) {
        let on = GeneralSettingsStore.showFileExtensions(in: UserDefaults.standard)
        GeneralSettingsStore.setShowFileExtensions(!on, in: UserDefaults.standard)
        applyNameSettings()
    }

    // MARK: - Function key bar (008)

    /// The panes (or the viewer) over the bar; hiding the bar gives its height to them.
    private func makeContent() -> NSView {
        let content = NSView()
        mainArea.translatesAutoresizingMaskIntoConstraints = false
        splitView.translatesAutoresizingMaskIntoConstraints = false
        functionKeyBar.translatesAutoresizingMaskIntoConstraints = false
        let terminal = shell.terminal
        terminal.translatesAutoresizingMaskIntoConstraints = false
        divider.translatesAutoresizingMaskIntoConstraints = false
        favoritesBar.translatesAutoresizingMaskIntoConstraints = false
        mainArea.addSubview(favoritesBar)
        mainArea.addSubview(splitView)
        mainArea.addSubview(divider)
        mainArea.addSubview(terminal)
        mainArea.onLayout = { [weak self] in self?.applyLayout() }
        content.addSubview(mainArea)
        content.addSubview(functionKeyBar)
        let toBar = mainArea.bottomAnchor.constraint(equalTo: functionKeyBar.topAnchor)
        let toBottom = mainArea.bottomAnchor.constraint(equalTo: content.bottomAnchor)
        // 012: the panes over the terminal (at least its prompt row); ⌃O lets the terminal fill it.
        splitToTerminal = splitView.bottomAnchor.constraint(equalTo: divider.topAnchor)
        splitToAreaBottom = splitView.bottomAnchor.constraint(equalTo: mainArea.bottomAnchor)
        terminalHeight = terminal.heightAnchor.constraint(equalToConstant: terminal.rowHeight + 4)
        terminalToTop = terminal.topAnchor.constraint(equalTo: mainArea.topAnchor)
        NSLayoutConstraint.activate([
            // 018: the favourites bar spans both panes, above them; it hides with them.
            favoritesBar.topAnchor.constraint(equalTo: mainArea.topAnchor),
            favoritesBar.leadingAnchor.constraint(equalTo: mainArea.leadingAnchor),
            favoritesBar.trailingAnchor.constraint(equalTo: mainArea.trailingAnchor),
            favoritesBar.heightAnchor.constraint(equalToConstant: FavoritesBarView.height),
            splitView.topAnchor.constraint(equalTo: favoritesBar.bottomAnchor),
            splitView.leadingAnchor.constraint(equalTo: mainArea.leadingAnchor),
            splitView.trailingAnchor.constraint(equalTo: mainArea.trailingAnchor),
            splitToTerminal!,
            terminalHeight!,
            divider.leadingAnchor.constraint(equalTo: mainArea.leadingAnchor),
            divider.trailingAnchor.constraint(equalTo: mainArea.trailingAnchor),
            divider.bottomAnchor.constraint(equalTo: terminal.topAnchor),
            divider.heightAnchor.constraint(equalToConstant: TerminalDivider.thickness),
            terminal.leadingAnchor.constraint(equalTo: mainArea.leadingAnchor, constant: 4),
            terminal.trailingAnchor.constraint(equalTo: mainArea.trailingAnchor),
            terminal.bottomAnchor.constraint(equalTo: mainArea.bottomAnchor),
            mainArea.topAnchor.constraint(equalTo: content.topAnchor),
            mainArea.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            mainArea.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            functionKeyBar.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            functionKeyBar.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            functionKeyBar.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            functionKeyBar.heightAnchor.constraint(equalToConstant: FunctionKeyBarView.height),
            toBar,
        ])
        splitToBar = toBar
        splitToBottom = toBottom
        return content
    }

    private func setFunctionKeyBarShown(_ shown: Bool) {
        if shown != showFunctionKeyBar { noteSessionChange() }
        showFunctionKeyBar = shown
        functionKeyBar.isHidden = !shown
        if shown {
            splitToBottom?.isActive = false
            splitToBar?.isActive = true
        } else {
            splitToBar?.isActive = false
            splitToBottom?.isActive = true
        }
        refreshFunctionKeyBar()
    }

    /// Recomputes the seven cells from the active pane (FR-012). Cheap: the bar redraws only
    /// when a cell changed.
    private func refreshFunctionKeyBar() {
        // 037: a server tab's ⓘ follows the same "can start" rule as its keys (busy, sheet).
        left.renderCommands()
        right.renderCommands()
        guard showFunctionKeyBar else { return }
        // The viewer's and editor's own keys while they are shown (Norton Commander).
        if let fileView {
            functionKeyBar.update(fileView.functionKeyCells)
            return
        }
        let pane: PaneViewController? = left.isActive ? left : (right.isActive ? right : nil)
        // 030 US3: the Connections tab has its own row (FR-023).
        if let pane, pane.model.showsConnections {
            functionKeyBar.update(FunctionKeyBar.connectionCells(shift: shiftHeld, available: pane.connectionsList.availableKeys,
                                                                 canAct: window?.attachedSheet == nil))
            return
        }
        // 048 FR-040: the Network list has its own row.
        if let pane, pane.showsNetwork {
            functionKeyBar.update(FunctionKeyBar.networkCells(shift: shiftHeld, available: pane.networkList.browser.availableKeys,
                                                              canAct: window?.attachedSheet == nil))
            return
        }
        var context = pane?.functionKeyContext ?? .none
        // 030 FR-074: F5 reads Upload on a local tab facing a connected server tab.
        if let pane { context.otherRemoteConnected = other(than: pane).model.remoteConnected }
        functionKeyBar.update(FunctionKeyBar.cells(shift: shiftHeld, context: context))
    }

    /// Shift shows the Shift row (FR-004): only `flagsChanged` events for this window, while it is
    /// key. The event always goes on to the list (006 ends a Shift-click range on it).
    private func watchModifiers() {
        modifierMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            let shift = event.modifierFlags.contains(.shift)
            let number = event.windowNumber
            MainActor.assumeIsolated {
                guard let self, let window = self.window, window.isKeyWindow, number == window.windowNumber else { return }
                self.setShift(shift)
            }
            return event
        }
    }

    private func setShift(_ held: Bool) {
        guard held != shiftHeld else { return }
        shiftHeld = held
        refreshFunctionKeyBar()
    }

    /// cmdr's stuck-Shift bug: the bar returns to the plain row when the window stops being key…
    func windowDidResignKey(_ notification: Notification) {
        setShift(false)
        refreshFunctionKeyBar()
    }

    /// …and reads the modifier state once when it becomes key again.
    func windowDidBecomeKey(_ notification: Notification) {
        setShift(NSEvent.modifierFlags.contains(.shift))
        refreshFunctionKeyBar()
        // 028: a branch may have changed in another app.
        left.refreshGitBranches()
        right.refreshGitBranches()
    }

    func windowWillBeginSheet(_ notification: Notification) {
        // The sheet is attached after this returns; refresh on the next turn of the main queue.
        Task { @MainActor [weak self] in self?.refreshFunctionKeyBar() }
    }

    func windowDidEndSheet(_ notification: Notification) {
        refreshFunctionKeyBar()
    }

    @objc func toggleFunctionKeyBar(_ sender: Any?) {
        setFunctionKeyBarShown(!showFunctionKeyBar)
    }

    @objc func hideFunctionKeyBar(_ sender: Any?) {
        setFunctionKeyBarShown(false)
    }

    private func other(than pane: PaneViewController) -> PaneViewController {
        pane === left ? right : left
    }

    /// The pane the keyboard is in (the left one until a pane takes focus).
    private var activePane: PaneViewController {
        if right.isActive { return right }
        if left.isActive { return left }
        let last = lastActivePane ?? left
        // 013: a side covered by a panel is never the active pane; the file pane is.
        if let side = modes.panelSide, last.model.side == side { return pane(on: side.other) }
        return last
    }

    // MARK: - Commands

    /// F5 (003 FR-001, 006 FR-013): the selection of `source`, else its cursor item, into the
    /// folder the other pane shows, which is the other pane's active tab (004 FR-031).
    private func copy(from source: PaneViewController) {
        copy(source.model.commandEntries.map(\.url), from: source)
    }

    /// Copies (or, F6, moves) `urls` (items of `source`) into the folder the other pane shows. A move
    /// from here (F6, File › Move…, Move… in the context menu) opens the "Move or copy" form (021).
    private func copy(_ urls: [URL], from source: PaneViewController, kind: TransferKind = .copy) {
        let destination = other(than: source)
        // 050 FR-020 / FR-060: out of an open archive (extract), or into one (add).
        if source.model.archiveRef != nil || destination.model.archiveRef != nil {
            return archiveTransfer(urls, from: source, to: destination, move: kind == .move)
        }
        // 030 US2: a server on either side.
        if source.model.showsRemote || destination.model.showsRemote {
            return remoteTransfer(urls, from: source, to: destination, move: kind == .move)
        }
        // 029: a Found tab as the destination stands for its search root. 035: a tree's one folder (FR-014).
        guard window != nil, !urls.isEmpty else { return }
        guard let folder = destination.transferFolder else {
            if destination.model.showsTree { source.model.showNotice(TreeText.chooseOneFolder) }
            return
        }
        copy(urls, from: source, into: folder, kind: kind)
    }

    /// F5 / F6 / Copy Here / Move Here: `urls` of `source` into `folder` (035: from a tree with its context).
    private func copy(_ urls: [URL], from source: PaneViewController, into folder: URL, kind: TransferKind) {
        guard let window, !urls.isEmpty else { return }
        let destination = other(than: source)
        var sources = urls
        var found: FoundTransferContext?
        // 035 FR-013: from a tree, each marked folder once; the dialog offers to keep the items' folders.
        let tree = source.model.showsTree ? treeContext(urls, in: source) : nil
        if let tree { sources = tree.sources }
        if let list = source.model.found {
            // 029 FR-026: sources inside another selected found folder come with it; same names are numbered.
            let folders = Set(source.model.rows.compactMap(\.entry).filter { $0.kind.isFolderLike }.map(\.url))
            let pruned = FoundTransfer.pruneNested(urls, isFolder: { folders.contains($0) })
            sources = pruned.kept
            let spans = FoundTransfer.spansFolders(sources)
            let folderCount = Set(sources.map { $0.deletingLastPathComponent().standardizedFileURL.path }).count
            found = FoundTransferContext(
                fromLine: spans ? FindText.transferFrom(items: sources.count, folders: folderCount,
                                                        root: FindText.rootText(list.roots)) : nil,
                nestedNote: pruned.inside > 0 ? FindText.transferNested(pruned.inside) : nil,
                numbering: spans)
        }
        guard !sources.isEmpty else { return }
        copier.start(sources: sources, into: folder, kind: kind, offersCopy: kind == .move, found: found,
                     tree: tree?.context,
                     panes: CopyCoordinator.Panes(source: source.model, destination: destination.model,
                                                  refocus: { [weak source] in source?.activate() }),
                     window: window, finished: afterTransfer(in: source, items: sources))
    }

    /// 035: a tree's items as transfer sources: the covered set (each marked folder once), each with its folder
    /// relative to the root, and the From line when they come from several folders.
    private func treeContext(_ urls: [URL], in pane: PaneViewController) -> (sources: [URL], context: TreeTransferContext)? {
        let model = pane.model
        guard model.showsTree, let root = model.folder else { return nil }
        let wanted = Set(urls.map(FolderTree.key))
        let entries = TreeRules.covered(model.rows.compactMap(\.entry).filter { wanted.contains(FolderTree.key($0.url)) })
        guard !entries.isEmpty else { return nil }
        let relative = entries.map { TreeRules.relativeFolder(of: $0.identity) }
        let folders = Set(relative).count
        let from = folders > 1 ? FindText.transferFrom(items: entries.count, folders: folders,
                                                       root: FindText.abbreviate(root.standardizedFileURL.path,
                                                                                 home: CloudDrives.userHome)) : nil
        return (entries.map(\.url), TreeTransferContext(relativeFolders: relative, fromLine: from))
    }

    /// 035 FR-016: Copy Here / Move Here from Other Panel: the other pane's items (its selection, else its cursor
    /// item) into `folder` of `pane`'s tree.
    private func sendHere(into folder: URL, in pane: PaneViewController, kind: TransferKind) {
        let source = other(than: pane)
        guard !fileOperationBusy, window?.attachedSheet == nil, !source.model.showsRemote else { return }
        copy(source.model.commandEntries.map(\.url), from: source, into: folder, kind: kind)
    }

    /// 006's deselection, and 029 FR-028: a Found tab drops what is gone once the operation ends.
    private func afterTransfer(in pane: PaneViewController, items: [URL]) -> CopyCoordinator.Finished? {
        let deselect = deselecter(in: pane, items: items)
        guard pane.model.showsFound else { return deselect }
        return { [weak pane] outcome in
            deselect?(outcome)
            if case .declined = outcome { return }
            pane?.tabs.pruneFound()
        }
    }

    // MARK: - 049 Activity line

    private func configureActivities() {
        activities.onChange = { [weak self] in
            guard let self else { return }
            self.left.renderActivity()
            self.right.renderActivity()
            self.activityList?.refresh()
            DockProgress.shared.refresh()
        }
        activities.onAnnounce = { text in
            NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [
                .announcement: text, .priority: NSAccessibilityPriorityLevel.medium.rawValue,
            ])
        }
        activities.onResult = { [weak self] sides, text, lifetime in
            guard let self else { return }
            for side in sides { self.pane(on: side).model.showNotice(text, lasting: lifetime) }
        }
        for pane in [left, right] {
            pane.activities = activities
            pane.onActivityMore = { [weak self] anchor in self?.showActivityList(from: anchor) }
            pane.isFileOperationBusy = { [weak self] in self?.fileOperationBusy ?? false }
            pane.onFileOperationBusy = { [weak self] pane in self?.noteBusy(in: pane) }
        }
        copier.activities = activities
        transfers.activities = activities
        servers.activities = activities
        remoteFiles.activities = activities
        deleter.activities = activities
        DockProgress.shared.add(activities)
    }

    /// FR-007: the sides work between `source` and `destination` shows on.
    func sides(_ panes: PaneViewController...) -> Set<Side> { Set(panes.map(\.model.side)) }

    private func showActivityList(from anchor: NSView) {
        if let list = activityList, list.isShown { return list.close() }
        let list = ActivityListPopover(center: activities)
        list.onClose = { [weak self, weak list] in
            if self?.activityList === list { self?.activityList = nil }
        }
        activityList = list
        list.show(relativeTo: anchor)
    }

    /// FR-030: a file operation runs: say which, instead of starting another.
    func noteBusy(in pane: PaneViewController) {
        let running = activities.items.last { [.copy, .move, .trash, .delete, .upload, .download, .serverOperation].contains($0.kind) }
        pane.model.showNotice(running.map { ActivityText.busy($0.text) } ?? RemoteText.transferBusy)
    }

    /// A copy, move or delete is open or running.
    var fileOperationBusy: Bool {
        copier.isBusy || deleter.isBusy || remoteFiles.isBusy || transfers.isBusy || servers.isBusy || archives.isBusy
    }

    /// 030 US2 (FR-033, FR-037, FR-080): F5 / F6 between a server tab and a local folder, or F6 between two tabs
    /// of one server. Copies between servers are refused (Clarifications).
    private func remoteTransfer(_ urls: [URL], from source: PaneViewController, to destination: PaneViewController,
                                move: Bool) {
        guard let window, !urls.isEmpty else { return }
        if transfers.isBusy { return source.model.showNotice(RemoteText.transferBusy) }
        let sourceRef = source.model.remote
        let destinationRef = destination.model.remote
        for (pane, ref) in [(source, sourceRef), (destination, destinationRef)] where ref != nil && !pane.model.remoteConnected {
            return source.model.showNotice(RemoteText.message(.connectionLost, connections.context(ref!.connection)))
        }
        if let sourceRef, let destinationRef {
            // 031: F5 between two tabs of one server copies on the server (`cp -R`, needs a shell).
            if !move, sourceRef.connection == destinationRef.connection,
               connections.shell(sourceRef.connection) == .available {
                let entries = source.model.rows.compactMap(\.entry).filter { urls.contains($0.url) }
                return servers.copyOnServer(entries, from: source, to: destination)
            }
            guard move, sourceRef.connection == destinationRef.connection else {
                return source.model.showNotice(L10n.tr(move ? "sftp.move.acrossConnections" : "sftp.copy.betweenServers"))
            }
            guard let connection = connections.connection(sourceRef.connection) else { return }
            let entries = source.model.rows.compactMap(\.entry).filter { urls.contains($0.url) }
            transfers.moveOnServer(entries, to: destinationRef, connection: connection, window: window,
                                   sourcePane: source.model) { [weak self] outcome in
                self?.afterRemoteTransfer(outcome, source: source, destination: destination)
            }
            return
        }
        if let sourceRef {
            // Download: into the local folder the other pane shows.
            guard let folder = destination.model.showsTree ? destination.transferFolder : destination.model.folder,
                  let connection = connections.connection(sourceRef.connection)
            else { return source.model.showNotice(RemoteText.notOnServer) }
            let entries = source.model.rows.compactMap(\.entry).filter { urls.contains($0.url) }
            guard !entries.isEmpty else { return }
            let request = RemoteTransferCoordinator.Request(direction: .download, move: move, connection: connection,
                                                            remoteFolder: sourceRef, localFolder: folder, localSources: [],
                                                            remoteSources: entries)
            transfers.start(request, window: window, sourcePane: source.model, sides: sides(source, destination)) { [weak self] outcome in
                self?.afterRemoteTransfer(outcome, source: source, destination: destination)
            }
        } else if let destinationRef, let connection = connections.connection(destinationRef.connection) {
            // Upload: local items into the server folder the other pane shows.
            let local = urls.filter(\.isFileURL)
            guard let first = local.first else { return }
            let request = RemoteTransferCoordinator.Request(direction: .upload, move: move, connection: connection,
                                                            remoteFolder: destinationRef,
                                                            localFolder: source.model.folder ?? first.deletingLastPathComponent(),
                                                            localSources: local, remoteSources: [])
            transfers.start(request, window: window, sourcePane: source.model, sides: sides(source, destination)) { [weak self] outcome in
                self?.afterRemoteTransfer(outcome, source: source, destination: destination)
            }
        }
    }

    /// FR-041: both panes re-list (the destination with the cursor on what landed); the source deselects what
    /// was done.
    private func afterRemoteTransfer(_ outcome: RemoteTransferCoordinator.Outcome, source: PaneViewController,
                                     destination: PaneViewController) {
        source.model.deselect(names: outcome.finishedNames)
        destination.model.refresh(placingCursorOn: outcome.landedName)
        if source !== destination { source.model.refresh() }
        if source.model.showsFound { source.tabs.pruneFound() }
        source.activate()
        refreshFunctionKeyBar()
    }

    /// F8 / ⇧F8 (022): `items` of `pane` to the Trash or deleted, after the confirmation. Afterwards the
    /// pane deselects what is gone, re-reads with the cursor on the nearest remaining row (FR-012), and
    /// the other pane re-reads when it shows the same folder.
    private func delete(_ items: [DeleteItem], mode: DeleteMode, from pane: PaneViewController) {
        if pane.model.archiveRef != nil { return archives.delete(in: pane) }
        if pane.model.showsFound { return deleteFound(items, mode: mode, from: pane) }
        if pane.model.showsTree { return deleteFromTree(items, mode: mode, from: pane) }
        guard let window, !fileOperationBusy, let first = items.first else { return }
        let model = pane.model
        let folder = first.url.deletingLastPathComponent()
        let oldRows = model.rows
        let oldCursor = model.cursor
        let shownFolder = model.folder?.standardizedFileURL.path
        deleter.start(items: items, mode: mode, folder: folder, window: window, side: pane.model.side,
                      refocus: { [weak pane] in pane?.activate() }) { [weak self, weak pane] summary in
            guard let self, let pane else { return }
            let model = pane.model
            let names = summary.removed.map(\.lastPathComponent)
            if model.folder?.standardizedFileURL.path == shownFolder {
                model.deselect(names: names)
                model.refresh(placingCursorOn: DeleteRules.cursorName(rows: oldRows, cursor: oldCursor,
                                                                      removing: Set(names)))
                if summary.isCleanSuccess { model.showNotice(DeleteText.notice(summary)) }
            }
            let other = self.other(than: pane).model
            if other.folder?.standardizedFileURL.path == folder.standardizedFileURL.path { other.refresh() }
        }
    }

    /// 035: F8 / ⇧F8 in a tree: each marked folder once, items from any open folders, each shown with its folder
    /// relative to the root (029's form); the tree reads its folders again afterwards.
    private func deleteFromTree(_ items: [DeleteItem], mode: DeleteMode, from pane: PaneViewController) {
        guard let window, !fileOperationBusy, let root = pane.model.folder else { return }
        let folders = Set(items.filter { $0.kind == .folder }.map(\.url))
        let kept = Set(FoundTransfer.pruneNested(items.map(\.url), isFolder: { folders.contains($0) }).kept)
        let remaining = items.filter { kept.contains($0.url) }
        guard !remaining.isEmpty else { return }
        let identities = pane.model.identities(of: remaining.map(\.url))
        deleter.start(items: remaining, mode: mode, folder: root, relativeFolder: { url in
            TreeRules.deletePrefix(of: url, root: root)
        }, window: window, side: pane.model.side, refocus: { [weak pane] in pane?.activate() }) { [weak self, weak pane] summary in
            guard let pane else { return }
            pane.model.deselect(names: identities)
            pane.model.refresh()
            if summary.isCleanSuccess { pane.model.showNotice(DeleteText.notice(summary)) }
            guard let self else { return }
            let other = self.other(than: pane).model
            let touched = Set(summary.removed.map { $0.deletingLastPathComponent().standardizedFileURL.path })
            if let shown = other.folder?.standardizedFileURL.path, touched.contains(shown) { other.refresh() }
        }
    }

    /// 029 FR-027: F8 / ⇧F8 on a Found tab: items inside another selected found folder come with it, the list
    /// shows each item's folder, F8 across cloud drives is refused, and deleted items leave the tab.
    private func deleteFound(_ items: [DeleteItem], mode: DeleteMode, from pane: PaneViewController) {
        guard let window, !fileOperationBusy, let list = pane.model.found else { return }
        let folders = Set(items.filter { $0.kind == .folder }.map(\.url))
        let kept = Set(FoundTransfer.pruneNested(items.map(\.url), isFolder: { folders.contains($0) }).kept)
        let remaining = items.filter { kept.contains($0.url) }
        guard !remaining.isEmpty else { return }
        if mode == .trash, let refusal = FoundTransfer.deleteRefusal(remaining) {
            pane.model.showNotice(refusal)
            return
        }
        deleter.start(items: remaining, mode: mode, folder: list.roots.searchRoot,
                      relativeFolder: { list.relativeFolder(of: $0) }, window: window, side: pane.model.side,
                      refocus: { [weak pane] in pane?.activate() }) { [weak self, weak pane] summary in
            guard let pane else { return }
            pane.tabs.pruneFound()
            if summary.isCleanSuccess { pane.model.showNotice(DeleteText.notice(summary)) }
            // The other pane re-reads when it shows a folder something was deleted from.
            guard let self else { return }
            let other = self.other(than: pane).model
            let touched = Set(summary.removed.map { $0.deletingLastPathComponent().standardizedFileURL.path })
            if let shown = other.folder?.standardizedFileURL.path, touched.contains(shown) { other.refresh() }
        }
    }

    /// After a copy, the pane the items came from deselects what finished (006 FR-014,
    /// FileManager): everything on completion and on failure, only the finished items after a
    /// cancel; only while it still shows the items' folder.
    private func deselecter(in pane: PaneViewController?, items: [URL]) -> CopyCoordinator.Finished? {
        // 035: a tree deselects by identity (items from many folders), while it still shows the same root.
        if let pane, pane.model.showsTree {
            let root = pane.model.folder.map(FolderTree.key)
            let identities = pane.model.identities(of: items)
            let byURL = Dictionary(zip(items.map(FolderTree.key), identities), uniquingKeysWith: { a, _ in a })
            return { [weak pane] outcome in
                guard let pane, pane.model.folder.map(FolderTree.key) == root else { return }
                switch outcome {
                case .completed, .failed:
                    pane.model.deselect(names: identities)
                case .cancelled(let summary):
                    pane.model.deselect(names: summary.finishedSources.compactMap { byURL[FolderTree.key($0)] })
                case .declined:
                    break
                }
            }
        }
        guard let pane, let folder = items.first?.deletingLastPathComponent().standardizedFileURL.path else { return nil }
        return { [weak pane] outcome in
            guard let pane, pane.model.folder?.standardizedFileURL.path == folder else { return }
            switch outcome {
            case .completed, .failed:
                pane.model.deselect(names: items.map(\.lastPathComponent))
            case .cancelled(let summary):
                pane.model.deselect(names: summary.finishedSources.map(\.lastPathComponent))
            case .declined:
                break
            }
        }
    }

    /// F3 (009): the viewer takes over the window's content, as in Norton Commander.
    private func openViewer(_ url: URL) {
        // 030: a server file is viewed through a private copy (US1-7).
        if RemoteURL.isRemote(url) { return viewRemoteFile(url, from: activePane) }
        // 050 FR-007: a file in an archive is viewed through a private copy.
        if ArchiveURL.isArchive(url) {
            return archives.viewFile(url, edit: false, from: activePane) { [weak self] copy in
                guard let self else { return }
                let viewer = ViewerViewController(url: copy, start: FileViewStart(wrap: self.fileViewWrap))
                viewer.allowsSwitch = false
                self.present(viewer)
            }
        }
        present(ViewerViewController(url: url, start: FileViewStart(wrap: fileViewWrap)))
    }

    /// F4 (010): the editor, with the remembered wrap (015 extension).
    private func openEditor(_ url: URL) {
        // 031: a server file is edited through a private copy that each save uploads.
        if RemoteURL.isRemote(url) { return editRemoteFile(url, from: activePane) }
        if ArchiveURL.isArchive(url) {
            return archives.viewFile(url, edit: true, from: activePane) { [weak self] copy in
                guard let self else { return }
                let editor = EditorViewController(url: copy, start: FileViewStart(wrap: self.fileViewWrap))
                editor.allowsSwitch = false
                self.present(editor)
            }
        }
        present(EditorViewController(url: url, start: FileViewStart(wrap: fileViewWrap)))
    }

    /// Hides both panes (and their tab bars) and shows `controller` in their place. The panes stop
    /// watching while hidden (Constitution II); their tabs, folders, cursors and selections stay.
    private func present(_ controller: ViewerViewController) {
        guard fileView == nil, window != nil else { return }
        paneBeforeFileView = activePane
        // 013: a hidden panel does no work; it refreshes when the panes come back.
        stopSizeCalculation(record: true)
        panelGate.reset()
        panelKey = nil
        left.model.suspend()
        right.model.suspend()
        splitView.isHidden = true
        favoritesBar.isHidden = true
        // 012: the terminal hides with the panes; its shell keeps running.
        shell.terminal.isHidden = true
        divider.isHidden = true
        install(controller)
    }

    /// Puts `controller` in the main area in place of the panes (or of the file view it replaces).
    private func install(_ controller: ViewerViewController) {
        guard let window else { return }
        let content = controller.view
        content.translatesAutoresizingMaskIntoConstraints = false
        mainArea.addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: mainArea.topAnchor),
            content.leadingAnchor.constraint(equalTo: mainArea.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: mainArea.trailingAnchor),
            content.bottomAnchor.constraint(equalTo: mainArea.bottomAnchor),
        ])
        controller.onClose = { [weak self] in self?.dismissFileView() }
        controller.onStateChange = { [weak self] in self?.refreshFunctionKeyBar() }
        controller.onWrapChange = { [weak self] wrap in
            guard let self, self.fileViewWrap != wrap else { return }
            self.fileViewWrap = wrap
            self.noteSessionChange()
        }
        controller.onSwitch = { [weak self, weak controller] next in
            guard let self, let controller, self.fileView === controller else { return }
            self.replaceFileView(with: next)
        }
        fileView = controller
        window.subtitle = controller.url.lastPathComponent
        window.makeFirstResponder(controller.focusView)
        refreshFunctionKeyBar()
    }

    /// F6 (011): the viewer gives way to the editor or the reverse. The panes stay hidden and
    /// unwatched, and the pane to refocus is still the one from before the first F3 / F4, so the
    /// final quit restores them exactly, however many switches there were.
    private func replaceFileView(with next: ViewerViewController) {
        guard let old = fileView else { return }
        old.tearDown()
        old.view.removeFromSuperview()
        fileView = nil
        install(next)
        ViewerViewController.announce(next.fileViewMode.announcement(name: next.url.lastPathComponent), in: window)
    }

    /// With the panes shown, File › Switch to Editor is dimmed (only a file view answers it).
    @objc func switchViewEditCommand(_ sender: Any?) {}

    /// Whether the editor holds edits that aren't saved (010).
    var hasUnsavedEdits: Bool { (fileView as? EditorViewController)?.isDirty == true }

    /// Asks about unsaved edits (010 FR-005); `done(true)` means go ahead and close or quit.
    func confirmBeforeClosing(_ done: @escaping (Bool) -> Void) {
        guard let editor = fileView as? EditorViewController else { return done(true) }
        editor.confirmDiscard(done)
    }

    /// 049 FR-031: the user agreed to stop the running work (Quit then doesn't ask again).
    private(set) var workStopConfirmed = false
    /// Tests: the open question.
    private(set) var workQuestion: NSAlert?

    /// 049 FR-031: running work is asked about once: Stop and Quit (or Close) / Cancel. Cancel is the default.
    func confirmStopWork(quitting: Bool, _ done: @escaping (Bool) -> Void) {
        guard !activities.isEmpty, !workStopConfirmed, let window else { return done(true) }
        let alert = NSAlert()
        alert.messageText = ActivityText.quitTitle
        let running = activities.items.reversed().prefix(5).map { "• \($0.text)" }.joined(separator: "\n")
        alert.informativeText = running + "\n\n" + ActivityText.quitMessage
        // Cancel first: the default (Return); Esc cancels too.
        alert.addButton(withTitle: L10n.tr("common.cancel"))
        let stop = alert.addButton(withTitle: quitting ? ActivityText.quitStop : ActivityText.closeStop)
        stop.hasDestructiveAction = true
        alert.setTips()
        workQuestion = alert
        let answer: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            self?.workQuestion = nil
            let yes = response == .alertSecondButtonReturn
            if yes {
                self?.workStopConfirmed = true
                self?.activities.stopAll()
            }
            done(yes)
        }
        // A progress sheet in front: the question can't queue behind it (it ends only with the work).
        if window.attachedSheet != nil {
            answer(alert.runModal())
        } else {
            alert.beginSheetModal(for: window) { response in MainActor.assumeIsolated { answer(response) } }
        }
    }

    /// The close button with unsaved edits asks first (010 FR-005).
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard hasUnsavedEdits || shell.isCommandRunning || (!activities.isEmpty && !workStopConfirmed) else { return true }
        confirmBeforeClosing { [weak self] proceed in
            guard proceed, let self else { return }
            // 012: a command still running in the terminal is asked about too.
            self.confirmStopShell { stop in
                guard stop else { return }
                // 049 FR-031: and running work.
                self.confirmStopWork(quitting: false) { stop in
                    guard stop else { return }
                    self.shell.stop()
                    sender.close()
                }
            }
        }
        return false
    }

    /// Back to the panes exactly as they were; they watch again and re-read their folders.
    private func dismissFileView() {
        guard let controller = fileView else { return }
        // 030: a server file's copy is deleted as its viewer closes (FR-042).
        remoteFiles.closed(controller.url)
        // 050 FR-007: an archive file's copy goes (an edited one may go back into the archive first).
        archives.closed(controller.url)
        controller.tearDown()
        controller.view.removeFromSuperview()
        fileView = nil
        splitView.isHidden = layout.panesHidden
        favoritesBar.isHidden = layout.panesHidden
        shell.terminal.isHidden = false
        divider.isHidden = layout.panesHidden
        window?.subtitle = ""
        // 013: a side covered by a panel stays unwatched.
        for pane in [left, right] where pane !== coveredPane { pane.model.resume() }
        (paneBeforeFileView ?? activePane).activate()
        paneBeforeFileView = nil
        // 013: the side panel was hidden with the panes and skipped every change meanwhile (the file may have been
        // edited): back over its slot, then refreshed to the file pane's cursor.
        if sidePanel != nil {
            positionPanel()
            panelStale = true
            refreshPanelIfStale()
        }
        refreshFunctionKeyBar()
        // 016: the shell catches up with a pane that moved while the file view covered it.
        tellShell(about: activePane)
        // 029: results put aside for F3 / F4 come back.
        finder.fileViewClosed()
    }

    /// Rename (008 FR-013): 007's Move of one item into its own folder, worded Rename. The pane
    /// is both source and destination, so it is refreshed and keeps the cursor on the new name.
    private func rename(_ url: URL, in pane: PaneViewController) {
        if pane.model.archiveRef != nil { return archives.rename(in: pane) }
        guard let window else { return }
        copier.start(sources: [url], into: url.deletingLastPathComponent(), kind: .move, renaming: true,
                     panes: CopyCoordinator.Panes(source: pane.model, destination: pane.model,
                                                  refocus: { [weak pane] in pane?.activate() }),
                     window: window, finished: afterTransfer(in: pane, items: [url]))
    }

    /// Swap panes (002 FR-012): the shown tabs exchange folder, sort and cursor; tab lists and
    /// pins stay (004 FR-032).
    private func swapPanes() {
        PaneTabs.swapActive(left.tabs, right.tabs)
        // 049 FR-008: running work moves with the panes' contents.
        activities.swapSides()
        swapPanel()
        noteSessionChange()
    }

    // MARK: - Drag and drop (005, 007; 030 follow-up FR-105–FR-114)

    private func configureDrops(of pane: PaneViewController) {
        pane.fileDragOver = { [weak self, unowned pane] target, info in
            self?.dropOperation(target, info, on: pane) ?? []
        }
        pane.fileDrop = { [weak self, unowned pane] target, info in
            self?.fileDrop(target, info, on: pane) ?? false
        }
        pane.fileDragLeft = { [weak self] in self?.dropLeft() }
        pane.remoteDragWriter = { [weak self] entry in
            guard let self else { return nil }
            return RemoteFilePromise(entry: entry, delegate: self.promises)
        }
        pane.archiveDragWriter = { [weak self, unowned pane] entry in
            self?.archiveDragWriter(entry, in: pane)
        }

        let bar = pane.tabBar
        bar.fileDragOver = { [weak self, unowned pane] tab, info in
            guard let self, let target = DropRules.tabTarget(list: pane.tabs.list, tab: tab,
                                                             shownFolder: Self.dropFolder(of: pane)),
                  case .tab(let id) = target.place, Self.takesDrops(pane.tabs.list.tab(id)) else { return nil }
            let operation = self.dropOperation(target, info, on: pane)
            return operation.isEmpty ? nil : (id, operation)
        }
        bar.fileDrop = { [weak self, unowned pane] tab, info in
            guard let self, let target = DropRules.tabTarget(list: pane.tabs.list, tab: tab,
                                                             shownFolder: Self.dropFolder(of: pane)),
                  case .tab(let id) = target.place, Self.takesDrops(pane.tabs.list.tab(id)) else { return false }
            return self.fileDrop(target, info, on: pane)
        }
        bar.fileDragLeft = { [weak self] in self?.dropLeft() }
    }

    /// The folder the pane shows, as a drop target: a local folder, or (030) the server folder's internal URL.
    private static func dropFolder(of pane: PaneViewController) -> URL? {
        if let ref = pane.model.remote { return RemoteURL.make(ref) }
        return pane.model.folder
    }

    /// A tab takes dropped files when it shows a local folder or (030 follow-up) a server folder; never the
    /// Connections tab (FR-025) or a Found tab (029, refused by `tabTarget`).
    private static func takesDrops(_ tab: TabState?) -> Bool {
        guard let tab, !tab.isConnections else { return false }
        // 050 FR-060: a tab showing an archive takes files into it (the capability table decides).
        return tab.remote != nil || tab.folder.isFileURL || ArchiveURL.isArchive(tab.folder)
    }

    /// Whether a server's connection is up for drops (FR-111): connected, and no pane shows it lost.
    private func dropConnected(_ id: ConnectionID) -> Bool {
        connections.state(id).isConnected
            && ![left, right].contains { $0.model.remote?.connection == id && !$0.model.remoteConnected }
    }

    /// The one verdict for a hover and for the release (FR-010, research R5; 007 FR-009; 030 FR-105). A drop
    /// can't start while a copy, move, delete or transfer is open or running, or while any sheet is on the window.
    private func dropVerdict(_ target: DropTarget, _ info: NSDraggingInfo, payload given: DragPayload? = nil) -> RemoteDropVerdict {
        let payload = given ?? DragPayload(info)
        let canStart = !fileOperationBusy && window?.attachedSheet == nil
        let source: RemoteDropSource
        if !payload.remoteItems.isEmpty {
            // Items of one of this window's server tabs (FR-113).
            guard let pane = [left, right].first(where: { $0.table === payload.sourceTable }),
                  let ref = pane.model.remote else { return .refused(.noFile) }
            let paths = payload.remoteItems.compactMap(RemoteURL.ref(of:)).filter { $0.connection == ref.connection }
                .map(\.path)
            source = .server(ref.connection, items: paths, connected: pane.model.remoteConnected)
        } else {
            source = .local(payload.items)
        }
        let destination = RemoteDropDestination.of(target.folder) { [unowned self] in self.dropConnected($0) }
        return RemoteDropRules.verdict(source: source, destination: destination, modifiers: DragSupport.currentModifiers,
                                       offer: payload.offer, canStart: canStart)
    }

    /// FR-112: a refusal with words is said once per hover in the notice line of the pane under the pointer.
    private func explain(_ verdict: RemoteDropVerdict, on pane: PaneViewController) {
        guard let refusal = verdict.refusal,
              let text = RemoteText.dropNotice(refusal, context: { [unowned self] in self.connections.context($0) }),
              text != lastDropNotice else { return }
        lastDropNotice = text
        pane.model.showNotice(text)
    }

    /// A hover: what AppKit shows — the copy badge for Copy, none for Move, "not allowed" for a
    /// refusal (007 SC-004: the dialog then matches it).
    private func dropOperation(_ target: DropTarget, _ info: NSDraggingInfo, on pane: PaneViewController) -> NSDragOperation {
        // 050 FR-026 / FR-060: an archive on either side. The pasteboard is read once per hover update.
        let payload = DragPayload(info)
        if let verdict = archiveDropVerdict(target, payload: payload) {
            explain(verdict, on: pane)
            switch verdict.operation {
            case .copy: return .copy
            case .move: return .move
            case nil: return []
            }
        }
        let verdict = dropVerdict(target, info, payload: payload)
        explain(verdict, on: pane)
        switch verdict.operation {
        case .copy: return .copy
        case .move: return .move
        case nil: return []
        }
    }

    /// A release: re-decides with the release-time keys and disk, then opens the dialog of the same operation by
    /// key: 003's Copy or Move for local folders, F5/F6's transfer for a server (030 follow-up). Nothing is
    /// written here.
    private func fileDrop(_ target: DropTarget, _ info: NSDraggingInfo, on pane: PaneViewController) -> Bool {
        guard let window else { return false }
        let payload = DragPayload(info)
        if let verdict = archiveDropVerdict(target, payload: payload) { return archiveDrop(verdict, payload, on: pane) }
        let verdict = dropVerdict(target, info, payload: payload)
        let fromPane = [left, right].first { $0.table === payload.sourceTable }
        if fromPane == nil, verdict.isAccepted {
            // From another app: come to the front so Return and Escape reach the dialog.
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
            pane.activate()
        }
        switch verdict {
        case .refused(let refusal):
            if refusal.hasNotice { explain(verdict, on: pane) }
            return false
        case .local(.refused):
            return false
        case .local(.transfer(let operation, let sources, let folder)):
            let refocusPane = fromPane ?? pane
            let panes = CopyCoordinator.Panes(source: other(than: pane).model, destination: pane.model,
                                              refocus: { [weak refocusPane] in refocusPane?.activate() })
            // On the next main-queue turn, so the drag session finishes before the sheet appears.
            Task { @MainActor [weak self] in
                // A dropped move offers Copy too, like F6 (021).
                // 035: from a tree, each marked folder once and the "Keep their folders" choice.
                let tree = fromPane.flatMap { pane in self?.treeContext(sources, in: pane) }
                let items = tree?.sources ?? sources
                self?.copier.start(sources: items, into: folder, kind: operation == .move ? .move : .copy,
                                   offersCopy: operation == .move, tree: tree?.context, panes: panes, window: window,
                                   finished: self?.deselecter(in: fromPane, items: items))
            }
            return true
        case .upload(let operation, let sources, let ref):
            guard let connection = connections.connection(ref.connection), let first = sources.first else { return false }
            let request = RemoteTransferCoordinator.Request(
                direction: .upload, move: operation == .move, connection: connection, remoteFolder: ref,
                localFolder: fromPane?.model.folder ?? first.deletingLastPathComponent(), localSources: sources,
                remoteSources: [])
            let noticePane = fromPane ?? pane
            Task { @MainActor [weak self] in
                self?.transfers.start(request, window: window, sourcePane: noticePane.model,
                                      sides: Set([noticePane, pane].map(\.model.side))) { [weak self] outcome in
                    self?.afterDrop(outcome, from: fromPane, source: first.deletingLastPathComponent(),
                                    destination: RemoteURL.make(ref), focus: noticePane)
                }
            }
            return true
        case .download(let operation, let id, let paths, let folder):
            guard let source = fromPane, let sourceRef = source.model.remote, sourceRef.connection == id,
                  let connection = connections.connection(id) else { return false }
            let entries = Self.entries(of: source, paths: paths)
            guard !entries.isEmpty else { return false }
            let request = RemoteTransferCoordinator.Request(
                direction: .download, move: operation == .move, connection: connection, remoteFolder: sourceRef,
                localFolder: folder, localSources: [], remoteSources: entries)
            Task { @MainActor [weak self] in
                self?.transfers.start(request, window: window, sourcePane: source.model,
                                      sides: Set([source, pane].map(\.model.side))) { [weak self] outcome in
                    self?.afterDrop(outcome, from: source, source: RemoteURL.make(sourceRef), destination: folder,
                                    focus: source)
                }
            }
            return true
        case .moveOnServer(let paths, let ref):
            guard let source = fromPane, let sourceRef = source.model.remote,
                  let connection = connections.connection(ref.connection) else { return false }
            let entries = Self.entries(of: source, paths: paths)
            guard !entries.isEmpty else { return false }
            Task { @MainActor [weak self] in
                self?.transfers.moveOnServer(entries, to: ref, connection: connection, window: window,
                                             sourcePane: source.model) { [weak self] outcome in
                    self?.afterDrop(outcome, from: source, source: RemoteURL.make(sourceRef),
                                    destination: RemoteURL.make(ref), focus: source)
                }
            }
            return true
        }
    }

    /// The listed entries of a server tab for dragged server paths.
    private static func entries(of pane: PaneViewController, paths: [String]) -> [Entry] {
        let wanted = Set(paths)
        return pane.model.rows.compactMap(\.entry).filter { RemoteURL.ref(of: $0.url).map { wanted.contains($0.path) } ?? false }
    }

    /// Whether `pane` shows `folder` (a local folder, or a server folder's internal URL).
    private static func shows(_ pane: PaneViewController, _ folder: URL) -> Bool {
        if let ref = RemoteURL.ref(of: folder) { return pane.model.remote == ref }
        return pane.model.folder?.standardizedFileURL.path == folder.standardizedFileURL.path
    }

    /// FR-041 for drops: the panes showing the destination re-list with the cursor on what landed, the panes showing
    /// the source re-list, and the pane the items came from deselects what was done.
    private func afterDrop(_ outcome: RemoteTransferCoordinator.Outcome, from sourcePane: PaneViewController?,
                           source: URL, destination: URL, focus: PaneViewController) {
        sourcePane?.model.deselect(names: outcome.finishedNames)
        for pane in [left, right] {
            if Self.shows(pane, destination) {
                pane.model.refresh(placingCursorOn: outcome.landedName)
            } else if Self.shows(pane, source) {
                pane.model.refresh()
            }
        }
        focus.activate()
        refreshFunctionKeyBar()
    }

    /// 030 follow-up FR-109: what another app's file promise runs: a download into the folder it named, no dialog.
    private func runPromisedDownload(_ entries: [Entry], into folder: URL, finished: @escaping (String?) -> Void) {
        guard let window, let first = entries.first, let ref = RemoteURL.ref(of: first.url),
              let connection = connections.connection(ref.connection) else {
            return finished(L10n.tr("sftp.error.failed", entries.first?.name ?? ""))
        }
        let folderRef = ref.with(path: RemotePath.parent(of: ref.path) ?? "/")
        let pane = [left, right].first { $0.model.remote == folderRef } ?? activePane
        if fileOperationBusy {
            pane.model.showNotice(RemoteText.transferBusy)
            return finished(RemoteText.transferBusy)
        }
        let request = RemoteTransferCoordinator.Request(direction: .download, move: false, connection: connection,
                                                        remoteFolder: folderRef, localFolder: folder, localSources: [],
                                                        remoteSources: entries)
        transfers.startPromised(request, window: window, sourcePane: pane.model) { [weak self] outcome in
            if let self {
                for pane in [self.left, self.right] where Self.shows(pane, folder) {
                    pane.model.refresh(placingCursorOn: outcome.landedName)
                }
                self.refreshFunctionKeyBar()
            }
            finished(outcome.failure)
        }
    }

    /// 037 FR-030: a borderless gear that sends Settings… (⌘,) up the responder chain to the app delegate, as the menu
    /// item does. Never takes the keyboard; the window title stays centred (a trailing accessory).
    private static func makeSettingsAccessory() -> NSTitlebarAccessoryViewController {
        let image = NSImage(systemSymbolName: "gearshape", accessibilityDescription: PaneCommandText.settingsLabel)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .regular))
        let button = NSButton(frame: NSRect(x: 0, y: 0, width: 28, height: 24))
        button.image = image
        button.title = ""
        button.imagePosition = .imageOnly
        button.isBordered = false
        button.contentTintColor = .secondaryLabelColor
        button.refusesFirstResponder = true
        button.focusRingType = .none
        button.target = nil
        button.action = #selector(AppDelegate.showSettings(_:))
        button.toolTip = PaneCommandText.settingsTooltip
        button.setAccessibilityLabel(PaneCommandText.settingsLabel)
        button.setAccessibilityIdentifier("titlebar.settings")
        let holder = NSView(frame: NSRect(x: 0, y: 0, width: 36, height: 24))
        button.frame.origin = NSPoint(x: 0, y: 0)
        button.autoresizingMask = [.minYMargin, .maxYMargin]
        holder.addSubview(button)
        let accessory = NSTitlebarAccessoryViewController()
        accessory.view = holder
        accessory.layoutAttribute = .trailing
        return accessory
    }

    /// The title bar's gear button (tests).
    var settingsButton: NSButton? { settingsAccessory.view.subviews.first as? NSButton }

    /// 037: View › Show Hidden Files (⇧⌘.): the active pane's shown tab (FR-010). The tab change arms the session save.
    @objc func toggleHiddenFiles(_ sender: Any?) {
        guard fileView == nil else { return }
        activePane.toggleHiddenHere()
    }

    /// 037: the last value used becomes the default of tabs that have no tab to take it from.
    private func noteHiddenUsed(_ on: Bool) {
        showHidden = on
        left.tabs.defaultShowsHidden = on
        right.tabs.defaultShowsHidden = on
    }

    /// 033: View › Show Thumbnails (⌃⇧⌘T): the active pane's shown tab. The tab change arms the session save.
    @objc func toggleThumbnailsCommand(_ sender: Any?) {
        guard window?.attachedSheet == nil, fileView == nil else { return }
        let tabs = activePane.tabs
        tabs.toggleThumbnails(tabs.active.id)
    }

    /// 035: View › Show as Tree (⌃⇧⌘L): the active pane's shown tab. The tab change arms the session save.
    @objc func toggleTreeCommand(_ sender: Any?) {
        guard window?.attachedSheet == nil, fileView == nil else { return }
        let tabs = activePane.tabs
        tabs.toggleTree(tabs.active.id)
    }

    /// 039: View › Ribbon Mode (⌃⇧⌘P): the active pane's shown tab. The tab change arms the session save.
    @objc func toggleRibbonCommand(_ sender: Any?) {
        guard window?.attachedSheet == nil, fileView == nil else { return }
        activePane.toggleRibbonHere()
    }

    /// 039: View › Ribbon Full Screen (⌥⌘F): the active pane's ribbon on the whole screen (FR-030).
    @objc func ribbonFullScreenCommand(_ sender: Any?) {
        guard window?.attachedSheet == nil, fileView == nil else { return }
        activePane.toggleRibbonFullScreen()
    }

    // MARK: - Favorites (017)

    /// Both headers redraw when the list changes, and when a volume is mounted, unmounted or renamed
    /// (a favourite on it changes state). Pushed by the system: no polling (FR-020).
    private func observeFavorites() {
        favoritesToken = favorites.addObserver { [weak self] in self?.renderHeaders() }
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification,
                     NSWorkspace.didRenameVolumeNotification] {
            volumeObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.renderHeaders() }
            })
        }
    }

    private func renderHeaders() {
        left.renderHeader()
        right.renderHeader()
        renderFavoritesBar()
    }

    /// 018: chip clicks and menus act on the focused pane (⌥-click: the other one).
    private func configureFavoritesBar() {
        favoritesBar.onChip = { [weak self] path, click in
            guard let self else { return }
            switch click {
            case .focused: self.activePane.openFavorite(path: path, .here)
            case .otherPane: self.activePane.openFavorite(path: path, .otherPane)
            case .newTab: self.activePane.openFavorite(path: path, .newTab)
            }
        }
        favoritesBar.chipMenu = { [weak self] path in self?.activePane.chipMenu(for: path) }
        // 034: a chip dragged to a new place; the focused pane shows a save failure and announces it.
        favoritesBar.onMoveChip = { [weak self] path, index in self?.activePane.moveFavorite(path: path, to: index) }
        favoritesBar.onStar = { [weak self] in self?.showFavoritesMenu() }
        renderFavoritesBar()
    }

    /// The chips, the focused pane's folder highlighted. Each chip's folder is checked now (one `stat`
    /// each, 017 FR-020); nothing is watched.
    private func renderFavoritesBar() {
        let current = activePane.model.folder.flatMap(FavoriteList.key)
        favoritesBar.update(items: favorites.items.map { favorite in
            ChipItem(path: favorite.path, name: favorite.name, current: favorite.path == current,
                     status: FavoriteStatus.of(path: favorite.path))
        })
    }

    /// ★▾ and ⌃D: the focused pane's favourites menu, under the bar's ★▾ button.
    private func showFavoritesMenu() {
        guard !favoritesBar.isHidden else { return }
        renderFavoritesBar()
        let menu = activePane.favoritesMenu()
        let star = favoritesBar.starFrame
        menu.popUp(positioning: nil, at: NSPoint(x: star.minX, y: star.maxY + 3), in: favoritesBar)
    }

    /// Go › Add to Favorites / Remove from Favorites (⌃⌘T): the active pane's folder.
    @objc func toggleFavoriteCommand(_ sender: Any?) {
        guard let folder = activePane.model.folder else { return }
        activePane.toggleFavorite(folder)
    }

    /// Go › Show Favorites (⌃D): the ★▾ menu, for the active pane.
    @objc func showFavoritesCommand(_ sender: Any?) {
        showFavoritesMenu()
    }

    /// Go › Favorites › ‹name›: opens in the active pane.
    @objc func openFavoriteFromMenu(_ sender: Any?) {
        guard let path = (sender as? NSMenuItem)?.representedObject as? String else { return }
        activePane.openFavorite(path: path, .here)
    }

    /// Go › Cloud Storage › ‹drive› (019): opens in the active pane.
    @objc func openCloudDriveFromMenu(_ sender: Any?) {
        guard let path = (sender as? NSMenuItem)?.representedObject as? String else { return }
        activePane.openCloudDrive(path: path)
    }

    private func validateFavoriteItem(_ item: NSMenuItem) -> Bool? {
        let sheet = window?.attachedSheet != nil
        switch item.action {
        case #selector(toggleFavoriteCommand(_:)):
            let folder = activePane.model.folder
            item.title = folder.map(favorites.contains) == true ? FavoriteText.remove : FavoriteText.add
            return !sheet && folder != nil
        case #selector(showFavoritesCommand(_:)):
            // ⌃D in the terminal is the shell's (EOF): the item is off and the key passes through.
            return !sheet && panesHaveKeyboard
        case #selector(openFavoriteFromMenu(_:)), #selector(openCloudDriveFromMenu(_:)):
            return !sheet
        default:
            return nil
        }
    }

    // MARK: - Tabs (004)

    private func configureTabBar(of pane: PaneViewController) {
        let bar = pane.tabBar
        bar.onActivatePane = { [unowned pane] in pane.activate() }
        bar.onSelect = { [unowned pane] id in pane.tabs.select(id) }
        bar.onNewTab = { [weak self, unowned pane] in self?.newTab(in: pane) }
        bar.onClose = { [weak self, unowned pane] id, middleClick in
            self?.close(id, in: pane, middleClick: middleClick)
        }
        bar.menuForTab = { [weak self, unowned pane] id in self?.tabMenu(for: id, in: pane) }
        bar.barAtWindowPoint = { [weak self] point in
            guard let self else { return nil }
            return [self.left.tabBar, self.right.tabBar].first { bar in
                // 013: a tab bar hidden under a panel is out of the window.
                bar.window != nil && bar.bounds.contains(bar.convert(point, from: nil))
            }
        }
        bar.onDrop = { [weak self, unowned pane] id, target, slot in
            self?.drop(id, from: pane, on: target, slot: slot)
        }
    }

    private func pane(of bar: TabBarView) -> PaneViewController {
        bar === left.tabBar ? left : right
    }

    private func newTab(in pane: PaneViewController) {
        pane.tabs.newTab()
    }

    /// Close tab (FR-016, FR-022). `closeWindowOnLast`: ⌘W on a pane's only tab closes the
    /// window, as in FileManager.
    private func close(_ id: TabID, in pane: PaneViewController, middleClick: Bool = false,
                       closeWindowOnLast: Bool = false) {
        guard let tab = pane.tabs.list.tab(id) else { return }
        // A middle-click closes a pinned tab without asking (FileManager unpins it first).
        if middleClick, tab.pinned, pane.tabs.list.count > 1 { pane.tabs.togglePin(id) }
        switch pane.tabs.close(id) {
        case .closed, .notFound:
            break
        case .lastTab:
            if closeWindowOnLast { window?.performClose(nil) }
        case .needsConfirmation:
            confirmClosePinned { [weak pane] in pane?.tabs.close(id, confirmed: true) }
        }
    }

    private func confirmClosePinned(_ close: @escaping @MainActor () -> Void) {
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = TabText.closePinnedTitle
        alert.informativeText = TabText.closePinnedMessage
        alert.addButton(withTitle: L10n.tr("common.close"))
        alert.addButton(withTitle: L10n.tr("common.cancel"))
        alert.setTips(L10n.tr("tip.tab.closePinned"))
        alert.beginSheetModal(for: window) { response in
            MainActor.assumeIsolated {
                if response == .alertFirstButtonReturn { close() }
            }
        }
    }

    /// The tab context menu (FR-027).
    private func tabMenu(for id: TabID, in pane: PaneViewController) -> NSMenu? {
        guard let tab = pane.tabs.list.tab(id) else { return nil }
        let menu = NSMenu()
        menu.autoenablesItems = false
        // 030 FR-079: a server tab's own menu (board 3.3).
        if let ref = tab.remote, let connection = connections.connection(ref.connection) {
            return serverTabMenu(tab, ref: ref, connection: connection, in: pane)
        }
        let pin = TabMenuItem(TabText.pinLabel(pinned: tab.pinned)) { [unowned pane] in pane.tabs.togglePin(id) }
        // 029: a Found tab is never pinned.
        pin.isEnabled = !tab.isFound && !tab.isConnections
        let others = TabMenuItem(TabText.closeOtherTabs) { [unowned pane] in pane.tabs.closeOthers(keeping: id) }
        others.isEnabled = pane.tabs.list.hasOtherUnpinned(than: id)
        let close = TabMenuItem(TabText.closeTab) { [weak self, unowned pane] in self?.close(id, in: pane) }
        close.isEnabled = pane.tabs.list.count > 1
        menu.addItem(pin)
        // 033: right after Pin Tab, for this tab (Board 2).
        menu.addItem(thumbnailsItem(for: tab, in: pane))
        // 035: right after Show Thumbnails (Menus board).
        menu.addItem(treeItem(for: tab, in: pane))
        // 039: right after Show as Tree.
        menu.addItem(ribbonItem(for: tab, in: pane))
        menu.addItem(.separator())
        menu.addItem(others)
        menu.addItem(close)
        // 020: this tab to another place (the same rows as the location button, without digits).
        menu.addItem(.separator())
        let switchItem = NSMenuItem(title: LocationText.switchLocation, action: nil, keyEquivalent: "")
        switchItem.submenu = pane.locationMenu(tab: id, hotkeys: false)
        menu.addItem(switchItem)
        return menu
    }

    /// FR-079: Edit Connection…, Open SSH Terminal Here, Reconnect, Disconnect, Copy Address, Duplicate Tab, Move Tab
    /// to Other Pane, Close Tab.
    private func serverTabMenu(_ tab: TabState, ref: RemoteRef, connection: Connection, in pane: PaneViewController) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let id = tab.id
        let state = connections.state(ref.connection)
        let shown = pane.tabs.active.id == id
        let edit = TabMenuItem(RemoteText.menuEdit) { [weak self, unowned pane] in
            self?.editConnection(ref.connection, in: pane)
        }
        edit.keyEquivalent = "e"
        edit.keyEquivalentModifierMask = [.command, .option]
        edit.isEnabled = canOpenConnectionSheet
        // 031: a terminal window on the server (research R9), in the tab's folder.
        let ssh = TabMenuItem(L10n.tr("sftp.term.open")) { [weak self, unowned pane] in
            if pane.tabs.active.id != id { pane.tabs.select(id) }
            self?.servers.openTerminal(in: pane, folder: ref.path)
        }
        ssh.keyEquivalent = "t"
        ssh.keyEquivalentModifierMask = [.command, .option]
        ssh.isEnabled = state.isConnected && connections.shell(ref.connection) == .available
        let reconnect = TabMenuItem(RemoteText.reconnectButton) { [weak self, unowned pane] in
            if pane.tabs.active.id != id { pane.tabs.select(id) }
            self?.reconnect(pane)
        }
        reconnect.keyEquivalent = "r"
        reconnect.keyEquivalentModifierMask = [.command]
        reconnect.isEnabled = !state.isConnecting && (!state.isConnected || (shown && pane.model.isStale))
        let disconnect = TabMenuItem(RemoteText.disconnectItem) { [weak self] in
            self?.disconnectConnection(ref.connection)
        }
        disconnect.isEnabled = state.isConnected || state.isConnecting
        let copy = TabMenuItem(L10n.tr("sftp.ctx.copyAddress")) {
            Clipboard.board.clearContents()
            Clipboard.board.setString(connection.sftpAddress(path: ref.path).url, forType: .string)
        }
        let duplicate = TabMenuItem(RemoteText.duplicateTabItem) { [unowned pane] in
            if pane.tabs.active.id != id { pane.tabs.select(id) }
            pane.tabs.openRemote(ref, newTab: true)
        }
        let move = TabMenuItem(L10n.tr("menu.moveTabToOtherPane")) { [weak self, unowned pane] in
            guard let self else { return }
            PaneTabs.move(id, from: pane.tabs, to: self.other(than: pane).tabs)
        }
        move.isEnabled = !tab.pinned && pane.tabs.list.count > 1
        let close = TabMenuItem(TabText.closeTab) { [weak self, unowned pane] in self?.close(id, in: pane) }
        close.keyEquivalent = "w"
        close.keyEquivalentModifierMask = [.command]
        close.isEnabled = pane.tabs.list.count > 1
        for item in [edit, ssh, reconnect, disconnect, copy] { menu.addItem(item) }
        // 033: dimmed on a server tab, with its reason (spec: no Pin Tab here, so before Duplicate Tab).
        menu.addItem(thumbnailsItem(for: tab, in: pane))
        menu.addItem(treeItem(for: tab, in: pane))
        menu.addItem(ribbonItem(for: tab, in: pane))
        menu.addItem(.separator())
        menu.addItem(duplicate)
        menu.addItem(move)
        menu.addItem(.separator())
        menu.addItem(close)
        return menu
    }

    /// 033: Show Thumbnails for `tab`, ticked when on; dimmed with its reason where it doesn't apply.
    private func thumbnailsItem(for tab: TabState, in pane: PaneViewController) -> NSMenuItem {
        let id = tab.id
        let state = ThumbnailRules.menuState(for: tab)
        let item = TabMenuItem(ThumbnailText.menuTitle) { [unowned pane] in pane.tabs.toggleThumbnails(id) }
        KeyEquivalents.apply(.showThumbnails, to: item)
        item.state = state.checked ? .on : .off
        item.isEnabled = state.enabled
        item.toolTip = state.note
        item.identifier = NSUserInterfaceItemIdentifier("tab.showThumbnails")
        return item
    }

    /// 035: Show as Tree for `tab`, ticked when on; dimmed with its reason where it doesn't apply.
    private func treeItem(for tab: TabState, in pane: PaneViewController) -> NSMenuItem {
        let id = tab.id
        let state = TreeRules.menuState(for: tab)
        let item = TabMenuItem(TreeText.menuTitle) { [unowned pane] in pane.tabs.toggleTree(id) }
        KeyEquivalents.apply(.showTree, to: item)
        item.state = state.checked ? .on : .off
        item.isEnabled = state.enabled
        item.toolTip = state.note
        item.identifier = NSUserInterfaceItemIdentifier("tab.showTree")
        return item
    }

    /// 039: Ribbon Mode for `tab`, ticked when on; dimmed with its reason where it doesn't apply.
    private func ribbonItem(for tab: TabState, in pane: PaneViewController) -> NSMenuItem {
        let id = tab.id
        let state = RibbonRules.menuState(for: tab)
        let item = TabMenuItem(RibbonText.menuTitle) { [unowned pane] in pane.tabs.toggleRibbon(id) }
        KeyEquivalents.apply(.ribbonMode, to: item)
        item.state = state.checked ? .on : .off
        item.isEnabled = state.enabled
        item.toolTip = state.note
        item.identifier = NSUserInterfaceItemIdentifier("tab.ribbonMode")
        return item
    }

    /// FR-079 Disconnect: the connection ends for every tab on it; they stay, "Not connected" (FR-077). A transfer
    /// on it stops as by Stop.
    private func disconnectConnection(_ id: ConnectionID) {
        if transfers.activeConnection == id { transfers.stop() }
        if connections.state(id).isConnecting { prompts.cancelAll() }
        connections.disconnect(id)
        for pane in [left, right] where pane.model.remote?.connection == id { pane.model.markNotConnected() }
        syncConnections()
        refreshFunctionKeyBar()
    }

    // MARK: - Go to Folder (024)

    /// ⇧⌘G: the active pane's path field becomes editable.
    @objc func goToFolderCommand(_ sender: Any?) {
        guard canGoToFolder else { return }
        activePane.beginPathEditing()
    }

    private var canGoToFolder: Bool {
        guard let window, window.attachedSheet == nil, fileView == nil, !layout.panesHidden else { return false }
        return activePane !== coveredPane && !slotView(activePane).isHidden
    }

    // MARK: - Find File (029)

    /// ⌥F7 / Edit › Find File…: the sheet, or the open results brought to the front (FR-001).
    @objc func findFileCommand(_ sender: Any?) {
        guard canFindFile else { return }
        finder.open()
    }

    /// Panes shown, no file view, no other sheet, and the keyboard not in the terminal (it keeps ⌥F7).
    private var canFindFile: Bool {
        guard let window, fileView == nil, !layout.panesHidden else { return false }
        if finder.isShowing { return true }
        guard window.attachedSheet == nil, !finder.isActive else { return false }
        if let view = window.firstResponder as? NSView, view.isDescendant(of: shell.terminal) { return false }
        // 030 FR-031: no Find File on a server or the Connections list.
        if activePane.model.showsRemote || activePane.model.showsConnections { return false }
        return activePane !== coveredPane
    }

    /// The window closes or the app quits.
    func cancelFind() {
        finder.cancelAll()
    }

    private func makeFinder() -> FindCoordinator {
        let host = FindCoordinator.Host(
            context: { [unowned self] in self.findContext() },
            goTo: { [unowned self] item in self.goTo(item) },
            panel: { [unowned self] list in
                let pane = self.activePane
                pane.tabs.showFound(list)
                pane.activate()
            },
            view: { [unowned self] url in self.openViewer(url) },
            edit: { [unowned self] url in self.openEditor(url) },
            refocus: { [unowned self] in self.activePane.activate() })
        let finder = FindCoordinator(window: window ?? NSWindow(), host: host)
        finder.activities = activities
        finder.side = { [unowned self] in self.activePane.model.side }
        return finder
    }

    /// The active pane's places (FR-003, US4): a Found tab offers its search root and its selected found
    /// folders.
    private func findContext() -> FindScopeContext {
        let model = activePane.model
        let home = FileManager.default.homeDirectoryForCurrentUser
        let current = model.found?.roots.searchRoot ?? model.folder ?? home
        let selected = model.selectedEntries
        var folders = selected.filter { $0.kind.isFolderLike }.map(\.url)
        if selected.isEmpty, let entry = model.cursorRow?.entry, entry.kind.isFolderLike { folders = [entry.url] }
        return FindScopeContext(currentFolder: current, selectedFolders: folders, home: home)
    }

    /// Go to (FR-020): the item's folder with the cursor on it, a user navigation (004's pinned rule; from a
    /// Found tab, a new tab). An item gone meanwhile: its folder, and the pane says so.
    private func goTo(_ item: FoundItem) {
        let pane = activePane
        let folder = item.entry.url.deletingLastPathComponent()
        let gone = FoundList.liveEntry(item.entry.url) == nil
        let task = pane.model.open(folder: folder, placingCursorOn: gone ? nil : item.entry.name)
        pane.activate()
        if gone {
            let name = item.entry.name
            Task { @MainActor [weak pane] in
                await task.value
                pane?.model.showNotice(FindText.goToGone(name))
            }
        }
    }

    // MARK: - Location menu (020)

    @objc func showLeftLocationMenu(_ sender: Any?) { showLocationMenu(.left) }
    @objc func showRightLocationMenu(_ sender: Any?) { showLocationMenu(.right) }

    /// ⌥F1 / ⌥F2 (Far): the menu of the pane on `side`, whichever pane has the keyboard.
    private func showLocationMenu(_ side: Side) {
        guard canShowLocationMenu(side) else { return }
        pane(on: side).showLocationMenu()
    }

    /// Off while a sheet or the viewer is up, while the terminal has the keyboard (it gets the key), and
    /// for a pane that is hidden (⌃O, ⌃P) or covered by a side panel (013).
    private func canShowLocationMenu(_ side: Side) -> Bool {
        guard let window, window.attachedSheet == nil, fileView == nil, !layout.panesHidden,
              panesHaveKeyboard || panelHasKeyboard else { return false }
        let target = pane(on: side)
        return target !== coveredPane && !slotView(target).isHidden
    }

    /// A tab released on a bar (FR-023, FR-025).
    private func drop(_ id: TabID, from source: PaneViewController, on bar: TabBarView, slot: Int) {
        let target = pane(of: bar)
        guard let sourceIndex = source.tabs.list.index(of: id) else { return }
        let resolution = TabDrop.resolve(slot: slot, sourceIndex: sourceIndex, targetCount: target.tabs.list.count,
                                         samePane: source === target)
        switch resolution {
        case .unchanged:
            break
        case .refused:
            target.model.showNotice(TabText.limitReached)
        case .move(let toIndex):
            if source === target {
                source.tabs.reorder(id, to: toIndex)
            } else {
                PaneTabs.move(id, from: source.tabs, to: target.tabs, at: toIndex)
            }
        }
    }

    @objc func newTab(_ sender: Any?) { newTab(in: activePane) }

    @objc func closeTab(_ sender: Any?) {
        let pane = activePane
        close(pane.tabs.active.id, in: pane, closeWindowOnLast: true)
    }

    @objc func reopenClosedTab(_ sender: Any?) { activePane.tabs.reopen() }
    @objc func nextTab(_ sender: Any?) { activePane.tabs.cycle(forward: true) }
    @objc func previousTab(_ sender: Any?) { activePane.tabs.cycle(forward: false) }

    @objc func togglePinTab(_ sender: Any?) {
        let tabs = activePane.tabs
        tabs.togglePin(tabs.active.id)
    }

    @objc func closeOtherTabs(_ sender: Any?) {
        let tabs = activePane.tabs
        tabs.closeOthers(keeping: tabs.active.id)
    }

    @objc func moveTabLeft(_ sender: Any?) { activePane.tabs.moveActive(by: -1) }
    @objc func moveTabRight(_ sender: Any?) { activePane.tabs.moveActive(by: 1) }

    @objc func moveTabToOtherPane(_ sender: Any?) {
        let pane = activePane
        PaneTabs.move(pane.tabs.active.id, from: pane.tabs, to: other(than: pane).tabs)
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        let tabs = activePane.tabs
        // While the viewer or editor covers the panes, the pane and tab commands wait.
        if fileView != nil, menuItem.action != #selector(toggleFunctionKeyBar(_:)) {
            if menuItem.action == #selector(toggleHiddenFiles(_:)) {
                menuItem.state = HiddenRules.menuState(for: tabs.active).checked ? .on : .off
            }
            if menuItem.action == #selector(toggleThumbnailsCommand(_:)) {
                menuItem.state = ThumbnailRules.menuState(for: tabs.active).checked ? .on : .off
            }
            if menuItem.action == #selector(toggleTreeCommand(_:)) {
                menuItem.state = TreeRules.menuState(for: tabs.active).checked ? .on : .off
            }
            if menuItem.action == #selector(toggleRibbonCommand(_:)) {
                menuItem.state = RibbonRules.menuState(for: tabs.active).checked ? .on : .off
            }
            if menuItem.action == #selector(toggleFileExtensions(_:)) {
                menuItem.state = GeneralSettingsStore.showFileExtensions(in: UserDefaults.standard) ? .on : .off
            }
            return false
        }
        // 050 FR-122: File › Archive by the same rules as the keys.
        if let archiveItem = validateArchiveItem(menuItem) { return archiveItem }
        // 047: while the Network list covers the active tab, only the commands that leave it or show places work.
        if activePane.showsNetwork, !Self.whileNetwork.contains(menuItem.action) { return false }
        if let enabled = validateCommandLineItem(menuItem) { return enabled }
        if let enabled = validateFavoriteItem(menuItem) { return enabled }
        if let enabled = validatePanelItem(menuItem) { return enabled }
        if let enabled = validateConnectionItem(menuItem) { return enabled }
        switch menuItem.action {
        case #selector(findFileCommand(_:)):
            return canFindFile
        case #selector(goToFolderCommand(_:)):
            return canGoToFolder
        case #selector(showLeftLocationMenu(_:)):
            return canShowLocationMenu(.left)
        case #selector(showRightLocationMenu(_:)):
            return canShowLocationMenu(.right)
        case #selector(switchViewEditCommand(_:)):
            menuItem.title = FileViewMode.viewer.switchTitle
            return false
        case #selector(toggleHiddenFiles(_:)):
            // 037: the active pane's shown tab (FR-010); off on the Connections list (FR-014).
            let state = HiddenRules.menuState(for: tabs.active)
            menuItem.state = state.checked ? .on : .off
            menuItem.toolTip = state.note
            return state.enabled
        case #selector(toggleThumbnailsCommand(_:)):
            let state = ThumbnailRules.menuState(for: tabs.active)
            menuItem.state = state.checked ? .on : .off
            menuItem.toolTip = state.note
            return state.enabled && window?.attachedSheet == nil
        case #selector(toggleTreeCommand(_:)):
            let state = TreeRules.menuState(for: tabs.active)
            menuItem.state = state.checked ? .on : .off
            menuItem.toolTip = state.note
            return state.enabled && window?.attachedSheet == nil
        case #selector(toggleRibbonCommand(_:)):
            let state = RibbonRules.menuState(for: tabs.active)
            menuItem.state = state.checked ? .on : .off
            menuItem.toolTip = state.note
            return state.enabled && window?.attachedSheet == nil
        case #selector(ribbonFullScreenCommand(_:)):
            // FR-030: only in ribbon mode.
            return activePane.canOpenRibbonFullScreen
        case #selector(toggleFunctionKeyBar(_:)):
            menuItem.state = showFunctionKeyBar ? .on : .off
            return true
        case #selector(toggleFileExtensions(_:)):
            menuItem.state = GeneralSettingsStore.showFileExtensions(in: UserDefaults.standard) ? .on : .off
            return true
        case #selector(newTab(_:)):
            return !tabs.list.isFull
        case #selector(reopenClosedTab(_:)):
            return tabs.canReopen
        case #selector(nextTab(_:)), #selector(previousTab(_:)):
            return tabs.list.count > 1
        case #selector(togglePinTab(_:)):
            menuItem.title = L10n.tr(tabs.active.pinned ? "menu.unpinTab" : "menu.pinTab")
            return !tabs.active.isFound && !tabs.active.isConnections
        case #selector(closeOtherTabs(_:)):
            return tabs.list.hasOtherUnpinned(than: tabs.active.id)
        case #selector(moveTabLeft(_:)):
            return tabs.list.activeIndex > 0
        case #selector(moveTabRight(_:)):
            return tabs.list.activeIndex < tabs.list.count - 1
        case #selector(moveTabToOtherPane(_:)):
            // 013: not into a side hidden under a panel. 029: a Found tab stays in its pane.
            return !modes.hasPanel && !tabs.active.isFound
        default:
            return true
        }
    }
}

/// A context-menu item that runs a closure.
@MainActor
private final class TabMenuItem: NSMenuItem {
    private let run: @MainActor () -> Void

    init(_ title: String, run: @escaping @MainActor () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(fire(_:)), keyEquivalent: "")
        target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("not used") }

    @objc private func fire(_ sender: Any?) { run() }
}

// MARK: - Command line and terminal (012)

extension MainWindowController {
    /// Wires the shell's reports to the panes and the layout.
    private func configureShell() {
        // 042: the hooks go into the app's one run folder, beside the server items.
        shell.tempRun = connections.run
        shell.activePaneFolder = { [weak self] in self.flatMap { Self.path(of: $0.activePane.model.folder) } }
        // Far: a `cd` typed in the shell moves the active pane, never the passive one.
        shell.onMovePane = { [weak self] folder in
            guard let self else { return }
            let pane = self.activePane
            self.toldFolder = folder
            pane.model.open(folder: URL(filePath: folder, directoryHint: .isDirectory))
            self.announce(CommandLineText.paneFollowed(pane.model.side, folder: folder))
        }
        shell.onCommandEnded = { [weak self] status in
            guard let self else { return }
            // Far: the panes re-read after a command (they keep cursors and selections).
            self.left.model.refresh()
            self.right.model.refresh()
            // 028: the command may have switched branch (`git checkout` in the terminal).
            self.left.refreshGitBranches()
            self.right.refreshGitBranches()
            if let status, status != 0, self.panesHaveKeyboard {
                self.announce(CommandLineText.commandFailed(status: status))
            }
        }
        shell.onAlternateScreen = { [weak self] on in self?.alternateScreen(on) }
        shell.onRunningChange = { [weak self] _ in self?.refreshFunctionKeyBar() }
        shell.terminal.onClick = { [weak self] in self?.shell.startIfNeeded() }
        divider.onDrag = { [weak self] point in self?.dragDivider(to: point) }
        divider.onDoubleClick = { [weak self] in self?.toggleHalfTerminal() }
        shell.showPlaceholder()
        terminalKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let keyCode = event.keyCode
            let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
            let number = event.windowNumber
            let swallow = MainActor.assumeIsolated {
                self?.terminalKey(keyCode: keyCode, flags: flags, windowNumber: number) ?? false
            }
            return swallow ? nil : event
        }
    }

    private static func path(of folder: URL?) -> String? {
        guard var path = folder?.path(percentEncoded: false) else { return nil }
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return path
    }

    /// The shell follows the active pane's folder (when idle at its prompt; ShellFollow decides). Not
    /// while the viewer or editor covers the panes; `dismissFileView` tells it again.
    private func tellShell(about pane: PaneViewController) {
        guard pane === activePane, fileView == nil, let folder = Self.path(of: pane.model.folder),
              folder != toldFolder else { return }
        toldFolder = folder
        shell.paneFolder(folder)
    }

    private var terminalHasKeyboard: Bool {
        guard let window else { return false }
        return window.firstResponder === shell.terminal
    }

    private var panesHaveKeyboard: Bool {
        guard let window, window.attachedSheet == nil, fileView == nil else { return false }
        return left.ownsList(window.firstResponder) || right.ownsList(window.firstResponder)
    }

    private func announce(_ text: String) {
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [
            .announcement: text,
            .priority: NSAccessibilityPriorityLevel.medium.rawValue,
        ])
    }

    // MARK: Keys

    /// A key in a pane's list: the command line's share of it (contracts/command-line-ui.md).
    private func commandLineKey(_ event: NSEvent, in pane: PaneViewController) -> Bool {
        guard let window, window.attachedSheet == nil, fileView == nil else { return false }
        var modifiers: KeyModifiers = []
        let flags = event.modifierFlags
        if flags.contains(.command) { modifiers.insert(.command) }
        if flags.contains(.option) { modifiers.insert(.option) }
        if flags.contains(.control) { modifiers.insert(.control) }
        if flags.contains(.shift) { modifiers.insert(.shift) }
        let key = KeyPress(keyCode: event.keyCode, characters: event.characters ?? "", modifiers: modifiers)
        guard let action = CommandLineKeys.action(for: key, lineHasText: shell.lineHasText) else { return false }
        return perform(action, from: pane)
    }

    private func perform(_ action: CommandLineAction, from pane: PaneViewController) -> Bool {
        switch action {
        case .type(let text):
            shell.type(text)
        case .send(let bytes, let marksText):
            shell.sendEditing(bytes, marksText: marksText)
        case .run:
            guard pane.model.folder != nil else { NSSound.beep(); return true }
            if layout.revealForCommand(in: space) { applyLayout() }
            shell.run()
        case .clearLine:
            shell.clearLine()
            announce(CommandLineText.lineCleared)
        case .insert(let kind):
            insert(kind)
        case .historySearch:
            searchHistory()
        case .interrupt:
            guard shell.isRunning else { return false }
            shell.interrupt()
        case .togglePanels:
            togglePanels()
        case .toggleOtherPane:
            toggleOtherPane()
        case .shiftPanels(let rows):
            shiftPanels(rows)
        }
        return true
    }

    private func insert(_ kind: CommandInsertion) {
        let active = activePane
        let other = other(than: active)
        // 031 (030 contract "Insertion keys"): a server pane's paths go in as `user@host:/path` for scp / rsync.
        let snapshot = { [connections] (pane: PaneViewController) -> PaneSnapshot in
            var remote: RemotePlace?
            if let ref = pane.model.remote, let connection = connections.connection(ref.connection) {
                remote = RemotePlace(prefix: RemotePlace.prefix(connection, resolvedUser: connections.resolvedUser(ref.connection)),
                                     folder: ref.path)
            }
            return PaneSnapshot(folder: pane.model.folder, cursor: pane.model.cursorRow, remote: remote)
        }
        guard let text = kind.text(active: snapshot(active), other: snapshot(other), activeSide: active.model.side) else {
            return NSSound.beep()
        }
        shell.type(text)
        announce(CommandLineText.inserted(text))
        // A port other than 22 isn't in `user@host:/path`: the pane says how to reach it.
        for pane in [active, other] {
            guard let ref = pane.model.remote, let port = connections.connection(ref.connection)?.port, port != 22,
                  text.contains(RemotePath.normalize(ref.path)) else { continue }
            active.model.showNotice(L10n.tr("sftp.term.portNote", String(port)))
            break
        }
    }

    private func searchHistory() {
        guard shell.startIfNeeded() else { return }
        window?.makeFirstResponder(shell.terminal)
        shell.typedIntoTerminal(isReturn: false)
        shell.terminal.send(CommandLineAction.historySearchBytes)
    }

    private func pasteIntoCommandLine() {
        // 031: ⌘V on a server tab with files on the clipboard (copied in Finder) uploads them (F5's upload).
        if activePane.model.showsRemote, uploadFromClipboard(into: activePane) { return }
        guard let text = Clipboard.board.string(forType: .string) else { return }
        let line = CommandLineKeys.pasteText(text)
        guard !line.isEmpty else { return }
        shell.type(line)
    }

    /// Keys typed into the terminal itself: ⌃O at an idle prompt goes back to the panes; any other
    /// key starts the shell if needed, and Return marks a command start (bash has no preexec).
    private func terminalKey(keyCode: UInt16, flags: NSEvent.ModifierFlags, windowNumber: Int) -> Bool {
        guard let window, windowNumber == window.windowNumber, window.firstResponder === shell.terminal,
              !flags.contains(.command) else { return false }
        if keyCode == 31, flags == [.control], !shell.isRunning || shell.isIdleAtPrompt {
            togglePanels()
            return true
        }
        shell.startIfNeeded()
        shell.typedIntoTerminal(isReturn: (keyCode == 36 || keyCode == 76) && flags.isEmpty)
        return false
    }

    // MARK: Layout

    private var space: PanelLayout.Space {
        PanelLayout.Space(available: Double(mainArea.bounds.height), rowHeight: Double(shell.terminal.rowHeight),
                          minPaneHeight: Double(Self.minPaneHeight))
    }

    /// Puts the panes and the terminal where `layout` says. Called on every layout of the main area;
    /// changes constraints only when something differs.
    private func applyLayout() {
        positionPanel(inLayout: true)
        guard fileView == nil, mainArea.bounds.height > 0 else { return }
        let hidden = layout.panesHidden
        if splitView.isHidden != hidden { splitView.isHidden = hidden }
        if favoritesBar.isHidden != hidden { favoritesBar.isHidden = hidden }
        if divider.isHidden != hidden { divider.isHidden = hidden }
        // Deactivate before activating, so the two sets never conflict; touch only what changes.
        let set = { (constraint: NSLayoutConstraint?, active: Bool) in
            if let constraint, constraint.isActive != active { constraint.isActive = active }
        }
        if hidden {
            set(splitToTerminal, false)
            set(terminalHeight, false)
            set(splitToAreaBottom, true)
            set(terminalToTop, true)
        } else {
            set(terminalToTop, false)
            set(splitToAreaBottom, false)
            set(splitToTerminal, true)
            set(terminalHeight, true)
            let rows = layout.terminalRows(in: space)
            let height = CGFloat(rows) * shell.terminal.rowHeight + 4
            if terminalHeight?.constant != height { terminalHeight?.constant = height }
            divider.setAccessibilityValue(CommandLineText.terminalRows(rows))
        }
    }

    private func togglePanels() {
        guard fileView == nil, let window else { return }
        noteSessionChange()
        if layout.panesHidden {
            layout.togglePanes()
            applyLayout()
            activePane.activate()
            announce(CommandLineText.panelsShown)
            refreshPanelIfStale()
        } else if terminalHasKeyboard {
            activePane.activate()
        } else {
            layout.togglePanes()
            applyLayout()
            shell.startIfNeeded()
            window.makeFirstResponder(shell.terminal)
            announce(CommandLineText.panelsHidden)
        }
        refreshFunctionKeyBar()
    }

    private func shiftPanels(_ rows: Int) {
        guard fileView == nil, layout.shift(by: rows, in: space) else { return }
        applyLayout()
        noteSessionChange()
    }

    /// The divider dragged to `point` (in the window): the terminal's top edge follows in whole rows.
    private func dragDivider(to point: NSPoint) {
        guard fileView == nil else { return }
        let local = mainArea.convert(point, from: nil)
        // The main area isn't flipped: the terminal runs from y = 0 up to the divider.
        let height = Double(local.y - TerminalDivider.thickness / 2 - 4)
        let rows = PanelLayout.rows(forHeight: height, rowHeight: Double(shell.terminal.rowHeight))
        if layout.setTerminalRows(rows, in: space) {
            applyLayout()
            noteSessionChange()
        }
    }

    /// A double-click on the divider: the one-row command line ⇄ a half-window terminal.
    private func toggleHalfTerminal() {
        guard fileView == nil, layout.toggleHalf(in: space) else { return }
        applyLayout()
        noteSessionChange()
    }

    /// ⌃P: only the active pane shows; ⌃P again shows both.
    private func toggleOtherPane() {
        noteSessionChange()
        layout.otherPaneHidden.toggle()
        let active = activePane
        slotView(other(than: active)).isHidden = layout.otherPaneHidden
        slotView(active).isHidden = false
        // Both again: at the user's divider (015 extension: kept, not reset to half); one side
        // alone: no width is held.
        splitView.adjustSubviews()
        applySplit()
        positionPanel()
        active.activate()
        refreshPanelIfStale()
    }

    /// Tab: the other pane; with ⌃P on, it is then the one shown (Far's "only the active panel").
    private func switchPane(from pane: PaneViewController) {
        let next = other(than: pane)
        if layout.otherPaneHidden {
            slotView(next).isHidden = false
            slotView(pane).isHidden = true
            splitView.adjustSubviews()
            positionPanel()
        }
        // 013: Tab enters the panel on the other side (Far).
        if next === coveredPane, let sidePanel {
            window?.makeFirstResponder(sidePanel.focusView)
            refreshPanelIfStale()
        } else {
            next.activate()
        }
    }

    /// A full-screen program takes the whole area and the keyboard; on exit the panes come back.
    private func alternateScreen(_ on: Bool) {
        guard fileView == nil, layout.alternateScreen(on) else { return }
        applyLayout()
        if on {
            window?.makeFirstResponder(shell.terminal)
        } else {
            activePane.activate()
            refreshPanelIfStale()
        }
        refreshFunctionKeyBar()
    }

    // MARK: Menu commands

    @objc func togglePanelsCommand(_ sender: Any?) { togglePanels() }
    @objc func toggleOtherPaneCommand(_ sender: Any?) { toggleOtherPane() }
    @objc func shiftPanelsUpCommand(_ sender: Any?) { shiftPanels(1) }
    @objc func shiftPanelsDownCommand(_ sender: Any?) { shiftPanels(-1) }
    @objc func moveDividerLeftCommand(_ sender: Any?) { moveDivider(-1) }
    @objc func moveDividerRightCommand(_ sender: Any?) { moveDivider(1) }
    @objc func insertNameCommand(_ sender: Any?) { insert(.activeName) }
    @objc func insertPathCommand(_ sender: Any?) { insert(.activeFullPath) }
    @objc func insertFolderCommand(_ sender: Any?) { insert(.activeFolder) }
    @objc func previousCommandCommand(_ sender: Any?) { shell.sendEditing([0x1B, 0x5B, 0x41], marksText: true) }
    @objc func nextCommandCommand(_ sender: Any?) { shell.sendEditing([0x1B, 0x5B, 0x42], marksText: true) }
    @objc func searchHistoryCommand(_ sender: Any?) { searchHistory() }
    @objc func interruptCommand(_ sender: Any?) { shell.interrupt() }

    /// ⌘K: the scroll-back goes; at an idle prompt the shell redraws its prompt on a clear screen (⌃L).
    @objc func clearTerminalCommand(_ sender: Any?) {
        shell.terminal.clearScrollback()
        if shell.isIdleAtPrompt {
            shell.terminal.send([0x0C])
        } else if !shell.isRunning {
            shell.terminal.feed(text: "\u{1B}[2J\u{1B}[H")
            shell.showPlaceholder()
        }
    }

    @objc func restartShellCommand(_ sender: Any?) {
        confirmStopShell { [weak self] proceed in
            guard proceed, let self else { return }
            // The next shell starts in the active pane's folder (016).
            self.shell.stop()
            self.toldFolder = nil
        }
    }

    /// The command-line items' state; nil for items that aren't theirs.
    private func validateCommandLineItem(_ item: NSMenuItem) -> Bool? {
        let sheet = window?.attachedSheet != nil
        switch item.action {
        case #selector(togglePanelsCommand(_:)):
            // ⌃O typed into the terminal while a program runs belongs to the program (vim): the key
            // equivalent is off then. Chosen from the menu with the mouse, it always works.
            let fromKey = NSApp.currentEvent?.type == .keyDown
            if fromKey, terminalHasKeyboard, shell.isRunning, !shell.isIdleAtPrompt { return false }
            return !sheet
        case #selector(toggleOtherPaneCommand(_:)):
            item.title = L10n.tr(layout.otherPaneHidden ? "menu.showBothPanes" : "menu.hideOtherPane")
            return panesHaveKeyboard
        case #selector(shiftPanelsUpCommand(_:)), #selector(shiftPanelsDownCommand(_:)):
            return !sheet && !layout.panesHidden
        case #selector(moveDividerLeftCommand(_:)), #selector(moveDividerRightCommand(_:)):
            return !sheet && canMoveDivider
        case #selector(insertNameCommand(_:)), #selector(insertPathCommand(_:)):
            return panesHaveKeyboard && activePane.model.cursorRow != nil
        case #selector(insertFolderCommand(_:)), #selector(previousCommandCommand(_:)), #selector(nextCommandCommand(_:)):
            return panesHaveKeyboard
        case #selector(searchHistoryCommand(_:)):
            return !sheet
        case #selector(interruptCommand(_:)):
            return panesHaveKeyboard && shell.isRunning
        case #selector(clearTerminalCommand(_:)):
            return !sheet
        case #selector(restartShellCommand(_:)):
            return !sheet && shell.isRunning
        default:
            return nil
        }
    }

    // MARK: Quit

    /// Asks before stopping a running command (Quit, Close, Restart Shell). An idle shell just ends.
    func confirmStopShell(_ done: @escaping (Bool) -> Void) {
        guard shell.isCommandRunning, let window else { return done(true) }
        let alert = NSAlert()
        alert.messageText = CommandLineText.quitTitle
        alert.informativeText = CommandLineText.quitMessage
        let stop = alert.addButton(withTitle: L10n.tr("common.stop"))
        stop.keyEquivalent = ""
        let cancel = alert.addButton(withTitle: L10n.tr("common.cancel"))
        cancel.keyEquivalent = "\r"
        alert.setTips(L10n.tr("tip.shell.stop"))
        alert.beginSheetModal(for: window) { response in
            MainActor.assumeIsolated { done(response == .alertFirstButtonReturn) }
        }
    }
}

// MARK: - Session (015)

extension MainWindowController {
    /// A change that matters (spec Clarifications list): one coalesced write about a second later.
    /// `arm: false` (cursor moves) only marks the session dirty; it is written with the next write.
    private func noteSessionChange(arm: Bool = true) {
        guard !restoringSession else { return }
        saver.changed(arm: arm)
    }

    private func noteActiveSide(_ side: Side) {
        guard side != notedActiveSide else { return }
        notedActiveSide = side
        noteSessionChange()
    }

    /// Cursor moves are noted without a write; a sort change (a re-read of the same sort is not one)
    /// arms one. Landings and tab changes come through `onTabsChange`.
    private func noteModelChange(_ pane: PaneViewController, _ change: PaneChange) {
        switch change {
        case .cursor:
            noteSessionChange(arm: false)
        case .rows:
            let side = pane.model.side
            if notedSorts[side] != pane.model.sort {
                notedSorts[side] = pane.model.sort
                noteSessionChange()
            } else if pane.model.tree != nil, notedTreeOpen[side] != pane.model.treeOpenPaths {
                // 035 FR-023: a folder opened or closed.
                notedTreeOpen[side] = pane.model.treeOpenPaths
                noteSessionChange()
            } else {
                noteSessionChange(arm: false)
            }
        case .notice, .selection:
            break
        }
    }

    /// What is saved now (spec restore table, "Yes" rows only).
    func sessionSnapshot() -> SessionState {
        let home = FileManager.default.homeDirectoryForCurrentUser
        func saved(_ pane: PaneViewController) -> PaneSession {
            let current = pane.tabs.currentTabs()
            // 030 stage 1: server and Connections tabs are not saved yet (their session keys come with US6);
            // the active one counts as the tab before it, as 029 does for Found tabs.
            let kept = current.tabs.enumerated().filter { $0.element.remote == nil && !$0.element.isConnections }
            let active = kept.lastIndex { $0.offset <= current.activeIndex } ?? 0
            return PaneSession(tabs: kept.map { TabSession($0.element) }, activeIndex: active, home: home)
        }
        var state = SessionState(left: saved(left), right: saved(right))
        state.activeSide = (paneBeforeFileView ?? activePane).model.side
        state.showHidden = showHidden
        state.splitFraction = split.fraction
        state.terminalRows = layout.savedTerminalRows
        state.panesHidden = layout.savedPanesHidden
        state.otherPaneHidden = layout.otherPaneHidden
        if let side = modes.panelSide, let kind = modes.kind { state.panel = PanelSession(side: side, kind: kind) }
        if let frame = normalFrame ?? window?.frame {
            state.windowFrame = SessionRect(x: frame.origin.x, y: frame.origin.y, width: frame.width, height: frame.height)
        }
        state.functionKeyBar = showFunctionKeyBar
        state.fileViewWrap = fileViewWrap
        return state
    }

    /// The layout part of a restore: terminal, bar, panel, ⌃P, ⌃O and the active pane. The panes'
    /// tabs are already being shown. Nothing here starts the shell.
    private func restoreLayout(_ session: SessionState) {
        if !session.functionKeyBar { setFunctionKeyBarShown(false) }
        layout.restore(terminalRows: session.terminalRows, panesHidden: session.panesHidden, otherPaneHidden: false)
        var active = pane(on: session.activeSide)
        if let panel = session.panel {
            // 013: a side covered by a panel is never the active pane.
            if active.model.side == panel.side { active = pane(on: panel.side.other) }
            lastActivePane = active
            togglePanel(panel.kind, announcing: false)
        }
        lastActivePane = active
        active.activate()
        if session.otherPaneHidden { toggleOtherPane() }
        applyLayout()
        shell.showPlaceholder()
    }

    /// The saved frame, moved and shrunk onto a connected screen (FR-008).
    private func placeWindow(_ saved: SessionRect) {
        guard let window else { return }
        // `NSScreen.screens[0]` is the main screen (the menu bar's).
        let screens = NSScreen.screens.map { screen in
            let frame = screen.visibleFrame
            return SessionRect(x: frame.origin.x, y: frame.origin.y, width: frame.width, height: frame.height)
        }
        guard let placed = WindowPlacement.place(saved, screens: screens, minWidth: Double(window.minSize.width),
                                                 minHeight: Double(window.minSize.height)) else { return }
        window.setFrame(NSRect(x: placed.x, y: placed.y, width: placed.width, height: placed.height), display: false)
    }

    // MARK: Window frame

    func windowDidMove(_ notification: Notification) { windowFrameChanged() }

    func windowDidResize(_ notification: Notification) {
        // During a live resize, only its end is noted.
        guard window?.inLiveResize != true else { return }
        windowFrameChanged()
    }

    func windowDidEndLiveResize(_ notification: Notification) { windowFrameChanged() }

    private func windowFrameChanged() {
        guard let window, !window.styleMask.contains(.fullScreen) else { return }
        guard window.frame != normalFrame else { return }
        normalFrame = window.frame
        noteSessionChange()
    }
}

#if DEBUG
// MARK: - Debug-only verification (specs/015 quickstart)

extension MainWindowController {
    /// Runs `FM_DEBUG_ACTIONS` steps, `;`-separated, one per one-shot dispatch (no timer, no
    /// keystrokes, no activation). Debug builds only.
    func runDebugActions(_ script: String) {
        var steps = script.split(separator: ";").map { String($0) }
        guard !steps.isEmpty else { return }
        let step = steps.removeFirst()
        let rest = steps.joined(separator: ";")
        var delay = 0.6
        let parts = step.split(separator: ":", maxSplits: 2).map(String.init)
        let side: Side = parts.count > 1 && parts[1] == "R" ? .right : .left
        let target = pane(on: side)
        switch parts[0] {
        case "open": if parts.count > 2 { target.model.open(folder: URL(filePath: parts[2], directoryHint: .isDirectory)) }
        case "newtab": newTab(in: target)
        // 045: the memory launch tests' browsing script.
        case "thumbs": target.tabs.toggleThumbnails(target.tabs.active.id)
        case "tree": target.tabs.toggleTree(target.tabs.active.id)
        case "ribbon": target.toggleRibbonHere()
        case "memory-pressure": MemoryRelief.pressure()
        case "wait": if parts.count > 1, let seconds = Double(parts[1]) { delay = seconds }
        case "done":
            // The script got here: `FM_DEBUG_DONE` is written (the memory launch tests wait for it).
            if let path = ProcessInfo.processInfo.environment["FM_DEBUG_DONE"] {
                FileManager.default.createFile(atPath: path, contents: Data())
            }
        case "closetab":
            if target.tabs.list.count > 1 { _ = target.tabs.close(target.tabs.active.id, confirmed: true) }
        case "pin": target.tabs.togglePin(target.tabs.active.id)
        case "sort": if parts.count > 2 { target.model.choose(Self.debugColumn(parts[2])) }
        case "active": target.activate()
        case "hidden": target.toggleHiddenHere()
        case "fkbar": toggleFunctionKeyBar(nil)
        case "panel": togglePanel(parts.count > 1 && parts[1] == "quickView" ? .quickView : .info)
        case "otherpane": toggleOtherPane()
        case "rows":
            if parts.count > 1, let rows = Int(parts[1]), layout.setTerminalRows(rows, in: space) {
                applyLayout()
                noteSessionChange()
            }
        case "view":
            // 015 extension: F3 on a file, then `wrap` toggles its wrap, `closeview` quits it.
            if parts.count > 2 { openViewer(URL(filePath: parts[2])) }
        case "wrap": fileView?.toggleWrapCommand(nil)
        case "closeview": fileView?.quitViewerCommand(nil)
        case "setw":
            // 015 extension: `setw:L:size=150` sets a width in code, for AppKit's column autosave.
            if parts.count > 2 {
                for pair in parts[2].split(separator: ",") {
                    let kv = pair.split(separator: "=")
                    if kv.count == 2, let width = Double(kv[1]) {
                        target.table.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier(String(kv[0])))?.width = CGFloat(width)
                    }
                }
            }
        case "dump":
            // What the window really shows (not the saved model), to `FM_DEBUG_DUMP`.
            if let path = ProcessInfo.processInfo.environment["FM_DEBUG_DUMP"] { debugDump(to: path) }
        case "split":
            if parts.count > 1, let fraction = Double(parts[1]) {
                split = PaneSplit(fraction: fraction)
                applySplit()
                noteSessionChange()
            }
        case "panes":
            // ⌃O's layout without starting the shell.
            layout.togglePanes()
            applyLayout()
            noteSessionChange()
        case "frame":
            let numbers = parts.dropFirst().joined(separator: ":").split(separator: ",").compactMap { Double($0) }
            if numbers.count == 4 { window?.setFrame(NSRect(x: numbers[0], y: numbers[1], width: numbers[2], height: numbers[3]), display: true) }
        case "run":
            // A command line typed into the shell's own pty (no key events), then Return.
            let command = parts.dropFirst().joined(separator: ":")
            shell.type(command)
            shell.run()
            delay = 1.5
        case "type":
            // 016: text on the shell's line from the panes, without Return.
            shell.type(parts.dropFirst().joined(separator: ":"))
        case "return":
            shell.run()
            delay = 1.5
        case "tab":
            // 016: Tab from the active pane (the shell follows the other pane).
            switchPane(from: activePane)
        case "swap":
            swapPanes()
        case "fav":
            // 017: toggles the pane's folder as a favourite.
            if let folder = target.model.folder { target.toggleFavorite(folder) }
        case "favrename":
            if parts.count > 2, let index = Int(parts[1]), favorites.items.indices.contains(index) {
                favorites.rename(path: favorites.items[index].path, to: parts[2])
            }
        case "favright":
            if parts.count > 1, let index = Int(parts[1]), favorites.items.indices.contains(index) {
                favorites.move(path: favorites.items[index].path, by: 1)
            }
        case "restart":
            shell.stop()
            toldFolder = nil
        case "quit":
            NSApp.terminate(nil)
            return
        default:
            // 052: the memory probe's steps (DebugProbe.swift).
            switch probeAction(parts, target: target) {
            case .next(let seconds): delay = seconds
            case .pause:
                DebugProbe.resume = { [weak self] in self?.runDebugActions(rest) }
                return
            case .unknown: break
            }
        }
        guard !rest.isEmpty else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            MainActor.assumeIsolated { self?.runDebugActions(rest) }
        }
    }

    /// One JSON line of on-screen geometry, appended to `path` (debug verification only).
    private func debugDump(to path: String) {
        let total = Double(splitView.bounds.width - splitView.dividerThickness)
        var object: [String: Any] = [
            "leftShare": total > 0 ? (Double(leftSlot.frame.width) / total * 1000).rounded() / 1000 : -1,
            "leftHidden": leftSlot.isHidden, "rightHidden": rightSlot.isHidden,
            "panesHidden": splitView.isHidden,
            "terminalHeight": Double(terminalHeight?.constant ?? -1),
            "terminalRows": layout.terminalRows(in: space),
            "panel": sidePanel.map { _ in coveredPane === left ? "left" : "right" } ?? "none",
            "fkbar": showFunctionKeyBar,
            "fileViewWrap": fileViewWrap,
            "viewerOpen": fileView.map { "\($0.url.lastPathComponent) wrap=\($0.wrap)" } ?? "none",
        ]
        if let frame = window?.frame { object["frame"] = [frame.minX, frame.minY, frame.width, frame.height].map(Double.init) }
        for pane in [left, right] {
            var columns: [String: Any] = ["pane": Int(pane.table.enclosingScrollView?.contentView.bounds.width ?? 0)]
            for column in pane.table.tableColumns {
                columns[column.identifier.rawValue] = column.isHidden ? "hidden" : Int(column.width)
            }
            object[pane.model.side == .left ? "leftColumns" : "rightColumns"] = columns
        }
        guard var data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return }
        data.append(0x0A)
        if let handle = FileHandle(forWritingAtPath: path) {
            handle.seekToEndOfFile()
            handle.write(data)
            try? handle.close()
        } else {
            FileManager.default.createFile(atPath: path, contents: data)
        }
    }

    private static func debugColumn(_ name: String) -> SortColumn {
        switch name {
        case "ext": .ext
        case "size": .size
        case "modified": .modified
        default: .name
        }
    }
}
#endif

/// The main area: tells the window when its size changed, so the terminal keeps whole rows.
@MainActor
final class LayoutReportingView: NSView {
    var onLayout: (() -> Void)?

    override func layout() {
        super.layout()
        onLayout?()
    }
}

/// The bar between the panes and the terminal (012): drag it to give the terminal more or fewer
/// rows (snapped to whole rows), double-click it for one row ⇄ half the window. The keyboard path
/// is View › Grow Terminal / Shrink Terminal.
@MainActor
final class TerminalDivider: NSView {
    static let thickness: CGFloat = 5
    /// The pointer, in window coordinates, while dragging.
    var onDrag: ((NSPoint) -> Void)?
    var onDoubleClick: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(true)
        setAccessibilityRole(.splitter)
        setAccessibilityLabel(CommandLineText.dividerLabel)
        toolTip = L10n.tr("tip.terminalDivider")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.separatorColor.setFill()
        NSRect(x: 0, y: (bounds.height - 1) / 2, width: bounds.width, height: 1).fill()
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .resizeUpDown)
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { return onDoubleClick?() ?? () }
        guard let window else { return }
        // Event-driven tracking until the button is released (no timers).
        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            onDrag?(next.locationInWindow)
            if next.type == .leftMouseUp { break }
        }
    }
}

// MARK: - Info and Quick View panels (013)

/// What the Info panel read in the background, kept so size updates redraw without reading again.
struct InfoSnapshot: Sendable {
    var system: SystemFacts
    var volume: VolumeFacts?
    var details: ItemDetails?
    var folderPath: String?
    var summary: SelectionSummary
    var description: (name: String, text: String, truncated: Bool)?
    var descriptionURL: URL?
}

extension MainWindowController {
    private func pane(on side: Side) -> PaneViewController {
        side == .left ? left : right
    }

    /// The side hidden under the panel, if any.
    private var coveredPane: PaneViewController? {
        modes.panelSide.map { pane(on: $0) }
    }

    /// A side's place in the split view (its pane, and the panel when it covers that side).
    private func slotView(_ pane: PaneViewController) -> NSView {
        pane === left ? leftSlot : rightSlot
    }

    private static func pin(_ view: NSView, in slot: NSView) {
        view.translatesAutoresizingMaskIntoConstraints = false
        slot.addSubview(view)
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: slot.topAnchor),
            view.bottomAnchor.constraint(equalTo: slot.bottomAnchor),
            view.leadingAnchor.constraint(equalTo: slot.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: slot.trailingAnchor),
        ])
    }

    private var panelHasKeyboard: Bool { sidePanel?.hasKeyboard ?? false }

    // MARK: Divider (013 fix)

    /// Puts the divider back where the user left it (after a toggle or swap); nothing while ⌃P shows
    /// one side alone.
    private func applySplit() {
        guard !layout.otherPaneHidden, !leftSlot.isHidden, !rightSlot.isHidden, splitView.bounds.width > 0 else { return }
        let want = CGFloat(split.leftWidth(total: Double(splitView.bounds.width),
                                           divider: Double(splitView.dividerThickness))).rounded()
        if abs(leftSlot.frame.width - want) > 0.5 { splitView.setPosition(want, ofDividerAt: 0) }
    }

    /// 032 FR-005: both sides show and there is room for two.
    private var canMoveDivider: Bool {
        fileView == nil && !layout.panesHidden && !layout.otherPaneHidden && !leftSlot.isHidden && !rightSlot.isHidden
            && Double(splitView.bounds.width - splitView.dividerThickness) > 2 * PaneSplit.minimumSide
    }

    /// ⌥⌘← / ⌥⌘→ (032): the divider moves a step and stays there, as after a drag.
    private func moveDivider(_ steps: Int) {
        guard canMoveDivider,
              split.nudge(by: steps, total: Double(splitView.bounds.width), divider: Double(splitView.dividerThickness))
        else { return }
        applySplit()
        noteSessionChange()
    }

    /// The panel follows its slot when the divider moves or the window resizes.
    func splitViewDidResizeSubviews(_ notification: Notification) {
        positionPanel()
    }

    /// The user's divider drag: the share follows the pointer (within `PaneSplit`'s limits). A toggle,
    /// a swap, a window resize or a panel's content never comes through here.
    func splitView(_ splitView: NSSplitView, constrainSplitPosition proposedPosition: CGFloat,
                   ofSubviewAt dividerIndex: Int) -> CGFloat {
        guard !layout.otherPaneHidden, splitView.bounds.width > 0 else { return proposedPosition }
        if split.leftWidthChanged(to: Double(proposedPosition), total: Double(splitView.bounds.width),
                                  divider: Double(splitView.dividerThickness), cause: .dividerDrag) {
            noteSessionChange()
        }
        return CGFloat(split.leftWidth(total: Double(splitView.bounds.width), divider: Double(splitView.dividerThickness)))
    }


    /// Shows the panel in the covered side's slot (over its hidden pane) and the other side's pane.
    private func placePanel() {
        if let responder = window?.firstResponder as? NSView, responder.isDescendant(of: splitView) {
            // Resign first, so a list leaving the screen updates its pane's active state; the caller
            // gives the keyboard to the file pane afterwards.
            window?.makeFirstResponder(nil)
        }
        let covered = coveredPane
        for pane in [left, right] where pane.view.isHidden != (pane === covered) { pane.view.isHidden = pane === covered }
        guard let sidePanel, covered != nil else {
            sidePanel?.view.removeFromSuperview()
            applySplit()
            return
        }
        // Over the split view, not in it: a change inside a split view's subview makes it re-tile that
        // side down to its content's fitting width (the 013 collapse). Placed by frame.
        if sidePanel.view.superview !== mainArea {
            sidePanel.view.removeFromSuperview()
            sidePanel.view.translatesAutoresizingMaskIntoConstraints = true
            sidePanel.view.autoresizingMask = []
            mainArea.addSubview(sidePanel.view, positioned: .above, relativeTo: splitView)
        }
        applySplit()
        positionPanel()
    }

    /// Lays the panel exactly over its side's slot; hidden whenever that slot or the panes are.
    private func positionPanel(inLayout: Bool = false) {
        guard let sidePanel, let covered = coveredPane else { return }
        let slot = slotView(covered)
        let hidden = fileView != nil || splitView.isHidden || slot.isHidden
        if sidePanel.view.isHidden != hidden { sidePanel.view.isHidden = hidden }
        guard !hidden else { return }
        if !inLayout { splitView.layoutSubtreeIfNeeded() }
        let frame = mainArea.convert(slot.bounds, from: slot)
        if sidePanel.view.frame != frame { sidePanel.view.frame = frame }
    }

    // MARK: Showing and hiding

    /// ⌃L / ⌃Q (Far): the side opposite the file pane shows `kind`; the same key brings its list
    /// back; the other key switches.
    func togglePanel(_ kind: PanelKind, announcing: Bool = true) {
        guard fileView == nil, window?.attachedSheet == nil else { return }
        noteSessionChange()
        let file = activePane
        let panelHadKeyboard = panelHasKeyboard
        let change = modes.toggle(kind, active: file.model.side)
        switch change {
        case .shown(let side, let kind):
            let covered = pane(on: side)
            let controller = SidePanelController(kind: kind, side: side)
            configure(controller)
            covered.model.suspend()
            sidePanel = controller
            placePanel()
            file.activate()
        case .switched(_, let kind):
            stopSizeCalculation(record: true)
            sidePanel?.setKind(kind)
            if !panelHadKeyboard { file.activate() }
        case .closed(let side):
            closePanel(uncovering: pane(on: side))
            file.activate()
        }
        panelGate.reset()
        panelKey = nil
        if sidePanel != nil { paneChanged(file, nil) }
        if announcing { announce(PanelText.announcement(change)) }
        refreshFunctionKeyBar()
    }

    private func closePanel(uncovering pane: PaneViewController) {
        stopSizeCalculation(record: false)
        panelGate.reset()
        panelToken += 1
        lastInfo = nil
        lastFolderDetails = nil
        descriptionURL = nil
        sizeResults = [:]
        refreshStatusTotals()
        sidePanel?.view.removeFromSuperview()
        sidePanel = nil
        placePanel()
        pane.model.resume()
    }

    private func configure(_ controller: SidePanelController) {
        controller.onLeave = { [weak self] in self?.leavePanel() }
        controller.onEscape = { [weak self] in
            guard let self else { return }
            if self.sizeCancel != nil { self.stopSizeCalculation(record: true) } else { self.leavePanel() }
        }
        controller.onViewDescription = { [weak self] in
            guard let self, let url = self.descriptionURL else { return NSSound.beep() }
            self.openViewer(url)
        }
        controller.onEditDescription = { [weak self] in
            guard let self, let url = self.descriptionURL else { return NSSound.beep() }
            self.openEditor(url)
        }
    }

    /// Tab / Esc in the panel: back to the file pane (with ⌃P on, it is then the one shown).
    private func leavePanel() {
        let file = activePane
        if layout.otherPaneHidden {
            slotView(file).isHidden = false
            slotView(other(than: file)).isHidden = true
            splitView.adjustSubviews()
            positionPanel()
        }
        file.activate()
    }

    /// ⌘U with a panel (Far Ctrl+U): the active tabs have exchanged folders; the panel moves to the
    /// other side and the file pane, now on the other side, keeps the keyboard.
    private func swapPanel() {
        guard let side = modes.panelSide, let sidePanel else { return }
        let wasCovered = pane(on: side)
        let wasFile = pane(on: side.other)
        stopSizeCalculation(record: false)
        sizeResults = [:]
        refreshStatusTotals()
        modes.swapSides()
        sidePanel.side = side.other
        wasFile.model.suspend()
        placePanel()
        wasCovered.model.resume()
        lastActivePane = wasCovered
        wasCovered.activate()
        panelGate.reset()
        panelKey = nil
        paneChanged(wasCovered, nil)
    }

    // MARK: Following the file pane

    /// Every change of a pane's model; only the file pane's matter. `change` nil: a forced refresh.
    private func paneChanged(_ pane: PaneViewController, _ change: PaneChange?) {
        guard let sidePanel, pane.model.side != modes.panelSide else { return }
        if change == .rows { rereadCount += 1 }
        guard fileView == nil else { return }
        // A running size stops as soon as what it measures is no longer what the panel is about.
        if let sizeRunning, sizeSignature(sizeTargets()) != sizeRunning { stopSizeCalculation(record: true) }
        let key = makeKey(pane)
        guard let urgency = key.urgency(from: panelKey) else { return }
        panelKey = key
        if splitView.isHidden || sidePanel.view.superview?.isHidden != false || layout.panesHidden {
            panelStale = true
            panelGate.reset()
            return
        }
        panelGate.submit(key, urgency: urgency) { [weak self] _ in self?.refreshPanel() }
    }

    private func refreshPanelIfStale() {
        guard panelStale, sidePanel != nil else { return }
        panelStale = false
        panelKey = nil
        paneChanged(activePane, nil)
    }

    private func makeKey(_ pane: PaneViewController) -> PanelKey {
        // 047 FR-050: the Network list's cursor row (and where its computer answers).
        if pane.showsNetwork {
            return PanelKey(folder: LocationMenu.networkPath, item: pane.networkList.panelItem, isParent: false,
                            selection: [], reread: rereadCount)
        }
        let model = pane.model
        let row = model.cursorRow
        var isParent = false
        if case .parent = row { isParent = true }
        return PanelKey(folder: model.folder?.path(percentEncoded: false), item: row?.entry?.name, isParent: isParent,
                        selection: model.selectedEntries.map(\.name), reread: rereadCount)
    }

    /// Reads what the panel shows, off the main thread; a newer refresh drops this one's result.
    private func refreshPanel() {
        guard let sidePanel else { return }
        panelStale = false
        panelToken += 1
        let token = panelToken
        let model = activePane.model
        let folder = model.folder
        let row = model.cursorRow
        // 047 FR-050: the Network list: the row's facts; its computer looked up once if needed.
        if activePane.showsNetwork {
            lastFolderDetails = nil
            lastInfo = nil
            let list = activePane.networkList
            sidePanel.setDetail(NetworkText.network)
            switch sidePanel.kind {
            case .info:
                list.lookUpForInfo()
                sidePanel.showSections(list.infoSection.map { [$0] } ?? [], description: nil)
            case .quickView:
                sidePanel.showMessage(NetworkText.quickViewUnavailable)
            }
            return
        }
        // 030 (T055): a server tab: Info shows the listing's facts; Quick View downloads nothing.
        if model.showsRemote || model.showsConnections {
            lastFolderDetails = nil
            lastInfo = nil
            let connection = model.remote.flatMap { connections.connection($0.connection) }
            sidePanel.setDetail(model.remote.flatMap { connections.headerText($0) } ?? RemoteText.connectionsTab)
            switch sidePanel.kind {
            case .info:
                var sections: [PanelSection] = []
                if let entry = row?.entry { sections.append(RemoteText.infoSection(entry, connection: connection)) }
                sidePanel.showSections(sections, description: nil)
            case .quickView:
                sidePanel.showMessage(RemoteText.quickViewUnavailable)
            }
            return
        }
        switch sidePanel.kind {
        case .info:
            let names = model.listing?.entries.map(\.name) ?? []
            let summary = model.summary
            let computer = computerName
            let item = row?.entry?.url
            sidePanel.setDetail(folder?.path(percentEncoded: false) ?? PanelText.noFolder)
            Task { [weak self] in
                let snapshot = await Task.detached(priority: .userInitiated) {
                    Self.readInfo(folder: folder, item: item, names: names, summary: summary, computerName: computer)
                }.value
                guard let self, token == self.panelToken, self.sidePanel?.kind == .info else { return }
                self.lastInfo = snapshot
                self.descriptionURL = snapshot.descriptionURL
                self.renderInfo()
            }
        case .quickView:
            lastFolderDetails = nil
            switch QuickViewTarget.decide(row: row) {
            case .nothing:
                sidePanel.setDetail("")
                sidePanel.showMessage(folder == nil ? PanelText.noFolder : PanelText.emptyFolder)
            case .parent:
                sidePanel.setDetail(folder?.lastPathComponent ?? "")
                var sections = [PanelText.folder(path: folder?.path(percentEncoded: false), summary: model.summary)]
                if let selection = PanelText.selection(model.summary, size: currentSizeState()) { sections.append(selection) }
                sidePanel.showSections(sections, description: nil)
            case .folder(let url), .brokenLink(let url):
                sidePanel.setDetail(url.lastPathComponent)
                Task { [weak self] in
                    let details = await Task.detached(priority: .userInitiated) { ItemDetails.read(url) }.value
                    guard let self, token == self.panelToken, let panel = self.sidePanel, panel.kind == .quickView else { return }
                    if details.isSymlink, details.linkTargetExists == false {
                        panel.showMessage(PanelText.brokenLink(target: details.linkTarget))
                    } else {
                        self.lastFolderDetails = details
                        self.renderQuickViewFolder()
                    }
                }
            case .onlineOnly(let url):
                // 019: a note instead of a read; reading would download the file.
                sidePanel.setDetail(url.lastPathComponent)
                sidePanel.showMessage(CloudText.quickViewOnlineOnly(
                    name: url.lastPathComponent, drive: CloudDrives.locate(url)?.name ?? L10n.tr("cloud.theCloud")))
            case .file(let url):
                sidePanel.setDetail(url.lastPathComponent)
                Task { [weak self] in
                    let result = await Task.detached(priority: .userInitiated) { Self.readQuickView(url) }.value
                    guard let self, token == self.panelToken, let panel = self.sidePanel, panel.kind == .quickView else { return }
                    switch result {
                    case .success(let read):
                        panel.setDetail(PanelText.quickViewHeader(name: url.lastPathComponent, totalSize: read.totalSize,
                                                                  content: read.content))
                        switch read.content {
                        case .text(let decoded, _, _):
                            panel.showCode(decoded.text, spans: read.spans, label: L10n.tr("panel.quickViewOf", url.lastPathComponent))
                        case .hex(let text, _):
                            panel.showCode(text, spans: [], label: L10n.tr("panel.quickViewOfHex", url.lastPathComponent))
                        case .media(let kind):
                            panel.showMedia(kind, url: url)
                        }
                    case .failure(let error):
                        if error is OnlineOnlySkip {
                            panel.showMessage(CloudText.quickViewOnlineOnly(
                                name: url.lastPathComponent, drive: CloudDrives.locate(url.resolvingSymlinksInPath())?.name
                                    ?? CloudDrives.locate(url)?.name ?? L10n.tr("cloud.theCloud")))
                        } else {
                            panel.showMessage(ViewerViewController.message(for: error, name: url.lastPathComponent, url: url))
                        }
                    }
                }
            }
        }
    }

    private struct QuickViewRead: Sendable {
        var content: QuickViewContent
        var totalSize: Int64
        var spans: [HighlightSpan]
    }

    /// The file's first 64 KB, classified; text is colored here, off the main thread.
    /// 019: Quick View met a file that became online-only (or a link to one): it is not read.
    private struct OnlineOnlySkip: Error {}

    nonisolated private static func readQuickView(_ url: URL) -> Result<QuickViewRead, Error> {
        Result {
            if CloudFileState.isOnlineOnly(url) { throw OnlineOnlySkip() }
            let head = try FileHead.read(url, limit: QuickViewLimits.textBytes)
            let content = QuickViewContent.make(head: head, fileName: url.lastPathComponent)
            var spans: [HighlightSpan] = []
            if case .text(let decoded, let language, _) = content, language != .plain {
                let text = decoded.text as NSString
                let document = HighlightDocument(language: language, text: text)
                spans = document.spans(lines: 0..<document.lineCount, text: text)
            }
            return QuickViewRead(content: content, totalSize: head.totalSize, spans: spans)
        }
    }

    nonisolated private static func readInfo(folder: URL?, item: URL?, names: [String], summary: SelectionSummary,
                                             computerName: String?) -> InfoSnapshot {
        let system = SystemFacts.read(computerName: computerName)
        let volume = folder.flatMap(VolumeFacts.read)
        let details = item.map { ItemDetails.read($0) }
        var description: (name: String, text: String, truncated: Bool)?
        var descriptionURL: URL?
        if let folder, let name = DescriptionFile.pick(names: names) {
            let url = folder.appending(path: name)
            if let read = DescriptionFile.read(url) {
                description = (name, read.text, read.truncated)
                descriptionURL = url
            }
        }
        return InfoSnapshot(system: system, volume: volume, details: details,
                            folderPath: folder?.path(percentEncoded: false), summary: summary,
                            description: description, descriptionURL: descriptionURL)
    }

    /// Draws the Info panel from the last snapshot and the current size state.
    private func renderInfo() {
        guard let sidePanel, sidePanel.kind == .info, let info = lastInfo else { return }
        let size = currentSizeState()
        var sections = [PanelText.system(info.system), PanelText.disk(info.volume),
                        PanelText.folder(path: info.folderPath, summary: info.summary)]
        let selected = info.summary.selectedCount > 0
        if let selection = PanelText.selection(info.summary, size: selected ? size : nil) { sections.append(selection) }
        if let details = info.details {
            sections.append(PanelText.item(details, size: !selected && details.isFolderLike ? size : nil))
        }
        sidePanel.showSections(sections, description: info.description, descriptionMissing: info.folderPath != nil)
    }

    private func renderQuickViewFolder() {
        guard let sidePanel, sidePanel.kind == .quickView, let details = lastFolderDetails else { return }
        let size = currentSizeState()
        var sections = [PanelText.item(details, size: activePane.model.selectedEntries.isEmpty ? size : nil)]
        if let selection = PanelText.selection(activePane.model.summary, size: size) { sections.append(selection) }
        sidePanel.showSections(sections, description: nil)
    }

    /// Redraws the size line wherever the panel shows it.
    private func renderSize() {
        guard let sidePanel else { return }
        switch sidePanel.kind {
        case .info: renderInfo()
        case .quickView:
            if lastFolderDetails != nil {
                renderQuickViewFolder()
            } else if case .parent = activePane.model.cursorRow {
                refreshPanel()
            } else if !activePane.model.selectedEntries.isEmpty {
                // A file under the cursor with a selection: the size shows in the top line.
                sidePanel.setDetail(PanelText.sizeLine(currentSizeState() ?? .notCalculated))
            }
        }
    }

    // MARK: Folder size (⌥F3)

    /// The selection, else the cursor item, else (on `..`) the folder.
    private func sizeTargets() -> [URL] {
        let model = activePane.model
        // 030 FR-031: no ⌥F3 on a server (nothing local to measure); 047: nor in the Network list.
        if model.showsRemote || model.showsConnections || activePane.showsNetwork { return [] }
        let selected = model.selectedEntries.map(\.url)
        if !selected.isEmpty { return selected }
        switch model.cursorRow {
        case .entry(let entry): return entry.kind == .brokenLink ? [] : [entry.url]
        case .parent: return model.folder.map { [$0] } ?? []
        case nil: return []
        }
    }

    private func sizeSignature(_ urls: [URL]) -> String {
        urls.map { $0.path(percentEncoded: false) }.joined(separator: "\n")
    }

    /// The size state for what the panel is about now; nil when no size applies (a lone file).
    private func currentSizeState() -> SizeState? {
        let targets = sizeTargets()
        guard !targets.isEmpty else { return nil }
        if let result = sizeResults[sizeSignature(targets)] { return result }
        let model = activePane.model
        if model.selectedEntries.isEmpty, let entry = model.cursorRow?.entry, !entry.kind.isFolderLike { return nil }
        return .notCalculated
    }

    @objc func calculateSizeCommand(_ sender: Any?) {
        // 031: on a server tab, a recursive SFTP walk; the answer goes to the pane's notice.
        let pane = activePane
        if pane.model.showsRemote {
            let targets = ServerMenuTargets.of(sender) ?? pane.model.commandEntries
            return servers.calculateSize(targets, in: pane)
        }
        if sizeCancel != nil { return stopSizeCalculation(record: true) }
        let targets = sizeTargets()
        guard sidePanel != nil, !targets.isEmpty else { return NSSound.beep() }
        let signature = sizeSignature(targets)
        let cancel = SizeCancel()
        sizeCancel = cancel
        sizeRunning = signature
        sizeResults[signature] = .calculating(FolderSize())
        renderSize()
        // 049 FR-027: a size that takes longer than 1 s shows on the activity line (a one-shot wait).
        sizeName = targets.count == 1 ? targets[0].lastPathComponent : CopyText.count(targets.count, .item)
        let side = pane.model.side
        sizeLineWait = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, let self, self.sizeCancel === cancel else { return }
            var bytes: Int64 = 0
            if case .calculating(let size)? = self.sizeResults[signature] { bytes = size.bytes }
            self.sizeActivity = self.activities.start(.size, text: ActivityText.sizing(self.sizeName, bytes: bytes),
                                                      sides: [side],
                                                      stop: { [weak self] in self?.stopSizeCalculation(record: true) })
        }
        Task { [weak self] in
            let result = await Task.detached(priority: .utility) {
                FolderSizer.measure(targets, cancel: cancel) { progress in
                    DispatchQueue.main.async { [weak self] in
                        MainActor.assumeIsolated { self?.sizeProgress(progress, signature: signature, cancel: cancel) }
                    }
                }
            }.value
            guard let self, self.sizeCancel === cancel else { return }
            self.sizeCancel = nil
            self.sizeRunning = nil
            self.endSizeLine()
            let state: SizeState = result.map { .done($0, Date()) } ?? .cancelled
            self.sizeResults[signature] = state
            self.renderSize()
            self.refreshStatusTotals()
            if let text = PanelText.sizeAnnouncement(state) { self.announce(text) }
        }
    }

    /// 023: a finished size of this folder alone (013), else nil. Never starts a calculation.
    private func knownFolderBytes(_ url: URL) -> Int64? {
        guard case .done(let size, _) = sizeResults[sizeSignature([url])] else { return nil }
        return size.bytes
    }

    /// 023: the known folder sizes changed: both panes redraw their totals.
    private func refreshStatusTotals() {
        left.renderStatusTotals()
        right.renderStatusTotals()
    }

    private func sizeProgress(_ progress: FolderSize, signature: String, cancel: SizeCancel) {
        guard sizeCancel === cancel, !cancel.isCancelled else { return }
        sizeResults[signature] = .calculating(progress)
        renderSize()
        if let sizeActivity { activities.update(sizeActivity, text: ActivityText.sizing(sizeName, bytes: progress.bytes)) }
    }

    /// 049 FR-027: the size's line goes (its result shows in the panel, as before).
    private func endSizeLine() {
        sizeLineWait?.cancel()
        sizeLineWait = nil
        if let sizeActivity { activities.finish(sizeActivity, .done(nil)) }
        sizeActivity = nil
    }

    /// Stops a running calculation (Esc, ⌥F3, item change, panel hidden or closed, window closing).
    private func stopSizeCalculation(record: Bool) {
        guard let cancel = sizeCancel else { return }
        cancel.cancel()
        sizeCancel = nil
        endSizeLine()
        if let sizeRunning {
            if record { sizeResults[sizeRunning] = .cancelled } else { sizeResults[sizeRunning] = nil }
        }
        sizeRunning = nil
        if record {
            renderSize()
            announce(PanelText.sizeAnnouncement(.cancelled) ?? "")
        }
    }

    // MARK: Menu commands

    @objc func infoPanelCommand(_ sender: Any?) { togglePanel(.info) }
    @objc func quickViewPanelCommand(_ sender: Any?) { togglePanel(.quickView) }

    /// The panel items' state; nil for items that aren't theirs. Like 012's ⌃P, the ⌃ keys are live
    /// only while a list or the panel has the keyboard, so the terminal keeps ⌃L (clear) and ⌃Q.
    private func validatePanelItem(_ item: NSMenuItem) -> Bool? {
        let canAct = window?.attachedSheet == nil && fileView == nil && !layout.panesHidden
            && (panesHaveKeyboard || panelHasKeyboard)
        switch item.action {
        case #selector(infoPanelCommand(_:)):
            item.state = modes.kind == .info ? .on : .off
            return canAct
        case #selector(quickViewPanelCommand(_:)):
            item.state = modes.kind == .quickView ? .on : .off
            return canAct
        case #selector(calculateSizeCommand(_:)) where activePane.model.showsRemote:
            item.title = servers.isCalculating ? PanelText.stopCalculating : PanelText.calculateSize
            return window?.attachedSheet == nil && fileView == nil && panesHaveKeyboard
                && (servers.isCalculating || (activePane.model.remoteConnected && !activePane.model.commandEntries.isEmpty))
        case #selector(calculateSizeCommand(_:)):
            item.title = sizeCancel != nil ? PanelText.stopCalculating : PanelText.calculateSize
            return canAct && sidePanel != nil && (sizeCancel != nil || !sizeTargets().isEmpty)
        default:
            return nil
        }
    }
}

// MARK: - SFTP connections (030)

extension MainWindowController: RemoteHost, ConnectionCommands, NetworkCommands {
    var connectionList: ConnectionList { connections.list }

    func connection(_ id: ConnectionID) -> Connection? { connections.connection(id) }

    func headerText(_ ref: RemoteRef) -> String? { connections.headerText(ref) }

    /// The panes follow their connections' states, and a drop turns their rows stale (FR-032).
    fileprivate func observeConnections() {
        connections.onStateChange = { [weak self] id, state in
            guard let self else { return }
            for pane in [self.left, self.right] where pane.model.remote?.connection == id {
                if case .disconnected(let error) = state, pane.model.listing != nil {
                    pane.model.markDisconnected(error)
                } else {
                    pane.model.setRemoteState(state)
                }
            }
            self.refreshFunctionKeyBar()
        }
        // 031 R1: the shell probe answered: ⇧F5 and F5's label may change.
        connections.onShellChange = { [weak self] _, _ in self?.refreshFunctionKeyBar() }
        connections.onDisconnect = { [weak self] id, _ in
            guard let self, let name = self.connections.connection(id)?.name else { return }
            self.announce(RemoteText.disconnectedAnnouncement(name))
            self.syncConnections()
        }
        connectionsToken = connections.book.addObserver { [weak self] in
            guard let self else { return }
            for pane in [self.left, self.right] { pane.connectionsChanged() }
        }
    }

    /// The connections the two panes' tabs show stay open; the others end (FR-003).
    func relieveMemory() {
        // 050 FR-083 / FR-005: passwords, encodings and entry lists only for archives a tab still shows.
        // A shown tab's stored folder is only updated when the tab is left: the folder each pane shows now, and the one
        // it is opening, count too (else a tab change dropped the listing, just read, of the archive being opened).
        let panes = Self.live.allObjects.flatMap { [$0.left, $0.right] }
        let open = Set((panes.flatMap { $0.tabs.list.tabs.map(\.folder) } + panes.compactMap(\.model.folder)
                        + panes.compactMap(\.model.navigating))
            .compactMap { ArchiveURL.ref(of: $0)?.archive.standardizedFileURL.path })
        ArchiveSessions.shared.keepOnly(open)
        let tabs = Self.live.allObjects.flatMap { $0.left.tabs.list.tabs + $0.right.tabs.list.tabs }
        let showing = panes.filter { ThumbnailRules.isShown($0.tabs.active) || RibbonRules.isShown($0.tabs.active) }
        let folders = PictureCacheRules.keptFolders(tabs, shown: showing.compactMap(\.model.folder))
        if folders != pictureFolders {
            let shrank = pictureFolders.map { old in folders.map { !old.isSubset(of: $0) } ?? false } ?? (folders != nil)
            pictureFolders = folders
            if shrank { MemoryRelief.dropPictures(keeping: folders) }
        }
        // 052 FR-005: a closed tab's (or a switched-off) tree's folder counts go with it.
        if FolderCountLoader.shared.cachedCount > 0 {
            let trees = PictureCacheRules.treeFolders(tabs, shown: panes.filter(\.model.showsTree).compactMap(\.model.folder))
            FolderCountLoader.shared.drop { !PictureCacheRules.keeps($0, folders: trees) }
        }
    }

    fileprivate func syncConnections() {
        connections.tabsUse(left.tabs.connectionsInUse.union(right.tabs.connectionsInUse))
    }

    /// File › New Connection… (no key): the sheet for the active pane.
    @objc func newConnectionCommand(_ sender: Any?) {
        newConnection(in: activePane)
    }

    fileprivate var canOpenConnectionSheet: Bool {
        guard let window else { return false }
        return window.attachedSheet == nil && fileView == nil && !layout.panesHidden && connectionSheet == nil
    }

    func newConnection(in pane: PaneViewController) {
        // ⇧F4 inside a group of the Connections tab: the new connection goes there.
        newConnection(in: pane, group: pane.model.showsConnections ? pane.connectionsList.currentGroup : nil)
    }

    fileprivate func newConnection(in pane: PaneViewController, group: GroupID?) {
        guard canOpenConnectionSheet else { return }
        var prefill = ConnectionSheet.newDraft()
        prefill.group = group
        present(ConnectionSheet(editing: nil, list: connections.list, prefill: prefill), for: pane)
    }

    /// FR-067 / T072: the sheet with the saved values. In use, it says the change applies at the next connect;
    /// Save moves a saved password when host, user or port change (FR-018) and never disconnects anything.
    func editConnection(_ id: ConnectionID, in pane: PaneViewController) {
        guard canOpenConnectionSheet, let connection = connections.connection(id) else { return }
        let saved = connections.hasSavedSecret(connection)
        let sheet = ConnectionSheet(editing: connection, list: connections.list, inUse: isInUse(id),
                                    hasSavedPassword: saved.password, hasSavedPassphrase: saved.passphrase)
        present(sheet, for: pane)
    }

    /// A tab shows the connection, or it is connected or connecting.
    fileprivate func isInUse(_ id: ConnectionID) -> Bool {
        left.tabs.connectionsInUse.contains(id) || right.tabs.connectionsInUse.contains(id) || connections.isActive(id)
    }

    private func present(_ sheet: ConnectionSheet, for pane: PaneViewController) {
        guard let window else { return }
        sheet.commit = { [weak self] draft in self?.connections.save(draft) }
        sheet.test = { [weak self] connection, password in
            guard let self else { return ("", false) }
            return await self.connections.test(connection, ui: self.prompts, oneTimePassword: password)
        }
        sheet.stopTest = { [weak self] in self?.connections.stopTest() }
        sheet.resolveAlias = { [weak self] alias in await self?.connections.resolve(alias: alias) }
        connectionSheet = sheet
        sheet.present(on: window) { [weak self, weak pane] outcome in
            guard let self else { return }
            self.connectionSheet = nil
            guard let pane else { return }
            switch outcome {
            case .connect(let connection, let password)?:
                self.connect(connection.id, in: pane, newTab: false, oneTimePassword: password)
            case .saved(let connection)?:
                if pane.model.showsConnections { pane.connectionsList.select(.connection(connection.id)) }
                pane.activate()
            case nil:
                pane.activate()
            }
        }
    }

    func connect(_ id: ConnectionID, in pane: PaneViewController, newTab: Bool) {
        connect(id, in: pane, newTab: newTab, oneTimePassword: nil)
    }

    /// Signs in (prompting as needed), then shows the start folder in the pane's active tab (or a new tab).
    /// Cancelled: "Connection cancelled" and nothing changes; failed: the reason, in plain words (FR-052).
    /// FR-068: from the Connections tab or into a new tab, the tab becomes the server tab at once and shows
    /// "Connecting to ‹host›…" with Cancel; from a local folder tab the pane's notice says it (Esc cancels).
    private func connect(_ id: ConnectionID, in pane: PaneViewController, newTab: Bool, oneTimePassword: String?) {
        guard let connection = connections.connection(id) else { return }
        pane.activate()
        let alreadyConnected = connections.state(id).isConnected
        // 049 FR-028: "Connecting to ‹server›…" with Stop on the activity line.
        var connecting: ActivityID?
        if !alreadyConnected {
            connecting = activities.start(.connect, text: RemoteText.connectingTo(connection.name), sides: [pane.model.side],
                                          stop: { [weak self, weak pane] in if let pane { self?.cancelConnect(pane) } })
            announce(RemoteText.connectingAnnouncement(connection.name))
        }
        let inTab = !alreadyConnected && (newTab || pane.model.showsConnections)
        let hold = UserToken()
        pendingConnects[ObjectIdentifier(pane)] = id
        Task { [weak self, weak pane] in
            guard let self else { return }
            var newTab = newTab
            if inTab, let pane {
                let start = connection.startFolder.flatMap { $0.hasPrefix("/") ? $0 : nil } ?? "/"
                await pane.tabs.openRemote(RemoteRef(connection: id, path: start), newTab: newTab)?.value
                newTab = false
                pane.model.setRemoteState(.connecting(.resolving))
            }
            let result = await self.connections.connect(id, ui: self.prompts, oneTimePassword: oneTimePassword, hold: hold)
            defer { self.connections.release(hold, of: id) }
            if let connecting { self.activities.finish(connecting, .done(nil)) }
            guard let pane else { return }
            self.pendingConnects[ObjectIdentifier(pane)] = nil
            switch result {
            case .success(let connected):
                let ref = RemoteRef(connection: id, path: connected.start)
                // The tab takes the connection over before the connect's own hold ends (see `connect`).
                await pane.tabs.openRemote(ref, newTab: newTab)?.value
                pane.model.setRemoteState(self.connections.state(id))
                self.syncConnections()
                if let missing = connected.startFolderMissing {
                    pane.model.showNotice(RemoteText.message(.startFolderNotFound(missing), self.connections.context(id)))
                }
                self.announce(RemoteText.connectedAnnouncement(connection.name))
                pane.activate()
            case .failure(let error):
                self.syncConnections()
                self.connectFailed(error, connection: connection, pane: pane)
            }
        }
    }

    /// FR-068: Cancel / Esc: the pane's connect in progress ends (an open prompt answers Cancel).
    func cancelConnect(_ pane: PaneViewController) {
        var target = pendingConnects[ObjectIdentifier(pane)]
        if let ref = pane.model.remote, connections.state(ref.connection).isConnecting { target = ref.connection }
        guard let target, connections.state(target).isConnecting else { return }
        prompts.cancelAll()
        connections.cancelConnect(target)
    }

    func resolvedUser(_ id: ConnectionID) -> String? { connections.resolvedUser(id) }

    private func connectFailed(_ error: RemoteError, connection: Connection, pane: PaneViewController) {
        if case .hostKeyChanged(let change) = error { prompts.showHostKeyChanged(change, connection: connection) }
        let text = error == .cancelled ? RemoteText.cancelledNotice
            : RemoteText.message(error, connections.context(connection.id))
        if pane.model.remote?.connection == connection.id { pane.model.setRemoteState(connections.state(connection.id)) }
        // 049 FR-005: a failure stays until replaced; a cancel is timed.
        pane.model.showNotice(text, lasting: error == .cancelled ? .timed : .untilReplaced)
        announce(text)
    }

    /// Connect / Reconnect / Return / ⌘R on a server tab that isn't connected: connect, then list it again
    /// (a user command, FR-047).
    func reconnect(_ pane: PaneViewController) {
        guard let ref = pane.model.remote, let connection = connections.connection(ref.connection) else { return }
        if connections.state(ref.connection).isConnected {
            pane.model.setRemoteState(connections.state(ref.connection))
            pane.model.reloadRemote()
            return
        }
        pane.model.setRemoteState(.connecting(.resolving))
        announce(RemoteText.connectingAnnouncement(connection.name))
        let connecting = activities.start(.connect, text: RemoteText.connectingTo(connection.name), sides: [pane.model.side],
                                          stop: { [weak self, weak pane] in if let pane { self?.cancelConnect(pane) } })
        let hold = UserToken()
        Task { [weak self, weak pane] in
            guard let self else { return }
            let result = await self.connections.connect(ref.connection, ui: self.prompts, hold: hold)
            defer { self.connections.release(hold, of: ref.connection) }
            self.activities.finish(connecting, .done(nil))
            guard let pane else { return }
            self.syncConnections()
            switch result {
            case .success:
                guard pane.model.remote?.connection == ref.connection else { return }
                pane.model.setRemoteState(self.connections.state(ref.connection))
                await pane.model.reloadRemote()?.value
                self.syncConnections()
                self.announce(RemoteText.connectedAnnouncement(connection.name))
            case .failure(let error):
                self.connectFailed(error, connection: connection, pane: pane)
            }
        }
    }

    func viewRemoteFile(_ url: URL, from pane: PaneViewController) {
        guard let window, fileView == nil, window.attachedSheet == nil, pane.model.remoteConnected else { return }
        remoteFiles.view(url, from: pane, window: window) { [weak self] copy, subtitle in
            guard let self, self.fileView == nil else {
                self?.remoteFiles.closed(copy)
                return
            }
            let viewer = ViewerViewController(url: copy, start: FileViewStart(wrap: self.fileViewWrap))
            viewer.allowsSwitch = false
            self.present(viewer)
            self.window?.subtitle = subtitle
        }
    }

    fileprivate func validateConnectionItem(_ item: NSMenuItem) -> Bool? {
        switch item.action {
        case #selector(openSSHTerminalCommand(_:)):
            activePane.model.remoteConnected && window?.attachedSheet == nil
                && activePane.model.remote.map { connections.shell($0.connection) == .available } == true
        case #selector(disconnectCommand(_:)):
            activePane.model.remote.map { connections.state($0.connection).isConnected } == true
        case #selector(newConnectionCommand(_:)): canOpenConnectionSheet
        case #selector(editConnectionCommand(_:)): canOpenConnectionSheet && editTarget != nil
        case #selector(goConnectionsCommand(_:)): canOpenConnectionSheet
        case #selector(connectionsKeyCommand(_:)): canOpenConnectionSheet && activePane.model.showsConnections
        default: nil
        }
    }

    // MARK: US3: managing connections (T067–T073)

    /// What File › Edit Connection… edits: the active server tab's connection, or the Connections tab's cursor
    /// connection (FR-067).
    private var editTarget: ConnectionID? {
        let pane = activePane
        if let ref = pane.model.remote { return connections.connection(ref.connection)?.id }
        if pane.model.showsConnections { return pane.connectionsList.cursorConnection?.id }
        return nil
    }

    /// File › Edit Connection… (⌥⌘E).
    @objc func editConnectionCommand(_ sender: Any?) {
        guard let id = editTarget else { return }
        editConnection(id, in: activePane)
    }

    /// Go › Connections (⇧⌘K): the active pane's Connections tab (FR-027, T069).
    /// 047: the menu commands that stay on while the Network list shows (they show a place or leave the list).
    static let whileNetwork: Set<Selector?> = [
        #selector(showLeftLocationMenu(_:)), #selector(showRightLocationMenu(_:)), #selector(goNetworkCommand(_:)),
        #selector(goConnectionsCommand(_:)), #selector(goToFolderCommand(_:)), #selector(PaneCommands.switchPane(_:)),
        #selector(toggleFunctionKeyBar(_:)), #selector(infoPanelCommand(_:)), #selector(quickViewPanelCommand(_:)),
        #selector(networkKeyCommand(_:)),
    ]

    /// 048: a function key cell of the Network list.
    @objc func networkKeyCommand(_ sender: Any?) {
        guard window?.attachedSheet == nil, activePane.showsNetwork,
              let tag = (sender as? NSControl)?.tag ?? (sender as? NSMenuItem)?.tag,
              NetworkKey.allCases.indices.contains(tag) else { return }
        activePane.networkList.performEditKey(NetworkKey.allCases[tag])
    }

    /// 047: Go › Network (⌥⌘K).
    @objc func goNetworkCommand(_ sender: Any?) {
        guard window?.attachedSheet == nil, fileView == nil else { return }
        activePane.showNetwork()
    }

    @objc func goConnectionsCommand(_ sender: Any?) {
        guard canOpenConnectionSheet else { return }
        let pane = activePane
        pane.tabs.showConnections()
        pane.activate()
    }

    /// A function key cell of the Connections tab (its tag is the key).
    @objc func connectionsKeyCommand(_ sender: Any?) {
        guard canOpenConnectionSheet, activePane.model.showsConnections,
              let tag = (sender as? NSControl)?.tag ?? (sender as? NSMenuItem)?.tag,
              ConnectionsKey.allCases.indices.contains(tag) else { return }
        activePane.connectionsList.perform(ConnectionsKey.allCases[tag])
    }

    func connectionsAction(_ action: ConnectionsAction, in pane: PaneViewController) {
        switch action {
        case .connect(let id, let newTab):
            connect(id, in: pane, newTab: newTab)
        case .edit(let id):
            editConnection(id, in: pane)
        case .new(let group):
            newConnection(in: pane, group: group)
        case .duplicate(let id):
            guard canOpenConnectionSheet else { return }
            var copy: Connection?
            connections.book.change { copy = $0.duplicate(id) }
            if let copy { pane.connectionsList.select(.connection(copy.id)) }
        case .rename(let id):
            renameConnection(id, in: pane)
        case .renameGroup(let id):
            renameGroup(id, in: pane)
        case .newGroup:
            newGroup(in: pane)
        case .delete(let id):
            guard let connection = connections.connection(id) else { return }
            confirmDelete(title: RemoteText.deleteTitle(connection.name), name: connection.name, ids: [id], group: nil,
                          in: pane)
        case .deleteGroup(let id):
            guard let group = connections.list.group(id) else { return }
            let members = connections.list.connections(in: id)
            confirmDelete(title: RemoteText.deleteGroupQuestion(group.name, count: members.count), name: group.name,
                          ids: Set(members.map(\.id)), group: id, in: pane)
        case .reload:
            pane.refresh(nil)
        case .close:
            closeTab(nil)
        case .enterGroup, .leaveGroup:
            break
        }
    }

    /// Clear Last Used Dates (US3-11, FR-049): every connection's date goes; the recent rows with them.
    func clearLastUsed() {
        connections.book.change { $0.clearLastUsed() }
    }

    /// F6 / ⇧F6: the name and the group (moving between groups) in one sheet.
    private func renameConnection(_ id: ConnectionID, in pane: PaneViewController) {
        guard canOpenConnectionSheet, let window, let connection = connections.connection(id) else { return }
        let list = connections.list
        let sheet = ConnectionNameSheet(title: RemoteText.renameTitle, name: connection.name,
                                        okTitle: L10n.tr("common.rename"), groups: list.groups,
                                        selectedGroup: connection.group) { name in
            let clean = ConnectionList.cleanName(name)
            if clean.isEmpty || clean.count > ConnectionList.maxNameLength { return RemoteText.issue(.emptyName) }
            return list.isConnectionNameFree(clean, for: id) ? nil : RemoteText.issue(.duplicateName)
        }
        sheet.present(on: window) { [weak self, weak pane] name, group in
            guard let self else { return }
            self.connections.book.change { _ = $0.rename(id, to: name, group: group) }
            pane?.connectionsList.select(.connection(id))
            pane?.activate()
        }
    }

    private func renameGroup(_ id: GroupID, in pane: PaneViewController) {
        guard canOpenConnectionSheet, let window, let group = connections.list.group(id) else { return }
        let list = connections.list
        let sheet = ConnectionNameSheet(title: RemoteText.renameGroupTitle, name: group.name,
                                        okTitle: L10n.tr("common.rename"), check: Self.groupNameIssue(list, id: id))
        sheet.present(on: window) { [weak self, weak pane] name, _ in
            guard let self else { return }
            self.connections.book.change { _ = $0.renameGroup(id, to: name) }
            pane?.connectionsList.select(.group(id))
            pane?.activate()
        }
    }

    /// F7: a group named "New group" (numbered when taken).
    private func newGroup(in pane: PaneViewController) {
        guard canOpenConnectionSheet, let window else { return }
        let list = connections.list
        let sheet = ConnectionNameSheet(title: RemoteText.newGroupTitle,
                                        name: list.uniqueGroupName(for: RemoteText.defaultGroupName),
                                        okTitle: L10n.tr("common.ok"), check: Self.groupNameIssue(list, id: nil))
        sheet.present(on: window) { [weak self, weak pane] name, _ in
            guard let self else { return }
            var made: ConnectionGroup?
            self.connections.book.change { made = $0.addGroup(named: name) }
            if let made { pane?.connectionsList.select(.group(made.id)) }
            pane?.activate()
        }
    }

    private static func groupNameIssue(_ list: ConnectionList, id: GroupID?) -> (String) -> String? {
        { name in
            let clean = ConnectionList.cleanName(name)
            if clean.isEmpty || clean.count > ConnectionList.maxNameLength { return RemoteText.issue(.emptyName) }
            return list.isGroupNameFree(clean, for: id) ? nil : RemoteText.duplicateGroupIssue
        }
    }

    /// F8 / ⇧F8 (US3-6, US3-7, US3-8): one question. The keychain box (checked) appears only when items exist,
    /// a passphrase only when no other connection uses the key; a connection in use is disconnected first
    /// ("Disconnect and Delete"), its tabs going to the home folder.
    private func confirmDelete(title: String, name: String, ids: Set<ConnectionID>, group: GroupID?,
                               in pane: PaneViewController) {
        guard canOpenConnectionSheet, let window else { return }
        let inUse = ids.filter(isInUse)
        let keys = connections.existingSecrets(deleting: ids)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        if !inUse.isEmpty { alert.informativeText = RemoteText.inUseQuestion(name) }
        var box: NSButton?
        if !keys.isEmpty {
            let check = NSButton(checkboxWithTitle: RemoteText.deleteKeychainBox(keys), target: nil, action: nil)
            check.state = .on
            check.toolTip = L10n.tr("tip.connDelete.keychain")
            check.sizeToFit()
            alert.accessoryView = check
            box = check
        }
        alert.addButton(withTitle: inUse.isEmpty ? L10n.tr("delete.button.delete") : RemoteText.disconnectAndDelete)
        let cancel = alert.addButton(withTitle: L10n.tr("common.cancel"))
        cancel.keyEquivalent = "\u{1b}"
        alert.setTips(inUse.isEmpty ? L10n.tr("tip.connDelete.delete") : L10n.tr("tip.connDelete.disconnect"))
        alert.beginSheetModal(for: window) { [weak self, weak pane] response in
            MainActor.assumeIsolated {
                guard let self else { return }
                defer { pane?.activate() }
                guard response == .alertFirstButtonReturn else { return }
                for id in inUse {
                    for side in [self.left, self.right] { side.tabs.dropConnection(id) }
                }
                self.connections.delete(ids, group: group, removing: box?.state == .on ? keys : [])
                self.syncConnections()
            }
        }
    }
}

// MARK: - Server right-click menu (031)

extension MainWindowController: ServerWindowCommands {
    func serverMenuContext(for pane: PaneViewController, place: ServerMenuContext.Place,
                           primary: Entry?) -> ServerMenuContext? {
        guard let ref = pane.model.remote, let connection = connections.connection(ref.connection) else { return nil }
        let other = self.other(than: pane)
        let otherPane: OtherPane
        if let otherRef = other.model.remote {
            otherPane = otherRef.connection == ref.connection && other.model.remoteConnected
                ? .sameServer(RemotePath.lastComponent(otherRef.path)) : .unavailable
        } else if let folder = other.model.folder, !other.model.showsFound {
            otherPane = .localFolder(MenuTargets.folderName(of: folder))
        } else {
            otherPane = .unavailable
        }
        return ServerMenuContext(place: place, primaryName: primary?.name ?? "", primarySize: primary?.size,
                                 folderPath: ref.path, connectionName: connection.name,
                                 connected: pane.model.remoteConnected, shell: connections.shell(ref.connection),
                                 other: otherPane, canChange: !fileOperationBusy && window?.attachedSheet == nil,
                                 clipboardHasFiles: !clipboardFiles().isEmpty,
                                 showsHidden: pane.tabs.active.showsHidden,
                                 canCloseTab: pane.tabs.list.count > 1)
    }

    func serverFacts(for pane: PaneViewController) -> (shell: Bool, otherSameServer: Bool) {
        guard let ref = pane.model.remote else { return (false, false) }
        let other = self.other(than: pane).model
        return (connections.shell(ref.connection) == .available,
                other.remote?.connection == ref.connection && other.remoteConnected)
    }

    /// A pane's server command (its key or its menu item).
    fileprivate func serverCommand(_ command: ServerCommand, _ entries: [Entry], in pane: PaneViewController) {
        guard fileView == nil else { return }
        switch command {
        case .delete: servers.delete(entries, in: pane)
        case .rename: if let entry = entries.first { servers.rename(entry, in: pane) }
        case .duplicate: servers.duplicate(entries, in: pane)
        case .newFolder: servers.newFolder(in: pane)
        case .newFile: servers.newFile(in: pane)
        case .newLink: if let entry = entries.first { servers.newLink(to: entry, in: pane) }
        case .downloadTo: downloadTo(entries, from: pane)
        case .copyAddress: servers.copyAddresses(entries, in: pane)
        case .permissions: servers.permissions(entries, in: pane)
        }
    }

    /// Command › Open SSH Terminal Here (⌥⌘T) and the folder menu's item.
    @objc func openSSHTerminalCommand(_ sender: Any?) {
        let pane = activePane
        guard pane.model.showsRemote else { return }
        servers.openTerminal(in: pane)
    }

    /// Esc in a server tab's list stops ⌥F3.
    func stopServerSize() { servers.stopSize() }

    /// The folder menu's Disconnect (030 FR-079).
    @objc func disconnectCommand(_ sender: Any?) {
        guard let ref = activePane.model.remote else { return }
        disconnectConnection(ref.connection)
    }

    /// 031 FR-024: the clipboard's local files (Finder's Copy).
    fileprivate func clipboardFiles() -> [URL] {
        let urls = Clipboard.board.readObjects(forClasses: [NSURL.self],
                                                    options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        return ClipboardFiles.uploadable(urls) { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) }
    }

    /// ⌘V on a server tab: the clipboard's files go up through F5's upload. False when there are none.
    fileprivate func uploadFromClipboard(into pane: PaneViewController) -> Bool {
        let files = clipboardFiles()
        guard !files.isEmpty else { return false }
        guard let window, let ref = pane.model.remote, let connection = connections.connection(ref.connection) else { return true }
        guard pane.model.remoteConnected else {
            pane.model.showNotice(RemoteText.message(.connectionLost, connections.context(ref.connection)))
            return true
        }
        guard !fileOperationBusy, window.attachedSheet == nil else { return true }
        let request = RemoteTransferCoordinator.Request(direction: .upload, move: false, connection: connection,
                                                        remoteFolder: ref, localFolder: files[0].deletingLastPathComponent(),
                                                        localSources: files, remoteSources: [])
        transfers.start(request, window: window, sourcePane: pane.model) { [weak pane] outcome in
            guard let pane else { return }
            pane.model.refresh(placingCursorOn: outcome.landedName)
            pane.activate()
        }
        return true
    }

    /// Download to… (board 7.4): a local folder, then F5's download into it.
    private func downloadTo(_ entries: [Entry], from pane: PaneViewController) {
        guard let window, window.attachedSheet == nil, !fileOperationBusy, !entries.isEmpty,
              let ref = pane.model.remote, let connection = connections.connection(ref.connection) else { return }
        let home = FileManager.default.homeDirectoryForCurrentUser.path(percentEncoded: false)
        var paneFolders: [String] = []
        let other = self.other(than: pane)
        for candidate in [other, pane] {
            for tab in candidate.tabs.list.tabs where tab.folder.isFileURL {
                paneFolders.append(tab.folder.path(percentEncoded: false))
            }
        }
        if let shown = other.model.folder { paneFolders.insert(shown.path(percentEncoded: false), at: 0) }
        let places = DownloadPlaces.list(paneFolders: paneFolders, favorites: favorites.list.items.map(\.path), home: home)
            .filter { path in
                var isFolder: ObjCBool = false
                return FileManager.default.fileExists(atPath: path, isDirectory: &isFolder) && isFolder.boolValue
            }
        let what = entries.count == 1 ? L10n.tr("srv.quoted", entries[0].name) : CopyText.count(entries.count, .item)
        let sheet = DownloadToSheet(what: what, places: places, start: other.model.folder?.path(percentEncoded: false),
                                    home: home)
        sheet.present(on: window) { [weak self, weak pane] folder in
            guard let self, let pane else { return }
            guard let folder else { return pane.activate() }
            let request = RemoteTransferCoordinator.Request(direction: .download, move: false, connection: connection,
                                                            remoteFolder: ref, localFolder: folder, localSources: [],
                                                            remoteSources: entries)
            // The download dialog follows once this sheet is gone.
            Task { @MainActor in
                self.transfers.start(request, window: window, sourcePane: pane.model) { [weak self, weak pane] outcome in
                    guard let self, let pane else { return }
                    pane.model.deselect(names: outcome.finishedNames)
                    let other = self.other(than: pane)
                    if other.model.folder?.standardizedFileURL == folder.standardizedFileURL {
                        other.model.refresh(placingCursorOn: outcome.landedName)
                    }
                    pane.activate()
                    self.refreshFunctionKeyBar()
                }
            }
        }
    }

    /// F4 on a server file (031 FR-019): a private copy in the editor; each save uploads it, never over a server file
    /// that changed since it was opened unless the user says Replace.
    fileprivate func editRemoteFile(_ url: URL, from pane: PaneViewController) {
        guard let window, fileView == nil, window.attachedSheet == nil, pane.model.remoteConnected,
              let ref = RemoteURL.ref(of: url), let session = connections.connectedSession(ref.connection),
              let connection = connections.connection(ref.connection) else { return }
        Task { @MainActor in
            var expected = (try? await ServerOps.stamp(session, path: ref.path).get()) ?? nil
            self.remoteFiles.view(url, from: pane, window: window) { [weak self] copy, subtitle in
                guard let self, self.fileView == nil else {
                    self?.remoteFiles.closed(copy)
                    return
                }
                let editor = EditorViewController(url: copy, start: FileViewStart(wrap: self.fileViewWrap))
                editor.allowsSwitch = false
                editor.onSaved = { [weak self, weak editor] in
                    guard let self, let editor else { return }
                    self.uploadEdit(copy: copy, ref: ref, connection: connection, editor: editor, force: false,
                                    expected: { expected }, landed: { expected = $0 })
                }
                self.present(editor)
                self.window?.subtitle = subtitle
            }
        }
    }

    private func uploadEdit(copy: URL, ref: RemoteRef, connection: Connection, editor: EditorViewController, force: Bool,
                            expected: @escaping () -> RemoteFileStamp?, landed: @escaping (RemoteFileStamp?) -> Void) {
        guard let window else { return }
        guard !editUploads.contains(copy) else {
            editUploadsAgain.insert(copy)
            return
        }
        guard let session = connections.connectedSession(ref.connection) else {
            return editAlert(L10n.tr("srv.edit.uploadFailed", copy.lastPathComponent,
                                     RemoteText.message(.connectionLost, connections.context(ref.connection))), on: window)
        }
        editUploads.insert(copy)
        // 049 FR-024: a server save always reports: on the line, and in the subtitle while the editor shows.
        let name = copy.lastPathComponent
        let saving = ActivityText.savingTo(name, connection.name)
        let side = (paneBeforeFileView ?? activePane).model.side
        let activity = activities.start(.save, text: saving, sides: [side])
        if fileView === editor { window.subtitle = saving }
        Task { @MainActor in
            let result = await ServerOps.uploadEdited(session, copy: copy, to: ref.path, expected: expected(), force: force,
                                                      tag: ConnectionManager.randomTag(6))
            self.editUploads.remove(copy)
            let again = self.editUploadsAgain.remove(copy) != nil
            switch result {
            case .uploaded(let stamp):
                self.activities.finish(activity, again ? .done(nil) : .done(ActivityText.saved(name)))
                landed(stamp)
                if again {
                    // The copy changed while it went up: its newest text goes up too.
                    return self.uploadEdit(copy: copy, ref: ref, connection: connection, editor: editor, force: false,
                                           expected: expected, landed: landed)
                }
                let time = Date().formatted(date: .omitted, time: .shortened)
                if self.fileView === editor {
                    window.subtitle = L10n.tr("srv.edit.uploaded", copy.lastPathComponent, connection.name, time)
                }
                for pane in [self.left, self.right] where pane.model.remote.map({ RemotePath.parent(of: ref.path) == $0.path }) == true {
                    pane.model.refresh()
                }
            case .changed:
                self.activities.finish(activity, .done(nil))
                if self.fileView === editor { window.subtitle = "" }
                let alert = NSAlert()
                alert.messageText = L10n.tr("srv.edit.changed.title", copy.lastPathComponent)
                alert.informativeText = L10n.tr("srv.edit.changed.text")
                alert.addButton(withTitle: L10n.tr("srv.edit.keepEditing"))
                alert.addButton(withTitle: L10n.tr("srv.edit.replace"))
                alert.setTips(L10n.tr("tip.edit.keepEditing"), L10n.tr("tip.edit.replace"))
                alert.beginSheetModal(for: window) { [weak self, weak editor] response in
                    MainActor.assumeIsolated {
                        guard let self, let editor, response == .alertSecondButtonReturn else { return }
                        self.uploadEdit(copy: copy, ref: ref, connection: connection, editor: editor, force: true,
                                        expected: expected, landed: landed)
                    }
                }
            case .failed(let error):
                let text = L10n.tr("srv.edit.uploadFailed", copy.lastPathComponent,
                                   RemoteText.message(error, self.connections.context(ref.connection, path: ref.path)))
                // 049 FR-024: never silent: a lasting line in the pane and the subtitle, besides the alert.
                self.activities.finish(activity, .failed(text))
                if self.fileView === editor { window.subtitle = text }
                self.editAlert(text, on: window)
            }
        }
    }

    private func editAlert(_ text: String, on window: NSWindow) {
        guard window.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.messageText = text
        alert.addButton(withTitle: L10n.tr("common.ok"))
        alert.setTips()
        alert.beginSheetModal(for: window)
    }
}


// 050: the window's archive commands (FR-020, FR-040, FR-041, FR-042, FR-060, FR-085, FR-120–FR-122).

extension MainWindowController: ArchiveCommands {
    func configureArchives() {
        archives.window = window
        archives.panes = { [weak self] in self.map { [$0.left, $0.right] } ?? [] }
        archives.onBusyChange = { [weak self] in self?.refreshFunctionKeyBar() }
        let run = connections.run
        archives.runFolder = { (try? run.folder()).map { URL(filePath: $0, directoryHint: .isDirectory) } }
        let settings = archives.settings
        for pane in [left, right] {
            pane.archives = archives
            pane.model.returnOpensArchives = settings.returnOpens
            pane.model.onArchivePassword = { [weak self, unowned pane] target, wrong in
                self?.archives.paneNeedsPassword(pane, target: target, wrong: wrong)
            }
            pane.otherArchive = { [weak self, unowned pane] in
                guard let self else { return nil }
                return ArchiveKeyFacts(pane: self.other(than: pane).model)
            }
        }
        NotificationCenter.default.addObserver(forName: MemoryRelief.didEmptyCaches, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                let shown = Set(Self.live.allObjects.flatMap { [$0.left, $0.right] }
                    .compactMap { $0.model.archiveRef?.archive.standardizedFileURL.path })
                ArchiveSessions.shared.emptyCaches(keeping: shown)
            }
        }
    }

    // MARK: Drag and drop (FR-026, FR-060, FR-125; T027)

    /// The pasteboard writer of an open archive's dragged item: a file promise (nothing extracted until a drop
    /// asks), or nil with a beep and the reason when the drag can't start (its password isn't in memory).
    func archiveDragWriter(_ entry: Entry, in pane: PaneViewController) -> (any NSPasteboardWriting)? {
        if case .refused(let reason) = archives.dragVerdict(entry) {
            if !reason.isEmpty { pane.model.showNotice(reason) }
            // One beep per mouse press, however many items it drags.
            if let event = NSApp.currentEvent, event !== lastRefusedDragEvent {
                lastRefusedDragEvent = event
                NSSound.beep()
            }
            return nil
        }
        return ArchiveFilePromise(entry: entry, delegate: archivePromises)
    }

    func dropLeft() {
        lastDropNotice = nil
        lastDropArchive = nil
    }

    /// The facts of the archive a drop goes into: the kept listing of an open one, else the archive file's first
    /// bytes (read once per hovered row), with its volume's write access.
    private func dropFacts(_ ref: ArchiveRef) -> ArchiveKeyFacts? {
        let readOnly = access(ref.archive.deletingLastPathComponent().path, W_OK) != 0
        if let listing = archives.listing(of: ref.archive) {
            var state = listing.state
            state.insideArchive = ref.outer != nil
            state.onReadOnlyVolume = readOnly
            return ArchiveKeyFacts(format: listing.format, state: state)
        }
        if let last = lastDropArchive, last.url == ref.archive { return last.facts }
        let facts = ArchiveDetection.format(of: ref.archive).map { format in
            ArchiveKeyFacts(format: format, state: ArchiveState(isSplit: format == .sevenZipSplit, onReadOnlyVolume: readOnly,
                                                                insideArchive: ref.outer != nil))
        }
        lastDropArchive = (ref.archive, facts)
        return facts
    }

    /// The archive verdict of a hover or a release (nil: no archive on either side). Same inputs as the folder
    /// rules: the held keys, the dragging app's offer, and whether work may start.
    func archiveDropVerdict(_ target: DropTarget, payload: DragPayload) -> ArchiveDropVerdict? {
        let canStart = !fileOperationBusy && window?.attachedSheet == nil
        let source: ArchiveDropSource
        var sourceFacts: ArchiveKeyFacts?
        if !payload.archiveItems.isEmpty {
            // Items of an open archive of this window; from anywhere else they are refused.
            guard let pane = [left, right].first(where: { $0.table === payload.sourceTable }),
                  let ref = pane.model.archiveRef,
                  payload.archiveItems.allSatisfy({ ArchiveURL.ref(of: $0)?.archive == ref.archive }) else {
                return .refused(nil)
            }
            sourceFacts = ArchiveKeyFacts(pane: pane.model)
            source = .archiveItems(payload.archiveItems)
        } else if !payload.remoteItems.isEmpty {
            source = .serverItems
        } else {
            source = .files(payload.items)
        }
        return ArchiveDropRules.verdict(source: source, target: target.folder, modifiers: DragSupport.currentModifiers,
                                        offer: payload.offer, canStart: canStart, sourceFacts: sourceFacts,
                                        targetFacts: { [unowned self] in self.dropFacts($0) })
    }

    /// FR-125: a refusal with a reason is said once per hover in the notice line of the pane under the pointer.
    private func explain(_ verdict: ArchiveDropVerdict, on pane: PaneViewController) {
        guard let text = verdict.reason, !text.isEmpty, text != lastDropNotice else { return }
        lastDropNotice = text
        pane.model.showNotice(text)
    }

    /// A release with an archive on one side: re-decided with the release-time keys, then F5 / F6's extraction or
    /// the Add sheet, on the next main-queue turn (the drag session ends first). Nothing is written here.
    private func archiveDrop(_ verdict: ArchiveDropVerdict, _ payload: DragPayload, on pane: PaneViewController) -> Bool {
        let fromPane = [left, right].first { $0.table === payload.sourceTable }
        lastDropArchive = nil
        switch verdict {
        case .refused:
            explain(verdict, on: pane)
            return false
        case .extract(let move, let items, let folder):
            guard let source = fromPane else { return false }
            Task { @MainActor [weak self] in
                self?.archives.extract(from: source, into: folder, move: move, destination: pane,
                                       paths: items.map(\.inner))
            }
            return true
        case .add(let move, let sources, let ref, _):
            if fromPane == nil {
                // From another app: come to the front so Return and Escape reach the Add sheet.
                NSApp.activate()
                window?.makeKeyAndOrderFront(nil)
                pane.activate()
            }
            let from = fromPane ?? pane
            Task { @MainActor [weak self] in
                guard let self else { return }
                if pane.model.archiveRef?.archive == ref.archive, pane.model.archiveListing != nil {
                    self.archives.add(sources, into: pane, move: move, from: from, folder: ref.inner)
                } else {
                    self.archives.addDropped(sources, toArchive: ref.archive, folder: ref.inner, move: move, from: from,
                                             noticePane: pane)
                }
            }
            return true
        }
    }

    /// Settings › Archives changed.
    func archiveSettingsChanged() {
        let settings = archives.settings
        for pane in [left, right] {
            pane.model.returnOpensArchives = settings.returnOpens
            pane.refreshColumns()
        }
    }

    /// F5 / F6 between an open archive and a folder (FR-020, FR-060).
    func archiveTransfer(_ urls: [URL], from source: PaneViewController, to destination: PaneViewController, move: Bool) {
        guard !urls.isEmpty, window?.attachedSheet == nil else { return }
        if source.model.archiveRef != nil {
            guard destination.model.archiveRef == nil, !destination.model.showsRemote,
                  let folder = destination.transferFolder, folder.isFileURL else {
                return source.model.showNotice(L10n.tr("arc.error.otherPane"))
            }
            return archives.extract(from: source, into: folder, move: move, destination: destination)
        }
        guard !source.model.showsRemote, urls.allSatisfy(\.isFileURL) else {
            return source.model.showNotice(ArchiveText.onServer)
        }
        archives.add(urls, into: destination, move: move, from: source)
    }

    private var archiveItems: [URL] {
        activePane.model.commandEntries.map(\.url).filter(\.isFileURL)
    }

    /// The archives a command acts on: the open archive, else the chosen archive files.
    private var archiveTargets: [URL] {
        if let ref = activePane.model.archiveRef { return [ref.archive] }
        return activePane.model.commandEntries.filter { !$0.kind.isFolderLike && $0.url.isFileURL }.map(\.url)
    }

    private var otherFolder: (PaneViewController, URL)? {
        let other = other(than: activePane)
        guard other.model.archiveRef == nil, !other.model.showsRemote, let folder = other.transferFolder, folder.isFileURL
        else { return nil }
        return (other, folder)
    }

    @objc func archiveCommand(_ sender: Any?) {
        guard let (other, folder) = otherFolder ?? activePane.model.folder.map({ (activePane, $0) }), canArchive else { return }
        archives.archiveSheet(archiveItems, from: activePane, to: folder, destination: other)
    }

    @objc func quickArchiveCommand(_ sender: Any?) {
        guard let (other, folder) = otherFolder ?? activePane.model.folder.map({ (activePane, $0) }), canArchive else { return }
        archives.quickArchive(archiveItems, from: activePane, to: folder, destination: other)
    }

    @objc func archiveEachCommand(_ sender: Any?) {
        guard let (other, folder) = otherFolder ?? activePane.model.folder.map({ (activePane, $0) }), canArchive else { return }
        archives.quickArchive(archiveItems, from: activePane, to: folder, destination: other, eachOwn: true, forceZip: true)
    }

    @objc func extractCommand(_ sender: Any?) {
        let targets = archiveTargets
        guard canExtract, !targets.isEmpty else { return }
        let (other, folder) = otherFolder ?? (activePane, activePane.model.folder ?? URL(filePath: NSHomeDirectory()))
        archives.extractSheet(targets, from: activePane, to: folder, destination: other)
    }

    @objc func testArchiveCommand(_ sender: Any?) {
        guard canExtract, let archive = archiveTargets.first else { return }
        archives.test(archive: archive, in: activePane)
    }

    @objc func addPasswordCommand(_ sender: Any?) { passwordCommand(.add) }
    @objc func changePasswordCommand(_ sender: Any?) { passwordCommand(.change) }
    @objc func removePasswordCommand(_ sender: Any?) { passwordCommand(.remove) }

    private func passwordCommand(_ kind: ArchiveCoordinator.PasswordChange) {
        guard canStartArchiveWork, let archive = archiveTargets.first else { return }
        archives.passwordCommand(kind, archive: archive, pane: activePane)
    }

    /// ⌘↓ (FR-001, FR-092): the cursor file opens in the pane by its contents; a folder opens as with Return.
    @objc func openInPaneCommand(_ sender: Any?) {
        guard let entry = activePane.model.cursorRow?.entry else { return }
        if entry.kind.isFolderLike || !entry.url.isFileURL { activePane.model.openCursorRow(); return }
        activePane.model.openArchive(entry.url)
    }

    /// View › Name Encoding (FR-005).
    @objc func nameEncodingCommand(_ sender: Any?) {
        guard let ref = activePane.model.archiveRef else { return }
        let value = ((sender as? NSMenuItem)?.representedObject as? String).flatMap(NameEncoding.init(rawValue:))
        ArchiveSessions.shared.setEncoding(value, for: ref.archive)
        activePane.model.open(folder: ArchiveURL.make(ref.with(inner: "")))
    }

    private var canStartArchiveWork: Bool { !fileOperationBusy && window?.attachedSheet == nil && fileView == nil }
    private var canArchive: Bool {
        canStartArchiveWork && activePane.model.archiveRef == nil && !activePane.model.showsRemote && !archiveItems.isEmpty
    }
    private var canExtract: Bool { canStartArchiveWork && !activePane.model.showsRemote && !archiveTargets.isEmpty }

    /// The verdict of a password command for the open archive (or nil when it isn't open: checked on reading).
    private func passwordVerdict(_ command: ArchiveCommand) -> Bool {
        guard canStartArchiveWork, !archiveTargets.isEmpty else { return false }
        guard let listing = activePane.model.archiveListing, let facts = ArchiveKeyFacts(pane: activePane.model) else {
            return archiveTargets.count == 1 && activePane.model.archiveRef == nil
        }
        _ = listing
        let verdict = ArchiveCapabilities.verdict(command, format: facts.format, state: facts.state)
        return verdict.isAllowed
    }

    func validateArchiveItem(_ item: NSMenuItem) -> Bool? {
        switch item.action {
        case #selector(archiveCommand(_:)), #selector(quickArchiveCommand(_:)), #selector(archiveEachCommand(_:)):
            return canArchive
        case #selector(extractCommand(_:)), #selector(testArchiveCommand(_:)): return canExtract
        case #selector(addPasswordCommand(_:)): return passwordVerdict(.setPassword)
        case #selector(changePasswordCommand(_:)): return passwordVerdict(.changePassword)
        case #selector(removePasswordCommand(_:)): return passwordVerdict(.removePassword)
        case #selector(openInPaneCommand(_:)):
            return fileView == nil && window?.attachedSheet == nil && activePane.model.cursorRow?.entry != nil
        case #selector(nameEncodingCommand(_:)):
            guard let ref = activePane.model.archiveRef else { return false }
            let chosen = ArchiveSessions.shared.encoding(for: ref.archive)
            let value = (item.representedObject as? String).flatMap(NameEncoding.init(rawValue:))
            item.state = value == chosen ? .on : .off
            return activePane.model.archiveListing?.format == .zip
        default: return nil
        }
    }
}
