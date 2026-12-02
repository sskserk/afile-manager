import Foundation

/// The terminal caret's shape (014). It is always steady (Constitution I and II).
public enum CursorShape: String, CaseIterable, Sendable {
    case block, underline, bar
}

/// The Terminal pane of Settings (014): what the user chose, with the rules of data-model.md.
public struct TerminalSettings: Equatable, Sendable {
    public static let fontSizeRange: ClosedRange<Double> = 8...36
    public static let defaultFontSize: Double = 12
    public static let maxFamilyLength = 200
    public static let defaults = TerminalSettings()

    /// A built-in theme id; unknown ids read as System.
    public var themeID: String
    /// The Dark Mode theme; nil = the same theme in both appearances.
    public var darkThemeID: String?
    /// nil = System Monospaced.
    public var fontFamily: String?
    public var fontSize: Double
    public var cursor: CursorShape
    public var boldAsBright: Bool

    public init(themeID: String = TerminalThemes.systemID, darkThemeID: String? = nil, fontFamily: String? = nil,
                fontSize: Double = TerminalSettings.defaultFontSize, cursor: CursorShape = .block, boldAsBright: Bool = true) {
        self.themeID = themeID
        self.darkThemeID = darkThemeID
        self.fontFamily = fontFamily
        self.fontSize = fontSize
        self.cursor = cursor
        self.boldAsBright = boldAsBright
    }

    /// Every rule applied: unknown themes, bad family names and sizes become their defaults.
    public func normalized() -> TerminalSettings {
        var copy = self
        if TerminalThemes.theme(id: themeID) == nil { copy.themeID = TerminalThemes.systemID }
        if let dark = darkThemeID, TerminalThemes.theme(id: dark) == nil { copy.darkThemeID = nil }
        copy.fontFamily = Self.validFamily(fontFamily)
        copy.fontSize = Self.validSize(fontSize)
        return copy
    }

    /// The theme in effect for an appearance.
    public func theme(dark: Bool) -> TerminalTheme {
        let id = dark ? (darkThemeID ?? themeID) : themeID
        return TerminalThemes.theme(id: id) ?? TerminalThemes.system
    }

    /// Whole points within the range; not a number → the default.
    public static func validSize(_ size: Double) -> Double {
        guard size.isFinite else { return defaultFontSize }
        return min(max(size.rounded(), fontSizeRange.lowerBound), fontSizeRange.upperBound)
    }

    static func validFamily(_ family: String?) -> String? {
        guard let family else { return nil }
        let trimmed = family.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= maxFamilyLength else { return nil }
        return trimmed
    }
}

/// Where preferences are read and written: the user's defaults in the app, a dictionary in tests.
/// `UserDefaults` conforms as it is.
public protocol PreferenceStore: AnyObject {
    func object(forKey defaultName: String) -> Any?
    func set(_ value: Any?, forKey defaultName: String)
    func removeObject(forKey defaultName: String)
}

extension UserDefaults: PreferenceStore {}

/// Reads and writes `TerminalSettings` under the six keys listed in the spec (Constitution III).
public enum TerminalSettingsStore {
    public static let themeKey = "TerminalTheme"
    public static let darkThemeKey = "TerminalDarkTheme"
    public static let fontFamilyKey = "TerminalFontFamily"
    public static let fontSizeKey = "TerminalFontSize"
    public static let cursorKey = "TerminalCursorStyle"
    public static let boldAsBrightKey = "TerminalBoldAsBright"

    /// Every key the app may write; it writes no other.
    public static let keys = [themeKey, darkThemeKey, fontFamilyKey, fontSizeKey, cursorKey, boldAsBrightKey]

    /// A missing, wrong-typed or invalid value reads as its default.
    public static func load(from store: PreferenceStore) -> TerminalSettings {
        var settings = TerminalSettings()
        if let id = store.object(forKey: themeKey) as? String { settings.themeID = id }
        if let id = store.object(forKey: darkThemeKey) as? String { settings.darkThemeID = id }
        if let family = store.object(forKey: fontFamilyKey) as? String { settings.fontFamily = family }
        if let size = number(store.object(forKey: fontSizeKey)) { settings.fontSize = size }
        if let raw = store.object(forKey: cursorKey) as? String, let shape = CursorShape(rawValue: raw) { settings.cursor = shape }
        if let bold = boolean(store.object(forKey: boldAsBrightKey)) { settings.boldAsBright = bold }
        return settings.normalized()
    }

    /// Writes each setting that differs from its default and removes each that does not.
    public static func save(_ settings: TerminalSettings, to store: PreferenceStore) {
        let value = settings.normalized()
        let initial = TerminalSettings.defaults
        put(value.themeID == initial.themeID ? nil : value.themeID, themeKey, store)
        put(value.darkThemeID, darkThemeKey, store)
        put(value.fontFamily, fontFamilyKey, store)
        put(value.fontSize == initial.fontSize ? nil : value.fontSize, fontSizeKey, store)
        put(value.cursor == initial.cursor ? nil : value.cursor.rawValue, cursorKey, store)
        put(value.boldAsBright == initial.boldAsBright ? nil : value.boldAsBright, boldAsBrightKey, store)
    }

    /// Restore Defaults: every key the app saved is removed.
    public static func restoreDefaults(in store: PreferenceStore) {
        for key in keys where store.object(forKey: key) != nil { store.removeObject(forKey: key) }
    }

    /// Only touches the store when the stored value differs, so an unchanged setting posts no change.
    private static func put(_ value: Any?, _ key: String, _ store: PreferenceStore) {
        let current = store.object(forKey: key)
        if let value {
            if let current, (current as AnyObject).isEqual(value) { return }
            store.set(value, forKey: key)
        } else if current != nil {
            store.removeObject(forKey: key)
        }
    }

    private static func number(_ object: Any?) -> Double? {
        guard let value = object as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID() else { return nil }
        return value.doubleValue
    }

    private static func boolean(_ object: Any?) -> Bool? {
        guard let value = object as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID() else { return nil }
        return value.boolValue
    }
}

/// The text the Settings preview shows (014): a prompt, an `ls -G`-style listing, bold text and the
/// 16-colour grid, with SGR escape sequences. Lines end with CR LF.
public enum ThemePreview {
    public static func sample() -> String {
        let esc = "\u{1B}["
        let reset = esc + "0m"
        let prompt = esc + "32m~/dev/project" + reset + " % "
        var lines: [String] = []
        lines.append(prompt + "ls -G")
        lines.append(esc + "34mDocuments" + reset + "  " + esc + "34msrc" + reset + "  "
                     + esc + "31mbuild.sh" + reset + "  " + esc + "31mrun" + reset + "  README.md  "
                     + esc + "35mlatest" + reset + "@")
        lines.append(esc + "1mBold:" + reset + " " + esc + "31mred" + reset + " " + esc + "1;31mbold red" + reset
                     + "  " + esc + "34mblue" + reset + " " + esc + "1;34mbold blue" + reset)
        // The grid: numbers in the default colour, each above its swatch (readable in any theme).
        for row in 0..<2 {
            var labels = ""
            var swatches = ""
            for column in 0..<8 {
                let index = row * 8 + column
                let code = index < 8 ? 40 + index : 100 + index - 8
                labels += (index < 10 ? "  \(index) " : " \(index) ")
                swatches += esc + "\(code)m" + "    " + reset
            }
            lines.append(labels)
            lines.append(swatches)
        }
        lines.append(prompt)
        return lines.joined(separator: "\r\n")
    }
}
