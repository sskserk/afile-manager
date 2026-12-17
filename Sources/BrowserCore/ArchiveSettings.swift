import Foundation

// 050 FR-100–FR-102 (T040): Settings › Archives as saved preferences. Each key holds only a value that differs from
// its default; the default removes the key (as the other stores do).

public struct ArchiveSettings: Equatable, Sendable {
    public var format: ArchiveFormat = .zip
    public var level: ArchiveLevel = .normal
    public var naming: ArchiveNaming = .item
    public var leaveOut: String = LeaveOut.defaultPatterns
    public var readBack = true
    public var quickWithoutSheet = true
    public var solid7z = false
    public var returnOpens = true
    public var showCompressed = true

    public init() {}

    public static let defaults = ArchiveSettings()
}

public enum ArchiveSettingsStore {
    public static let formatKey = "ArchiveFormat"
    public static let levelKey = "ArchiveCompression"
    public static let namingKey = "ArchiveNameAfter"
    public static let leaveOutKey = "ArchiveLeaveOut"
    public static let readBackKey = "ArchiveReadBack"
    public static let quickKey = "ArchiveQuickWithoutSheet"
    public static let solidKey = "ArchiveSolid7z"
    public static let returnOpensKey = "ArchiveReturnOpens"
    public static let showCompressedKey = "ArchiveShowCompressed"
    /// Every key this pane may write.
    public static let keys = [formatKey, levelKey, namingKey, leaveOutKey, readBackKey, quickKey, solidKey,
                              returnOpensKey, showCompressedKey]

    public static func load(from store: PreferenceStore) -> ArchiveSettings {
        var s = ArchiveSettings()
        if let raw = store.object(forKey: formatKey) as? String, let f = ArchiveFormat(rawValue: raw),
           ArchiveFormat.creatable.contains(f) { s.format = f }
        if let raw = store.object(forKey: levelKey) as? String, let l = ArchiveLevel(rawValue: raw) { s.level = l }
        if let raw = store.object(forKey: namingKey) as? String, let n = ArchiveNaming(rawValue: raw) { s.naming = n }
        if let text = store.object(forKey: leaveOutKey) as? String { s.leaveOut = text }
        s.readBack = bool(store, readBackKey, default: true)
        s.quickWithoutSheet = bool(store, quickKey, default: true)
        s.solid7z = bool(store, solidKey, default: false)
        s.returnOpens = bool(store, returnOpensKey, default: true)
        s.showCompressed = bool(store, showCompressedKey, default: true)
        return s
    }

    public static func save(_ s: ArchiveSettings, to store: PreferenceStore) {
        let d = ArchiveSettings.defaults
        put(store, formatKey, s.format == d.format ? nil : s.format.rawValue)
        put(store, levelKey, s.level == d.level ? nil : s.level.rawValue)
        put(store, namingKey, s.naming == d.naming ? nil : s.naming.rawValue)
        put(store, leaveOutKey, s.leaveOut == d.leaveOut ? nil : s.leaveOut)
        put(store, readBackKey, s.readBack == d.readBack ? nil : s.readBack)
        put(store, quickKey, s.quickWithoutSheet == d.quickWithoutSheet ? nil : s.quickWithoutSheet)
        put(store, solidKey, s.solid7z == d.solid7z ? nil : s.solid7z)
        put(store, returnOpensKey, s.returnOpens == d.returnOpens ? nil : s.returnOpens)
        put(store, showCompressedKey, s.showCompressed == d.showCompressed ? nil : s.showCompressed)
    }

    static func bool(_ store: PreferenceStore, _ key: String, default value: Bool) -> Bool {
        guard let number = store.object(forKey: key) as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return value }
        return number.boolValue
    }

    static func put(_ store: PreferenceStore, _ key: String, _ value: Any?) {
        if let value {
            store.set(value, forKey: key)
        } else if store.object(forKey: key) != nil {
            store.removeObject(forKey: key)
        }
    }
}
