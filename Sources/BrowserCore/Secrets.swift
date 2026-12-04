import Foundation

// 030: where passwords and key passphrases live (research R10). BrowserCore only knows the protocol; the
// app's KeychainSecretStore talks to the login keychain, the tests use InMemorySecretStore.

/// A keychain item's key.
public enum SecretKey: Hashable, Sendable {
    /// An internet password: server = host, account = user, port, protocol SSH, label `user@host`.
    case password(host: String, user: String, port: Int)
    /// A generic password: service "AFile Manager SSH key", account = the key's full path.
    case passphrase(keyPath: String)

    public static let passphraseService = "AFile Manager SSH key"

    /// The label Keychain Access shows.
    public func label(home: String = NSHomeDirectory()) -> String {
        switch self {
        case .password(let host, let user, _): user.isEmpty ? host : "\(user)@\(host)"
        case .passphrase(let path): "SSH key passphrase: " + DisplayHome.abbreviate(path, home: home)
        }
    }
}

/// What reading a secret gave.
public enum SecretRead: Sendable, Equatable {
    case found(Data)
    case missing
    /// The user denied access, or the keychain stayed locked.
    case denied
    case failed(Int32)
}

/// Reads and writes secrets (Constitution III: only the login keychain in the app).
@MainActor
public protocol SecretStore: AnyObject {
    func read(_ key: SecretKey) -> SecretRead
    /// Whether an item exists, without reading its secret (no keychain access prompt): the delete question's
    /// box (US3-6) and the sheet's "Saved in keychain" placeholders.
    func contains(_ key: SecretKey) -> Bool
    func write(_ secret: Data, for key: SecretKey) throws
    func delete(_ key: SecretKey)
}

/// The tests' store: memory only.
@MainActor
public final class InMemorySecretStore: SecretStore {
    public private(set) var items: [SecretKey: Data] = [:]
    public private(set) var writes = 0
    /// Simulates a keychain that can't be read.
    public var readResult: SecretRead?

    public init() {}

    public func read(_ key: SecretKey) -> SecretRead {
        if let readResult { return readResult }
        return items[key].map(SecretRead.found) ?? .missing
    }

    public func contains(_ key: SecretKey) -> Bool { items[key] != nil }

    public func write(_ secret: Data, for key: SecretKey) throws {
        items[key] = secret
        writes += 1
    }

    public func delete(_ key: SecretKey) {
        items[key] = nil
    }
}

/// `~/x` for paths under the home folder (labels and texts).
public enum DisplayHome {
    public static func abbreviate(_ path: String, home: String = NSHomeDirectory()) -> String {
        let home = home.hasSuffix("/") && home.count > 1 ? String(home.dropLast()) : home
        if path == home { return "~" }
        if !home.isEmpty, home != "/", path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
        return path
    }
}
