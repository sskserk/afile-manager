import AppKit
import BrowserCore

/// 047 T016: the pane's Network list, shown over the pane's tab while the user browses the network (FR-010). It
/// owns the discovery, which runs only while the list is shown and the app isn't hidden (constitution 4.0.0
/// Principles II and III), and runs the list's actions: resolve and list a computer's shares, mount and open a share
/// (guest first, then macOS's own sign-in), eject. What it shows is dropped when it hides: nothing is kept.
@MainActor
final class NetworkListView: NSView, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate, NSTextFieldDelegate {
    let table = ConnectionsTableView()
    private let scrollView = NSScrollView()
    private let infoLabel = NSTextField(labelWithString: "")
    private let emptyLabel = NSTextField(wrappingLabelWithString: NetworkText.empty)
    private(set) var browser = NetworkBrowser()
    private var syncing = false

    /// Mounts and unmounts (tests give one that mounts into a temporary folder).
    var mounter: ShareMounting = ShareMounter()
    /// Resolves a computer (tests may replace it).
    var resolve: (NetworkService) async -> NetworkEndpoint? = { await NetworkResolver.resolve($0) }
    /// Lists an SMB server's shares.
    var listShares: (NetworkEndpoint, @escaping @MainActor (Result<[String], NetworkFailure>) -> Void) -> Cancellable = {
        ShareLister.list($0, completion: $1)
    }
    /// The mount table now.
    var mountedShares: () -> [MountedShare] = { MountTable.networkShares() }

    /// Makes the discovery each time the list shows (tests give a fake).
    var makeDiscovery: () -> NetworkDiscovering = { NetworkDiscovery() }
    private(set) var discovery: NetworkDiscovering?
    /// Work in flight (a listing or a mount): Esc stops it first.
    private var work: Cancellable?
    private(set) var isBusy = false
    /// Which piece of work runs: an answer to an older one is dropped.
    private var workID = 0

    /// 048: the user's records of computers and shares, shared by both panes; read when the list first shows.
    var book: SavedPlacesBook?
    private var bookToken: Int?
    /// 048 FR-051: the list was opened by a pinned computer: no discovery until it goes back to the computers.
    private(set) var discoveryWaits = false
    /// A question before a removal (title, text, button); tests answer it.
    lazy var ask: (_ title: String, _ text: String, _ button: String, _ answer: @escaping (Bool) -> Void) -> Void = {
        [weak self] title, text, button, answer in self?.askInSheet(title, text, button, answer)
    }
    private var observers: [NSObjectProtocol] = []
    /// While true the list is on screen (discovery may run).
    private(set) var isShowing = false

    /// A folder to open in the pane's tab (a share mounted or already mounted); the list closes first.
    var onOpenFolder: ((URL) -> Void)?
    /// Esc, ⌫ at the top: the pane shows its folder again.
    var onClose: (() -> Void)?
    /// A notice on the pane's line (046: it goes after 5 s).
    var onNotice: ((String) -> Void)?
    /// 049 FR-005: a failure, shown until replaced.
    var onFailure: ((String) -> Void)?
    /// 049 FR-025: the window's activity line, the pane's side, and the running work's item there.
    weak var activities: ActivityCenter?
    var side: Side = .left
    private var activity: ActivityID?
    /// The list's last row: the window asks for an address.
    var onConnectToServer: (() -> Void)?
    var onCursorChange: (() -> Void)?
    /// FR-050: what the Info panel shows changed (a lookup answered).
    var onInfoChange: (() -> Void)?
    var onQuickSearchKey: ((NSEvent) -> Bool)?
    var onSwitchPane: ((_ backwards: Bool) -> Void)?
    var onCycleTab: ((_ forward: Bool) -> Void)?
    var onFocusChange: ((Bool) -> Void)?

    private enum Column: String, CaseIterable {
        case name, kind, state

        var title: String {
            switch self {
            case .name: L10n.tr("panel.row.name")
            case .kind: NetworkText.columnKind
            case .state: NetworkText.columnState
            }
        }

        var width: CGFloat {
            switch self {
            case .name: 220
            case .kind: 90
            case .state: 120
            }
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        table.style = .fullWidth
        table.rowHeight = 20
        table.allowsEmptySelection = true
        table.allowsMultipleSelection = false
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        for column in Column.allCases {
            let tableColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(column.rawValue))
            tableColumn.title = column.title
            tableColumn.width = column.width
            tableColumn.resizingMask = [.autoresizingMask, .userResizingMask]
            table.addTableColumn(tableColumn)
        }
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(doubleClicked(_:))
        table.setAccessibilityLabel(NetworkText.listLabel)
        table.onKey = { [weak self] event in self?.key(event) ?? false }
        table.onFocusChange = { [weak self] focused in self?.onFocusChange?(focused) }
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = self
        table.menu = menu
        scrollView.documentView = table
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        infoLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        infoLabel.textColor = .secondaryLabelColor
        infoLabel.lineBreakMode = .byTruncatingMiddle
        infoLabel.translatesAutoresizingMaskIntoConstraints = false
        emptyLabel.alignment = .center
        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(infoLabel)
        addSubview(scrollView)
        addSubview(emptyLabel)
        NSLayoutConstraint.activate([
            infoLabel.topAnchor.constraint(equalTo: topAnchor, constant: 3),
            infoLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            infoLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            scrollView.topAnchor.constraint(equalTo: infoLabel.bottomAnchor, constant: 3),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            emptyLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 24),
            emptyLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -24),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    /// Opaque: it covers the pane's list, ribbon or Connections list while it shows.
    override var isOpaque: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
    }

    // MARK: Showing (FR-010, FR-011, FR-040)

    /// Starts the list: the discovery runs from now until `stop()`. `discover` false: only once the list goes back to
    /// the computers (048 FR-051).
    func start(discover: Bool = true) {
        guard !isShowing else { return }
        cancelWork()
        isShowing = true
        discoveryWaits = !discover
        browser = NetworkBrowser(places: book?.places ?? SavedPlaces())
        bookToken = book?.addObserver { [weak self] in self?.placesChanged() }
        browser.update(mounted: mountedShares())
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshMounts() }
            })
        }
        // FR-011: no discovery while the app is hidden.
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didHideNotification, object: nil,
                                                                queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.pauseDiscovery() }
        })
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didUnhideNotification,
                                                                object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.resumeDiscovery() }
        })
        resumeDiscovery()
        reload()
    }

    /// Stops the discovery and any work, and forgets everything shown.
    func stop() {
        guard isShowing else { return }
        isShowing = false
        closeProperties()
        closeForm()
        endRename(commit: false)
        if let bookToken { book?.removeObserver(bookToken) }
        bookToken = nil
        discoveryWaits = false
        cancelWork()
        pauseDiscovery()
        let center = NSWorkspace.shared.notificationCenter
        for observer in observers {
            center.removeObserver(observer)
            NotificationCenter.default.removeObserver(observer)
        }
        observers = []
        lookedUp = []
        lookingUp = nil
        browser = NetworkBrowser()
        table.reloadData()
    }

    private func resumeDiscovery() {
        guard isShowing, !discoveryWaits, discovery == nil, !NSApp.isHidden else { return }
        let discovery = makeDiscovery()
        discovery.onChange = { [weak self] services in
            guard let self else { return }
            self.browser.update(services: services)
            self.reload()
        }
        self.discovery = discovery
        discovery.start()
        browser.setSearching(true)
        reload()
    }

    private func pauseDiscovery() {
        discovery?.stop()
        discovery = nil
        browser.setSearching(false)
        if isShowing { reload() }
    }

    /// 048: the waiting discovery starts: the list is back at the computers with nothing under way.
    private func startWaitingDiscovery() {
        guard isShowing, discoveryWaits, !isBusy, browser.level == .computers else { return }
        discoveryWaits = false
        resumeDiscovery()
    }

    /// 048: a record changed here or in the other pane.
    private func placesChanged() {
        guard isShowing, let book else { return }
        // A computer's place may be another one now: look it up again when asked.
        lookedUp = []
        browser.update(places: book.places)
        reload()
    }

    private func refreshMounts() {
        guard isShowing else { return }
        browser.update(mounted: mountedShares())
        reload()
    }

    func reload() {
        table.reloadData()
        emptyLabel.isHidden = !browser.isEmpty
        syncSelection()
        placeRenameField()
    }

    private func syncSelection() {
        syncing = true
        if browser.rows.isEmpty {
            table.deselectAll(nil)
        } else {
            table.selectRowIndexes(IndexSet(integer: browser.cursor), byExtendingSelection: false)
            table.scrollRowToVisible(browser.cursor)
        }
        syncing = false
        refreshProperties()
        let info = browser.infoLine
        infoLabel.stringValue = info
        infoLabel.isHidden = info.isEmpty
        onCursorChange?()
    }

    var statusLine: String { browser.statusLine }

    // MARK: Info (FR-050, FR-051)

    /// Computers looked up for the Info panel (lower-cased names): once each while the list shows.
    private var lookedUp: Set<String> = []
    private var lookingUp: String?

    /// ⓘ / ⌘I act on the cursor row (a computer or a share).
    var infoAvailable: Bool { browser.cursorPlace != nil }

    /// A mounted share under the cursor: ⌘I opens Finder's Get Info of its folder.
    var mountPointUnderCursor: URL? {
        if case .share(let share)? = browser.cursorRow { return share.mountPoint }
        return nil
    }

    /// The Info panel's section for the cursor row; nil on `..` and Connect to Server.
    var infoSection: PanelSection? {
        guard let row = browser.cursorRow else { return nil }
        let place = browser.cursorPlace
        let resolving = place.map { lookingUp == $0.computer.key || !lookedUp.contains($0.computer.key) } ?? false
        return NetworkText.infoSection(row, computer: place?.computer, endpoint: place?.endpoint, resolving: resolving)
    }

    /// What the Info panel is about (it refreshes when this changes).
    var panelItem: String {
        guard let row = browser.cursorRow else { return "" }
        let place = browser.cursorPlace
        return "\(row.id)|\(place?.endpoint?.serverURL.absoluteString ?? (lookingUp ?? "-"))|\(mountPointUnderCursor?.path ?? "")"
    }

    /// The Info panel shows the cursor's computer and doesn't know where it answers: look it up, once (FR-050).
    func lookUpForInfo() {
        guard isShowing, let place = browser.cursorPlace, place.endpoint == nil else { return }
        let key = place.computer.key
        guard !lookedUp.contains(key), lookingUp == nil else { return }
        lookingUp = key
        let computer = place.computer
        Task { @MainActor [weak self] in
            guard let self else { return }
            let endpoint = await self.resolve(computer.service)
            guard self.isShowing, self.lookingUp == key else { return }
            self.lookingUp = nil
            self.lookedUp.insert(key)
            if let endpoint {
                self.browser.remember(endpoint, for: computer)
                if case .computer(let edited)? = self.formPopover?.form.subject, edited.key == key {
                    self.formPopover?.lookedUp(endpoint)
                }
            }
            self.reload()
            self.onInfoChange?()
        }
    }

    // MARK: Properties popover (FR-053)

    private(set) var propertiesPopover: NetworkPropertiesPopover?
    private var propertiesRow: NetworkRowID?
    private var propertiesSpace: (free: Int64, total: Int64)?
    /// Shows the popover below the row (tests present it off screen).
    var presentPopover: (NSPopover, NSRect, NSView) -> Void = { popover, rect, view in
        popover.show(relativeTo: rect, of: view, preferredEdge: .maxY)
    }

    /// What the popover shows for the cursor row now; nil on `..` and Connect to Server.
    var currentProperties: NetworkProperties? {
        guard let row = browser.cursorRow else { return nil }
        let place = browser.cursorPlace
        let key = place?.computer.key
        let resolving = key.map { lookingUp == $0 || !lookedUp.contains($0) } ?? false
        return NetworkProperties.make(row, computer: place?.computer, endpoint: place?.endpoint, resolving: resolving,
                                      mounted: browser.mountedShares, space: propertiesSpace)
    }

    /// ⓘ, ⌘I, right-click › Properties: the popover of the cursor row.
    func showProperties() {
        guard isShowing, formPopover == nil, let properties = currentProperties, let row = browser.cursorRow else { return }
        closeProperties()
        propertiesRow = row.id
        propertiesSpace = nil
        let popover = NetworkPropertiesPopover(properties)
        popover.onAction = { [weak self] action in self?.propertiesAction(action) }
        popover.onEdit = { [weak self] in self?.editFromProperties() }
        popover.onMore = { [weak self] button in
            guard let self else { return }
            let menu = NSMenu()
            menu.autoenablesItems = false
            self.fillRowMenu(menu)
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.maxY + 4), in: button)
        }
        popover.onClose = { [weak self, weak popover] in
            guard let self, self.propertiesPopover === popover else { return }
            self.propertiesPopover = nil
            self.propertiesRow = nil
        }
        propertiesPopover = popover
        presentPopover(popover.popover, table.rect(ofRow: browser.cursor), table)
        lookUpForInfo()
        readSpace()
    }

    func closeProperties() {
        let popover = propertiesPopover
        propertiesPopover = nil
        propertiesRow = nil
        propertiesSpace = nil
        popover?.close()
    }

    /// The list changed: the popover follows (a lookup answered, a mount came or went), or closes when the cursor
    /// left its row.
    private func refreshProperties() {
        guard let popover = propertiesPopover else { return }
        guard browser.cursorRow?.id == propertiesRow, let properties = currentProperties else { return closeProperties() }
        popover.update(properties)
    }

    /// A mounted share's free and total space, from the mount (`statfs`), off the main thread: a server that stopped
    /// answering must not stall the list.
    private func readSpace() {
        guard let point = mountPointUnderCursor, let row = propertiesRow else { return }
        Task.detached(priority: .userInitiated) {
            let values = try? point.resourceValues(forKeys: [.volumeAvailableCapacityKey, .volumeTotalCapacityKey])
            guard let free = values?.volumeAvailableCapacity, let total = values?.volumeTotalCapacity else { return }
            await MainActor.run { [weak self] in
                guard let self, self.propertiesRow == row else { return }
                self.propertiesSpace = (Int64(free), Int64(total))
                self.refreshProperties()
            }
        }
    }

    private func propertiesAction(_ action: NetworkProperties.Action) {
        closeProperties()
        switch action {
        case .copyAddress(let address): ItemActions.copy(address)
        case .open, .mount: perform(.open)
        case .eject: perform(.eject)
        case .connectToServer: perform(.connectToServer)
        }
    }

    // MARK: Quick search (027 on names)

    var searchNames: [String?] { browser.rows.map(\.searchName) }
    var cursorIndex: Int { browser.cursor }

    func moveCursor(to index: Int) {
        browser.moveCursor(to: index)
        syncSelection()
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { browser.rows.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let id = tableColumn.flatMap({ Column(rawValue: $0.identifier.rawValue) }), browser.rows.indices.contains(row)
        else { return nil }
        let item = browser.rows[row]
        let identifier = NSUserInterfaceItemIdentifier("network." + id.rawValue)
        let cell = (tableView.makeView(withIdentifier: identifier, owner: nil) as? NSTableCellView)
            ?? makeCell(identifier, icon: id == .name)
        switch id {
        case .name:
            cell.textField?.stringValue = item.name
            let symbol = switch item {
            case .up: "arrow.turn.left.up"
            case .computer: "desktopcomputer"
            case .share(let share): share.isMounted ? "externaldrive.connected.to.line.below" : "folder"
            case .connectToServer: "plus"
            }
            cell.imageView?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            // 048 FR-012: hidden rows are dimmed while they show.
            cell.alphaValue = item.isHidden ? 0.5 : 1
            cell.setAccessibilityLabel([item.name, item.kind, item.state].filter { !$0.isEmpty }.joined(separator: ", "))
        case .kind: cell.textField?.stringValue = item.kind
        case .state: cell.textField?.stringValue = item.state
        }
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !syncing, table.selectedRow >= 0 else { return }
        browser.moveCursor(to: table.selectedRow)
        syncSelection()
    }

    private func makeCell(_ identifier: NSUserInterfaceItemIdentifier, icon: Bool) -> NSTableCellView {
        let cell = NSTableCellView()
        cell.identifier = identifier
        let text = NSTextField(labelWithString: "")
        text.lineBreakMode = .byTruncatingTail
        text.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(text)
        cell.textField = text
        if icon {
            let image = NSImageView()
            image.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(image)
            cell.imageView = image
            NSLayoutConstraint.activate([
                image.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
                image.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                image.widthAnchor.constraint(equalToConstant: 16),
                image.heightAnchor.constraint(equalToConstant: 16),
                text.leadingAnchor.constraint(equalTo: image.trailingAnchor, constant: 4),
            ])
        } else {
            text.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2).isActive = true
        }
        NSLayoutConstraint.activate([
            text.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2),
            text.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    @objc private func doubleClicked(_ sender: Any?) {
        guard browser.rows.indices.contains(table.clickedRow) else { return }
        browser.moveCursor(to: table.clickedRow)
        perform(.open)
    }

    // MARK: Keys

    @discardableResult
    func perform(_ key: NetworkKey) -> Bool {
        // Esc stops work in flight before it closes anything (FR-020).
        if key == .close, isBusy {
            cancelWork()
            return true
        }
        guard let action = browser.action(for: key) else { return false }
        run(action)
        return true
    }

    private func key(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if onQuickSearchKey?(event) == true { return true }
        switch event.keyCode {
        case 48: // Tab
            if flags.contains(.control) { onCycleTab?(!flags.contains(.shift)) } else { onSwitchPane?(flags.contains(.shift)) }
            return true
        case 115 where flags.subtracting(.function).isEmpty: // Home
            moveCursor(to: 0)
            return true
        case 119 where flags.subtracting(.function).isEmpty: // End
            moveCursor(to: browser.rows.count - 1)
            return true
        case 36, 76 where flags.subtracting(.function).isEmpty: // Return, Enter
            perform(.open)
            return true
        case 51 where flags.isEmpty: // ⌫
            perform(.up)
            return true
        case 53: // Esc
            perform(.close)
            return true
        default:
            break
        }
        // 048 FR-040: F3–F8. A key that does nothing on this row is still the list's.
        if let key = NetworkKey.from(KeyPress(event)) {
            performEditKey(key)
            return true
        }
        // ⌘E (Shortcut.ejectShare): eject the mounted share under the cursor (FR-024).
        if flags == [.command], event.charactersIgnoringModifiers?.lowercased() == "e" {
            if !perform(.eject) { NSSound.beep() }
            return true
        }
        return false
    }

    // MARK: Actions

    private func run(_ action: NetworkAction) {
        switch action {
        case .close:
            onClose?()
        case .connectToServer:
            onConnectToServer?()
        case .leaveShares:
            cancelWork()
            browser.leaveShares()
            reload()
            startWaitingDiscovery()
        case .openComputer(let computer):
            open(computer)
        case .openShare(let share, let computer, let endpoint):
            open(share, of: computer, at: endpoint)
        case .eject(let share):
            guard let point = share.mountPoint else { return }
            let ejecting = activities?.start(.eject, text: ActivityText.ejecting(share.title), sides: [side])
            mounter.unmount(point) { [weak self] done in
                guard let self else { return }
                if let ejecting { self.activities?.finish(ejecting, .done(nil)) }
                if !done { self.fail(NetworkText.ejectFailed(share.title)) }
                self.refreshMounts()
            }
        case .ejectAll(_, let shares):
            ejectAll(shares[...], failed: [])
        case .properties:
            showProperties()
        case .edit(let subject):
            showForm(subject)
        case .duplicate(let computer):
            duplicate(computer)
        case .rename(let row):
            beginRename(row)
        case .remove(let row):
            guard let place = owner(of: row) else { return }
            var text = NetworkText.removeFoundText
            if case .computer(let computer, _) = row, computer.record?.isAdded == true { text = NetworkText.removeText }
            ask(NetworkText.removeTitle(row.name), text, NetworkText.removeButton) { [weak self] yes in
                guard yes else { return }
                self?.change { places in
                    if case .share(let share) = row {
                        return places.takeOut(share: share.name, of: place.computer, endpoint: place.endpoint)
                    }
                    return places.takeOut(place.computer, endpoint: place.endpoint)
                }
            }
        case .forget(let computer):
            ask(NetworkText.forgetTitle(computer.title), NetworkText.forgetText, NetworkText.forgetButton) { [weak self] yes in
                guard yes, let id = computer.record?.id else { return }
                self?.change { $0.remove(id); return true }
            }
        case .setHidden(let row, let hidden):
            change(row, computer: { $0.hidden = hidden }, share: { $0.hidden = hidden })
        case .setPinned(let row, let pinned):
            change(row, computer: { $0.pinned = pinned }, share: { $0.pinned = pinned })
        case .showHidden(let shows):
            browser.setShowsHidden(shows)
            reload()
        }
    }

    /// FR-045: one after another; what stays mounted is named in one notice.
    private func ejectAll(_ shares: ArraySlice<MountedShare>, failed: [String], activity: ActivityID? = nil) {
        guard let share = shares.first else {
            if let activity { activities?.finish(activity, .done(nil)) }
            if !failed.isEmpty { fail(NetworkText.ejectFailed(failed.joined(separator: ", "))) }
            return refreshMounts()
        }
        let text = ActivityText.ejecting(share.share)
        let id = activity ?? activities?.start(.eject, text: text, sides: [side])
        if let id { activities?.update(id, text: text) }
        mounter.unmount(share.point) { [weak self] done in
            self?.ejectAll(shares.dropFirst(), failed: done ? failed : failed + [share.share], activity: id)
        }
    }

    /// 049 FR-005: failures last until replaced (a plain notice without an activity line).
    private func fail(_ text: String) {
        if let onFailure, activities != nil { onFailure(text) } else { onNotice?(text) }
    }

    /// FR-022 of 047 and 048 FR-020, FR-021: a mounted share opens; another is mounted as its settings say.
    private func open(_ share: NetworkShare, of computer: NetworkComputer, at endpoint: NetworkEndpoint) {
        if let point = share.mountPoint { return onOpenFolder?(point) ?? () }
        let user = share.connectAs(on: computer).user
        mount(endpoint.url(share: share.name, user: user), name: share.title, signInTried: user != nil,
              readOnly: share.record?.readOnly ?? false)
    }

    // MARK: Pins (048 FR-051)

    /// Opens a pinned computer in the list, which shows already (started without discovery).
    func openPinned(computer id: UUID) {
        guard isShowing, let record = book?.places.computer(id) else { return }
        cancelWork()
        if browser.level != .computers {
            browser.leaveShares()
            reload()
        }
        let computer = NetworkComputer(record: record)
        browser.select(.computer(computer.key))
        syncSelection()
        open(computer)
    }

    /// Mounts and opens a pinned share; the list need not show. Only its computer is looked up, never searched for.
    func openPinned(share name: String, of id: UUID) {
        guard let record = book?.places.computer(id) else { return }
        cancelWork()
        let computer = NetworkComputer(record: record)
        place(of: computer) { [weak self] endpoint in
            guard let self else { return }
            let point = self.mountedShares().first { $0.matches(endpoint, share: name) }?.point
            self.open(NetworkShare(name: name, mountPoint: point, record: record.share(name)), of: computer, at: endpoint)
        }
    }

    /// Where `computer` answers: the user's address, else looked up (a notice when it isn't found).
    private func place(of computer: NetworkComputer, then next: @escaping (NetworkEndpoint) -> Void) {
        if let endpoint = computer.fixedEndpoint { return next(endpoint) }
        let id = begin(nil, .list, NetworkText.listing(computer.title))
        Task { @MainActor [weak self] in
            guard let self else { return }
            let found = await self.resolve(computer.service)
            guard self.isBusy, self.workID == id else { return }
            self.end()
            guard let found else { return self.fail(NetworkText.unreachable(computer.title)) }
            self.browser.remember(found, for: computer)
            next(computer.adjusted(found))
        }
    }

    /// FR-020 / FR-021: resolve, then list the shares; a server that wants a password goes to macOS's own dialog.
    private func open(_ computer: NetworkComputer) {
        guard !isBusy else { return }
        if activities == nil { onNotice?(NetworkText.listing(computer.title)) }
        place(of: computer) { [weak self] endpoint in
            guard let self, self.isShowing else { return }
            self.list(endpoint, name: computer.title, computer: computer)
        }
    }

    /// Lists `endpoint`'s shares (SMB) and shows them as `computer`'s; AFP and refusals go to macOS's dialog.
    func list(_ endpoint: NetworkEndpoint, name: String, computer: NetworkComputer) {
        let signIn = endpoint.url(share: nil, user: computer.record?.connectAs.user)
        guard endpoint.kind == .smb else {
            end()
            return mount(signIn, name: name, signInTried: true)
        }
        let id = begin(nil, .list, NetworkText.listing(name))
        let request = listShares(endpoint) { [weak self] result in
            guard let self, self.isBusy, self.workID == id else { return }
            self.end()
            switch result {
            case .success(let shares) where shares.isEmpty:
                self.onNotice?(NetworkText.noShares(name))
            case .success(let shares):
                self.browser.update(mounted: self.mountedShares())
                self.browser.showShares(shares, of: computer, at: endpoint)
                self.reload()
            case .failure(.signInNeeded), .failure(.notFound):
                // macOS's own sign-in, then its share chooser (FR-021).
                self.mount(signIn, name: name, signInTried: true)
            case .failure(let failure):
                if let text = NetworkText.failure(failure, name: name) { self.fail(text) }
            }
        }
        if isBusy, workID == id { work = request }
    }

    /// FR-022: guest without UI first; then macOS's sign-in (once). A mounted share opens in the pane.
    func mount(_ url: URL, name: String, signInTried: Bool, readOnly: Bool = false) {
        let id = begin(nil, .mount, NetworkText.mounting(name))
        if activities == nil { onNotice?(NetworkText.mounting(name)) }
        let request = mounter.mount(url, guest: !signInTried, allowUI: signInTried, readOnly: readOnly) { [weak self] result in
            guard let self, self.isBusy, self.workID == id else { return }
            self.end()
            switch result {
            case .success(let point):
                self.onOpenFolder?(point)
            case .failure(.other(17)) where self.openExistingMount(of: url):
                // EEXIST: the share was mounted meanwhile (elsewhere or by another window): open that mount.
                break
            case .failure(let failure):
                switch NetworkMountPlan.next(after: failure, signInTried: signInTried) {
                case .retryWithSignIn:
                    self.mount(url, name: name, signInTried: true, readOnly: readOnly)
                case .report(let failure):
                    if let text = NetworkText.failure(failure, name: name) { self.fail(text) }
                }
            }
        }
        if isBusy, workID == id { work = request }
    }

    /// Opens the mount of `url`'s share from the mount table; false if it isn't there.
    private func openExistingMount(of url: URL) -> Bool {
        guard case .success(let address) = ServerAddress.parse(url.absoluteString), let share = address.share,
              let mounted = mountedShares().first(where: { $0.matches(address.endpoint, share: share) })
        else { return false }
        refreshMounts()
        onOpenFolder?(mounted.point)
        return true
    }

    /// `kind` and `text`: what the activity line says while the work runs (049 FR-025); Stop there cancels it.
    @discardableResult
    private func begin(_ request: Cancellable?, _ kind: ActivityKind? = nil, _ text: String? = nil) -> Int {
        isBusy = true
        work = request
        workID += 1
        finishActivity()
        if let kind, let text {
            activity = activities?.start(kind, text: text, sides: [side], stop: { [weak self] in self?.cancelWork() })
        }
        return workID
    }

    private func finishActivity() {
        if let activity { activities?.finish(activity, .done(nil)) }
        activity = nil
    }

    private func end() {
        isBusy = false
        work = nil
        finishActivity()
        // 048 FR-051: nothing follows (a failure, a cancel): the computers are searched for from now.
        if discoveryWaits {
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated { self?.startWaitingDiscovery() }
            }
        }
    }

    private func cancelWork() {
        let pending = work
        end()
        pending?.cancel()
    }

    // MARK: Right-click menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let clicked = table.clickedRow
        if browser.rows.indices.contains(clicked), clicked != browser.cursor {
            browser.moveCursor(to: clicked)
            syncSelection()
        }
        fillRowMenu(menu)
    }

    /// 048 FR-041: the cursor row's commands (a right-click, and the popover's ⋯).
    func fillRowMenu(_ menu: NSMenu) {
        func add(_ title: String, _ key: NetworkKey, _ shortcut: Shortcut? = nil, functionKey: Int? = nil) {
            let item = MenuClosureItem(title) { [weak self] in self?.performEditKey(key) }
            if let shortcut { KeyEquivalents.apply(shortcut, to: item) }
            if let functionKey {
                item.keyEquivalent = String(UnicodeScalar(UInt32(NSF1FunctionKey + functionKey - 1))!)
                item.keyEquivalentModifierMask = []
            }
            item.isEnabled = browser.action(for: key) != nil
            menu.addItem(item)
        }
        let row = browser.cursorRow
        let place = browser.cursorPlace
        add(L10n.tr("common.open"), .open)
        if let row, let place {
            add(NetworkText.propertiesMenu, .properties, .getInfo)
            menu.addItem(.separator())
            add(NetworkText.editMenu, .edit, functionKey: 4)
            add(L10n.tr("common.rename"), .rename, functionKey: 6)
            var address = place.endpoint?.serverURL
            if case .share(let share) = row { address = place.endpoint?.url(share: share.name) }
            if case .computer = row { add(NetworkText.duplicateMenu, .duplicate, functionKey: 5) }
            let copy = MenuClosureItem(NetworkText.copyAddress) { address.map { ItemActions.copy($0.absoluteString) } }
            copy.isEnabled = address != nil
            menu.addItem(copy)
            add(NetworkText.pinMenu, .togglePin)
            menu.items.last?.state = row.isPinned ? .on : .off
            menu.addItem(.separator())
            if browser.action(for: .eject) != nil {
                var title = NetworkText.eject
                if case .computer = row { title = NetworkText.ejectAllMenu }
                add(title, .eject, .ejectShare)
            }
            if browser.action(for: .forget) != nil { add(NetworkText.forgetMenu, .forget) }
            if row.isHidden { add(NetworkText.unhideMenu, .toggleHidden) }
            if browser.action(for: .remove) != nil { add(NetworkText.removeMenu, .remove, functionKey: 8) }
        }
        menu.addItem(.separator())
        add(NetworkText.addMenu, .add, functionKey: 7)
        if browser.action(for: .toggleShowHidden) != nil {
            add(NetworkText.showHiddenMenu(browser.hiddenCount), .toggleShowHidden)
            menu.items.last?.state = browser.showsHidden ? .on : .off
        }
        add(NetworkText.connectToServer, .connectToServer)
    }

    // MARK: Editing (048)

    private(set) var formPopover: NetworkFormPopover?
    private(set) var renameField: NSTextField?
    private var renaming: NetworkRow?

    /// A function key, its cell in the key bar or a menu item: whatever is open over the rows goes first.
    @discardableResult
    func performEditKey(_ key: NetworkKey) -> Bool {
        guard formPopover == nil else { return false }
        endRename(commit: true)
        if key != .properties { closeProperties() }
        return perform(key)
    }

    /// Applies a change to the records; no room or an unwritable file is a notice.
    @discardableResult
    private func change(_ body: (inout SavedPlaces) -> Bool) -> Bool {
        guard let book else { return false }
        guard book.change(body) else {
            onNotice?(NetworkText.full)
            return false
        }
        if book.lastSaveFailed { onNotice?(NetworkText.saveFailed) }
        return true
    }

    private func change(_ row: NetworkRow, computer change: (inout SavedComputer) -> Void,
                        share changeShare: (inout SavedShare) -> Void) {
        guard let place = owner(of: row) else { return }
        self.change { places in
            places.change(place.computer, endpoint: place.endpoint) { record in
                if case .share(let share) = row { return record.changeShare(share.name, changeShare) }
                change(&record)
                return true
            }
        }
    }

    /// The computer `row` is about, and where it answers if known.
    private func owner(of row: NetworkRow) -> (computer: NetworkComputer, endpoint: NetworkEndpoint?)? {
        switch (row, browser.level) {
        case (.computer(let computer, _), _): (computer, browser.endpoint(for: computer))
        case (.share, .shares(let computer, let endpoint)): (computer, endpoint)
        default: nil
        }
    }

    /// The popover's pencil: the form takes the facts' place; they come back after Save or Cancel (FR-030).
    private func editFromProperties() {
        guard case .edit(let subject)? = browser.action(for: .edit) else { return }
        closeProperties()
        showForm(subject, backToProperties: true)
    }

    func showForm(_ subject: NetworkEditForm.Subject, backToProperties: Bool = false) {
        guard isShowing, book != nil else { return }
        closeProperties()
        closeForm()
        var found: NetworkEndpoint?
        switch subject {
        case .newComputer: break
        // What was found, not what the user set: "Use found values" goes back to it.
        case .computer(let computer): found = browser.endpoints[computer.key]
        case .share(_, let computer): found = browser.cursorPlace?.endpoint ?? browser.endpoint(for: computer)
        }
        let popover = NetworkFormPopover(NetworkEditForm(subject, found: found))
        popover.onCancel = { [weak self] in
            self?.closeForm()
            if backToProperties { self?.showProperties() }
        }
        popover.onSave = { [weak self] form in
            guard let self else { return }
            let before = Set(self.book?.places.computers.map(\.id) ?? [])
            guard self.change({ form.apply(to: &$0) }) else { return }
            self.closeForm()
            if case .newComputer = form.subject, let new = self.book?.places.computers.first(where: { !before.contains($0.id) }) {
                self.browser.select(.computer(new.key))
                self.syncSelection()
            }
            if backToProperties { self.showProperties() }
        }
        formPopover = popover
        var row = browser.cursor
        if case .newComputer = subject { row = browser.rows.count - 1 }
        presentPopover(popover.popover, table.rect(ofRow: row), table)
        // Not looked up yet: its host and port fill in when it answers.
        if popover.form.isFound, found == nil { lookUpForInfo() }
    }

    func closeForm() {
        guard let popover = formPopover else { return }
        formPopover = nil
        popover.close()
        if isShowing { window?.makeFirstResponder(table) }
    }

    /// FR-042: an added computer with the same values, then its form. A found one is looked up first if needed.
    private func duplicate(_ computer: NetworkComputer) {
        guard !isBusy else { return }
        if let endpoint = browser.endpoint(for: computer) { return duplicate(computer, at: endpoint) }
        place(of: computer) { [weak self] endpoint in self?.duplicate(computer, at: endpoint) }
    }

    private func duplicate(_ computer: NetworkComputer, at endpoint: NetworkEndpoint) {
        guard isShowing else { return }
        let copy = SavedComputer(name: NetworkText.copyName(computer.title), host: endpoint.host, port: endpoint.port,
                                 kind: endpoint.kind, connectAs: computer.record?.connectAs ?? .guest,
                                 shares: (computer.record?.shares ?? []).map { share in
                                     var share = share
                                     share.pinned = false
                                     return share
                                 }.filter { !$0.isDefault })
        guard change({ $0.add(copy) }) else { return }
        browser.select(.computer(copy.key))
        syncSelection()
        showForm(.computer(NetworkComputer(record: copy)))
    }

    // MARK: Rename in place (048 FR-040)

    private func beginRename(_ row: NetworkRow) {
        guard book != nil else { return }
        closeProperties()
        let field = NSTextField(string: row.name)
        field.font = .systemFont(ofSize: NSFont.systemFontSize)
        field.delegate = self
        field.setAccessibilityLabel(NetworkText.formName)
        renaming = row
        renameField = field
        table.addSubview(field)
        placeRenameField()
        window?.makeFirstResponder(field)
    }

    /// The field stays on its row as rows come and go; a row that went away ends the rename.
    private func placeRenameField() {
        guard let field = renameField, let renaming else { return }
        guard let index = browser.rows.firstIndex(where: { $0.id == renaming.id }) else { return endRename(commit: false) }
        let cell = table.frameOfCell(atColumn: 0, row: index)
        field.frame = NSRect(x: cell.minX + 20, y: cell.minY, width: max(cell.width - 20, 60), height: cell.height)
    }

    /// An empty name goes back to the computer's or share's own.
    func endRename(commit: Bool) {
        guard let field = renameField, let row = renaming else { return }
        renameField = nil
        renaming = nil
        let text = field.stringValue
        let focused = field.currentEditor() != nil
        field.delegate = nil
        field.removeFromSuperview()
        if focused { window?.makeFirstResponder(table) }
        guard commit, text != row.name else { return }
        change(row, computer: { $0.rename(to: text) }, share: { $0.rename(to: text) })
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        guard notification.object as? NSTextField === renameField else { return }
        endRename(commit: true)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard control === renameField else { return false }
        switch selector {
        case #selector(NSResponder.insertNewline(_:)): endRename(commit: true)
        case #selector(NSResponder.cancelOperation(_:)): endRename(commit: false)
        default: return false
        }
        return true
    }

    private func askInSheet(_ title: String, _ text: String, _ button: String, _ answer: @escaping (Bool) -> Void) {
        guard let window, window.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: L10n.tr("common.cancel"))
        alert.beginSheetModal(for: window) { [weak self] response in
            answer(response == .alertFirstButtonReturn)
            if let self, self.isShowing { self.window?.makeFirstResponder(self.table) }
        }
    }
}
