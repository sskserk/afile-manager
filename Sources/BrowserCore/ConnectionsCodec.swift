import Foundation

/// The JSON form of the saved connections (spec "Persisted state" 1, data-model.md `ConnectionsCodec`):
/// `{version: 1, groups: [...], connections: [...]}`. Only the listed keys are written, never a secret.
public enum ConnectionsCodec {
    public static let version = 1
    /// A larger file is refused (1 MiB).
    public static let maxBytes = 1024 * 1024

    nonisolated(unsafe) private static let dateFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    // MARK: Encode

    public static func encode(_ list: ConnectionList) -> Data {
        let object: [String: Any] = [
            "version": version,
            "groups": list.groups.map { ["id": $0.id.description, "name": $0.name] },
            "connections": list.connections.map(connection),
        ]
        return (try? JSONSerialization.data(withJSONObject: object,
                                            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])) ?? Data()
    }

    private static func connection(_ c: Connection) -> [String: Any] {
        var object: [String: Any] = [
            "id": c.id.description,
            "name": c.name,
            "host": c.host,
            "keepAlive": c.options.keepAlive,
            "compression": c.options.compression,
            "timeoutSeconds": c.options.timeoutSeconds,
            "useSSHConfig": c.options.useSSHConfig,
        ]
        if let port = c.port { object["port"] = port }
        if let user = c.user { object["user"] = user }
        switch c.auth {
        case .password(let storage):
            object["auth"] = "password"
            object["passwordStorage"] = storage.rawValue
            object["savePassphrase"] = false
        case .keyFile(let path, let save):
            object["auth"] = "keyFile"
            object["keyPath"] = path
            object["passwordStorage"] = PasswordStorage.keychain.rawValue
            object["savePassphrase"] = save
        case .agent:
            object["auth"] = "agent"
            object["passwordStorage"] = PasswordStorage.keychain.rawValue
            object["savePassphrase"] = false
        }
        if let start = c.startFolder { object["startFolder"] = start }
        if let group = c.group { object["group"] = group.description }
        if let date = c.lastUsed { object["lastUsed"] = dateFormatter.string(from: date) }
        return object
    }

    // MARK: Decode

    /// The saved list, or nil for an unknown version, corrupt or over-size input. Invalid entries are
    /// dropped one by one, as are duplicate ids; duplicate names get a numbered suffix; unknown keys are
    /// ignored; a group that doesn't exist is treated as none.
    public static func decode(_ data: Data) -> ConnectionList? {
        guard data.count <= maxBytes,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let version = object["version"] as? Int, version == Self.version else { return nil }
        var groups: [ConnectionGroup] = []
        var groupIDs = Set<GroupID>()
        for raw in object["groups"] as? [Any] ?? [] {
            guard let item = raw as? [String: Any], let idText = item["id"] as? String, let id = GroupID(string: idText),
                  let name = item["name"] as? String, !ConnectionList.cleanName(name).isEmpty,
                  groupIDs.insert(id).inserted else { continue }
            let taken = Set(groups.map { ConnectionList.nameKey($0.name) })
            var candidate = ConnectionList.cleanName(name)
            var counter = 1
            while taken.contains(ConnectionList.nameKey(candidate)) {
                candidate = UniqueName.numberedName(base: ConnectionList.cleanName(name), ext: nil, counter: counter)
                counter += 1
            }
            groups.append(ConnectionGroup(id: id, name: candidate))
        }
        var list = ConnectionList(groups: groups)
        var ids = Set<ConnectionID>()
        for raw in object["connections"] as? [Any] ?? [] {
            guard let item = raw as? [String: Any], var connection = connection(item),
                  ids.insert(connection.id).inserted else { continue }
            if let group = connection.group, !groupIDs.contains(group) { connection.group = nil }
            if list.connection(named: connection.name) != nil { connection.name = list.uniqueName(for: connection.name) }
            list.save(connection)
        }
        return list
    }

    private static func connection(_ item: [String: Any]) -> Connection? {
        guard let idText = item["id"] as? String, let id = ConnectionID(string: idText),
              let name = item["name"] as? String, !ConnectionList.cleanName(name).isEmpty,
              ConnectionList.cleanName(name).count <= ConnectionList.maxNameLength,
              let host = item["host"] as? String, !host.isEmpty, !host.contains(where: { $0.isWhitespace || $0 == "/" })
        else { return nil }
        var port: Int?
        if let value = item["port"] {
            guard let number = value as? Int, (1...65535).contains(number) else { return nil }
            port = number
        }
        let user = (item["user"] as? String).flatMap { $0.isEmpty || $0.contains(where: { $0.isWhitespace || $0 == "@" }) ? nil : $0 }
        let auth: ConnectionAuth
        switch item["auth"] as? String {
        case "password":
            auth = .password(storage: PasswordStorage(rawValue: item["passwordStorage"] as? String ?? "") ?? .keychain)
        case "keyFile":
            guard let path = item["keyPath"] as? String, !path.isEmpty else { return nil }
            auth = .keyFile(path: path, savePassphrase: item["savePassphrase"] as? Bool ?? false)
        case "agent":
            auth = .agent
        default:
            return nil
        }
        var options = ConnectionOptions()
        if let value = item["keepAlive"] as? Bool { options.keepAlive = value }
        if let value = item["compression"] as? Bool { options.compression = value }
        if let value = item["timeoutSeconds"] as? Int, ConnectionOptions.timeoutRange.contains(value) {
            options.timeoutSeconds = value
        }
        if let value = item["useSSHConfig"] as? Bool { options.useSSHConfig = value }
        let start = (item["startFolder"] as? String).flatMap { text -> String? in
            text.hasPrefix("/") || text == "~" || text.hasPrefix("~/") ? text : nil
        }
        let group = (item["group"] as? String).flatMap(GroupID.init(string:))
        let lastUsed = (item["lastUsed"] as? String).flatMap { dateFormatter.date(from: $0) }
        return Connection(id: id, name: ConnectionList.cleanName(name), host: host, port: port, user: user, auth: auth,
                          startFolder: start, options: options, group: group, lastUsed: lastUsed)
    }
}

/// The saved connections the window, the menus and the sheets share (data-model.md `ConnectionsBook`).
///
/// - Loaded once at launch; no file means an empty list (nothing is written until the user saves).
/// - A file that can't be read as connections is kept aside as `connections.json.bad` (replacing an
///   older one) and the list starts empty, so it is never overwritten (FR-009).
/// - Every change is written at once, atomically (0700 folder, 0600 file), then observers are told.
@MainActor
public final class ConnectionsBook {
    public static let fileName = "connections.json"
    public static let badSuffix = ".bad"

    public private(set) var list: ConnectionList
    public private(set) var lastSaveFailed = false
    public private(set) var writeCount = 0

    private let store: FileSessionStore
    /// The app's state folder (048: the saved network places lie beside the connections).
    public var folder: URL { store.folder }
    private var observers: [Int: () -> Void] = [:]
    private var nextToken = 0

    public init(list: ConnectionList, store: FileSessionStore) {
        self.list = list
        self.store = store
    }

    /// The saved list from `folder/connections.json`.
    public static func load(folder: URL) -> ConnectionsBook {
        let store = FileSessionStore(folder: folder, fileName: fileName)
        let file = store.file
        let files = FileManager.default
        guard files.fileExists(atPath: file.path(percentEncoded: false)) else {
            return ConnectionsBook(list: ConnectionList(), store: store)
        }
        let size = (try? files.attributesOfItem(atPath: file.path(percentEncoded: false))[.size] as? Int) ?? 0
        if size <= ConnectionsCodec.maxBytes, let data = try? Data(contentsOf: file),
           let list = ConnectionsCodec.decode(data) {
            return ConnectionsBook(list: list, store: store)
        }
        let bad = folder.appending(path: fileName + badSuffix, directoryHint: .notDirectory)
        try? files.removeItem(at: bad)
        try? files.moveItem(at: file, to: bad)
        return ConnectionsBook(list: ConnectionList(), store: store)
    }

    @discardableResult
    public func addObserver(_ observer: @escaping () -> Void) -> Int {
        nextToken += 1
        observers[nextToken] = observer
        return nextToken
    }

    public func removeObserver(_ token: Int) { observers[token] = nil }

    /// Applies a change and, when it changed something, writes the file and tells the observers.
    public func change(_ body: (inout ConnectionList) -> Void) {
        var next = list
        body(&next)
        guard next != list else { return }
        list = next
        save()
        for observer in observers.values { observer() }
    }

    private func save() {
        do {
            try store.write(ConnectionsCodec.encode(list))
            writeCount += 1
            lastSaveFailed = false
        } catch {
            lastSaveFailed = true
        }
    }
}
