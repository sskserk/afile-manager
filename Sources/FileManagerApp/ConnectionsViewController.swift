import AppKit
import BrowserCore

/// 030: the pane's Connections list, shown in place of the file list while the Connections tab is active
/// (research R16: its rows and keys have nothing in common with files).
///
/// US3 (T067): groups shown as folders with `..` inside them, the info line above the list, columns Name,
/// Address, Sign-in and Last used (a click on Name or Last used sorts by it), the cursor kept on the same row
/// when the list changes, Far NetBox's keys (FR-023), the right-click menu and VoiceOver labels. The rows and
/// the keys' meaning are `ConnectionsBrowser`'s; the window runs the actions.
@MainActor
final class ConnectionsListView: NSView, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
    let table = ConnectionsTableView()
    private let scrollView = NSScrollView()
    private let infoLabel = NSTextField(labelWithString: "")
    private let emptyLabel = NSTextField(wrappingLabelWithString: RemoteText.empty)
    private(set) var browser = ConnectionsBrowser()
    private var list = ConnectionList()
    /// True while the table's selection is set from the browser (no echo back).
    private var syncing = false

    /// A row or menu action for the window (connect, edit, delete…).
    var onAction: ((ConnectionsAction) -> Void)?
    var onClearLastUsed: (() -> Void)?
    /// The cursor moved (the function key bar and the info line follow it).
    var onCursorChange: (() -> Void)?
    /// A key for 027's quick search first (true: taken).
    var onQuickSearchKey: ((NSEvent) -> Bool)?
    var onSwitchPane: ((_ backwards: Bool) -> Void)?
    var onCycleTab: ((_ forward: Bool) -> Void)?
    var onFocusChange: ((Bool) -> Void)?

    private enum Column: String, CaseIterable {
        case name, address, signIn, lastUsed

        var title: String {
            switch self {
            case .name: L10n.tr("panel.row.name")
            case .address: L10n.tr("sftp.column.address")
            case .signIn: L10n.tr("sftp.column.signIn")
            case .lastUsed: L10n.tr("sftp.column.lastUsed")
            }
        }

        var width: CGFloat {
            switch self {
            case .name: 150
            case .address: 200
            case .signIn: 110
            case .lastUsed: 120
            }
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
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
        table.setAccessibilityLabel(RemoteText.connectionsTabLabel)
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
        infoLabel.setAccessibilityRole(.staticText)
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
        updateSortIndicator()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: Showing

    /// The saved connections; the cursor stays on the same row (FR-021).
    func show(_ list: ConnectionList) {
        self.list = list
        browser.show(list)
        reload()
    }

    private func reload() {
        table.reloadData()
        emptyLabel.isHidden = !list.isEmpty
        syncSelection()
    }

    /// The table's selection and the info line follow the browser's cursor.
    private func syncSelection() {
        syncing = true
        if browser.rows.isEmpty {
            table.deselectAll(nil)
        } else {
            table.selectRowIndexes(IndexSet(integer: browser.cursor), byExtendingSelection: false)
            table.scrollRowToVisible(browser.cursor)
        }
        syncing = false
        let info = browser.infoLine()
        infoLabel.stringValue = info
        infoLabel.isHidden = info.isEmpty
        onCursorChange?()
    }

    var cursorConnection: Connection? { browser.cursorRow?.connection }
    /// The group shown (⇧F4 makes the new connection there).
    var currentGroup: GroupID? { browser.group }
    var availableKeys: Set<ConnectionsKey> { browser.availableKeys }

    /// Puts the cursor on a row (after New, Duplicate, New group). A connection in another group: that group
    /// is shown.
    func select(_ id: ConnectionRowID) {
        switch id {
        case .connection(let connectionID):
            if let connection = list.connection(connectionID), connection.group != browser.group {
                if let group = connection.group { browser.enter(group, list: list) } else { browser.leave(list: list) }
            }
        case .group:
            // Groups are listed at the top level only.
            if browser.group != nil { browser.leave(list: list) }
        case .up:
            break
        }
        table.reloadData()
        browser.select(id)
        syncSelection()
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
        guard let id = tableColumn.flatMap({ Column(rawValue: $0.identifier.rawValue) }), browser.rows.indices.contains(row) else {
            return nil
        }
        let item = browser.rows[row]
        let identifier = NSUserInterfaceItemIdentifier("connection." + id.rawValue)
        let cell = (tableView.makeView(withIdentifier: identifier, owner: nil) as? NSTableCellView) ?? makeCell(identifier, icon: id == .name)
        switch (id, item) {
        case (.name, _):
            cell.textField?.stringValue = item.name
            let symbol = switch item {
            case .up: "arrow.turn.left.up"
            case .group: "folder"
            case .connection: "server.rack"
            }
            cell.imageView?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            cell.setAccessibilityLabel(accessibilityLabel(item))
        case (.address, .connection(let connection)): cell.textField?.stringValue = connection.address()
        case (.address, .group(_, let count)): cell.textField?.stringValue = RemoteText.groupCount(count)
        case (.signIn, .connection(let connection)): cell.textField?.stringValue = RemoteText.signInSummary(connection.auth)
        case (.lastUsed, .connection(let connection)): cell.textField?.stringValue = RemoteText.lastUsed(connection.lastUsed)
        default: cell.textField?.stringValue = ""
        }
        return cell
    }

    private func accessibilityLabel(_ row: ConnectionRow) -> String {
        switch row {
        case .up(let group): ".. " + group.name
        case .group(let group, let count): RemoteText.groupRowLabel(group.name, count: count)
        case .connection(let connection): RemoteText.rowLabel(connection)
        }
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !syncing, table.selectedRow >= 0 else { return }
        browser.moveCursor(to: table.selectedRow)
        syncSelection()
    }

    /// Name sorts by name, Last used by last used (FR-021); the other columns don't sort.
    func tableView(_ tableView: NSTableView, didClick tableColumn: NSTableColumn) {
        switch Column(rawValue: tableColumn.identifier.rawValue) {
        case .name?: browser.setSort(.name, list: list)
        case .lastUsed?: browser.setSort(.lastUsed, list: list)
        default: return
        }
        updateSortIndicator()
        reload()
    }

    private func updateSortIndicator() {
        for column in table.tableColumns {
            let sorted = (column.identifier.rawValue == Column.name.rawValue && browser.sort == .name)
                || (column.identifier.rawValue == Column.lastUsed.rawValue && browser.sort == .lastUsed)
            table.setIndicatorImage(sorted ? NSImage(named: "NSAscendingSortIndicator") : nil, in: column)
        }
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

    // MARK: Keys and actions

    /// Runs a key of FR-023 on the cursor row: groups open and close here, the rest goes to the window.
    /// False when the key does nothing on that row.
    @discardableResult
    func perform(_ key: ConnectionsKey) -> Bool {
        guard let action = browser.action(for: key) else { return false }
        run(action)
        return true
    }

    private func run(_ action: ConnectionsAction) {
        switch action {
        case .enterGroup(let group):
            browser.enter(group, list: list)
            reload()
        case .leaveGroup:
            browser.leave(list: list)
            reload()
        default:
            onAction?(action)
        }
    }

    /// The list's own keys: Tab and ⌃Tab, Home/End, quick search, then FR-023's keys.
    private func key(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if onQuickSearchKey?(event) == true { return true }
        switch event.keyCode {
        case 48: // Tab
            if flags.contains(.control) {
                onCycleTab?(!flags.contains(.shift))
            } else {
                onSwitchPane?(flags.contains(.shift))
            }
            return true
        case 115 where flags.subtracting(.function).isEmpty: // Home
            moveCursor(to: 0)
            return true
        case 119 where flags.subtracting(.function).isEmpty: // End
            moveCursor(to: browser.rows.count - 1)
            return true
        default:
            break
        }
        guard let key = ConnectionsKey.from(KeyPress(event)) else { return false }
        perform(key)
        // A key that does nothing on this row is still the list's (no beep for F5 on a group).
        return true
    }

    // MARK: Right-click menu (US3-11)

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let clicked = table.clickedRow
        if browser.rows.indices.contains(clicked), clicked != browser.cursor {
            browser.moveCursor(to: clicked)
            syncSelection()
        }
        let row = browser.rows.indices.contains(clicked) ? browser.rows[clicked] : nil
        switch row {
        case .connection(let connection)?:
            add(menu, L10n.tr("sftp.ctx.connect"), .open)
            add(menu, L10n.tr("sftp.ctx.connectNewTab"), .openInNewTab)
            menu.addItem(.separator())
            add(menu, L10n.tr("sftp.ctx.edit"), .edit)
            add(menu, L10n.tr("sftp.ctx.duplicate"), .duplicate)
            add(menu, L10n.tr("sftp.ctx.rename"), .rename)
            add(menu, L10n.tr("sftp.ctx.delete"), .delete)
            menu.addItem(.separator())
            let copy = MenuClosureItem(L10n.tr("sftp.ctx.copyAddress")) {
                ItemActions.copy(connection.sftpAddress().url)
            }
            menu.addItem(copy)
        case .group?:
            add(menu, L10n.tr("common.open"), .open)
            add(menu, L10n.tr("sftp.ctx.rename"), .rename)
            add(menu, L10n.tr("sftp.ctx.delete"), .delete)
        case .up?, nil:
            add(menu, RemoteText.menuNew, .new)
            add(menu, L10n.tr("sftp.ctx.newGroup"), .newGroup)
        }
        menu.addItem(.separator())
        let clear = MenuClosureItem(L10n.tr("sftp.ctx.clearLastUsed")) { [weak self] in self?.onClearLastUsed?() }
        clear.isEnabled = list.connections.contains { $0.lastUsed != nil }
        menu.addItem(clear)
    }

    private func add(_ menu: NSMenu, _ title: String, _ key: ConnectionsKey) {
        let item = MenuClosureItem(title) { [weak self] in self?.perform(key) }
        item.isEnabled = browser.action(for: key) != nil
        menu.addItem(item)
    }
}

/// A menu item that runs a closure (the Connections list's right-click menu).
@MainActor
final class MenuClosureItem: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run(_:)), keyEquivalent: "")
        target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("not used") }

    @objc private func run(_ sender: Any?) { handler() }
}

/// The Connections list's table: it reports its keys and focus to its view.
@MainActor
final class ConnectionsTableView: NSTableView {
    var onKey: ((NSEvent) -> Bool)?
    var onFocusChange: ((Bool) -> Void)?

    override func keyDown(with event: NSEvent) {
        if onKey?(event) == true { return }
        super.keyDown(with: event)
    }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { onFocusChange?(true) }
        return accepted
    }

    override func resignFirstResponder() -> Bool {
        let accepted = super.resignFirstResponder()
        if accepted { onFocusChange?(false) }
        return accepted
    }
}
