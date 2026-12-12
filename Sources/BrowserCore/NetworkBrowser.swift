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
        case .computer(let computer, _): .computer(computer.name.lowercased())
        case .share(let share): .share(share.name.lowercased())
        case .connectToServer: .connectToServer
        }
    }

    /// The Name column.
    public var name: String {
        switch self {
        case .up: ".."
        case .computer(let computer, _): computer.name
        case .share(let share): share.name
        case .connectToServer: NetworkText.connectToServer
        }
    }

    /// The name quick search matches (027); nil for `..` and Connect to Server.
    public var searchName: String? {
        switch self {
        case .computer(let computer, _): computer.name
        case .share(let share): share.name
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
        case .computer(_, let mounted): mounted > 0 ? NetworkText.mountedCount(mounted) : ""
        case .share(let share): share.isMounted ? NetworkText.mounted : NetworkText.notMounted
        case .up, .connectToServer: ""
        }
    }
}

/// The keys of the Network list.
public enum NetworkKey: Sendable, Equatable {
    /// Return or a double click.
    case open
    /// ⌫: up a level; at the computers it closes the list.
    case up
    /// Esc: closes the list (the app first stops work in flight).
    case close
    /// ⌘E on a mounted share.
    case eject
    /// ⌘K.
    case connectToServer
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
    /// Where computers answered when opened, by computer name (lower-cased): their mounted shares are counted.
    public private(set) var endpoints: [String: NetworkEndpoint] = [:]
    private var services: Set<NetworkService> = []
    private var shareNames: [String] = []
    private var mounted: [MountedShare] = []

    public init() {}

    public var cursorRow: NetworkRow? { rows.indices.contains(cursor) ? rows[cursor] : nil }

    // MARK: Changes

    /// Discovery reported its current services (FR-012): the computers change, the cursor stays on its row.
    public mutating func update(services: Set<NetworkService>) {
        guard services != self.services else { return }
        self.services = services
        computers = NetworkComputer.merge(services)
        if level == .computers { rebuild() }
    }

    public mutating func setSearching(_ searching: Bool) { isSearching = searching }

    /// The mount table changed (a mount, an eject, a volume notification).
    public mutating func update(mounted: [MountedShare]) {
        guard mounted != self.mounted else { return }
        self.mounted = mounted
        rebuild()
    }

    /// FR-050: where `computer` answers, once resolved (opened, or looked up for the Info panel).
    public func endpoint(for computer: NetworkComputer) -> NetworkEndpoint? { endpoints[computer.name.lowercased()] }

    /// Remembers where `computer` answers (its mounted shares are counted from now).
    public mutating func remember(_ endpoint: NetworkEndpoint, for computer: NetworkComputer) {
        guard endpoints[computer.name.lowercased()] != endpoint else { return }
        endpoints[computer.name.lowercased()] = endpoint
        rebuild()
    }

    /// The mount table as the list last read it (FR-053: a computer's mounted shares).
    public var mountedShares: [MountedShare] { mounted }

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
        endpoints[computer.name.lowercased()] = endpoint
        level = .shares(computer, endpoint)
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
        select(.computer(computer.name.lowercased()))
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
            rows = computers.map { computer in
                let endpoint = endpoints[computer.name.lowercased()]
                let count = endpoint.map { endpoint in mounted.filter { $0.isOn(endpoint) }.count } ?? 0
                return .computer(computer, mounted: count)
            } + [.connectToServer]
        case .shares(let computer, let endpoint):
            rows = [.up(computer)] + shareNames.map { name in
                .share(NetworkShare(name: name, mountPoint: mounted.first { $0.matches(endpoint, share: name) }?.point))
            }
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
            return nil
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

    // MARK: Lines

    /// The line above the list.
    public var infoLine: String {
        switch level {
        case .computers: isSearching ? NetworkText.searching : ""
        case .shares(let computer, let endpoint): NetworkText.sharesOf(computer.name, address: endpoint.serverURL.absoluteString)
        }
    }

    /// The status bar's totals.
    public var statusLine: String {
        switch level {
        case .computers: NetworkText.computerCount(computers.count)
        case .shares:
            NetworkText.shareCount(shareNames.count, mounted: rows.filter { if case .share(let s) = $0 { s.isMounted } else { false } }.count)
        }
    }

    /// Shown in place of the rows when no computer has been seen.
    public var isEmpty: Bool { level == .computers && computers.isEmpty }
}
