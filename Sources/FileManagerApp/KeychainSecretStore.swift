import Foundation
import Security
import BrowserCore

/// 030 (research R10): passwords and key passphrases in the user's login keychain, and nowhere else.
/// Passwords are internet passwords (server, account, port, protocol SSH, label `user@host`); passphrases
/// generic passwords (service "AFile Manager SSH key", account = the key's path). The access list is never
/// widened.
@MainActor
final class KeychainSecretStore: SecretStore {
    /// Tests only: a throwaway keychain file instead of the user's default keychains (never the login keychain).
    private let keychain: SecKeychain?

    init(keychain: SecKeychain? = nil) {
        self.keychain = keychain
    }

    /// The item's attributes, limited to the test keychain when there is one.
    private func query(_ key: SecretKey) -> [String: Any] {
        var query = baseQuery(key)
        if let keychain { query[kSecMatchSearchList as String] = [keychain] }
        return query
    }

    private func baseQuery(_ key: SecretKey) -> [String: Any] {
        switch key {
        case .password(let host, let user, let port):
            return [
                kSecClass as String: kSecClassInternetPassword,
                kSecAttrServer as String: host,
                kSecAttrAccount as String: user,
                kSecAttrPort as String: port,
                kSecAttrProtocol as String: kSecAttrProtocolSSH,
                kSecUseDataProtectionKeychain as String: false,
            ]
        case .passphrase(let path):
            return [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: SecretKey.passphraseService,
                kSecAttrAccount as String: path,
                kSecUseDataProtectionKeychain as String: false,
            ]
        }
    }

    func read(_ key: SecretKey) -> SecretRead {
        var request = query(key)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        switch status {
        case errSecSuccess:
            guard let data = result as? Data else { return .failed(status) }
            return .found(data)
        case errSecItemNotFound:
            return .missing
        case errSecUserCanceled, errSecAuthFailed, errSecInteractionNotAllowed, errSecNoSuchKeychain:
            return .denied
        default:
            return .failed(status)
        }
    }

    /// Attributes only: macOS doesn't ask for access to look an item up.
    func contains(_ key: SecretKey) -> Bool {
        var request = query(key)
        request[kSecReturnAttributes as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        return SecItemCopyMatching(request as CFDictionary, &result) == errSecSuccess
    }

    func write(_ secret: Data, for key: SecretKey) throws {
        let base = query(key)
        let update: [String: Any] = [kSecValueData as String: secret]
        let status = SecItemUpdate(base as CFDictionary, update as CFDictionary)
        if status == errSecSuccess { return }
        guard status == errSecItemNotFound else { throw KeychainError(status: status) }
        var add = baseQuery(key)
        if let keychain { add[kSecUseKeychain as String] = keychain }
        add[kSecValueData as String] = secret
        add[kSecAttrLabel as String] = key.label()
        let added = SecItemAdd(add as CFDictionary, nil)
        guard added == errSecSuccess else { throw KeychainError(status: added) }
    }

    func delete(_ key: SecretKey) {
        SecItemDelete(query(key) as CFDictionary)
    }
}

struct KeychainError: Error {
    let status: OSStatus
}
