import Foundation

// 047: network computers and shares as data. Pure: nothing here touches the network; the app's discovery, share
// listing and mounting (through macOS itself, constitution 4.0.0 Principle III) feed and use these values.

/// The file-sharing protocols the Network list knows.
public enum NetworkKind: String, Sendable, Hashable, CaseIterable, Comparable {
    case smb, afp

    /// The Bonjour service type.
    public var serviceType: String {
        switch self {
        case .smb: "_smb._tcp"
        case .afp: "_afpovertcp._tcp"
        }
    }

    /// The URL scheme macOS mounts with.
    public var scheme: String { rawValue }

    /// The Kind column.
    public var title: String { rawValue.uppercased() }

    public static func < (a: NetworkKind, b: NetworkKind) -> Bool { a.rawValue < b.rawValue }
}

/// One Bonjour service seen by discovery.
public struct NetworkService: Sendable, Hashable {
    public let name: String
    public let kind: NetworkKind
    public let domain: String

    public init(name: String, kind: NetworkKind, domain: String = "local.") {
        self.name = name
        self.kind = kind
        self.domain = domain
    }
}

/// A computer of the Network list: every service with the same name is one computer (FR-013).
public struct NetworkComputer: Sendable, Hashable {
    /// The Bonjour name, or the host of a computer added or typed by address.
    public let name: String
    public let kinds: Set<NetworkKind>
    public let domain: String
    /// 048: the user's settings of this computer.
    public let record: SavedComputer?
    /// The address typed into Connect to Server, for a computer reached that way (nothing is saved about it).
    public let typed: NetworkEndpoint?

    public init(name: String, kinds: Set<NetworkKind>, domain: String = "local.", record: SavedComputer? = nil) {
        self.name = name
        self.kinds = kinds
        self.domain = domain
        self.record = record
        typed = nil
    }

    /// 047 FR-030: the computer at an address typed by hand.
    public init(typed endpoint: NetworkEndpoint) {
        name = endpoint.host
        kinds = [endpoint.kind]
        domain = "local."
        record = nil
        typed = endpoint
    }

    /// 048: a computer known from its record alone (added by address, or found earlier).
    public init(record: SavedComputer) {
        self.init(name: record.foundName ?? record.host ?? "", kinds: [record.foundKind ?? record.kind ?? .smb],
                  record: record)
    }

    /// The same computer with another record.
    func with(_ record: SavedComputer?) -> NetworkComputer {
        NetworkComputer(name: name, kinds: kinds, domain: domain, record: record)
    }

    /// 048: the row's identity: two computers with the same shown name stay apart.
    public var key: String { typed.map { "typed:" + $0.serverURL.absoluteString } ?? record?.key ?? name.lowercased() }

    /// 048: the name shown: the user's, else the computer's own.
    public var title: String { record?.name ?? name }

    /// The protocol the computer offers: SMB when it has it (FR-013).
    public var offered: NetworkKind { kinds.contains(.smb) ? .smb : .afp }

    /// The protocol used: the user's, else the one offered.
    public var preferred: NetworkKind { record?.kind ?? offered }

    /// The Kind column: "SMB", "AFP" or "SMB, AFP"; only the user's once it is set.
    public var kindTitle: String { record?.kind?.title ?? kinds.sorted().map(\.title).joined(separator: ", ") }

    /// 048 FR-013: where the user says the computer is; nil: it is looked up.
    public var fixedEndpoint: NetworkEndpoint? {
        typed ?? record?.host.map { NetworkEndpoint(host: $0, port: record?.port, kind: preferred) }
    }

    /// The place found for the computer, with the port the user set.
    public func adjusted(_ found: NetworkEndpoint) -> NetworkEndpoint {
        guard let port = record?.port else { return found }
        return NetworkEndpoint(host: found.host, port: port, kind: found.kind)
    }

    /// The service to resolve for `preferred`.
    public var service: NetworkService { NetworkService(name: name, kind: preferred, domain: domain) }

    /// Services merged into computers by name (case-insensitively), sorted by name like Finder.
    public static func merge(_ services: some Sequence<NetworkService>) -> [NetworkComputer] {
        var byKey: [String: (name: String, kinds: Set<NetworkKind>, domain: String)] = [:]
        for service in services {
            let key = service.name.lowercased()
            if var found = byKey[key] {
                found.kinds.insert(service.kind)
                byKey[key] = found
            } else {
                byKey[key] = (service.name, [service.kind], service.domain)
            }
        }
        return byKey.values.map { NetworkComputer(name: $0.name, kinds: $0.kinds, domain: $0.domain) }
            .sorted(by: NetworkComputer.order)
    }

    static func order(_ a: NetworkComputer, _ b: NetworkComputer) -> Bool {
        let order = a.title.localizedStandardCompare(b.title)
        return order == .orderedSame ? a.key < b.key : order == .orderedAscending
    }
}

/// Where a resolved computer answers: its host name (never an IP, FR-014) and port.
public struct NetworkEndpoint: Sendable, Hashable {
    public let host: String
    public let port: Int?
    public let kind: NetworkKind

    public init(host: String, port: Int?, kind: NetworkKind) {
        self.host = NetworkEndpoint.normalized(host)
        self.port = port
        self.kind = kind
    }

    /// Lower-cased, without the trailing dot DNS-SD gives (`nas.local.` → `nas.local`).
    public static func normalized(_ host: String) -> String {
        var host = host.lowercased()
        while host.hasSuffix(".") { host.removeLast() }
        return host
    }

    /// The port in an address: nil for the protocol's default (445 / 548).
    var portPart: String {
        guard let port, port != defaultPort else { return "" }
        return ":\(port)"
    }

    var defaultPort: Int { kind == .smb ? 445 : 548 }

    /// `smb://host[:port]` (a server, no share).
    public var serverURL: URL { URL(string: "\(kind.scheme)://\(Self.encodedHost(host))\(portPart)")! }

    /// `smb://host[:port]/share`.
    public func url(share: String) -> URL {
        URL(string: "\(kind.scheme)://\(Self.encodedHost(host))\(portPart)/\(ServerAddress.encodedPathPart(share))")!
    }

    /// 048: the server, or one of its shares, with the user macOS should ask the password for.
    public func url(share: String?, user: String?) -> URL {
        ServerAddress(endpoint: self, share: share, user: user).url
    }

    /// `//host[:port]`, the form `smbutil view` takes.
    public var smbutilAddress: String { "//\(host)\(portPart)" }

    static func encodedHost(_ host: String) -> String {
        host.addingPercentEncoding(withAllowedCharacters: .urlHostAllowed) ?? host
    }
}

/// One share of a computer, and where it is mounted now (nil: not mounted).
public struct NetworkShare: Sendable, Hashable {
    public let name: String
    public let mountPoint: URL?
    /// 048: the user's settings of this share.
    public let record: SavedShare?

    public init(name: String, mountPoint: URL? = nil, record: SavedShare? = nil) {
        self.name = name
        self.mountPoint = mountPoint
        self.record = record
    }

    /// 048: the name shown.
    public var title: String { record?.name ?? name }

    /// 048 FR-020: who the share is opened as.
    public func connectAs(on computer: NetworkComputer) -> ConnectAs {
        record?.connectAs ?? computer.record?.connectAs ?? .guest
    }

    public var isMounted: Bool { mountPoint != nil }
}

/// An address typed into Connect to Server (FR-030): `smb://host[:port][/share]`, `afp://…`, `cifs://…` or a bare
/// host. A user name is kept; a password in the address is refused (the app never handles passwords).
public struct ServerAddress: Sendable, Hashable {
    public let endpoint: NetworkEndpoint
    public let share: String?
    public let user: String?

    public enum Problem: Error, Sendable, Equatable {
        case empty, unsupportedScheme(String), noHost, hasPassword
    }

    public static func parse(_ text: String) -> Result<ServerAddress, Problem> {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return .failure(.empty) }
        if !text.contains("://") {
            if text.hasPrefix("//") { text.removeFirst(2) }
            text = "smb://" + text
        }
        guard let components = URLComponents(string: text), let scheme = components.scheme?.lowercased() else {
            return .failure(.noHost)
        }
        let kind: NetworkKind
        switch scheme {
        case "smb", "cifs": kind = .smb
        case "afp": kind = .afp
        default: return .failure(.unsupportedScheme(scheme))
        }
        if components.password != nil { return .failure(.hasPassword) }
        guard let host = components.host, !host.isEmpty else { return .failure(.noHost) }
        let parts = components.path.split(separator: "/", omittingEmptySubsequences: true)
        let share = parts.first.map { String($0).removingPercentEncoding ?? String($0) }
        let user = components.user.flatMap { $0.isEmpty ? nil : ($0.removingPercentEncoding ?? $0) }
        return .success(ServerAddress(endpoint: NetworkEndpoint(host: host, port: components.port, kind: kind),
                                      share: share, user: user))
    }

    /// The URL to mount: with the share when there is one, else the server (macOS asks which share).
    public var url: URL {
        let base = share.map { endpoint.url(share: $0) } ?? endpoint.serverURL
        guard let user, var components = URLComponents(url: base, resolvingAgainstBaseURL: false) else { return base }
        components.user = user
        return components.url ?? base
    }

    static func encodedPathPart(_ text: String) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove("/")
        return text.addingPercentEncoding(withAllowedCharacters: allowed) ?? text
    }
}

/// `smbutil view` output → the names of the disk shares, sorted; `$` (administrative) shares are left out.
public enum ShareListParser {
    public static func parse(_ output: String) -> [String] {
        var names: [String] = []
        var inTable = false
        for line in output.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("---") { inTable = true; continue }
            guard inTable else { continue }
            if line.trimmingCharacters(in: .whitespaces).isEmpty { break }
            // Columns are padded to 48 characters; a name may hold spaces, so the type is found from the right.
            guard let range = line.range(of: #"\s+(Disk|Pipe|Printer|Device|Unknown)(\s|$)"#, options: .regularExpression)
            else { continue }
            let type = line[range].trimmingCharacters(in: .whitespaces).split(separator: " ").first ?? ""
            let name = line[..<range.lowerBound].trimmingCharacters(in: .whitespaces)
            guard type == "Disk", !name.isEmpty, !name.hasSuffix("$") else { continue }
            names.append(name)
        }
        return names.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }
}

/// A mounted network share, from the mount table (`statfs`'s `f_mntfromname` and `f_mntonname`).
public struct MountedShare: Sendable, Hashable {
    public let host: String
    public let port: Int?
    public let share: String
    public let point: URL

    /// `//[user[:x]@]host[:port]/share` (smbfs, afpfs), percent-decoded. nil for anything else.
    public init?(from source: String, on point: URL) {
        guard source.hasPrefix("//") else { return nil }
        var rest = Substring(source.dropFirst(2))
        if let at = rest.lastIndex(of: "@") { rest = rest[rest.index(after: at)...] }
        guard let slash = rest.firstIndex(of: "/") else { return nil }
        let authority = rest[..<slash]
        let share = rest[rest.index(after: slash)...].split(separator: "/").first.map(String.init) ?? ""
        guard !share.isEmpty, !authority.isEmpty else { return nil }
        var host = String(authority)
        var port: Int?
        if let colon = authority.lastIndex(of: ":"), !authority.hasPrefix("[") || authority[..<colon].hasSuffix("]") {
            port = Int(authority[authority.index(after: colon)...])
            host = String(authority[..<colon])
        }
        self.host = NetworkEndpoint.normalized(host.removingPercentEncoding ?? host)
        self.port = port
        self.share = share.removingPercentEncoding ?? share
        self.point = point
    }

    /// Whether this is `share` of `endpoint` (port: the default matches an unspecified one).
    public func matches(_ endpoint: NetworkEndpoint, share name: String) -> Bool {
        let ports = (port ?? endpoint.defaultPort) == (endpoint.port ?? endpoint.defaultPort)
        return host == endpoint.host && ports && share.compare(name, options: .caseInsensitive) == .orderedSame
    }

    /// Whether this share belongs to `endpoint`'s server.
    public func isOn(_ endpoint: NetworkEndpoint) -> Bool {
        host == endpoint.host && (port ?? endpoint.defaultPort) == (endpoint.port ?? endpoint.defaultPort)
    }
}

/// Why a network operation didn't work, from a status (errno or a NetFS / Carbon code).
public enum NetworkFailure: Error, Sendable, Equatable {
    /// The server wants a (different) password.
    case signInNeeded
    /// Nothing answered.
    case unreachable
    /// The share isn't there, or the server won't show it to this user: Samba answers a guest's access to a
    /// password-only share with "no such file" (2), measured against the network target.
    case notFound
    /// The user cancelled macOS's sign-in or share chooser: nothing to say.
    case cancelled
    case other(Int32)

    public init(status: Int32) {
        switch status {
        case 80, 81, 13, 1: self = .signInNeeded // EAUTH, ENEEDAUTH, EACCES, EPERM
        case 60, 61, 64, 65, 57, 50, 51: self = .unreachable // timeout, refused, host down/unreachable, net down
        case 2: self = .notFound
        case -128, 89: self = .cancelled // userCanceledErr, ECANCELED
        default: self = .other(status)
        }
    }
}

/// 047 FR-022: a share is mounted as a guest first, without any UI; when the server wants more, macOS's own sign-in
/// takes over. Connection failures are told to the user at once (no dialog for a server that isn't there).
public enum NetworkMountPlan: Sendable, Equatable {
    case retryWithSignIn
    case report(NetworkFailure)

    public static func next(after failure: NetworkFailure, signInTried: Bool) -> NetworkMountPlan {
        switch failure {
        case .signInNeeded, .notFound: signInTried ? .report(failure) : .retryWithSignIn
        case .unreachable, .cancelled, .other: .report(failure)
        }
    }
}
