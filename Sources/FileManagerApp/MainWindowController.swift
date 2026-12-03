import AppKit
import BrowserCore
import SystemConfiguration

/// The main window: two equal panes side by side (FR-001), each with its own tabs (004). Holds
/// the one app-wide setting, "show hidden entries" (FR-029). 015: built from the saved session when
/// there is one, and reports every change that matters to the `SessionSaver`.
@MainActor
final class MainWindowController: NSWindowController, NSWindowDelegate, WindowCommands, TabCommands,
    CommandLineCommands, PanelCommands, FavoriteCommands, LocationCommands, GoToFolderCommands, FindCommands,
    NSMenuItemValidation,
    NSSplitViewDelegate
{
    private let left: PaneViewController
    private let right: PaneViewController
    private let splitView = NSSplitView()
    private var showHidden = false
    /// Runs F5 copies, one at a time (003).
    let copier = CopyCoordinator()
    /// 022: F8 / ⇧F8. One file operation at a time: copy, move and delete share the busy gate.
    let deleter = DeleteCoordinator()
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
    private var fileView: ViewerViewController?
    private var paneBeforeFileView: PaneViewController?
    /// 013: which side shows Far's Info or Quick View panel, and that panel.
    private var modes = PanelModes()
    private var sidePanel: SidePanelController?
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
    private var notedActiveSide: Side?

    /// 017: the favourites both panes show, and the observers that redraw their headers.
    let favorites: FavoritesBook
    private var favoritesToken: Int?
    private var volumeObservers: [NSObjectProtocol] = []
    /// 018: the one favourites bar above both panes; it acts on the focused pane.
    private let favoritesBar = FavoritesBarView()
    /// 029: Find File (⌥F7): the sheet, its one search and the last query (in memory only).
    private lazy var finder = makeFinder()

    /// `session`: what to restore (nil: the first-launch state of 001 FR-005 / 004 FR-006).
    init(session: SessionState?, saver: SessionSaver, favorites: FavoritesBook) {
        self.saver = saver
        self.favorites = favorites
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

        let window = NSWindow(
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
        window.delegate = self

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

        for pane in [left, right] {
            pane.onSwitchPane = { [weak self, unowned pane] _ in self?.switchPane(from: pane) }
            pane.onOpenInOtherPane = { [weak self, unowned pane] folder in
                self?.other(than: pane).model.open(folder: folder)
            }
            pane.onSwapPanes = { [weak self] in self?.swapPanes() }
            pane.onCopy = { [weak self, unowned pane] in self?.copy(from: pane) }
            pane.onCopyItems = { [weak self, unowned pane] items in self?.copy(items, from: pane) }
            pane.onMove = { [weak self, unowned pane] in self?.copy(pane.model.commandEntries.map(\.url), from: pane, kind: .move) }
            pane.onMoveItems = { [weak self, unowned pane] items in self?.copy(items, from: pane, kind: .move) }
            pane.onRename = { [weak self, unowned pane] url in self?.rename(url, in: pane) }
            pane.onDelete = { [weak self, unowned pane] items, mode in self?.delete(items, mode: mode, from: pane) }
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
            pane.onTabsChange = { [weak self] in self?.noteSessionChange() }
            pane.commandLineHasText = { [weak self] in self?.shell.lineHasText ?? false }
            pane.table.onCommandLineKey = { [weak self, unowned pane] event in
                self?.commandLineKey(event, in: pane) ?? false
            }
            pane.table.onPaste = { [weak self] in self?.pasteIntoCommandLine() }
            pane.onNewTab = { [weak self, unowned pane] in self?.newTab(in: pane) }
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
        }
        left.table.nextKeyView = right.table
        right.table.nextKeyView = left.table
        window.initialFirstResponder = left.table

        copier.onBusyChange = { [weak self] in self?.refreshFunctionKeyBar() }
        deleter.onBusyChange = { [weak self] in self?.refreshFunctionKeyBar() }
        configureFavoritesBar()
        observeFavorites()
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
        guard showFunctionKeyBar else { return }
        // The viewer's and editor's own keys while they are shown (Norton Commander).
        if let fileView {
            functionKeyBar.update(fileView.functionKeyCells)
            return
        }
        let pane: PaneViewController? = left.isActive ? left : (right.isActive ? right : nil)
        let context = pane?.functionKeyContext ?? .none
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
        // 029: a Found tab as the destination stands for its search root.
        guard let window, !urls.isEmpty, let folder = destination.shownFolder else { return }
        var sources = urls
        var found: FoundTransferContext?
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
                     panes: CopyCoordinator.Panes(source: source.model, destination: destination.model,
                                                  refocus: { [weak source] in source?.activate() }),
                     window: window, finished: afterTransfer(in: source, items: sources))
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

    /// A copy, move or delete is open or running.
    var fileOperationBusy: Bool { copier.isBusy || deleter.isBusy }

    /// F8 / ⇧F8 (022): `items` of `pane` to the Trash or deleted, after the confirmation. Afterwards the
    /// pane deselects what is gone, re-reads with the cursor on the nearest remaining row (FR-012), and
    /// the other pane re-reads when it shows the same folder.
    private func delete(_ items: [DeleteItem], mode: DeleteMode, from pane: PaneViewController) {
        if pane.model.showsFound { return deleteFound(items, mode: mode, from: pane) }
        guard let window, !fileOperationBusy, let first = items.first else { return }
        let model = pane.model
        let folder = first.url.deletingLastPathComponent()
        let oldRows = model.rows
        let oldCursor = model.cursor
        let shownFolder = model.folder?.standardizedFileURL.path
        deleter.start(items: items, mode: mode, folder: folder, window: window,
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
                      relativeFolder: { list.relativeFolder(of: $0) }, window: window,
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
        present(ViewerViewController(url: url, start: FileViewStart(wrap: fileViewWrap)))
    }

    /// F4 (010): the editor, with the remembered wrap (015 extension).
    private func openEditor(_ url: URL) {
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

    /// The close button with unsaved edits asks first (010 FR-005).
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard hasUnsavedEdits || shell.isCommandRunning else { return true }
        confirmBeforeClosing { [weak self] proceed in
            guard proceed, let self else { return }
            // 012: a command still running in the terminal is asked about too.
            self.confirmStopShell { stop in
                if stop {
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
        refreshFunctionKeyBar()
        // 016: the shell catches up with a pane that moved while the file view covered it.
        tellShell(about: activePane)
        // 029: results put aside for F3 / F4 come back.
        finder.fileViewClosed()
    }

    /// Rename (008 FR-013): 007's Move of one item into its own folder, worded Rename. The pane
    /// is both source and destination, so it is refreshed and keeps the cursor on the new name.
    private func rename(_ url: URL, in pane: PaneViewController) {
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
        swapPanel()
        noteSessionChange()
    }

    // MARK: - Drag and drop (005, 007)

    private func configureDrops(of pane: PaneViewController) {
        pane.fileDragOver = { [weak self] target, info in
            self?.dropOperation(target, info) ?? []
        }
        pane.fileDrop = { [weak self, unowned pane] target, info in
            self?.fileDrop(target, info, on: pane) ?? false
        }

        let bar = pane.tabBar
        bar.fileDragOver = { [weak self, unowned pane] tab, info in
            guard let self, let target = DropRules.tabTarget(list: pane.tabs.list, tab: tab,
                                                             shownFolder: pane.model.folder),
                  case .tab(let id) = target.place else { return nil }
            let operation = self.dropOperation(target, info)
            return operation.isEmpty ? nil : (id, operation)
        }
        bar.fileDrop = { [weak self, unowned pane] tab, info in
            guard let self, let target = DropRules.tabTarget(list: pane.tabs.list, tab: tab,
                                                             shownFolder: pane.model.folder) else { return false }
            return self.fileDrop(target, info, on: pane)
        }
    }

    /// The one verdict for a hover and for the release (FR-010, research R5; 007 FR-009). A drop
    /// can't start while a copy or move is open or running, or while any sheet is on the window.
    private func dropVerdict(_ target: DropTarget, _ info: NSDraggingInfo) -> DropVerdict {
        let payload = DragPayload(info)
        let canStart = !fileOperationBusy && window?.attachedSheet == nil
        return DropRules.verdict(items: payload.items, target: target.folder, modifiers: DragSupport.currentModifiers,
                                 offer: payload.offer, canStart: canStart)
    }

    /// A hover: what AppKit shows — the copy badge for Copy, none for Move, "not allowed" for a
    /// refusal (007 SC-004: the dialog then matches it).
    private func dropOperation(_ target: DropTarget, _ info: NSDraggingInfo) -> NSDragOperation {
        switch dropVerdict(target, info).operation {
        case .copy: .copy
        case .move: .move
        case nil: []
        }
    }

    /// A release: re-decides with the release-time keys and disk, then opens 003's dialog in its
    /// Copy or Move form, prefilled with the target (FR-014–FR-016, research R8; 007 FR-010).
    /// Nothing is written here.
    private func fileDrop(_ target: DropTarget, _ info: NSDraggingInfo, on pane: PaneViewController) -> Bool {
        guard let window, case .transfer(let operation, let sources, let folder) = dropVerdict(target, info) else {
            return false
        }
        let sourceTable = DragPayload(info).sourceTable
        let fromPane = [left, right].first { $0.table === sourceTable }
        let refocusPane = fromPane ?? pane
        let panes = CopyCoordinator.Panes(source: other(than: pane).model, destination: pane.model,
                                          refocus: { [weak refocusPane] in refocusPane?.activate() })
        if fromPane == nil {
            // From another app: come to the front so Return and Escape reach the dialog.
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
            pane.activate()
        }
        // On the next main-queue turn, so the drag session finishes before the sheet appears.
        Task { @MainActor [weak self] in
            // A dropped move offers Copy too, like F6 (021).
            self?.copier.start(sources: sources, into: folder, kind: operation == .move ? .move : .copy,
                               offersCopy: operation == .move, panes: panes, window: window, finished: self?.deselecter(in: fromPane, items: sources))
        }
        return true
    }

    @objc func toggleHiddenFiles(_ sender: Any?) {
        noteSessionChange()
        showHidden.toggle()
        left.model.setShowHidden(showHidden)
        right.model.setShowHidden(showHidden)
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
        let pin = TabMenuItem(TabText.pinLabel(pinned: tab.pinned)) { [unowned pane] in pane.tabs.togglePin(id) }
        // 029: a Found tab is never pinned.
        pin.isEnabled = !tab.isFound
        let others = TabMenuItem(TabText.closeOtherTabs) { [unowned pane] in pane.tabs.closeOthers(keeping: id) }
        others.isEnabled = pane.tabs.list.hasOtherUnpinned(than: id)
        let close = TabMenuItem(TabText.closeTab) { [weak self, unowned pane] in self?.close(id, in: pane) }
        close.isEnabled = pane.tabs.list.count > 1
        menu.addItem(pin)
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
        return FindCoordinator(window: window ?? NSWindow(), host: host)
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
            if menuItem.action == #selector(toggleHiddenFiles(_:)) { menuItem.state = showHidden ? .on : .off }
            if menuItem.action == #selector(toggleFileExtensions(_:)) {
                menuItem.state = GeneralSettingsStore.showFileExtensions(in: UserDefaults.standard) ? .on : .off
            }
            return false
        }
        if let enabled = validateCommandLineItem(menuItem) { return enabled }
        if let enabled = validateFavoriteItem(menuItem) { return enabled }
        if let enabled = validatePanelItem(menuItem) { return enabled }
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
            menuItem.state = showHidden ? .on : .off
            return true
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
            return !tabs.active.isFound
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
        return window.firstResponder === left.table || window.firstResponder === right.table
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
        let snapshot = { (pane: PaneViewController) in PaneSnapshot(folder: pane.model.folder, cursor: pane.model.cursorRow) }
        guard let text = kind.text(active: snapshot(active), other: snapshot(other), activeSide: active.model.side) else {
            return NSSound.beep()
        }
        shell.type(text)
        announce(CommandLineText.inserted(text))
    }

    private func searchHistory() {
        guard shell.startIfNeeded() else { return }
        window?.makeFirstResponder(shell.terminal)
        shell.typedIntoTerminal(isReturn: false)
        shell.terminal.send(CommandLineAction.historySearchBytes)
    }

    private func pasteIntoCommandLine() {
        guard let text = NSPasteboard.general.string(forType: .string) else { return }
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
            return PaneSession(tabs: current.tabs.map(TabSession.init), activeIndex: current.activeIndex, home: home)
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
        case "pin": target.tabs.togglePin(target.tabs.active.id)
        case "sort": if parts.count > 2 { target.model.choose(Self.debugColumn(parts[2])) }
        case "active": target.activate()
        case "hidden": toggleHiddenFiles(nil)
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
            break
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
        if sizeCancel != nil { return stopSizeCalculation(record: true) }
        let targets = sizeTargets()
        guard sidePanel != nil, !targets.isEmpty else { return NSSound.beep() }
        let signature = sizeSignature(targets)
        let cancel = SizeCancel()
        sizeCancel = cancel
        sizeRunning = signature
        sizeResults[signature] = .calculating(FolderSize())
        renderSize()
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
    }

    /// Stops a running calculation (Esc, ⌥F3, item change, panel hidden or closed, window closing).
    private func stopSizeCalculation(record: Bool) {
        guard let cancel = sizeCancel else { return }
        cancel.cancel()
        sizeCancel = nil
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
        case #selector(calculateSizeCommand(_:)):
            item.title = sizeCancel != nil ? PanelText.stopCalculating : PanelText.calculateSize
            return canAct && sidePanel != nil && (sizeCancel != nil || !sizeTargets().isEmpty)
        default:
            return nil
        }
    }
}
