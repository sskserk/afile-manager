import Foundation

/// 043: Settings › Appearance: which app theme is in use, now or per macOS appearance (FR-010 – FR-014).
public struct AppearanceSettings: Equatable, Sendable {
    /// Follow macOS: the Light theme in light mode, the Dark theme in dark mode. Off: `fixedID` always.
    public var followsSystem: Bool
    public var fixedID: String
    public var lightID: String
    public var darkID: String

    public static let defaults = AppearanceSettings()

    public init(followsSystem: Bool = true, fixedID: String = AppThemes.systemLightID,
                lightID: String = AppThemes.systemLightID, darkID: String = AppThemes.systemDarkID) {
        self.followsSystem = followsSystem
        self.fixedID = fixedID
        self.lightID = lightID
        self.darkID = darkID
    }

    /// Unknown ids, and a slot holding a theme its pop-up doesn't list, read as their defaults.
    public func normalized() -> AppearanceSettings {
        var copy = self
        if AppThemes.theme(id: fixedID) == nil { copy.fixedID = Self.defaults.fixedID }
        if !AppThemes.lightChoices.contains(where: { $0.id == lightID }) { copy.lightID = Self.defaults.lightID }
        if !AppThemes.darkChoices.contains(where: { $0.id == darkID }) { copy.darkID = Self.defaults.darkID }
        return copy
    }

    /// The theme in effect while macOS is in dark mode (`systemDark`) or not.
    public func theme(systemDark: Bool) -> AppTheme {
        let id = followsSystem ? (systemDark ? darkID : lightID) : fixedID
        return AppThemes.theme(id: id) ?? AppThemes.theme(id: systemDark ? AppThemes.systemDarkID : AppThemes.systemLightID)!
    }

    /// The appearance the app forces (FR-003): nil in Follow macOS (each theme there matches the system's), else the
    /// fixed theme's kind.
    public var forcedKind: AppTheme.Kind? {
        followsSystem ? nil : (AppThemes.theme(id: fixedID)?.kind ?? .light)
    }

    /// FR-012: a click on a card. Follow macOS: a light card sets the Light theme, a dark one the Dark theme; High
    /// Contrast the one of the current appearance. Always: the one theme.
    public mutating func pick(_ id: String, systemDark: Bool) {
        guard let theme = AppThemes.theme(id: id) else { return }
        guard followsSystem else { return fixedID = id }
        if theme.id == AppThemes.contrastID {
            if systemDark { darkID = id } else { lightID = id }
        } else if theme.kind == .light {
            lightID = id
        } else {
            darkID = id
        }
    }

    /// Whether a card shows as chosen: the theme in use, or (Follow macOS) either slot's theme.
    public func isChosen(_ id: String) -> Bool {
        followsSystem ? (id == lightID || id == darkID) : id == fixedID
    }
}

/// 043 FR-014: the four keys, with 014's rules (a default is stored as no key; writes only on a real change).
public enum AppearanceSettingsStore {
    public static let followsSystemKey = "AppearanceFollowsSystem"
    public static let fixedKey = "AppTheme"
    public static let lightKey = "AppThemeLight"
    public static let darkKey = "AppThemeDark"
    public static let keys = [followsSystemKey, fixedKey, lightKey, darkKey]

    public static func load(from store: PreferenceStore) -> AppearanceSettings {
        var settings = AppearanceSettings()
        if let value = store.object(forKey: followsSystemKey) as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID() {
            settings.followsSystem = value.boolValue
        }
        if let id = store.object(forKey: fixedKey) as? String { settings.fixedID = id }
        if let id = store.object(forKey: lightKey) as? String { settings.lightID = id }
        if let id = store.object(forKey: darkKey) as? String { settings.darkID = id }
        return settings.normalized()
    }

    public static func save(_ settings: AppearanceSettings, to store: PreferenceStore) {
        let settings = settings.normalized()
        let defaults = AppearanceSettings.defaults
        write(settings.followsSystem == defaults.followsSystem ? nil : settings.followsSystem, followsSystemKey, store)
        write(settings.fixedID == defaults.fixedID ? nil : settings.fixedID, fixedKey, store)
        write(settings.lightID == defaults.lightID ? nil : settings.lightID, lightKey, store)
        write(settings.darkID == defaults.darkID ? nil : settings.darkID, darkKey, store)
    }

    private static func write(_ value: Any?, _ key: String, _ store: PreferenceStore) {
        let current = store.object(forKey: key)
        switch value {
        case nil:
            if current != nil { store.removeObject(forKey: key) }
        case let flag as Bool:
            if (current as? NSNumber)?.boolValue != flag || !(current is NSNumber) { store.set(flag, forKey: key) }
        case let text as String:
            if current as? String != text { store.set(text, forKey: key) }
        default:
            break
        }
    }
}
