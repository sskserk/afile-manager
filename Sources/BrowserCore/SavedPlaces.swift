import Foundation

// 048: what the user sets about network computers and shares (constitution 5.0.0, Principle III): one small record per
// computer the user edits, adds, pins or hides, with its shares' records. Never a password; what discovery finds is
// never saved. Pure, except `SavedPlacesBook`, which reads and writes the file.

/// Who a share or a computer is opened as (FR-020).
public enum ConnectAs: Sendable, Hashable {
    /// Guest first; macOS's own sign-in if the server refuses.
    case guest
    /// macOS's own sign-in with this name (macOS asks for the password and keeps it).
    case user(String)

    public var user: String? {
        if case .user(let name) = self { name } else { nil }
    }
}

/// The user's settings of one share.
public struct SavedShare: Sendable, Hashable {
    /// The share's name on the server.
    public let share: String
    /// The name in the list; nil: the share's own.
    public var name: String?
    /// nil: the same as its computer.
    public var connectAs: ConnectAs?
    public var readOnly = false
    public var pinned = false
    public var hidden = false

    public init(share: String, name: String? = nil, connectAs: ConnectAs? = nil, readOnly: Bool = false,
                pinned: Bool = false, hidden: Bool = false) {
        self.share = share
        self.name = name
        self.connectAs = connectAs
        self.readOnly = readOnly
        self.pinned = pinned
        self.hidden = hidden
    }

    /// The name in the list; empty, or the share's own: none.
    public mutating func rename(to text: String) {
        name = NetworkEditForm.cleanName(text).flatMap { $0 == share ? nil : $0 }
    }

    /// It says nothing more than "as found" (FR-003: dropped).
    public var isDefault: Bool { name == nil && connectAs == nil && !readOnly && !pinned && !hidden }
}

/// The user's settings of one computer: a *found* one (keyed by its Bonjour name) or one *added* by address.
public struct SavedComputer: Sendable, Hashable, Identifiable {
    public let id: UUID
    /// The Bonjour name; nil: added by address.
    public let foundName: String?
    /// How the computer was found when the record was last changed: the protocol a pin asks for, and the host its
    /// mounted shares are recognised by. Not a setting.
    public var foundKind: NetworkKind?
    public var foundHost: String?
    public var foundPort: Int?
    /// The user's values; nil: as found.
    public var name: String?
    public var host: String?
    public var port: Int?
    public var kind: NetworkKind?
    public var connectAs = ConnectAs.guest
    public var pinned = false
    public var hidden = false
    public var shares: [SavedShare] = []

    public init(id: UUID = UUID(), foundName: String? = nil, foundKind: NetworkKind? = nil, name: String? = nil,
                host: String? = nil, port: Int? = nil, kind: NetworkKind? = nil, connectAs: ConnectAs = .guest,
                pinned: Bool = false, hidden: Bool = false, shares: [SavedShare] = []) {
        self.id = id
        self.foundName = foundName
        self.foundKind = foundKind
        self.name = name
        self.host = host
        self.port = port
        self.kind = kind
        self.connectAs = connectAs
        self.pinned = pinned
        self.hidden = hidden
        self.shares = shares
    }

    public var isAdded: Bool { foundName == nil }

    /// The name in the list; empty, or the computer's own: none.
    public mutating func rename(to text: String) {
        name = NetworkEditForm.cleanName(text).flatMap { $0 == foundName ? nil : $0 }
    }

    /// The row's identity in the list.
    public var key: String { foundName?.lowercased() ?? "saved:" + id.uuidString }

    /// The user changed how the computer is named or reached (the list says "Edited").
    public var isEdited: Bool { name != nil || host != nil || port != nil || kind != nil || connectAs != .guest }

    /// FR-003: a found computer's record with every value as found is dropped. An added one always says something.
    public var isDefault: Bool { !isAdded && !isEdited && !pinned && !hidden && shares.isEmpty }

    public func share(_ name: String) -> SavedShare? {
        shares.first { $0.share.compare(name, options: .caseInsensitive) == .orderedSame }
    }

    /// Changes `name`'s record; one that then says nothing is dropped. False when there is no room for a new one.
    @discardableResult
    public mutating func changeShare(_ name: String, _ body: (inout SavedShare) -> Void) -> Bool {
        let index = shares.firstIndex { $0.share.compare(name, options: .caseInsensitive) == .orderedSame }
        var share = index.map { shares[$0] } ?? SavedShare(share: name)
        body(&share)
        if let index {
            if share.isDefault { shares.remove(at: index) } else { shares[index] = share }
        } else if !share.isDefault {
            guard shares.count < SavedPlaces.maxShares else { return false }
            shares.append(share)
        }
        return true
    }
}

/// A place pinned to the location menu (FR-050).
public struct NetworkPin: Sendable, Hashable {
    public let computer: UUID
    /// nil: the computer itself.
    public let share: String?
    public let title: String
    /// The row's tooltip.
    public let detail: String
    /// What its mounted share is recognised by: the host and port set, else those last found.
    let endpoint: NetworkEndpoint?

    /// Whether `mounted` is this share (it is then listed once, as the mounted one).
    func isMounted(in mounted: [MountedShare]) -> Bool {
        guard let share, let endpoint else { return false }
        return mounted.contains { $0.matches(endpoint, share: share) }
    }
}

/// Every record, in the order they were made.
public struct SavedPlaces: Sendable, Equatable {
    /// FR-004.
    public static let maxComputers = 200
    public static let maxShares = 100
    public static let maxNameLength = 200

    public private(set) var computers: [SavedComputer]

    public init(computers: [SavedComputer] = []) { self.computers = computers }

    public func computer(_ id: UUID) -> SavedComputer? { computers.first { $0.id == id } }

    /// The record of a found computer.
    public func found(_ name: String) -> SavedComputer? {
        let key = name.lowercased()
        return computers.first { !$0.isAdded && $0.key == key }
    }

    /// The computer added with this address.
    public func added(at endpoint: NetworkEndpoint) -> SavedComputer? {
        computers.first { record in
            guard record.isAdded, let host = record.host else { return false }
            let own = NetworkEndpoint(host: host, port: record.port, kind: record.kind ?? .smb)
            return own.host == endpoint.host && own.kind == endpoint.kind
                && (own.port ?? own.defaultPort) == (endpoint.port ?? endpoint.defaultPort)
        }
    }

    /// The record `computer` has now.
    public func record(of computer: NetworkComputer) -> SavedComputer? {
        if let record = computer.record { return self.computer(record.id) }
        if let typed = computer.typed { return added(at: typed) }
        return found(computer.name)
    }

    /// Adds a record. False when the list is full (FR-004).
    @discardableResult
    public mutating func add(_ record: SavedComputer) -> Bool {
        guard computers.count < Self.maxComputers else { return false }
        computers.append(record)
        return true
    }

    public mutating func remove(_ id: UUID) { computers.removeAll { $0.id == id } }

    /// FR-043: a computer goes from the list: an added one's record is deleted; a found one would come back with the
    /// next search, so its settings are dropped and only "hidden" is kept.
    @discardableResult
    public mutating func takeOut(_ computer: NetworkComputer, endpoint: NetworkEndpoint? = nil) -> Bool {
        if let record = record(of: computer), record.isAdded {
            remove(record.id)
            return true
        }
        return change(computer, endpoint: endpoint) { record in
            record = SavedComputer(id: record.id, foundName: record.foundName, hidden: true)
            return true
        }
    }

    /// FR-043: the same for a share, which its computer keeps listing.
    @discardableResult
    public mutating func takeOut(share: String, of computer: NetworkComputer, endpoint: NetworkEndpoint? = nil) -> Bool {
        change(computer, endpoint: endpoint) { record in
            record.changeShare(share) {
                $0 = SavedShare(share: $0.share)
                $0.hidden = true
            }
        }
    }

    /// Changes `computer`'s record, making one if needed; one that then says nothing is dropped (FR-003). A computer
    /// reached through Connect to Server gets an added record with its address. `endpoint`: where a found computer
    /// answers now, if known. False when there is no room.
    @discardableResult
    public mutating func change(_ computer: NetworkComputer, endpoint: NetworkEndpoint? = nil,
                                _ body: (inout SavedComputer) -> Bool) -> Bool {
        let old = record(of: computer)
        var record: SavedComputer
        if let old {
            record = old
        } else if let typed = computer.typed {
            record = SavedComputer(host: typed.host, port: typed.port, kind: typed.kind)
        } else {
            record = SavedComputer(foundName: computer.name)
        }
        guard body(&record) else { return false }
        if !record.isAdded {
            record.foundKind = computer.offered
            if let endpoint, record.host == nil, record.port == nil {
                record.foundHost = endpoint.host
                record.foundPort = endpoint.port
            }
        }
        if let index = computers.firstIndex(where: { $0.id == record.id }) {
            if record.isDefault { computers.remove(at: index) } else { computers[index] = record }
            return true
        }
        return record.isDefault ? true : add(record)
    }

    /// FR-050: the pinned computers, then the pinned shares, each by name. Hidden in the list or not, a pin shows.
    public var pins: [NetworkPin] {
        func sorted(_ pins: [NetworkPin]) -> [NetworkPin] {
            pins.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        }
        var machines: [NetworkPin] = [], shares: [NetworkPin] = []
        for record in computers {
            let computer = NetworkComputer(record: record)
            let endpoint = computer.fixedEndpoint
                ?? record.foundHost.map { computer.adjusted(NetworkEndpoint(host: $0, port: record.foundPort, kind: computer.preferred)) }
            if record.pinned {
                machines.append(NetworkPin(computer: record.id, share: nil, title: computer.title,
                                           detail: endpoint?.serverURL.absoluteString ?? computer.name, endpoint: endpoint))
            }
            for share in record.shares where share.pinned {
                shares.append(NetworkPin(computer: record.id, share: share.share,
                                         title: NetworkText.pinnedShare(share.name ?? share.share, computer: computer.title),
                                         detail: endpoint?.url(share: share.share).absoluteString ?? share.share,
                                         endpoint: endpoint))
            }
        }
        return sorted(machines) + sorted(shares)
    }
}

/// `{version: 1, computers: [...]}`. Only the listed keys are written; unknown ones are ignored.
public enum SavedPlacesCodec {
    public static let version = 1
    /// FR-004.
    public static let maxBytes = 256 * 1024

    public static func encode(_ places: SavedPlaces) -> Data {
        let object: [String: Any] = ["version": version, "computers": places.computers.map(computer)]
        return (try? JSONSerialization.data(withJSONObject: object,
                                            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])) ?? Data()
    }

    private static func computer(_ c: SavedComputer) -> [String: Any] {
        var object: [String: Any] = ["id": c.id.uuidString]
        object["foundName"] = c.foundName
        object["foundProtocol"] = c.foundKind?.rawValue
        object["foundHost"] = c.foundHost
        object["foundPort"] = c.foundPort
        object["name"] = c.name
        object["host"] = c.host
        object["port"] = c.port
        object["protocol"] = c.kind?.rawValue
        object["user"] = c.connectAs.user
        if c.pinned { object["pinned"] = true }
        if c.hidden { object["hidden"] = true }
        if !c.shares.isEmpty { object["shares"] = c.shares.map(share) }
        return object
    }

    private static func share(_ s: SavedShare) -> [String: Any] {
        var object: [String: Any] = ["share": s.share]
        object["name"] = s.name
        switch s.connectAs {
        case .guest?: object["guest"] = true
        case .user(let user)?: object["user"] = user
        case nil: break
        }
        if s.readOnly { object["readOnly"] = true }
        if s.pinned { object["pinned"] = true }
        if s.hidden { object["hidden"] = true }
        return object
    }

    /// The saved places, or nil for an unknown version, corrupt or over-size input. Entries that make no sense are
    /// dropped one by one, as are doubles and what is over the bounds.
    public static func decode(_ data: Data) -> SavedPlaces? {
        guard data.count <= maxBytes,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              object["version"] as? Int == version else { return nil }
        var places = SavedPlaces()
        var ids = Set<UUID>(), keys = Set<String>()
        for raw in object["computers"] as? [Any] ?? [] {
            guard let item = raw as? [String: Any], let record = computer(item), !record.isDefault,
                  !ids.contains(record.id), !keys.contains(record.key) else { continue }
            ids.insert(record.id)
            keys.insert(record.key)
            guard places.add(record) else { break }
        }
        return places
    }

    private static func text(_ value: Any?) -> String? {
        (value as? String).flatMap(NetworkEditForm.cleanName)
    }

    private static func host(_ value: Any?) -> String? {
        (value as? String).flatMap { NetworkEditForm.isHost($0) ? NetworkEndpoint.normalized($0) : nil }
    }

    private static func port(_ value: Any?) -> Int? {
        (value as? Int).flatMap { (1...65535).contains($0) ? $0 : nil }
    }

    private static func computer(_ item: [String: Any]) -> SavedComputer? {
        guard let id = (item["id"] as? String).flatMap(UUID.init(uuidString:)) else { return nil }
        let foundName = (item["foundName"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let host = host(item["host"])
        // An added computer is nothing without its address.
        guard foundName != nil || host != nil else { return nil }
        var record = SavedComputer(id: id, foundName: foundName, name: text(item["name"]), host: host,
                                   port: port(item["port"]),
                                   kind: (item["protocol"] as? String).flatMap(NetworkKind.init(rawValue:)),
                                   connectAs: text(item["user"]).map(ConnectAs.user) ?? .guest,
                                   pinned: item["pinned"] as? Bool ?? false, hidden: item["hidden"] as? Bool ?? false)
        if foundName != nil {
            record.foundKind = (item["foundProtocol"] as? String).flatMap(NetworkKind.init(rawValue:))
            record.foundHost = Self.host(item["foundHost"])
            record.foundPort = port(item["foundPort"])
        }
        for raw in item["shares"] as? [Any] ?? [] {
            guard let item = raw as? [String: Any], let name = item["share"] as? String, !name.isEmpty,
                  record.share(name) == nil else { continue }
            record.changeShare(name) {
                $0.name = text(item["name"])
                $0.connectAs = text(item["user"]).map(ConnectAs.user) ?? (item["guest"] as? Bool == true ? .guest : nil)
                $0.readOnly = item["readOnly"] as? Bool ?? false
                $0.pinned = item["pinned"] as? Bool ?? false
                $0.hidden = item["hidden"] as? Bool ?? false
            }
        }
        return record
    }
}

/// The records the panes and the location menu share (FR-002). Read from `network.json` on first use, never at launch
/// (FR-060); every change is written at once. A file that can't be read is set aside, never overwritten.
@MainActor
public final class SavedPlacesBook {
    public static let fileName = "network.json"
    public static let badSuffix = ".bad"

    private let store: FileSessionStore
    private var loaded: SavedPlaces?
    private var observers: [Int: () -> Void] = [:]
    private var nextToken = 0
    public private(set) var lastSaveFailed = false

    public init(folder: URL) { store = FileSessionStore(folder: folder, fileName: Self.fileName) }

    /// Read already (tests: launch reads nothing).
    public var isLoaded: Bool { loaded != nil }

    public var places: SavedPlaces {
        if let loaded { return loaded }
        let places = load()
        loaded = places
        return places
    }

    private func load() -> SavedPlaces {
        let files = FileManager.default
        let path = store.file.path(percentEncoded: false)
        guard files.fileExists(atPath: path) else { return SavedPlaces() }
        let size = (try? files.attributesOfItem(atPath: path)[.size] as? Int) ?? 0
        if size <= SavedPlacesCodec.maxBytes, let data = try? Data(contentsOf: store.file),
           let places = SavedPlacesCodec.decode(data) {
            return places
        }
        let bad = store.folder.appending(path: Self.fileName + Self.badSuffix, directoryHint: .notDirectory)
        try? files.removeItem(at: bad)
        try? files.moveItem(at: store.file, to: bad)
        return SavedPlaces()
    }

    @discardableResult
    public func addObserver(_ observer: @escaping () -> Void) -> Int {
        nextToken += 1
        observers[nextToken] = observer
        return nextToken
    }

    public func removeObserver(_ token: Int) { observers[token] = nil }

    /// Applies a change; when it changed something, writes the file and tells the observers. False when `body` says
    /// there was no room, or the file would be too large: nothing changes then.
    @discardableResult
    public func change(_ body: (inout SavedPlaces) -> Bool) -> Bool {
        var next = places
        guard body(&next) else { return false }
        guard next != places else { return true }
        let data = SavedPlacesCodec.encode(next)
        guard data.count <= SavedPlacesCodec.maxBytes else { return false }
        loaded = next
        do {
            try store.write(data)
            lastSaveFailed = false
        } catch {
            lastSaveFailed = true
        }
        for observer in observers.values { observer() }
        return true
    }
}
