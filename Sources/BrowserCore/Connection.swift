import Foundation

// 030: saved SFTP connections and their rules (data-model.md). Pure values; the file is
// ConnectionsCodec / ConnectionsBook, the secrets SecretStore.

/// A saved connection's identity, stable across edits; the host part of `RemoteURL`.
public struct ConnectionID: Hashable, Sendable, CustomStringConvertible, Comparable {
    public let raw: UUID
    public init(_ raw: UUID = UUID()) { self.raw = raw }
    public init?(string: String) {
        guard let id = UUID(uuidString: string) else { return nil }
        raw = id
    }
    public var description: String { raw.uuidString }
    public static func < (a: ConnectionID, b: ConnectionID) -> Bool { a.description < b.description }
}

/// A connection group's identity.
public struct GroupID: Hashable, Sendable, CustomStringConvertible {
    public let raw: UUID
    public init(_ raw: UUID = UUID()) { self.raw = raw }
    public init?(string: String) {
        guard let id = UUID(uuidString: string) else { return nil }
        raw = id
    }
    public var description: String { raw.uuidString }
}

/// Where a password lives.
public enum PasswordStorage: String, Sendable, Equatable {
    case keychain
    case ask
}

/// How the connection signs in (data-model.md `ConnectionAuth`).
public enum ConnectionAuth: Sendable, Equatable {
    case password(storage: PasswordStorage)
    case keyFile(path: String, savePassphrase: Bool)
    case agent

    public var isPassword: Bool { if case .password = self { true } else { false } }
    public var keyPath: String? { if case .keyFile(let path, _) = self { path } else { nil } }
}

/// The Advanced options (data-model.md `ConnectionOptions`).
public struct ConnectionOptions: Sendable, Equatable {
    public static let timeoutRange = 5...120
    public var keepAlive: Bool
    public var compression: Bool
    public var timeoutSeconds: Int
    public var useSSHConfig: Bool

    public init(keepAlive: Bool = true, compression: Bool = false, timeoutSeconds: Int = 15, useSSHConfig: Bool = true) {
        self.keepAlive = keepAlive
        self.compression = compression
        self.timeoutSeconds = timeoutSeconds
        self.useSSHConfig = useSSHConfig
    }
}

/// One saved connection (spec "Persisted state" 1). Never holds a secret.
public struct Connection: Sendable, Equatable, Identifiable {
    public let id: ConnectionID
    public var name: String
    public var host: String
    public var port: Int?
    public var user: String?
    public var auth: ConnectionAuth
    public var startFolder: String?
    public var options: ConnectionOptions
    public var group: GroupID?
    public var lastUsed: Date?

    public init(id: ConnectionID = ConnectionID(), name: String, host: String, port: Int? = nil, user: String? = nil,
                auth: ConnectionAuth = .password(storage: .keychain), startFolder: String? = nil,
                options: ConnectionOptions = ConnectionOptions(), group: GroupID? = nil, lastUsed: Date? = nil) {
        self.id = id
        self.name = name
        self.host = host
        self.port = port
        self.user = user?.isEmpty == true ? nil : user
        self.auth = auth
        self.startFolder = startFolder?.isEmpty == true ? nil : startFolder
        self.options = options
        self.group = group
        self.lastUsed = lastUsed
    }

    /// `user@host[:port]`: the port only when not 22, IPv6 in brackets. `resolvedUser` (from `ssh -G`)
    /// stands in for an empty User when known.
    public func address(resolvedUser: String? = nil) -> String {
        let who = user ?? resolvedUser
        var text = (who.map { "\($0)@" } ?? "") + SFTPAddress.hostText(host)
        if let port, port != 22 { text += ":\(port)" }
        return text
    }

    /// The address as `SFTPAddress` with a path (Copy Address / Copy Path).
    public func sftpAddress(path: String? = nil) -> SFTPAddress {
        SFTPAddress(user: user, host: host, port: port == 22 ? nil : port, path: path)
    }

    /// The keychain items this connection may have (for the delete question and moves).
    public func keychainKeys(resolvedUser: String? = nil, resolvedPort: Int? = nil) -> [SecretKey] {
        switch auth {
        case .password:
            return [.password(host: host, user: user ?? resolvedUser ?? "", port: port ?? resolvedPort ?? 22)]
        case .keyFile(let path, _):
            return [.passphrase(keyPath: path)]
        case .agent:
            return []
        }
    }
}

/// A group of connections, one level deep.
public struct ConnectionGroup: Sendable, Equatable, Identifiable {
    public let id: GroupID
    public var name: String

    public init(id: GroupID = GroupID(), name: String) {
        self.id = id
        self.name = name
    }
}

/// What is wrong with a sheet's field (FR-008, FR-011).
public enum ConnectionIssue: Sendable, Equatable, Hashable, CaseIterable {
    case emptyName, duplicateName, emptyHost, invalidHost, invalidPort, invalidUser, emptyKeyPath
    case invalidStartFolder, invalidTimeout
}

/// The sheet's fields as typed (data-model.md `ConnectionDraft`). The secrets stay in memory and are never
/// encoded; they go to the `SecretStore` only after `validate` is empty.
public struct ConnectionDraft: Sendable, Equatable {
    /// The connection being edited; nil for a new one.
    public var id: ConnectionID?
    public var name: String
    public var host: String
    /// As typed; empty means the default.
    public var port: String
    public var user: String
    public var method: Method
    public var passwordStorage: PasswordStorage
    public var keyPath: String
    public var savePassphrase: Bool
    public var startFolder: String
    public var options: ConnectionOptions
    public var group: GroupID?
    public var password: String?
    public var passphrase: String?

    public enum Method: Sendable, Equatable { case password, keyFile, agent }

    public init(id: ConnectionID? = nil, name: String = "", host: String = "", port: String = "", user: String = "",
                method: Method = .password, passwordStorage: PasswordStorage = .keychain, keyPath: String = "",
                savePassphrase: Bool = false, startFolder: String = "", options: ConnectionOptions = ConnectionOptions(),
                group: GroupID? = nil, password: String? = nil, passphrase: String? = nil) {
        self.id = id
        self.name = name
        self.host = host
        self.port = port
        self.user = user
        self.method = method
        self.passwordStorage = passwordStorage
        self.keyPath = keyPath
        self.savePassphrase = savePassphrase
        self.startFolder = startFolder
        self.options = options
        self.group = group
        self.password = password
        self.passphrase = passphrase
    }

    /// The draft of an existing connection (Edit).
    public init(_ connection: Connection) {
        self.init(id: connection.id, name: connection.name, host: connection.host,
                  port: connection.port.map(String.init) ?? "", user: connection.user ?? "",
                  startFolder: connection.startFolder ?? "", options: connection.options, group: connection.group)
        switch connection.auth {
        case .password(let storage):
            method = .password
            passwordStorage = storage
        case .keyFile(let path, let save):
            method = .keyFile
            keyPath = path
            savePassphrase = save
        case .agent:
            method = .agent
        }
    }

    /// The connection these fields describe (call after `validate` is empty). `home` expands `~` in the key
    /// path.
    public func connection(home: String = NSHomeDirectory(), keeping old: Connection? = nil) -> Connection {
        let auth: ConnectionAuth = switch method {
        case .password: .password(storage: passwordStorage)
        case .keyFile: .keyFile(path: Self.expand(keyPath.trimmingCharacters(in: .whitespaces), home: home),
                                savePassphrase: savePassphrase)
        case .agent: .agent
        }
        let trimmedPort = port.trimmingCharacters(in: .whitespaces)
        let user = user.trimmingCharacters(in: .whitespaces)
        let start = startFolder.trimmingCharacters(in: .whitespaces)
        return Connection(id: id ?? ConnectionID(), name: ConnectionList.cleanName(name),
                          host: host.trimmingCharacters(in: .whitespaces), port: Int(trimmedPort),
                          user: user.isEmpty ? nil : user, auth: auth, startFolder: start.isEmpty ? nil : start,
                          options: options, group: group, lastUsed: old?.lastUsed)
    }

    public static func expand(_ path: String, home: String) -> String {
        if path == "~" { return home }
        if path.hasPrefix("~/") { return home + "/" + path.dropFirst(2) }
        return path
    }
}

/// The saved groups and connections with every rule (data-model.md `ConnectionList`). Pure value.
public struct ConnectionList: Sendable, Equatable {
    public static let maxNameLength = 100
    public static let recentLimit = 5

    public private(set) var groups: [ConnectionGroup]
    public private(set) var connections: [Connection]

    public init(groups: [ConnectionGroup] = [], connections: [Connection] = []) {
        self.groups = groups
        self.connections = connections
    }

    public var isEmpty: Bool { connections.isEmpty && groups.isEmpty }

    public func connection(_ id: ConnectionID) -> Connection? { connections.first { $0.id == id } }
    public func group(_ id: GroupID) -> ConnectionGroup? { groups.first { $0.id == id } }

    /// Trimmed, single spaces kept as typed.
    public static func cleanName(_ name: String) -> String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// The comparison key of names: case and Unicode form ignored.
    static func nameKey(_ name: String) -> String {
        cleanName(name).precomposedStringWithCanonicalMapping.lowercased()
    }

    /// A saved connection by name, ignoring case (the path field, FR-046).
    public func connection(named name: String) -> Connection? {
        let key = Self.nameKey(name)
        return connections.first { Self.nameKey($0.name) == key }
    }

    /// The saved connection for a typed address: host ignoring case, port equal (none = 22), and user equal
    /// when the address has one (FR-046).
    public func matching(address: SFTPAddress) -> Connection? {
        connections.first { connection in
            connection.host.lowercased() == address.host.lowercased()
                && (connection.port ?? 22) == (address.port ?? 22)
                && (address.user == nil || connection.user == address.user)
        }
    }

    /// Up to `limit` connections by last used, newest first; used ones only (FR-026).
    public func recent(limit: Int = recentLimit) -> [Connection] {
        Array(connections.filter { $0.lastUsed != nil }
            .sorted { a, b in
                if a.lastUsed! != b.lastUsed! { return a.lastUsed! > b.lastUsed! }
                return a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
            .prefix(limit))
    }

    /// How many connections use the key file `path` (the passphrase removal offer, US3-6).
    public func keyPathUsers(_ path: String) -> Int {
        connections.filter { $0.auth.keyPath == path }.count
    }

    /// The connections in `group` (nil: not in any group).
    public func connections(in group: GroupID?) -> [Connection] {
        connections.filter { $0.group == group }
    }

    // MARK: Validation

    public func validate(_ draft: ConnectionDraft) -> [ConnectionIssue] {
        var issues: [ConnectionIssue] = []
        let name = Self.cleanName(draft.name)
        if name.isEmpty || name.contains(where: \.isNewline) || name.count > Self.maxNameLength {
            issues.append(.emptyName)
        } else if connections.contains(where: { $0.id != draft.id && Self.nameKey($0.name) == Self.nameKey(name) }) {
            issues.append(.duplicateName)
        }
        let host = draft.host.trimmingCharacters(in: .whitespaces)
        if host.isEmpty {
            issues.append(.emptyHost)
        } else if host.contains(where: { $0.isWhitespace || $0 == "/" }) || host.hasPrefix("-") {
            issues.append(.invalidHost)
        }
        let port = draft.port.trimmingCharacters(in: .whitespaces)
        if !port.isEmpty, !(port.allSatisfy(\.isASCII) && Int(port).map { (1...65535).contains($0) } == true) {
            issues.append(.invalidPort)
        }
        let user = draft.user.trimmingCharacters(in: .whitespaces)
        if user.contains(where: { $0.isWhitespace || $0 == "@" }) || user.hasPrefix("-") {
            issues.append(.invalidUser)
        }
        if draft.method == .keyFile, draft.keyPath.trimmingCharacters(in: .whitespaces).isEmpty {
            issues.append(.emptyKeyPath)
        }
        let start = draft.startFolder.trimmingCharacters(in: .whitespaces)
        if !start.isEmpty, !(start.hasPrefix("/") || start == "~" || start.hasPrefix("~/")) || start.contains(where: \.isNewline) {
            issues.append(.invalidStartFolder)
        }
        if !ConnectionOptions.timeoutRange.contains(draft.options.timeoutSeconds) {
            issues.append(.invalidTimeout)
        }
        return issues
    }

    // MARK: Changes

    /// Adds a new connection or replaces the one with the same id. Returns the stored connection.
    @discardableResult
    public mutating func save(_ connection: Connection) -> Connection {
        var connection = connection
        if let group = connection.group, self.group(group) == nil { connection.group = nil }
        if let index = connections.firstIndex(where: { $0.id == connection.id }) {
            connections[index] = connection
        } else {
            connections.append(connection)
        }
        return connection
    }

    /// A copy with every field but the name (numbered `prod (1)`) and last used; a new id (FR-024).
    @discardableResult
    public mutating func duplicate(_ id: ConnectionID) -> Connection? {
        guard let original = connection(id) else { return nil }
        var copy = original
        copy = Connection(name: uniqueName(for: original.name), host: copy.host, port: copy.port, user: copy.user,
                          auth: copy.auth, startFolder: copy.startFolder, options: copy.options, group: copy.group)
        connections.append(copy)
        return copy
    }

    /// The first free ` (N)` name for `name` among the connections.
    public func uniqueName(for name: String) -> String {
        let taken = Set(connections.map { Self.nameKey($0.name) })
        let (base, start) = UniqueName.splitSequence(Self.cleanName(name))
        var counter = start
        while true {
            let candidate = UniqueName.numberedName(base: base, ext: nil, counter: counter)
            if !taken.contains(Self.nameKey(candidate)) { return candidate }
            counter += 1
        }
    }

    /// Renames and moves to a group (F6). False when the name is taken or empty.
    @discardableResult
    public mutating func rename(_ id: ConnectionID, to name: String, group: GroupID?) -> Bool {
        let clean = Self.cleanName(name)
        guard !clean.isEmpty, clean.count <= Self.maxNameLength,
              let index = connections.firstIndex(where: { $0.id == id }),
              !connections.contains(where: { $0.id != id && Self.nameKey($0.name) == Self.nameKey(clean) })
        else { return false }
        connections[index].name = clean
        connections[index].group = group.flatMap { self.group($0) == nil ? nil : $0 }
        return true
    }

    /// A new group named `name` (numbered when taken).
    @discardableResult
    public mutating func addGroup(named name: String) -> ConnectionGroup {
        let taken = Set(groups.map { Self.nameKey($0.name) })
        let (base, start) = UniqueName.splitSequence(Self.cleanName(name))
        var candidate = Self.cleanName(name)
        var counter = start
        while taken.contains(Self.nameKey(candidate)) {
            candidate = UniqueName.numberedName(base: base, ext: nil, counter: counter)
            counter += 1
        }
        let group = ConnectionGroup(name: candidate)
        groups.append(group)
        return group
    }

    @discardableResult
    public mutating func renameGroup(_ id: GroupID, to name: String) -> Bool {
        let clean = Self.cleanName(name)
        guard !clean.isEmpty, let index = groups.firstIndex(where: { $0.id == id }),
              !groups.contains(where: { $0.id != id && Self.nameKey($0.name) == Self.nameKey(clean) }) else { return false }
        groups[index].name = clean
        return true
    }

    /// Removes a connection (and so its last-used date).
    @discardableResult
    public mutating func delete(_ id: ConnectionID) -> Connection? {
        guard let index = connections.firstIndex(where: { $0.id == id }) else { return nil }
        return connections.remove(at: index)
    }

    /// Removes a group and its connections; returns the removed connections (for the keychain question).
    @discardableResult
    public mutating func deleteGroup(_ id: GroupID) -> [Connection] {
        let removed = connections.filter { $0.group == id }
        connections.removeAll { $0.group == id }
        groups.removeAll { $0.id == id }
        return removed
    }

    /// A successful connect: the one last-used date is overwritten (amendment item 2).
    public mutating func touch(_ id: ConnectionID, at date: Date) {
        guard let index = connections.firstIndex(where: { $0.id == id }) else { return }
        connections[index].lastUsed = date
    }

    /// Clear Last Used Dates.
    public mutating func clearLastUsed() {
        for index in connections.indices { connections[index].lastUsed = nil }
    }
}
