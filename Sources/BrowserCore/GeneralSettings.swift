import Foundation

/// Settings › General (015): whether the session is restored at launch, under the one key listed in
/// the spec (Constitution III; 014's rules: the default is stored as no key).
public enum GeneralSettingsStore {
    public static let restoreSessionKey = "RestoreSession"
    /// 025: whether the Name column shows the full file name (extension included).
    public static let showFileExtensionsKey = "ShowFileExtensions"
    /// Every key this pane may write.
    public static let keys = [restoreSessionKey, showFileExtensionsKey]

    /// On unless the key holds the boolean `false`; anything else reads as the default (on).
    public static func restoreSession(in store: PreferenceStore) -> Bool {
        guard let value = store.object(forKey: restoreSessionKey) as? NSNumber,
              CFGetTypeID(value) == CFBooleanGetTypeID() else { return true }
        return value.boolValue
    }

    /// Off is saved as `false`; on (the default) removes the key.
    public static func setRestoreSession(_ on: Bool, in store: PreferenceStore) {
        if on {
            if store.object(forKey: restoreSessionKey) != nil { store.removeObject(forKey: restoreSessionKey) }
        } else if restoreSession(in: store) || store.object(forKey: restoreSessionKey) == nil {
            store.set(false, forKey: restoreSessionKey)
        }
    }
}

extension GeneralSettingsStore {
    /// 025: off unless the key holds the boolean `true`; anything else reads as the default (off).
    public static func showFileExtensions(in store: PreferenceStore) -> Bool {
        guard let value = store.object(forKey: showFileExtensionsKey) as? NSNumber,
              CFGetTypeID(value) == CFBooleanGetTypeID() else { return false }
        return value.boolValue
    }

    /// On is saved as `true`; off (the default) removes the key. Writes only on a real change, so
    /// no needless defaults notification is posted.
    public static func setShowFileExtensions(_ on: Bool, in store: PreferenceStore) {
        if on {
            if !showFileExtensions(in: store) { store.set(true, forKey: showFileExtensionsKey) }
        } else if store.object(forKey: showFileExtensionsKey) != nil {
            store.removeObject(forKey: showFileExtensionsKey)
        }
    }
}

/// Keys AppKit writes on its own into the app's defaults domain (015 FR-014, research R9): the open
/// panel's last folder (`NSOSPLastRootDirectory`, a bookmark) and its size and state (`NSNav…`).
/// They are neither preferences nor session state, so they are removed.
public enum DefaultsLeftovers {
    public static let prefixes = ["NSNav", "NSOSP"]

    public static func keys(toRemoveFrom keys: some Sequence<String>) -> [String] {
        keys.filter { key in prefixes.contains { key.hasPrefix($0) } }.sorted()
    }

    /// Removes those of `domainKeys` from `store`; returns the keys removed.
    @discardableResult
    public static func clean(_ store: PreferenceStore, domainKeys: some Sequence<String>) -> [String] {
        let leftovers = keys(toRemoveFrom: domainKeys)
        for key in leftovers { store.removeObject(forKey: key) }
        return leftovers
    }
}
