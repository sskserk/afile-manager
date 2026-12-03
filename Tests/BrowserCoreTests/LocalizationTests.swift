import Foundation
import Testing
@testable import BrowserCore

/// 026: the string tables in every shipped language, read from the source tree (what `bundle.sh` copies into
/// the app) and through `L10n` (SwiftPM's resource bundle).
@Suite struct LocalizationTests {
    static let repo = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    static let resources = repo.appending(path: "Sources/BrowserCore/Resources")
    static let support = repo.appending(path: "Support")

    /// The CLDR plural forms each language must write (macOS falls back to `other` for the rest).
    static let pluralForms: [String: Set<String>] = [
        "en": ["one", "other"], "en-AU": ["one", "other"], "en-GB": ["one", "other"],
        "de": ["one", "other"], "nl": ["one", "other"],
        "es": ["one", "many", "other"], "es-419": ["one", "many", "other"],
        "fr": ["one", "many", "other"], "pt-BR": ["one", "many", "other"],
        "cs": ["one", "few", "many", "other"], "ru": ["one", "few", "many", "other"],
        "ko": ["other"], "zh-Hans": ["other"], "zh-Hant": ["other"],
    ]

    struct Table {
        var strings: [String: String]
        var plurals: [String: [String: String]]
        var keys: Set<String> { Set(strings.keys).union(plurals.keys) }
    }

    static func table(_ lang: String) -> Table {
        let folder = resources.appending(path: "\(lang).lproj")
        let strings = NSDictionary(contentsOf: folder.appending(path: "Localizable.strings")) as? [String: String] ?? [:]
        let dict = NSDictionary(contentsOf: folder.appending(path: "Localizable.stringsdict")) as? [String: Any] ?? [:]
        var plurals: [String: [String: String]] = [:]
        for (key, value) in dict {
            guard let entry = value as? [String: Any], let rule = entry["n"] as? [String: Any] else { continue }
            plurals[key] = rule.compactMapValues { $0 as? String }
                .filter { !$0.key.hasPrefix("NSString") }
        }
        return Table(strings: strings, plurals: plurals)
    }

    /// The inserts of a format: `%@` counts in order, `%2$@` names its index. `%ld` and `%%` never appear.
    static func inserts(_ text: String) -> Set<Int> {
        var result = Set<Int>()
        var next = 1
        let pattern = /%(?:(\d+)\$)?@/
        for match in text.matches(of: pattern) {
            if let index = match.output.1.flatMap({ Int($0) }) { result.insert(index) } else { result.insert(next); next += 1 }
        }
        return result
    }

    static let english = table("en")

    // MARK: The shipped set

    @Test func shippedLanguagesAgreeEverywhere() throws {
        let info = try #require(NSDictionary(contentsOf: Self.support.appending(path: "Info.plist")) as? [String: Any])
        let declared = try #require(info["CFBundleLocalizations"] as? [String])
        #expect(declared == LanguageSettings.ids)
        #expect(declared.count == 14)
        #expect(Set(declared) == Set(Self.pluralForms.keys))
        let folders = try FileManager.default.contentsOfDirectory(atPath: Self.resources.path)
            .filter { $0.hasSuffix(".lproj") }.map { String($0.dropLast(6)) }
        #expect(Set(folders) == Set(declared))
        for excluded in ["hu", "sv", "uk", "vi"] { #expect(!declared.contains(excluded)) }
    }

    @Test func languageNamesAreUniqueEndonyms() {
        let names = LanguageSettings.all.map(\.name)
        #expect(Set(names).count == names.count)
        #expect(LanguageSettings.all.first { $0.id == "de" }?.name == "Deutsch")
        #expect(LanguageSettings.all.first { $0.id == "ru" }?.name == "Русский")
        #expect(LanguageSettings.all.first { $0.id == "zh-Hans" }?.name == "简体中文")
        #expect(LanguageSettings.all.first { $0.id == "zh-Hant" }?.name == "繁體中文")
        #expect(LanguageSettings.all.first { $0.id == "en-GB" }?.name == "English (UK)")
    }

    // MARK: Completeness

    @Test(arguments: LanguageSettings.ids)
    func everyKeyIsTranslated(_ lang: String) {
        let table = Self.table(lang)
        let english = Self.english
        #expect(english.keys.count > 700)
        #expect(table.keys == english.keys, "\(lang): missing \(english.keys.subtracting(table.keys).sorted()), extra \(table.keys.subtracting(english.keys).sorted())")
        #expect(Set(table.strings.keys) == Set(english.strings.keys), "\(lang): a key changed between plain and counted")
        for (key, value) in table.strings {
            #expect(!value.trimmingCharacters(in: .whitespaces).isEmpty || english.strings[key]?.trimmingCharacters(in: .whitespaces).isEmpty == true,
                    "\(lang): \(key) is empty")
        }
        for (key, forms) in table.plurals {
            for (form, value) in forms { #expect(!value.isEmpty, "\(lang): \(key).\(form) is empty") }
        }
    }

    @Test(arguments: LanguageSettings.ids)
    func insertsMatchEnglish(_ lang: String) {
        let table = Self.table(lang)
        for (key, value) in table.strings {
            guard let source = Self.english.strings[key] else { continue }
            #expect(Self.inserts(value) == Self.inserts(source), "\(lang): \(key) inserts \(value)")
            #expect(!value.contains("%%") && !value.contains("%d") && !value.contains("%ld"), "\(lang): \(key)")
        }
        for (key, forms) in table.plurals {
            guard let source = Self.english.plurals[key]?["other"] else { continue }
            let expected = Self.inserts(source)
            #expect(Self.inserts(forms["other"] ?? "") == expected, "\(lang): \(key).other inserts")
            for (form, value) in forms {
                // A one-form may leave the number out ("If a file inside it already exists:"), never add one.
                #expect(Self.inserts(value).isSubset(of: expected), "\(lang): \(key).\(form) inserts \(value)")
                #expect(Self.inserts(value).isSuperset(of: expected.subtracting([2])), "\(lang): \(key).\(form) drops an insert")
            }
        }
    }

    @Test(arguments: LanguageSettings.ids)
    func pluralFormsFollowTheLanguage(_ lang: String) throws {
        let needed = try #require(Self.pluralForms[lang])
        for (key, forms) in Self.table(lang).plurals {
            #expect(needed.isSubset(of: Set(forms.keys)), "\(lang): \(key) lacks \(needed.subtracting(forms.keys).sorted())")
            #expect(Set(forms.keys).isSubset(of: ["zero", "one", "two", "few", "many", "other"]), "\(lang): \(key)")
        }
    }

    @Test(arguments: LanguageSettings.ids)
    func infoPlistUsageDescriptionsAreTranslated(_ lang: String) throws {
        let url = Self.support.appending(path: "\(lang).lproj/InfoPlist.strings")
        let strings = try #require(NSDictionary(contentsOf: url) as? [String: String])
        let info = try #require(NSDictionary(contentsOf: Self.support.appending(path: "Info.plist")) as? [String: Any])
        let usage = Set(info.keys.filter { $0.hasSuffix("UsageDescription") })
        #expect(usage.count == 6)
        #expect(Set(strings.keys) == usage)
        for (key, value) in strings {
            #expect(!value.isEmpty, "\(lang): \(key)")
            #expect(value.contains("AFile Manager"), "\(lang): \(key) must name the app as is")
        }
    }

    /// Every key spelled out in the code exists (keys built from parts, like `title.\(verb)`, are covered by
    /// the lookups below).
    @Test func everyKeyInTheCodeExists() throws {
        let sources = Self.repo.appending(path: "Sources")
        let files = try #require(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
        var used = Set<String>()
        for case let url as URL in files where url.pathExtension == "swift" {
            let text = try String(contentsOf: url, encoding: .utf8)
            for match in text.matches(of: /L10n\.(?:tr|plural)\("([A-Za-z0-9.]+)"/) { used.insert(String(match.output.1)) }
            for match in text.matches(of: /L10n\.tr\([^"\n]*\? "([A-Za-z0-9.]+)" : "([A-Za-z0-9.]+)"/) {
                used.insert(String(match.output.1))
                used.insert(String(match.output.2))
            }
        }
        #expect(used.count > 300)
        #expect(used.subtracting(Self.english.keys).isEmpty, "missing: \(used.subtracting(Self.english.keys).sorted())")
    }

    @Test func keysBuiltFromPartsExist() {
        let keys = Self.english.keys
        for verb in ["copy", "move", "rename", "moveOrCopy", "trash", "delete"] {
            #expect(keys.contains("title.\(verb)") && keys.contains("title.\(verb).bare"))
        }
        for noun in ["file", "folder", "item", "dir"] { #expect(keys.contains("count.\(noun)")) }
        for unit in ["kB", "MB", "GB", "TB", "PB"] { #expect(keys.contains("size.unit.\(unit)")) }
        for mode in ["copy", "move"] {
            for end in ["allSkippedOne", "allSkipped", "doneSkipped", "done"] { #expect(keys.contains("summary.\(mode).\(end)")) }
        }
        for kind in ["info", "quickView"] {
            for side in ["left", "right"] {
                #expect(keys.contains("panel.group.\(kind).\(side)") && keys.contains("panel.announce.\(kind).\(side)"))
            }
        }
        for shape in CursorShape.allCases {
            #expect(keys.contains("settings.term.cursor.\(shape.rawValue)") && keys.contains("settings.term.cursorShapeLabel.\(shape.rawValue)"))
        }
    }

    // MARK: Lookups

    @Test func testsRunInEnglish() {
        #expect(L10n.language == "en")
        #expect(CopyText.count(3, .file) == "3 files")
        #expect(L10n.plural("count.file", 1) == "1 file")
    }

    @Test func russianCountsUseFewAndMany() {
        let one = L10n.plural("count.file", 1, language: "ru")
        let few = L10n.plural("count.file", 3, language: "ru")
        let many = L10n.plural("count.file", 5, language: "ru")
        #expect(one.hasPrefix("1 ") && few.hasPrefix("3 ") && many.hasPrefix("5 "))
        #expect(Set([one, few.dropFirst(2).description, many.dropFirst(2).description]).count == 3)
        #expect(many == L10n.plural("count.file", 11, language: "ru").replacingOccurrences(of: "11", with: "5"))
        #expect(L10n.plural("count.file", 1_234, language: "ru").hasPrefix("1\u{A0}234"))
    }

    @Test func czechCountsUseFew() {
        let few = L10n.plural("count.folder", 2, language: "cs")
        let other = L10n.plural("count.folder", 5, language: "cs")
        #expect(few.dropFirst(2) != other.dropFirst(2))
    }

    @Test func otherLanguagesDifferFromEnglish() {
        for lang in ["cs", "de", "es", "fr", "ko", "nl", "pt-BR", "ru", "zh-Hans", "zh-Hant"] {
            let text = L10n.tr("delete.button.trash", language: lang)
            #expect(!text.isEmpty && text != "Move to Trash" && text != "delete.button.trash", "\(lang): \(text)")
            #expect(L10n.tr("copy.spaceLine", language: lang, "1 GB", "2 GB").contains("2 GB"))
        }
        #expect(L10n.tr("size.unit.MB", language: "fr") == "Mo")
        #expect(L10n.tr("size.unit.MB", language: "ru") == "МБ")
        #expect(L10n.plural("count.file", 3, language: "zh-Hans").contains("3"))
    }

    @Test func regionalVariantsFork() {
        #expect(L10n.tr("delete.button.trash", language: "en-GB") == "Move to Bin")
        #expect(L10n.tr("delete.button.trash", language: "en-AU") == "Move to Bin")
        #expect(L10n.tr("fav.submenu", language: "en-GB") == "Favourites")
        #expect(L10n.tr("sel.deselectAll", language: "en-GB") == "Deselect all")
        #expect(L10n.tr("sel.deselectAll", language: "en-AU") == "Unselect all")
        #expect(L10n.tr("settings.term.bold", language: "en-GB").contains("colours"))
        #expect(L10n.tr("settings.term.bold", language: "en") == "Use bright colors for bold text")
        // es-419 is es plus its forks: Trash is "basurero" there, never Spain's "Papelera".
        #expect(L10n.tr("delete.button.trash", language: "es-419") != L10n.tr("delete.button.trash", language: "es"))
        #expect(L10n.tr("delete.button.trash", language: "es-419").lowercased().contains("basurero"))
        #expect(L10n.tr("common.cancel", language: "es-419") == L10n.tr("common.cancel", language: "es"))
    }

    // MARK: Language choice (FR-007)

    @Test func languageChoiceDefaultsToSystem() {
        #expect(LanguageSettings.chosen(appDomain: nil) == nil)
        #expect(LanguageSettings.chosen(appDomain: [:]) == nil)
        #expect(LanguageSettings.chosen(appDomain: ["AppleLanguages": ["de"]]) == "de")
        #expect(LanguageSettings.chosen(appDomain: ["AppleLanguages": ["de", "en"]]) == nil)
        #expect(LanguageSettings.chosen(appDomain: ["AppleLanguages": ["it"]]) == nil)
        #expect(LanguageSettings.chosen(appDomain: ["AppleLanguages": "de"]) == nil)
        #expect(LanguageSettings.chosen(appDomain: ["AppleLanguages": ["pt"]]) == nil)
        #expect(LanguageSettings.chosen(appDomain: ["AppleLanguages": ["sv"]]) == nil)
    }

    @Test func choosingWritesOnlyOnChange() {
        let store = MemoryStore()
        #expect(LanguageSettings.choose(nil, appDomain: store.values, in: store) == false)
        #expect(store.writes == 0)
        #expect(LanguageSettings.choose("ru", appDomain: store.values, in: store))
        #expect(store.values["AppleLanguages"] as? [String] == ["ru"])
        #expect(LanguageSettings.choose("ru", appDomain: store.values, in: store) == false)
        #expect(store.writes == 1)
        #expect(LanguageSettings.choose("zh-Hant", appDomain: store.values, in: store))
        #expect(store.values["AppleLanguages"] as? [String] == ["zh-Hant"])
        #expect(LanguageSettings.choose(nil, appDomain: store.values, in: store))
        #expect(store.values["AppleLanguages"] == nil)
        #expect(store.writes == 3)
    }

    @Test func anUnknownChoiceMeansSystemDefault() {
        let store = MemoryStore()
        store.values["AppleLanguages"] = ["de", "en"]
        #expect(LanguageSettings.choose("xx", appDomain: store.values, in: store))
        #expect(store.values["AppleLanguages"] == nil)
    }

    // MARK: 029 Find File

    /// Every `find.` key of contracts/find-file-ui.md is in every table, and each takes the number of inserts
    /// the code passes (a translation may reorder them, never drop or add one).
    @Test(arguments: LanguageSettings.ids)
    func findKeysAndTheirInserts(_ lang: String) {
        let inserts: [String: Int] = [
            "find.scope.currentAndSub": 1, "find.error.regex": 1, "find.header.matching": 2,
            "find.header.containing": 2, "find.header.in": 2, "find.progress.reading": 1, "find.progress.counts": 3,
            "find.end.complete": 2, "find.end.stopped": 2, "find.end.capped": 1, "find.end.failed": 1,
            "find.end.unreadable": 1, "find.end.notSearched": 1, "find.end.onlineOnly": 1, "find.tab.title": 1,
            "find.tab.axLabel": 1, "find.tab.tooltip": 2, "find.info.counts": 3, "find.info.stopped": 1,
            "find.info.capped": 2, "find.transfer.from": 3, "find.transfer.nested": 1, "find.transfer.numbered": 2,
            "find.goTo.gone": 1, "find.ax.row": 3,
        ]
        let plain = ["find.menu", "find.title", "find.kind.label", "find.kind.both", "find.kind.files", "find.kind.folders",
                     "find.mask.label", "find.mask.placeholder", "find.text.label", "find.text.caseSensitive",
                     "find.text.wholeWords", "find.text.regex", "find.scope.label", "find.scope.currentOnly",
                     "find.scope.selected", "find.scope.home", "find.scope.allDisks", "find.option.hidden",
                     "find.option.followLinks", "find.option.skipCloud", "find.option.modifiedAfter",
                     "find.option.largerThan", "find.unit.kb", "find.unit.mb", "find.unit.gb", "find.hint",
                     "find.error.size", "find.button.find", "find.button.newSearch", "find.button.view",
                     "find.button.edit", "find.button.panel", "find.button.stop", "find.button.close",
                     "find.button.goTo", "find.header.kind.both", "find.header.kind.files", "find.header.kind.folders",
                     "find.header.allDisks", "find.nothingFound", "find.column.folder", "find.info.searchAgain",
                     "find.delete.multiDrive", "find.ax.started", "find.ax.sheet", "find.ax.results"]
        let table = Self.table(lang)
        let findKeys = Set(table.strings.keys.filter { $0.hasPrefix("find.") })
        #expect(findKeys == Set(inserts.keys).union(plain), "\(lang): \(findKeys.symmetricDifference(Set(inserts.keys).union(plain)).sorted())")
        for key in plain {
            #expect(Self.inserts(table.strings[key] ?? "").isEmpty, "\(lang): \(key) has an insert")
        }
        for (key, count) in inserts {
            #expect(Self.inserts(table.strings[key] ?? "") == Set(1...count), "\(lang): \(key)")
        }
    }
}
