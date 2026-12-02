import Foundation
import Testing
@testable import BrowserCore

/// An in-memory preference store: these tests never touch the user's real defaults
/// (constitution v1.5.0 VII). Counts writes so "nothing changed" can be checked.
final class MemoryStore: PreferenceStore {
    var values: [String: Any] = [:]
    var writes = 0

    func object(forKey defaultName: String) -> Any? { values[defaultName] }
    func set(_ value: Any?, forKey defaultName: String) {
        writes += 1
        values[defaultName] = value
    }
    func removeObject(forKey defaultName: String) {
        writes += 1
        values[defaultName] = nil
    }
}

/// 014: colours, themes, contrast, the settings rules and the preference store.
@Suite struct TerminalSettingsTests {
    // MARK: RGB

    @Test func parsesHexColours() {
        #expect(RGB(hex: "#FF8000") == RGB(red: 255, green: 128, blue: 0))
        #expect(RGB(hex: "ff8000") == RGB(red: 255, green: 128, blue: 0))
        #expect(RGB(hex: "  #0a0B0c ") == RGB(red: 10, green: 11, blue: 12))
        #expect(RGB(hex: "#FF8000")?.hex == "#FF8000")
        #expect(RGB(red: 1, green: 2, blue: 255).hex == "#0102FF")
    }

    @Test(arguments: ["", "#", "#FFF", "#FF80001", "#FF800080", "#GG8000", "FF80 0", "##FF8000", "+FF8000"])
    func rejectsBadHex(_ text: String) {
        #expect(RGB(hex: text) == nil)
    }

    @Test func contrastFollowsWCAG() {
        let black = RGB(red: 0, green: 0, blue: 0), white = RGB(red: 255, green: 255, blue: 255)
        #expect(abs(RGB.contrast(black, white) - 21) < 0.001)
        #expect(abs(RGB.contrast(white, black) - 21) < 0.001)
        #expect(RGB.contrast(white, white) == 1)
        // Solarized base00 on base3 misses AA, base01 passes (research R2).
        #expect(RGB.contrast(RGB(hex: "#657B83")!, RGB(hex: "#FDF6E3")!) < 4.5)
        #expect(RGB.contrast(RGB(hex: "#586E75")!, RGB(hex: "#FDF6E3")!) >= 4.5)
    }

    // MARK: Themes

    @Test func builtInThemesAreValid() {
        #expect(TerminalThemes.all.count == 12)
        for theme in TerminalThemes.all {
            #expect(ThemeCheck.problems(theme).isEmpty, "\(ThemeCheck.problems(theme))")
            #expect(theme.ansi.count == 16)
            #expect(!theme.source.isEmpty)
            #expect(theme.id.allSatisfy { $0.isLowercase || $0 == "-" })
        }
        let ids = TerminalThemes.all.map(\.id)
        #expect(Set(ids).count == ids.count)
        #expect(ids.first == "system")
        #expect(TerminalThemes.system.kind == .system)
        #expect(TerminalThemes.system.darkVariant != nil)
        #expect(TerminalThemes.all.filter { $0.kind == .system }.count == 1)
        for id in ["basic", "pro", "homebrew", "solarized-light", "solarized-dark", "one-dark", "dracula", "nord",
                   "gruvbox-light", "gruvbox-dark", "far-classic"] {
            #expect(TerminalThemes.theme(id: id) != nil, "\(id)")
        }
        #expect(TerminalThemes.theme(id: "nope") == nil)
    }

    @Test func popupOrderIsSystemThenLightThenDark() {
        let kinds = TerminalThemes.all.dropFirst().map(\.kind)
        let firstDark = kinds.firstIndex(of: .dark)!
        #expect(kinds[..<firstDark].allSatisfy { $0 == .light })
        #expect(kinds[firstDark...].allSatisfy { $0 == .dark })
    }

    @Test func farClassicIsNavyWithCyanText() throws {
        let far = try #require(TerminalThemes.theme(id: "far-classic"))
        #expect(far.background.hex == "#000080")
        #expect(far.foreground.hex == "#55FFFF")
        #expect(far.cursor.hex == "#FFFF55")
        // ANSI blue must show on the navy background (ls -G folders).
        #expect(RGB.contrast(far.ansi[4], far.background) >= 4.5)
    }

    @Test func parseReportsBadDefinitions() {
        var definition = TerminalThemes.definitions[1]
        definition.ansi = Array(definition.ansi.prefix(15))
        #expect(throws: ThemeError.wrongCount(15)) { try TerminalTheme.parse(definition) }
        definition = TerminalThemes.definitions[1]
        definition.foreground = "#12345"
        #expect(throws: ThemeError.badColor("foreground")) { try TerminalTheme.parse(definition) }
        definition = TerminalThemes.definitions[1]
        definition.ansi[3] = "red"
        #expect(throws: ThemeError.badColor("ansi 3")) { try TerminalTheme.parse(definition) }
    }

    @Test func checkFindsLowContrast() throws {
        var definition = TerminalThemes.definitions[1]
        definition.foreground = "#EEEEEE"
        definition.cursor = "#FAFAFA"
        definition.selection = definition.background
        let problems = ThemeCheck.problems(try TerminalTheme.parse(definition))
        #expect(problems.count == 4)  // text, caret, selection = background, selected text
    }

    @Test func systemThemeHasBothAppearances() {
        let system = TerminalThemes.system
        #expect(system.base(dark: false).background.hex == "#FFFFFF")
        #expect(system.base(dark: true).background.hex == "#1E1E1E")
        let dracula = TerminalThemes.theme(id: "dracula")!
        #expect(dracula.base(dark: false) == dracula.base(dark: true))
    }

    // MARK: Settings

    @Test func defaults() {
        let settings = TerminalSettings()
        #expect(settings.themeID == "system")
        #expect(settings.darkThemeID == nil)
        #expect(settings.fontFamily == nil)
        #expect(settings.fontSize == 12)
        #expect(settings.cursor == .block)
        #expect(settings.boldAsBright)
        #expect(settings == TerminalSettings.defaults)
    }

    @Test func themeFollowsAppearance() {
        var settings = TerminalSettings(themeID: "solarized-light")
        #expect(settings.theme(dark: false).id == "solarized-light")
        #expect(settings.theme(dark: true).id == "solarized-light")
        settings.darkThemeID = "solarized-dark"
        #expect(settings.theme(dark: false).id == "solarized-light")
        #expect(settings.theme(dark: true).id == "solarized-dark")
        settings.themeID = "gone"
        settings.darkThemeID = "also-gone"
        #expect(settings.theme(dark: false).id == "system")
        #expect(settings.theme(dark: true).id == "system")
    }

    @Test func normalizationAppliesEveryRule() {
        let odd = TerminalSettings(themeID: "nope", darkThemeID: "nope", fontFamily: "   ", fontSize: 99, cursor: .bar)
        let fixed = odd.normalized()
        #expect(fixed.themeID == "system")
        #expect(fixed.darkThemeID == nil)
        #expect(fixed.fontFamily == nil)
        #expect(fixed.fontSize == 36)
        #expect(fixed.cursor == .bar)
        #expect(TerminalSettings.validSize(3) == 8)
        #expect(TerminalSettings.validSize(13.4) == 13)
        #expect(TerminalSettings.validSize(.nan) == 12)
        #expect(TerminalSettings.validSize(.infinity) == 12)
        #expect(TerminalSettings(fontFamily: String(repeating: "x", count: 201)).normalized().fontFamily == nil)
        #expect(TerminalSettings(fontFamily: " Menlo ").normalized().fontFamily == "Menlo")
    }

    // MARK: Store

    @Test func emptyStoreReadsDefaults() {
        #expect(TerminalSettingsStore.load(from: MemoryStore()) == .defaults)
    }

    @Test func badValuesReadAsDefaults() {
        let store = MemoryStore()
        store.values = [
            "TerminalTheme": "does-not-exist", "TerminalDarkTheme": 42, "TerminalFontFamily": "",
            "TerminalFontSize": "large", "TerminalCursorStyle": "blinking", "TerminalBoldAsBright": "yes",
        ]
        #expect(TerminalSettingsStore.load(from: store) == .defaults)
        store.values = ["TerminalFontSize": true, "TerminalBoldAsBright": 0]
        #expect(TerminalSettingsStore.load(from: store) == .defaults)
        store.values = ["TerminalFontSize": 500]
        #expect(TerminalSettingsStore.load(from: store).fontSize == 36)
        store.values = ["TerminalFontSize": 14.6]
        #expect(TerminalSettingsStore.load(from: store).fontSize == 15)
    }

    @Test func savingDefaultsWritesNothing() {
        let store = MemoryStore()
        TerminalSettingsStore.save(.defaults, to: store)
        #expect(store.values.isEmpty)
        #expect(store.writes == 0)
    }

    @Test func saveWritesOnlyTheListedKeysAndRoundTrips() {
        let store = MemoryStore()
        let settings = TerminalSettings(themeID: "nord", darkThemeID: "dracula", fontFamily: "Menlo", fontSize: 14,
                                        cursor: .underline, boldAsBright: false)
        TerminalSettingsStore.save(settings, to: store)
        #expect(Set(store.values.keys) == Set(TerminalSettingsStore.keys))
        #expect(TerminalSettingsStore.keys.count == 6)
        #expect(store.values["TerminalTheme"] as? String == "nord")
        #expect(store.values["TerminalDarkTheme"] as? String == "dracula")
        #expect(store.values["TerminalFontFamily"] as? String == "Menlo")
        #expect(store.values["TerminalFontSize"] as? Double == 14)
        #expect(store.values["TerminalCursorStyle"] as? String == "underline")
        #expect(store.values["TerminalBoldAsBright"] as? Bool == false)
        #expect(TerminalSettingsStore.load(from: store) == settings)
    }

    @Test func settingBackToDefaultRemovesTheKey() {
        let store = MemoryStore()
        var settings = TerminalSettings(themeID: "pro", fontSize: 16)
        TerminalSettingsStore.save(settings, to: store)
        #expect(Set(store.values.keys) == ["TerminalTheme", "TerminalFontSize"])
        settings.fontSize = 12
        TerminalSettingsStore.save(settings, to: store)
        #expect(Set(store.values.keys) == ["TerminalTheme"])
        settings.themeID = "system"
        TerminalSettingsStore.save(settings, to: store)
        #expect(store.values.isEmpty)
    }

    @Test func unchangedSaveDoesNotWrite() {
        let store = MemoryStore()
        let settings = TerminalSettings(themeID: "pro", cursor: .bar)
        TerminalSettingsStore.save(settings, to: store)
        let writes = store.writes
        TerminalSettingsStore.save(settings, to: store)
        #expect(store.writes == writes)
    }

    @Test func invalidSettingsAreSavedNormalized() {
        let store = MemoryStore()
        TerminalSettingsStore.save(TerminalSettings(themeID: "nope", fontSize: 1), to: store)
        #expect(Set(store.values.keys) == ["TerminalFontSize"])
        #expect(store.values["TerminalFontSize"] as? Double == 8)
    }

    @Test func restoreDefaultsRemovesEverything() {
        let store = MemoryStore()
        store.values["Unrelated"] = "kept"
        TerminalSettingsStore.save(TerminalSettings(themeID: "nord", darkThemeID: "pro", fontFamily: "Menlo", fontSize: 20,
                                                    cursor: .bar, boldAsBright: false), to: store)
        TerminalSettingsStore.restoreDefaults(in: store)
        #expect(store.values.keys.sorted() == ["Unrelated"])
        #expect(TerminalSettingsStore.load(from: store) == .defaults)
    }

    // MARK: Preview

    @Test func previewSampleShowsPromptListingAndGrid() {
        let sample = ThemePreview.sample()
        for code in Array(40...47) + Array(100...107) {
            #expect(sample.contains("\u{1B}[\(code)m"), "\(code)")
        }
        #expect(sample.contains("ls -G"))
        #expect(sample.contains("\u{1B}[1;31m"))
        #expect(sample.hasSuffix(" % "))
        #expect(!sample.replacingOccurrences(of: "\r\n", with: "").contains("\n"))
    }
}
