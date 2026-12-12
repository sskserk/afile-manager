import Foundation

// 047 T012: the Network list as data: its two levels (computers, a computer's shares), the rows, the cursor kept by
// identity through live changes, and what each key does on the cursor row. Pure; the app's NetworkListView draws it,
// its discovery feeds it and the window runs the actions.

/// A row's identity: what the cursor stays on when the list changes.
public enum NetworkRowID: Hashable, Sendable {
    case up
    case computer(String)
    case share(String)
    case connectToServer
}

/// One row of the Network list.
public enum NetworkRow: Sendable, Equatable {
    /// `..` in a computer's shares: back to the computers.
    case up(NetworkComputer)
    /// A computer and how many of its shares are mounted (known once it was opened).
    case computer(NetworkComputer, mounted: Int)
    case share(NetworkShare)
    /// The last row of the computers: an address typed by hand (FR-030).
    case connectToServer

    public var id: NetworkRowID {
        switch self {
        case .up: .up
        case .computer(let computer, _): .computer(computer.key)
        case .share(let share): .share(share.name.lowercased())
        case .connectToServer: .connectToServer
        }
    }

    /// The Name column.
    public var name: String {
        switch self {
        case .up: ".."
        case .computer(let computer, _): computer.title
        case .share(let share): share.title
        case .connectToServer: NetworkText.connectToServer
        }
    }

    /// The name quick search matches (027); nil for `..` and Connect to Server.
    public var searchName: String? {
        switch self {
        case .computer(let computer, _): computer.title
        case .share(let share): share.title
        case .up, .connectToServer: nil
        }
    }

    /// The Kind column.
    public var kind: String {
        switch self {
        case .computer(let computer, _): computer.kindTitle
        case .share: NetworkText.shareKind
        case .up, .connectToServer: ""
        }
    }

    /// The State column.
    public var state: String {
        switch self {
        case .computer(let computer, let mounted):
            // 048 FR-010: "Edited · Mounted: 1".
            [computer.record.flatMap { $0.isAdded ? NetworkText.saved : $0.isEdited ? NetworkText.edited : nil },
             isHidden ? NetworkText.hidden : nil,
             mounted > 0 ? NetworkText.mountedCount(mounted) : nil].compactMap(\.self).joined(separator: " · ")
        case .share(let share):
            [isHidden ? NetworkText.hidden : nil,
             share.isMounted ? NetworkText.mounted : NetworkText.notMounted].compactMap(\.self).joined(separator: " · ")
        case .up, .connectToServer: ""
        }
    }

    /// 048 FR-012: the user hid it; it is listed (dimmed) only while hidden rows show.
    public var isHidden: Bool {
        switch self {
        case .computer(let computer, _): computer.record?.hidden ?? false
        case .share(let share): share.record?.hidden ?? false
        case .up, .connectToServer: false
        }
    }

    /// 048 FR-050: it is in the location menu.
    public var isPinned: Bool {
        switch self {
        case .computer(let computer, _): computer.record?.pinned ?? false
        case .share(let share): share.record?.pinned ?? false
        case .up, .connectToServer: false
        }
    }
}

/// The keys of the Network list.
public enum NetworkKey: Sendable, Equatable, Hashable, CaseIterable {
    /// Return or a double click.
    case open
    /// ⌫: up a level; at the computers it closes the list.
    case up
    /// Esc: closes the list (the app first stops work in flight).
    case close
    /// ⌘E on a mounted share, or a computer with mounted shares (048).
    case eject
    /// ⌘K.
    case connectToServer
    // 048 FR-040. F3 (and ⌘I, ⓘ).
    case properties
    /// F4.
    case edit
    /// F5.
    case duplicate
    /// F6, ⇧F6.
    case rename
    /// F7.
    case add
    /// F8: any computer or share goes from the list.
    case remove
    // Right-click only.
    case forget
    case toggleHidden
    case togglePin
    case toggleShowHidden

    /// The function key a key press means in the list, or nil.
    public static func from(_ key: KeyPress) -> NetworkKey? {
        guard key.modifiers.isEmpty || (key.modifiers == [.shift] && key.keyCode == ConnectionsKey.f6) else { return nil }
        return switch key.keyCode {
        case 99: .properties
        case ConnectionsKey.f4: .edit
        case ConnectionsKey.f5: .duplicate
        case ConnectionsKey.f6: .rename
        case ConnectionsKey.f7: .add
        case ConnectionsKey.f8: .remove
        default: nil
        }
    }
}

/// What a key asks the window to do.
public enum NetworkAction: Sendable, Equatable {
    /// Resolve the computer and list its shares (FR-020).
    case openComputer(NetworkComputer)
    /// Mount the share (or open it when mounted) and show its folder (FR-022).
    case openShare(NetworkShare, computer: NetworkComputer, endpoint: NetworkEndpoint)
    /// Back to the computers, the cursor on `computer`.
    case leaveShares(NetworkComputer)
    /// The pane shows its folder again.
    case close
    case connectToServer
    case eject(NetworkShare)
    // 048.
    case ejectAll(NetworkComputer, [MountedShare])
    case properties
    case edit(NetworkEditForm.Subject)
    case duplicate(NetworkComputer)
    case rename(NetworkRow)
    /// Asks first (FR-043).
    case remove(NetworkRow)
    case forget(NetworkComputer)
    case setHidden(NetworkRow, Bool)
    case setPinned(NetworkRow, Bool)
    case showHidden(Bool)
}

public struct NetworkBrowser: Sendable {
    public enum Level: Sendable, Equatable {
        case computers
        case shares(NetworkComputer, NetworkEndpoint)
    }

    public private(set) var level = Level.computers
    public private(set) var computers: [NetworkComputer] = []
    public private(set) var rows: [NetworkRow] = [.connectToServer]
    public private(set) var cursor = 0
    /// Discovery is running (the info line says so).
    public private(set) var isSearching = false
    /// Where found computers answered when looked up, by computer key: their mounted shares are counted.
    public private(set) var endpoints: [String: NetworkEndpoint] = [:]
    private var services: Set<NetworkService> = []
    private var shareNames: [String] = []
    private var mounted: [MountedShare] = []
    /// 048: the user's records, and whether hidden rows are listed (FR-012: not saved).
    public private(set) var places = SavedPlaces()
    public private(set) var showsHidden = false
    /// How many rows of this level the user hid.
    public private(set) var hiddenCount = 0

    public init(places: SavedPlaces = SavedPlaces()) {
        self.places = places
        merge()
        rebuild()
        cursor = 0
    }

    public var cursorRow: NetworkRow? { rows.indices.contains(cursor) ? rows[cursor] : nil }

    // MARK: Changes

    /// Discovery reported its current services (FR-012): the computers change, the cursor stays on its row.
    public mutating func update(services: Set<NetworkService>) {
        guard services != self.services else { return }
        self.services = services
        merge()
        if level == .computers { rebuild() }
    }

    /// 048: the user's records changed; the rows follow, the cursor stays on its row.
    public mutating func update(places: SavedPlaces) {
        guard places != self.places else { return }
        self.places = places
        merge()
        if case .shares(let computer, let endpoint) = level {
            if let record = places.record(of: computer) {
                level = .shares(computer.with(record), endpoint)
            } else if computer.typed == nil {
                level = .shares(computer.with(nil), endpoint)
            }
        }
        rebuild()
    }

    public mutating func setShowsHidden(_ shows: Bool) {
        guard shows != showsHidden else { return }
        showsHidden = shows
        rebuild()
    }

    /// 048 FR-010, FR-011: the found computers with their records, the added ones, and the found ones whose host the
    /// user set (they can be reached whether or not Bonjour finds them).
    private mutating func merge() {
        let found = NetworkComputer.merge(services).map { $0.with(places.found($0.name)) }
        let keys = Set(found.map(\.key))
        let saved = places.computers.filter { $0.host != nil && !keys.contains($0.key) }.map(NetworkComputer.init(record:))
        computers = (found + saved).sorted(by: NetworkComputer.order)
    }

    public mutating func setSearching(_ searching: Bool) { isSearching = searching }

    /// The mount table changed (a mount, an eject, a volume notification).
    public mutating func update(mounted: [MountedShare]) {
        guard mounted != self.mounted else { return }
        self.mounted = mounted
        rebuild()
    }

    /// FR-050: where `computer` answers, once resolved (opened, or looked up for the Info panel).
    /// 048: the address the user set comes first; a place found for another protocol doesn't count.
    public func endpoint(for computer: NetworkComputer) -> NetworkEndpoint? {
        if let fixed = computer.fixedEndpoint { return fixed }
        guard let found = endpoints[computer.key], found.kind == computer.preferred else { return nil }
        return computer.adjusted(found)
    }

    /// Remembers where `computer` answers (its mounted shares are counted from now).
    public mutating func remember(_ endpoint: NetworkEndpoint, for computer: NetworkComputer) {
        guard computer.fixedEndpoint == nil, endpoints[computer.key] != endpoint else { return }
        endpoints[computer.key] = endpoint
        rebuild()
    }

    /// The mount table as the list last read it (FR-053: a computer's mounted shares).
    public var mountedShares: [MountedShare] { mounted }

    /// 048 FR-045: the mounted shares of `computer`.
    public func mountedShares(of computer: NetworkComputer) -> [MountedShare] {
        guard let endpoint = endpoint(for: computer) else { return [] }
        return mounted.filter { $0.isOn(endpoint) }.sorted { $0.share < $1.share }
    }

    /// The computer the cursor row is about (a computer, or the shares' computer), and where it answers if known.
    public var cursorPlace: (computer: NetworkComputer, endpoint: NetworkEndpoint?)? {
        switch (cursorRow, level) {
        case (.computer(let computer, _)?, _): (computer, endpoint(for: computer))
        case (.share?, .shares(let computer, let endpoint)): (computer, endpoint)
        default: nil
        }
    }

    /// The computer `computer` answered at `endpoint` with `shares` (FR-020): its shares are shown, the cursor on the
    /// first share.
    public mutating func showShares(_ shares: [String], of computer: NetworkComputer, at endpoint: NetworkEndpoint) {
        // A place with the user's own host or port is not what was found.
        if computer.fixedEndpoint == nil, computer.record?.port == nil { endpoints[computer.key] = endpoint }
        // 048: a typed address the user saved earlier brings its settings.
        level = .shares(places.record(of: computer).map { computer.with($0) } ?? computer, endpoint)
        shareNames = shares
        rebuild()
        cursor = rows.count > 1 ? 1 : 0
    }

    /// Back to the computers with the cursor on `computer`.
    public mutating func leaveShares() {
        guard case .shares(let computer, _) = level else { return }
        level = .computers
        shareNames = []
        rebuild()
        select(.computer(computer.key))
    }

    public mutating func moveCursor(to index: Int) {
        guard !rows.isEmpty else { return }
        cursor = min(max(index, 0), rows.count - 1)
    }

    public mutating func select(_ id: NetworkRowID) {
        if let index = rows.firstIndex(where: { $0.id == id }) { cursor = index }
    }

    private mutating func rebuild() {
        let keep = cursorRow?.id
        let oldCursor = cursor
        let wasEmpty = rows == [.connectToServer]
        switch level {
        case .computers:
            hiddenCount = computers.count { $0.record?.hidden ?? false }
            rows = computers.filter { showsHidden || !($0.record?.hidden ?? false) }.map { computer in
                .computer(computer, mounted: mountedShares(of: computer).count)
            } + [.connectToServer]
        case .shares(let computer, let endpoint):
            let shares = shareNames.map { name in
                NetworkShare(name: name, mountPoint: mounted.first { $0.matches(endpoint, share: name) }?.point,
                             record: computer.record?.share(name))
            }
            hiddenCount = shares.count { $0.record?.hidden ?? false }
            rows = [.up(computer)] + shares.filter { showsHidden || !($0.record?.hidden ?? false) }.map(NetworkRow.share)
        }
        if keep == .connectToServer, wasEmpty {
            // The first computers arrived while the cursor waited on Connect to Server: it goes to the first one.
            cursor = 0
        } else if let keep, let index = rows.firstIndex(where: { $0.id == keep }) {
            cursor = index
        } else {
            // The row went away: the cursor stays at its place (Far's rule for a vanished item).
            cursor = min(oldCursor, rows.count - 1)
        }
    }

    // MARK: Keys

    /// What `key` does on the cursor row; nil when it does nothing there.
    public func action(for key: NetworkKey) -> NetworkAction? {
        switch key {
        case .close:
            return .close
        case .connectToServer:
            return .connectToServer
        case .up:
            if case .shares(let computer, _) = level { return .leaveShares(computer) }
            return .close
        case .eject:
            if case .share(let share)? = cursorRow, share.isMounted { return .eject(share) }
            if case .computer(let computer, _)? = cursorRow {
                let shares = mountedShares(of: computer)
                return shares.isEmpty ? nil : .ejectAll(computer, shares)
            }
            return nil
        case .properties:
            return cursorPlace == nil ? nil : .properties
        case .add:
            return .edit(.newComputer)
        case .edit:
            switch cursorRow {
            case .computer(let computer, _)?: return .edit(.computer(computer))
            case .share(let share)?:
                guard case .shares(let computer, _) = level else { return nil }
                return .edit(.share(share, computer: computer))
            default: return nil
            }
        case .duplicate:
            if case .computer(let computer, _)? = cursorRow { return .duplicate(computer) }
            return nil
        case .rename:
            guard let row = cursorRow, cursorPlace != nil else { return nil }
            return .rename(row)
        case .remove:
            guard let row = cursorRow, cursorPlace != nil else { return nil }
            if case .computer(let computer, _) = row, computer.record?.isAdded == true { return .remove(row) }
            // A row shown with Show Hidden is removed already.
            return row.isHidden ? nil : .remove(row)
        case .forget:
            guard case .computer(let computer, _)? = cursorRow, let record = computer.record, !record.isAdded,
                  hasChanges(record) else { return nil }
            return .forget(computer)
        case .toggleHidden:
            guard let row = cursorRow, cursorPlace != nil else { return nil }
            return .setHidden(row, !row.isHidden)
        case .togglePin:
            guard let row = cursorRow, cursorPlace != nil else { return nil }
            return .setPinned(row, !row.isPinned)
        case .toggleShowHidden:
            return hiddenCount > 0 || showsHidden ? .showHidden(!showsHidden) : nil
        case .open:
            switch cursorRow {
            case .computer(let computer, _)?: return .openComputer(computer)
            case .share(let share)?:
                guard case .shares(let computer, let endpoint) = level else { return nil }
                return .openShare(share, computer: computer, endpoint: endpoint)
            case .up(let computer)?: return .leaveShares(computer)
            case .connectToServer?: return .connectToServer
            case nil: return nil
            }
        }
    }

    /// FR-043: there is something to forget: a setting of the computer or of its shares (being hidden alone is undone
    /// with Show in List).
    private func hasChanges(_ record: SavedComputer) -> Bool { record.isEdited || record.pinned || !record.shares.isEmpty }

    /// 048: the keys that do something on the cursor row (the function key bar's cells).
    public var availableKeys: Set<NetworkKey> { Set(NetworkKey.allCases.filter { action(for: $0) != nil }) }

    // MARK: Lines

    /// The line above the list.
    public var infoLine: String {
        switch level {
        case .computers: isSearching ? NetworkText.searching : ""
        case .shares(let computer, let endpoint): NetworkText.sharesOf(computer.title, address: endpoint.serverURL.absoluteString)
        }
    }

    /// The status bar's totals.
    public var statusLine: String {
        let hidden = hiddenCount > 0 ? " · " + NetworkText.hiddenCount(hiddenCount) : ""
        return totals + hidden
    }

    private var totals: String {
        switch level {
        case .computers: NetworkText.computerCount(computers.count)
        case .shares:
            NetworkText.shareCount(shareNames.count, mounted: rows.filter { if case .share(let s) = $0 { s.isMounted } else { false } }.count)
        }
    }

    /// Shown in place of the rows when no computer has been seen.
    public var isEmpty: Bool { level == .computers && rows == [.connectToServer] }
}
