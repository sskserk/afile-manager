import Foundation
import Security
@testable import BrowserCore
@testable import FileManagerApp
import Testing

// 030 follow-up (full SFTP test coverage): the app's keychain store, on a throwaway keychain file this test creates
// and deletes. The user's login keychain is never read or written (every query names the test keychain only).

@Suite("Keychain secret store", .serialized) @MainActor
struct KeychainSecretStoreTests {
    /// A new, unlocked keychain in a temporary folder, deleted (file and all) by `remove`.
    final class TestKeychain {
        let folder: TempFolder
        let keychain: SecKeychain

        init() throws {
            folder = try TempFolder()
            let path = folder.path + "/afm-test.keychain-db"
            let password = "afm-test-" + UUID().uuidString
            var made: SecKeychain?
            let status = password.withCString { pointer in
                SecKeychainCreate(path, UInt32(strlen(pointer)), pointer, false, nil, &made)
            }
            guard status == errSecSuccess, let made else {
                throw KeychainError(status: status)
            }
            keychain = made
        }

        func remove() { SecKeychainDelete(keychain) }
    }

    @Test func passwordRoundTrip() throws {
        let test = try TestKeychain()
        defer { test.remove() }
        let store = KeychainSecretStore(keychain: test.keychain)
        let key = SecretKey.password(host: "example.com", user: "deploy", port: 2222)
        #expect(store.read(key) == .missing)
        #expect(!store.contains(key))
        try store.write(Data("first".utf8), for: key)
        #expect(store.contains(key))
        #expect(store.read(key) == .found(Data("first".utf8)))
        // Writing again replaces (one item, not two).
        try store.write(Data("second".utf8), for: key)
        #expect(store.read(key) == .found(Data("second".utf8)))
        // Another port is another item.
        #expect(store.read(.password(host: "example.com", user: "deploy", port: 22)) == .missing)
        store.delete(key)
        #expect(store.read(key) == .missing)
        #expect(!store.contains(key))
    }

    @Test func passphraseRoundTripAndMoves() throws {
        let test = try TestKeychain()
        defer { test.remove() }
        let store = KeychainSecretStore(keychain: test.keychain)
        let key = SecretKey.passphrase(keyPath: "/Users/test/.ssh/id_ed25519")
        try store.write(Data("correct horse".utf8), for: key)
        #expect(store.read(key) == .found(Data("correct horse".utf8)))
        // FR-018: a changed host / user / port moves the saved password (SecretMove's steps, applied here).
        let old = SecretKey.password(host: "a.example.com", user: "u", port: 22)
        let new = SecretKey.password(host: "b.example.com", user: "u", port: 22)
        try store.write(Data("pw".utf8), for: old)
        store.apply([.copy(from: old, to: new), .delete(old)])
        #expect(store.read(new) == .found(Data("pw".utf8)))
        #expect(store.read(old) == .missing)
        store.delete(key)
        store.delete(new)
        #expect(store.read(key) == .missing)
    }
}
