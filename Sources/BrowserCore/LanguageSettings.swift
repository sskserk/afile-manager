import Foundation

/// One UI language the app ships (026). `id` is its `.lproj` folder and its `AppleLanguages` value.
public struct AppLanguage: Sendable, Equatable, Identifiable {
    public let id: String
    /// The language named in itself (an endonym), so a reader finds their own row whatever the app
    /// speaks: "Deutsch", "Русский", "简体中文".
    public let name: String
}

/// Settings › General › Language (026): "System default" or one shipped language, saved as the app's
/// own `AppleLanguages` (an array with the one chosen tag). macOS reads it at launch, so a change
/// applies after a relaunch.
public enum LanguageSettings {
    /// The key macOS reads for the app's language order. In the app's own domain only.
    public static let key = "AppleLanguages"

    /// The shipped languages, in the popup's order: English first, then by endonym the way cmdr's
    /// picker lists them. Picked from cmdr's shipped set (cmdr `messages/`), minus hu, sv, uk and vi.
    /// `pt-BR` is cmdr's `pt` (Brazilian), `zh-Hans` is cmdr's `zh` (Simplified).
    public static let all: [AppLanguage] = [
        AppLanguage(id: "en", name: "English (US)"),
        AppLanguage(id: "en-AU", name: "English (Australia)"),
        AppLanguage(id: "en-GB", name: "English (UK)"),
        AppLanguage(id: "cs", name: "Čeština"),
        AppLanguage(id: "de", name: "Deutsch"),
        AppLanguage(id: "es", name: "Español (España)"),
        AppLanguage(id: "es-419", name: "Español (Latinoamérica)"),
        AppLanguage(id: "fr", name: "Français"),
        AppLanguage(id: "nl", name: "Nederlands"),
        AppLanguage(id: "pt-BR", name: "Português (Brasil)"),
        AppLanguage(id: "ru", name: "Русский"),
        AppLanguage(id: "ko", name: "한국어"),
        AppLanguage(id: "zh-Hans", name: "简体中文"),
        AppLanguage(id: "zh-Hant", name: "繁體中文"),
    ]

    public static var ids: [String] { all.map(\.id) }

    /// The language the user chose in Settings, or nil for System default. `appDomain` is the app's
    /// own defaults domain (`UserDefaults.persistentDomain(forName:)`), never the merged view, which
    /// would also return the Mac-wide language list. Anything but a one-tag array naming a shipped
    /// language reads as System default.
    public static func chosen(appDomain: [String: Any]?) -> String? {
        guard let tags = appDomain?[key] as? [String], tags.count == 1, ids.contains(tags[0]) else { return nil }
        return tags[0]
    }

    /// Saves a choice: nil (System default) removes the key; a shipped language is saved as `[id]`.
    /// Writes only on a real change. Returns whether anything changed (a relaunch is then needed).
    @discardableResult
    public static func choose(_ id: String?, appDomain: [String: Any]?, in store: PreferenceStore) -> Bool {
        let current = appDomain?[key]
        guard let id, ids.contains(id) else {
            guard current != nil else { return false }
            store.removeObject(forKey: key)
            return true
        }
        if chosen(appDomain: appDomain) == id { return false }
        store.set([id], forKey: key)
        return true
    }
}
