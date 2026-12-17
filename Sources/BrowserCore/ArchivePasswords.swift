import CArchive
import Foundation
import Synchronization

// 050 FR-083, FR-084, FR-114 (constitution 6.0.0, Principle III "Archive passwords"): an archive password lives in
// memory only, while its tab is open or its job runs, and its bytes are overwritten when it is forgotten. It is never
// stored: no file, no session, no defaults, no keychain, no log, no clipboard, no argument, no environment.

/// One password's bytes (UTF-8, NUL-terminated) in memory the app owns, overwritten by `wipe()` and on release.
public final class ArchiveSecret: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: UnsafeMutableBufferPointer<UInt8>
    private var wiped = false

    /// Copies `text` once; the caller should drop its own copy as soon as it can.
    public init(_ text: String) {
        let utf8 = Array(text.utf8)
        storage = .allocate(capacity: utf8.count + 1)
        _ = storage.initialize(from: utf8)
        storage[utf8.count] = 0
    }

    /// From bytes the caller wipes itself (a text field's buffer).
    public init(bytes: UnsafeRawBufferPointer) {
        storage = .allocate(capacity: bytes.count + 1)
        for (i, b) in bytes.enumerated() { storage[i] = b }
        storage[bytes.count] = 0
    }

    deinit {
        wipe()
        storage.deallocate()
    }

    /// The password as a C string, for the libraries' own calls only (FR-114).
    public func withCString<R>(_ body: (UnsafePointer<CChar>) throws -> R) rethrows -> R {
        try lock.withLock {
            try storage.withMemoryRebound(to: CChar.self) { try body($0.baseAddress!) }
        }
    }

    /// Copies the password (NUL-terminated) into `buffer` of `capacity` bytes; false when it doesn't fit.
    public func copy(into buffer: UnsafeMutablePointer<CChar>, capacity: Int) -> Bool {
        lock.withLock {
            guard storage.count <= capacity else { return false }
            for i in 0..<storage.count { buffer[i] = CChar(bitPattern: storage[i]) }
            return true
        }
    }

    public var isEmpty: Bool { lock.withLock { storage.count <= 1 } }

    /// Overwrites the bytes (FR-083). The secret is empty afterwards.
    public func wipe() {
        lock.withLock {
            guard !wiped else { return }
            if let base = storage.baseAddress { _ = memset_s(base, storage.count, 0, storage.count) }
            wiped = true
        }
    }

    public var isWiped: Bool { lock.withLock { wiped } }

    /// Tests only (SC-003): whether every byte is zero now.
    var allZero: Bool { lock.withLock { storage.allSatisfy { $0 == 0 } } }

    /// Tests only: compares without making a String (no extra copy in the app).
    public func matches(_ text: String) -> Bool {
        lock.withLock {
            let utf8 = Array(text.utf8)
            return !wiped && utf8.count + 1 == storage.count && utf8.indices.allSatisfy { storage[$0] == utf8[$0] }
        }
    }
}

/// The passwords of the open archives, one per archive file, in memory (FR-083). Cleared when the archive's last
/// tab closes, the app quits or the Mac sleeps; each forgotten secret is wiped.
public final class ArchivePasswords: Sendable {
    public static let shared = ArchivePasswords()

    private let secrets = Mutex<[String: ArchiveSecret]>([:])

    public init() {}

    private static func key(_ archive: URL) -> String { archive.standardizedFileURL.path }

    public func password(for archive: URL) -> ArchiveSecret? {
        secrets.withLock { $0[Self.key(archive)] }
    }

    /// Keeps `secret` for `archive` (the one before is wiped).
    public func remember(_ secret: ArchiveSecret, for archive: URL) {
        let old = secrets.withLock { dict -> ArchiveSecret? in
            let previous = dict[Self.key(archive)]
            dict[Self.key(archive)] = secret
            return previous
        }
        if let old, old !== secret {
            old.wipe()
            Self.forgetDerivedKeys()
        }
    }

    /// 052 FR-005: the 7z code keeps its own copy of each password it was given, with the key made from it, for the
    /// life of the process (LZMA SDK 7zAes.cpp, a cache of 32). When the app forgets a password, that copy goes too.
    /// Runs only when a password is forgotten (no key is derived: placeholders push the cache's entries out).
    static func forgetDerivedKeys() {
        keyCacheGate.withLock { _ in sz_forget_keys() }
    }

    /// Held while the 7z key cache is emptied; tests hold it to look at the cache without another forget in between.
    static let keyCacheGate = Mutex(())

    /// FR-083: the archive's tab closed.
    public func forget(_ archive: URL) {
        let old = secrets.withLock { $0.removeValue(forKey: Self.key(archive)) }
        guard let old else { return }
        old.wipe()
        Self.forgetDerivedKeys()
    }

    /// Forgets every archive not in `open` (the archives some tab still shows).
    public func keepOnly(_ open: Set<String>) {
        let gone = secrets.withLock { dict -> [ArchiveSecret] in
            let keys = dict.keys.filter { !open.contains($0) }
            return keys.compactMap { dict.removeValue(forKey: $0) }
        }
        for secret in gone { secret.wipe() }
        if !gone.isEmpty { Self.forgetDerivedKeys() }
    }

    /// FR-083: quit and sleep.
    public func forgetAll() {
        let all = secrets.withLock { dict -> [ArchiveSecret] in
            let values = Array(dict.values)
            dict.removeAll()
            return values
        }
        for secret in all { secret.wipe() }
        if !all.isEmpty { Self.forgetDerivedKeys() }
    }

    public var count: Int { secrets.withLock { $0.count } }

    public static func key(of url: URL) -> String { key(url) }
}

/// FR-080: Suggest's strong random password, and the strength hint.
public enum PasswordRules {
    /// 20 characters from a 56-letter alphabet without look-alikes (about 116 bits).
    public static func suggest(length: Int = 20) -> String {
        let alphabet = Array("abcdefghijkmnpqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789")
        var rng = SystemRandomNumberGenerator()
        return String((0..<length).map { _ in alphabet[Int(rng.next(upperBound: UInt(alphabet.count)))] })
    }

    public enum Strength: Sendable, Equatable { case weak, fair, strong }

    public static func strength(_ text: String) -> Strength {
        var classes = 0
        if text.contains(where: \.isLowercase) { classes += 1 }
        if text.contains(where: \.isUppercase) { classes += 1 }
        if text.contains(where: \.isNumber) { classes += 1 }
        if text.contains(where: { !$0.isLetter && !$0.isNumber }) { classes += 1 }
        let count = text.count
        if count >= 14 && classes >= 2 || count >= 20 { return .strong }
        if count >= 10 && classes >= 2 || count >= 14 { return .fair }
        return .weak
    }

    public static func label(_ strength: Strength) -> String {
        switch strength {
        case .weak: ArchiveText.strengthWeak
        case .fair: ArchiveText.strengthFair
        case .strong: ArchiveText.strengthStrong
        }
    }
}
