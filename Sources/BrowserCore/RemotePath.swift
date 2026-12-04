import Foundation

// 030: paths on a server and the addresses the user types or copies. Pure string rules: nothing here
// touches the disk or the network.

/// POSIX path rules for server paths (data-model.md `RemotePath`). Server paths are always absolute.
public enum RemotePath {
    /// Collapses `//` and `.`, resolves `..` without going above `/`, drops a trailing `/` (except the
    /// root). A relative path is read from `/`.
    public static func normalize(_ path: String) -> String {
        var parts: [Substring] = []
        for part in path.split(separator: "/", omittingEmptySubsequences: true) {
            switch part {
            case ".": continue
            case "..": if !parts.isEmpty { parts.removeLast() }
            default: parts.append(part)
            }
        }
        return "/" + parts.joined(separator: "/")
    }

    /// The parent folder; nil at `/`.
    public static func parent(of path: String) -> String? {
        let clean = normalize(path)
        guard clean != "/" else { return nil }
        guard let slash = clean.lastIndex(of: "/") else { return "/" }
        return slash == clean.startIndex ? "/" : String(clean[..<slash])
    }

    /// `folder` + `/` + `name` (a single name, used as is).
    public static func appending(_ name: String, to folder: String) -> String {
        let base = normalize(folder)
        return base == "/" ? "/" + name : base + "/" + name
    }

    /// The last component; `/` for the root.
    public static func lastComponent(_ path: String) -> String {
        let clean = normalize(path)
        guard clean != "/", let slash = clean.lastIndex(of: "/") else { return "/" }
        return String(clean[clean.index(after: slash)...])
    }

    /// A path the user typed on a remote tab: absolute, `~` / `~/x` (the server's home), or relative to
    /// `current`.
    public static func resolve(typed: String, current: String, home: String) -> String {
        let text = typed.trimmingCharacters(in: .whitespaces)
        if text.isEmpty { return normalize(current) }
        if text == "~" { return normalize(home) }
        if text.hasPrefix("~/") { return normalize(home + "/" + text.dropFirst(2)) }
        if text.hasPrefix("/") { return normalize(text) }
        return normalize(current + "/" + text)
    }

    /// Whether `path` is `folder` or inside it.
    public static func isInside(_ path: String, folder: String) -> Bool {
        let p = normalize(path), f = normalize(folder)
        return f == "/" || p == f || p.hasPrefix(f + "/")
    }
}

/// A folder or item on the server of a saved connection (data-model.md `RemoteRef`).
public struct RemoteRef: Hashable, Sendable {
    public let connection: ConnectionID
    public let path: String

    public init(connection: ConnectionID, path: String) {
        self.connection = connection
        self.path = RemotePath.normalize(path)
    }

    /// The same connection, another path.
    public func with(path: String) -> RemoteRef { RemoteRef(connection: connection, path: path) }
}

/// The app's internal URL for a server folder or item: `x-afm-sftp://<connection uuid>/<path>`
/// (research R16). Never shown, never saved; `isFileURL` is false, so local-only code refuses it.
public enum RemoteURL {
    public static let scheme = "x-afm-sftp"

    public static func make(_ ref: RemoteRef) -> URL {
        var components = URLComponents()
        components.scheme = scheme
        components.host = ref.connection.description.lowercased()
        components.path = ref.path
        // URLComponents percent-encodes the path; `url` is nil only for impossible input.
        return components.url ?? URL(string: "\(scheme)://\(ref.connection.description.lowercased())/")!
    }

    public static func ref(of url: URL) -> RemoteRef? {
        guard url.scheme == scheme,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let host = components.host, let id = UUID(uuidString: host) else { return nil }
        let path = components.path.isEmpty ? "/" : components.path
        return RemoteRef(connection: ConnectionID(id), path: path)
    }

    public static func isRemote(_ url: URL) -> Bool { url.scheme == scheme }

    /// The `..` target at a server's root: the pane's Connections list (data-model.md).
    public static let connectionsList = URL(string: "\(scheme)-connections://list")!

    public static func isConnectionsList(_ url: URL) -> Bool { url == connectionsList }
}

/// Why typed text isn't an SFTP address.
public enum SFTPAddressIssue: Error, Sendable, Equatable {
    case notSFTP
    case noHost
    /// `sftp://user:password@host`: never accepted (FR-046).
    case refusedPassword
    case invalidPort
}

/// An address the user types or copies: `sftp://[user@]host[:port][/path]` (data-model.md `SFTPAddress`).
public struct SFTPAddress: Sendable, Equatable {
    public var user: String?
    public var host: String
    public var port: Int?
    public var path: String?

    public init(user: String? = nil, host: String, port: Int? = nil, path: String? = nil) {
        self.user = user?.isEmpty == true ? nil : user
        self.host = host
        self.port = port
        self.path = path
    }

    public static func parse(_ text: String) -> Result<SFTPAddress, SFTPAddressIssue> {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard trimmed.lowercased().hasPrefix("sftp://") else { return .failure(.notSFTP) }
        var rest = Substring(trimmed.dropFirst("sftp://".count))
        var pathPart: String?
        if let slash = rest.firstIndex(of: "/") {
            pathPart = String(rest[slash...])
            rest = rest[..<slash]
        }
        var user: String?
        if let at = rest.lastIndex(of: "@") {
            let userInfo = rest[..<at]
            if userInfo.contains(":") { return .failure(.refusedPassword) }
            user = String(userInfo).removingPercentEncoding ?? String(userInfo)
            rest = rest[rest.index(after: at)...]
        }
        var host: String
        var port: Int?
        if rest.hasPrefix("[") {
            guard let close = rest.firstIndex(of: "]") else { return .failure(.noHost) }
            host = String(rest[rest.index(after: rest.startIndex)..<close])
            let after = rest[rest.index(after: close)...]
            if after.hasPrefix(":") {
                guard let value = Int(after.dropFirst()), (1...65535).contains(value) else { return .failure(.invalidPort) }
                port = value
            } else if !after.isEmpty {
                return .failure(.noHost)
            }
        } else if let colon = rest.lastIndex(of: ":") {
            host = String(rest[..<colon])
            let digits = rest[rest.index(after: colon)...]
            if !digits.isEmpty {
                guard let value = Int(digits), (1...65535).contains(value) else { return .failure(.invalidPort) }
                port = value
            }
        } else {
            host = String(rest)
        }
        host = host.removingPercentEncoding ?? host
        guard !host.isEmpty, !host.contains(where: \.isWhitespace) else { return .failure(.noHost) }
        var path: String?
        if let pathPart {
            let decoded = pathPart.removingPercentEncoding ?? pathPart
            let clean = RemotePath.normalize(decoded)
            path = clean
        }
        return .success(SFTPAddress(user: user, host: host, port: port, path: path))
    }

    /// The host as it appears in an address: IPv6 in brackets.
    public static func hostText(_ host: String) -> String {
        host.contains(":") ? "[\(host)]" : host
    }

    /// `sftp://user@host:port/path` (Copy Path, Copy Address); no secret, ever.
    public var url: String {
        var text = "sftp://"
        if let user { text += (user.addingPercentEncoding(withAllowedCharacters: .urlUserAllowed) ?? user) + "@" }
        text += Self.hostText(host)
        if let port { text += ":\(port)" }
        let path = path ?? "/"
        text += path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path
        return text
    }

    /// `user@host:/path` (the header, dialogs).
    public var display: String {
        (user.map { "\($0)@" } ?? "") + Self.hostText(host) + ":" + (path ?? "/")
    }
}
