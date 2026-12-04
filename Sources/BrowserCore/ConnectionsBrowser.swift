import Foundation

// 030 US3 (T065): the Connections tab as data: its rows (groups, `..`, connections), the sort, the cursor kept by
// identity, the info line, and what each key of FR-023 does on the cursor row. Pure; the app's
// ConnectionsListView draws it and runs the actions.

/// A row's identity: what the cursor stays on when the list changes.
public enum ConnectionRowID: Hashable, Sendable {
    case up
    case group(GroupID)
    case connection(ConnectionID)
}

/// One row of the Connections tab.
public enum ConnectionRow: Sendable, Equatable {
    /// `..` inside a group: back to the top.
    case up(ConnectionGroup)
    /// A group (folder icon) with the number of its connections.
    case group(ConnectionGroup, count: Int)
    case connection(Connection)

    public var id: ConnectionRowID {
        switch self {
        case .up: .up
        case .group(let group, _): .group(group.id)
        case .connection(let connection): .connection(connection.id)
        }
    }

    /// The name quick search matches (027); nil for `..`.
    public var searchName: String? {
        switch self {
        case .up: nil
        case .group(let group, _): group.name
        case .connection(let connection): connection.name
        }
    }

    /// The Name column.
    public var name: String {
        switch self {
        case .up: ".."
        case .group(let group, _): group.name
        case .connection(let connection): connection.name
        }
    }

    public var connection: Connection? {
        if case .connection(let connection) = self { connection } else { nil }
    }
}

/// The Connections tab's order (FR-021): groups always first by name; connections by name, or by last used
/// (newest first, never-used last) when that column is chosen.
public enum ConnectionsSort: Sendable, Equatable {
    case name
    case lastUsed
}

/// The keys of FR-023 that act on rows (arrows, Page, Home/End, Tab and quick search are the list's own).
public enum ConnectionsKey: Sendable, Equatable, Hashable, CaseIterable {
    /// Return.
    case open
    /// ⌘Return.
    case openInNewTab
    /// F4.
    case edit
    /// ⇧F4.
    case new
    /// F5.
    case duplicate
    /// F6 / ⇧F6.
    case rename
    /// F7.
    case newGroup
    /// F8 / ⇧F8.
    case delete
    /// ⌘R.
    case reload
    /// ⌘W.
    case close

    static let returnKey: UInt16 = 36, enter: UInt16 = 76
    static let f4: UInt16 = 118, f5: UInt16 = 96, f6: UInt16 = 97, f7: UInt16 = 98, f8: UInt16 = 100
    static let keyR: UInt16 = 15, keyW: UInt16 = 13

    /// The key a key press means in the Connections tab, or nil (the list handles it, or nobody).
    public static func from(_ key: KeyPress) -> ConnectionsKey? {
        let mods = key.modifiers
        switch key.keyCode {
        case returnKey, enter:
            if mods.isEmpty { return .open }
            if mods == [.command] { return .openInNewTab }
            return nil
        case f4:
            if mods.isEmpty { return .edit }
            if mods == [.shift] { return .new }
            return nil
        case f5: return mods.isEmpty ? .duplicate : nil
        case f6: return mods.isEmpty || mods == [.shift] ? .rename : nil
        case f7: return mods.isEmpty ? .newGroup : nil
        case f8: return mods.isEmpty || mods == [.shift] ? .delete : nil
        case keyR: return mods == [.command] ? .reload : nil
        case keyW: return mods == [.command] ? .close : nil
        default: return nil
        }
    }
}

/// What a key or a menu command asks the app to do.
public enum ConnectionsAction: Sendable, Equatable {
    case connect(ConnectionID, newTab: Bool)
    case enterGroup(GroupID)
    case leaveGroup
    case edit(ConnectionID)
    /// A new connection in this group (nil: none).
    case new(group: GroupID?)
    case duplicate(ConnectionID)
    /// Rename or move to a group (one sheet).
    case rename(ConnectionID)
    case renameGroup(GroupID)
    case newGroup
    case delete(ConnectionID)
    case deleteGroup(GroupID)
    case reload
    case close
}

/// The rows, the group shown, the sort and the cursor of one Connections tab.
public struct ConnectionsBrowser: Sendable, Equatable {
    /// The group being shown (nil: the top level).
    public private(set) var group: GroupID?
    public private(set) var sort: ConnectionsSort
    public private(set) var rows: [ConnectionRow] = []
    public private(set) var cursor: Int = 0

    public init(sort: ConnectionsSort = .name) {
        self.sort = sort
    }

    public var cursorRow: ConnectionRow? { rows.indices.contains(cursor) ? rows[cursor] : nil }

    /// The rows of `list` for the group shown; the cursor stays on the same group or connection (or the same
    /// place when that is gone). A group that no longer exists shows the top level.
    public mutating func show(_ list: ConnectionList) {
        let keep = cursorRow?.id
        let oldIndex = cursor
        if let group, list.group(group) == nil { self.group = nil }
        rows = Self.rows(list, group: group, sort: sort)
        if let keep, let index = rows.firstIndex(where: { $0.id == keep }) {
            cursor = index
        } else {
            cursor = rows.isEmpty ? 0 : min(max(oldIndex, 0), rows.count - 1)
        }
    }

    /// Sorts again and keeps the cursor's row.
    public mutating func setSort(_ sort: ConnectionsSort, list: ConnectionList) {
        self.sort = sort
        show(list)
    }

    /// Moves the cursor (clamped).
    public mutating func moveCursor(to index: Int) {
        guard !rows.isEmpty else { cursor = 0; return }
        cursor = min(max(index, 0), rows.count - 1)
    }

    /// Puts the cursor on `id` when it is shown.
    @discardableResult
    public mutating func select(_ id: ConnectionRowID) -> Bool {
        guard let index = rows.firstIndex(where: { $0.id == id }) else { return false }
        cursor = index
        return true
    }

    /// Shows a group's connections; the cursor on `..`.
    public mutating func enter(_ group: GroupID, list: ConnectionList) {
        guard list.group(group) != nil else { return }
        self.group = group
        rows = Self.rows(list, group: group, sort: sort)
        cursor = 0
    }

    /// Back to the top level; the cursor on the group left.
    public mutating func leave(list: ConnectionList) {
        guard let left = group else { return }
        group = nil
        rows = Self.rows(list, group: nil, sort: sort)
        cursor = rows.firstIndex { $0.id == .group(left) } ?? 0
    }

    /// Groups first by name (top level only), `..` first inside a group, then the connections in order.
    public static func rows(_ list: ConnectionList, group: GroupID?, sort: ConnectionsSort) -> [ConnectionRow] {
        var rows: [ConnectionRow] = []
        if let group, let shown = list.group(group) {
            rows.append(.up(shown))
        } else {
            rows += list.groups.sorted(by: { byName($0.name, $1.name) })
                .map { .group($0, count: list.connections(in: $0.id).count) }
        }
        let shownGroup = group.flatMap { list.group($0) == nil ? nil : $0 }
        let connections = list.connections(in: shownGroup)
        rows += connections.sorted { a, b in
            switch sort {
            case .name:
                return byName(a.name, b.name)
            case .lastUsed:
                switch (a.lastUsed, b.lastUsed) {
                case (let x?, let y?) where x != y: return x > y
                case (.some, nil): return true
                case (nil, .some): return false
                default: return byName(a.name, b.name)
                }
            }
        }.map(ConnectionRow.connection)
        return rows
    }

    static func byName(_ a: String, _ b: String) -> Bool {
        a.localizedStandardCompare(b) == .orderedAscending
    }

    // MARK: Keys

    /// What `key` does on the cursor row (FR-023); nil when it does nothing there.
    public func action(for key: ConnectionsKey) -> ConnectionsAction? {
        let row = cursorRow
        switch key {
        case .open, .openInNewTab:
            switch row {
            case .connection(let connection)?: return .connect(connection.id, newTab: key == .openInNewTab)
            case .group(let group, _)?: return .enterGroup(group.id)
            case .up?: return .leaveGroup
            case nil: return nil
            }
        case .edit:
            switch row {
            case .connection(let connection)?: return .edit(connection.id)
            // A group has only its name.
            case .group(let group, _)?: return .renameGroup(group.id)
            default: return nil
            }
        case .new:
            return .new(group: group)
        case .duplicate:
            return row?.connection.map { .duplicate($0.id) }
        case .rename:
            switch row {
            case .connection(let connection)?: return .rename(connection.id)
            case .group(let group, _)?: return .renameGroup(group.id)
            default: return nil
            }
        case .newGroup:
            return .newGroup
        case .delete:
            switch row {
            case .connection(let connection)?: return .delete(connection.id)
            case .group(let group, _)?: return .deleteGroup(group.id)
            default: return nil
            }
        case .reload:
            return .reload
        case .close:
            return .close
        }
    }

    /// The keys that do something on the cursor row (the function key bar's enabled cells).
    public var availableKeys: Set<ConnectionsKey> {
        Set(ConnectionsKey.allCases.filter { action(for: $0) != nil })
    }

    // MARK: Info line

    /// The line above the list (FR-021): the cursor connection's summary, a group's count, or the group a `..`
    /// leads out of.
    public func infoLine(timeZone: TimeZone = .current, home: String = NSHomeDirectory()) -> String {
        switch cursorRow {
        case .connection(let connection)?: RemoteText.infoLine(connection, timeZone: timeZone, home: home)
        case .group(_, let count)?: CopyText.count(count, .connection)
        case .up(let group)?: group.name
        case nil: ""
        }
    }
}

extension ConnectionList {
    /// The keychain items deleting `ids` may remove (US3-6, US3-7): their password and passphrase keys that no
    /// remaining connection uses (a key file shared with another connection keeps its passphrase). In order,
    /// without duplicates. The app shows the box only for the items that exist.
    public func removableSecrets(deleting ids: Set<ConnectionID>) -> [SecretKey] {
        let kept = Set(connections.filter { !ids.contains($0.id) }.flatMap { $0.keychainKeys() })
        var out: [SecretKey] = []
        for connection in connections where ids.contains(connection.id) {
            for key in connection.keychainKeys() where !kept.contains(key) && !out.contains(key) {
                out.append(key)
            }
        }
        return out
    }

    /// The group's name for a new group: "New group", numbered when taken.
    public func uniqueGroupName(for name: String) -> String {
        let taken = Set(groups.map { Self.nameKey($0.name) })
        let clean = Self.cleanName(name)
        guard taken.contains(Self.nameKey(clean)) else { return clean }
        let (base, start) = UniqueName.splitSequence(clean)
        var counter = start
        while true {
            let candidate = UniqueName.numberedName(base: base, ext: nil, counter: counter)
            if !taken.contains(Self.nameKey(candidate)) { return candidate }
            counter += 1
        }
    }

    /// Whether `name` is free for group `id` (rename) or a new group (nil).
    public func isGroupNameFree(_ name: String, for id: GroupID?) -> Bool {
        let key = Self.nameKey(name)
        return !groups.contains { $0.id != id && Self.nameKey($0.name) == key }
    }

    /// Whether `name` is free for connection `id` (rename).
    public func isConnectionNameFree(_ name: String, for id: ConnectionID?) -> Bool {
        let key = Self.nameKey(name)
        return !connections.contains { $0.id != id && Self.nameKey($0.name) == key }
    }
}

/// One keychain change of a Save (FR-012, FR-018).
public enum SecretStep: Sendable, Equatable {
    /// Copy the item at `from` to `to` (when it exists).
    case copy(from: SecretKey, to: SecretKey)
    case delete(SecretKey)
}

/// What Save does to an edited connection's saved password before writing a newly typed one (FR-012,
/// FR-018): a changed host, user or port moves the item to the new key (copied, then the old one removed
/// unless another connection still uses it); switching to "Ask every time" removes it (same exception). A
/// typed password is written by the caller afterwards, so nothing is copied then.
public enum SecretMove {
    public static func plan(old: Connection?, new: Connection, typedPassword: Bool,
                            others: [Connection]) -> [SecretStep] {
        guard let old, case .password(.keychain) = old.auth else { return [] }
        let oldKey = ConnectionList.passwordKey(old)
        let shared = others.contains { other in
            other.id != old.id && other.auth == .password(storage: .keychain) && ConnectionList.passwordKey(other) == oldKey
        }
        switch new.auth {
        case .password(.keychain):
            let newKey = ConnectionList.passwordKey(new)
            guard newKey != oldKey else { return [] }
            var steps: [SecretStep] = typedPassword ? [] : [.copy(from: oldKey, to: newKey)]
            if !shared { steps.append(.delete(oldKey)) }
            return steps
        case .password(.ask):
            return shared ? [] : [.delete(oldKey)]
        case .keyFile, .agent:
            return []
        }
    }
}

extension ConnectionList {
    /// The keychain key of a connection's password: its host, its User field and its port as saved (research
    /// "Stage 1 deviations" 7).
    public static func passwordKey(_ connection: Connection) -> SecretKey {
        .password(host: connection.host, user: connection.user ?? "", port: connection.port ?? 22)
    }
}

extension SecretStore {
    /// Applies Save's steps. A copy whose source can't be read leaves the new key empty (the next connect
    /// asks); the old item is still removed only when asked.
    public func apply(_ steps: [SecretStep]) {
        for step in steps {
            switch step {
            case .copy(let from, let to):
                if case .found(var data) = read(from) {
                    try? write(data, for: to)
                    AskPassWipe.wipe(&data)
                }
            case .delete(let key):
                delete(key)
            }
        }
    }
}
