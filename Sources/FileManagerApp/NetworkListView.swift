import AppKit
import BrowserCore

/// 047 T016: the pane's Network list, shown over the pane's tab while the user browses the network (FR-010). It
/// owns the discovery, which runs only while the list is shown and the app isn't hidden (constitution 4.0.0
/// Principles II and III), and runs the list's actions: resolve and list a computer's shares, mount and open a share
/// (guest first, then macOS's own sign-in), eject. What it shows is dropped when it hides: nothing is kept.
@MainActor
final class NetworkListView: NSView, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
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
    private var observers: [NSObjectProtocol] = []
    /// While true the list is on screen (discovery may run).
    private(set) var isShowing = false

    /// A folder to open in the pane's tab (a share mounted or already mounted); the list closes first.
    var onOpenFolder: ((URL) -> Void)?
    /// Esc, ⌫ at the top: the pane shows its folder again.
    var onClose: (() -> Void)?
    /// A notice on the pane's line (046: it goes after 5 s).
    var onNotice: ((String) -> Void)?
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

    /// Starts the list: the discovery runs from now until `stop()`.
    func start() {
        guard !isShowing else { return }
        isShowing = true
        browser = NetworkBrowser()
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
        guard isShowing, discovery == nil, !NSApp.isHidden else { return }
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

    private func refreshMounts() {
        guard isShowing else { return }
        browser.update(mounted: mountedShares())
        reload()
    }

    func reload() {
        table.reloadData()
        emptyLabel.isHidden = !browser.isEmpty
        syncSelection()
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
        let resolving = place.map { lookingUp == $0.computer.name.lowercased() || !lookedUp.contains($0.computer.name.lowercased()) } ?? false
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
        let key = place.computer.name.lowercased()
        guard !lookedUp.contains(key), lookingUp == nil else { return }
        lookingUp = key
        let computer = place.computer
        Task { @MainActor [weak self] in
            guard let self else { return }
            let endpoint = await self.resolve(computer.service)
            guard self.isShowing, self.lookingUp == key else { return }
            self.lookingUp = nil
            self.lookedUp.insert(key)
            if let endpoint { self.browser.remember(endpoint, for: computer) }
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
        let key = place?.computer.name.lowercased()
        let resolving = key.map { lookingUp == $0 || !lookedUp.contains($0) } ?? false
        return NetworkProperties.make(row, computer: place?.computer, endpoint: place?.endpoint, resolving: resolving,
                                      mounted: browser.mountedShares, space: propertiesSpace)
    }

    /// ⓘ, ⌘I, right-click › Properties: the popover of the cursor row.
    func showProperties() {
        guard isShowing, let properties = currentProperties, let row = browser.cursorRow else { return }
        closeProperties()
        propertiesRow = row.id
        propertiesSpace = nil
        let popover = NetworkPropertiesPopover(properties)
        popover.onAction = { [weak self] action in self?.propertiesAction(action) }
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
        case .openComputer(let computer):
            open(computer)
        case .openShare(let share, _, let endpoint):
            if let point = share.mountPoint { return onOpenFolder?(point) ?? () }
            mount(endpoint.url(share: share.name), name: share.name, signInTried: false)
        case .eject(let share):
            guard let point = share.mountPoint else { return }
            mounter.unmount(point) { [weak self] done in
                guard let self else { return }
                if !done { self.onNotice?(NetworkText.ejectFailed(share.name)) }
                self.refreshMounts()
            }
        }
    }

    /// FR-020 / FR-021: resolve, then list the shares; a server that wants a password goes to macOS's own dialog.
    private func open(_ computer: NetworkComputer) {
        guard !isBusy else { return }
        begin(nil)
        onNotice?(NetworkText.listing(computer.name))
        Task { @MainActor [weak self] in
            guard let self else { return }
            let endpoint = await self.resolve(computer.service)
            guard self.isBusy, self.isShowing else { return }
            guard let endpoint else {
                self.end()
                return self.onNotice?(NetworkText.unreachable(computer.name)) ?? ()
            }
            self.list(endpoint, name: computer.name, computer: computer)
        }
    }

    /// Lists `endpoint`'s shares (SMB) and shows them as `computer`'s; AFP and refusals go to macOS's dialog.
    func list(_ endpoint: NetworkEndpoint, name: String, computer: NetworkComputer) {
        guard endpoint.kind == .smb else {
            end()
            return mount(endpoint.serverURL, name: name, signInTried: true)
        }
        begin(nil)
        work = listShares(endpoint) { [weak self] result in
            guard let self, self.isBusy else { return }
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
                self.mount(endpoint.serverURL, name: name, signInTried: true)
            case .failure(let failure):
                if let text = NetworkText.failure(failure, name: name) { self.onNotice?(text) }
            }
        }
    }

    /// FR-022: guest without UI first; then macOS's sign-in (once). A mounted share opens in the pane.
    func mount(_ url: URL, name: String, signInTried: Bool) {
        begin(nil)
        onNotice?(NetworkText.mounting(name))
        let request = mounter.mount(url, guest: !signInTried, allowUI: signInTried) { [weak self] result in
            guard let self, self.isBusy else { return }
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
                    self.mount(url, name: name, signInTried: true)
                case .report(let failure):
                    if let text = NetworkText.failure(failure, name: name) { self.onNotice?(text) }
                }
            }
        }
        if isBusy { work = request }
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

    private func begin(_ request: Cancellable?) {
        isBusy = true
        work = request
    }

    private func end() {
        isBusy = false
        work = nil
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
        let open = MenuClosureItem(L10n.tr("common.open")) { [weak self] in self?.perform(.open) }
        open.isEnabled = browser.action(for: .open) != nil
        menu.addItem(open)
        // FR-053: the row's properties popover (⌘I).
        let properties = MenuClosureItem(NetworkText.propertiesMenu) { [weak self] in self?.showProperties() }
        KeyEquivalents.apply(Shortcut.getInfo, to: properties)
        properties.isEnabled = currentProperties != nil
        menu.addItem(properties)
        if case .share(let share)? = browser.cursorRow, share.isMounted {
            let eject = MenuClosureItem(L10n.tr("net.eject")) { [weak self] in self?.perform(.eject) }
            KeyEquivalents.apply(Shortcut.ejectShare, to: eject)
            menu.addItem(eject)
        }
        menu.addItem(.separator())
        menu.addItem(MenuClosureItem(NetworkText.connectToServer) { [weak self] in self?.perform(.connectToServer) })
    }
}
