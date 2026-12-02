import Foundation

/// The app's localized text (026). One string table, `Localizable.strings` plus
/// `Localizable.stringsdict` for counts, in `Resources/<language>.lproj`.
///
/// Where the table is read from:
/// - In the built app, `scripts/bundle.sh` copies every `.lproj` into `Contents/Resources`, so the
///   main bundle holds the table and declares the languages (`CFBundleLocalizations`). macOS then picks
///   the language from the user's order, or from the app's own `AppleLanguages` (Settings › General ›
///   Language).
/// - Anywhere else (`swift test`, `swift run`), SwiftPM's resource bundle (`Bundle.module`). A bare
///   executable declares no languages, so that resolves to English: tests that compare English text
///   stay stable whatever the Mac's language is.
///
/// Conventions: keys are dotted names (`copy.dialog.title`). A string with inserts uses `%@`, or
/// `%1$@`, `%2$@` when there are several; every insert is passed as text. A counted string lives in the
/// stringsdict and gets the count first (`%1$ld`, which picks the plural form) and the count as
/// formatted text second (`%2$@`), then its other inserts (`%3$@`…).
public enum L10n {
    /// The bundle whose `.lproj` folders hold the table.
    public static let bundle: Bundle = {
        if Bundle.main.path(forResource: "Localizable", ofType: "strings") != nil { return Bundle.main }
        return Bundle.module
    }()

    /// The language the table resolved to (`de`, `zh-Hans`, `en-GB`…).
    public static let language: String = bundle.preferredLocalizations.first ?? "en"

    /// The locale for numbers and plural rules: the app's language, as cmdr does (numbers follow the
    /// language, not the region).
    public static let locale = Locale(identifier: language)

    /// Tests only: render every string in this language instead of the app's (e.g. `nl`), so whole
    /// sentences built by the app's code can be checked in each language (regression for raw keys such
    /// as `count.bestand` reaching the status bar). Nil in the app.
    @TaskLocal public static var languageOverride: String?

    private static var currentBundle: Bundle {
        if let languageOverride, let other = bundle(for: languageOverride) { return other }
        return bundle
    }

    private static var currentLocale: Locale {
        languageOverride.map { Locale(identifier: $0) } ?? locale
    }

    /// The localized text for `key`.
    public static func tr(_ key: String) -> String {
        currentBundle.localizedString(forKey: key, value: nil, table: nil)
    }

    /// The localized text for `key` with its inserts.
    public static func tr(_ key: String, _ args: any CVarArg...) -> String {
        String(format: tr(key), locale: currentLocale, arguments: args)
    }

    /// The counted text for `key`: `count` picks the plural form and is shown as `number(count)`.
    public static func plural(_ key: String, _ count: Int, _ args: any CVarArg...) -> String {
        String(format: tr(key), locale: currentLocale, arguments: [count, number(count)] + args)
    }

    /// `1,234` in English, `1 234` in Russian, `1.234` in German.
    public static func number(_ value: Int) -> String {
        value.formatted(.number.locale(currentLocale))
    }

    // MARK: - Other languages (tests and the language list)

    /// The table of one language, by its folder name (`de`, `zh-Hans`). SwiftPM may lower-case the folder
    /// names it copies, so the match ignores case.
    public static func bundle(for language: String) -> Bundle? {
        let base = bundle.resourceURL ?? bundle.bundleURL
        let names = (try? FileManager.default.contentsOfDirectory(atPath: base.path)) ?? []
        guard let folder = names.first(where: { $0.lowercased() == language.lowercased() + ".lproj" }) else { return nil }
        return Bundle(url: base.appendingPathComponent(folder))
    }

    /// `key` in `language`, formatted with that language's rules.
    public static func tr(_ key: String, language: String, _ args: any CVarArg...) -> String {
        let format = bundle(for: language)?.localizedString(forKey: key, value: nil, table: nil) ?? key
        return args.isEmpty ? format : String(format: format, locale: Locale(identifier: language), arguments: args)
    }

    /// A counted `key` in `language`.
    public static func plural(_ key: String, _ count: Int, language: String, _ args: any CVarArg...) -> String {
        let locale = Locale(identifier: language)
        let format = bundle(for: language)?.localizedString(forKey: key, value: nil, table: nil) ?? key
        return String(format: format, locale: locale, arguments: [count, count.formatted(.number.locale(locale))] + args)
    }
}
