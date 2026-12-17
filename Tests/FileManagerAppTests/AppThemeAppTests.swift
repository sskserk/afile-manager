import AppKit
import BrowserCore
import Testing
@testable import FileManagerApp

/// A private preference store: these tests never touch the user's real defaults.
private final class ThemeStore: PreferenceStore {
    var values: [String: Any] = [:]
    func object(forKey defaultName: String) -> Any? { values[defaultName] }
    func set(_ value: Any?, forKey defaultName: String) { values[defaultName] = value }
    func removeObject(forKey defaultName: String) { values[defaultName] = nil }
}

/// 043: the app colour themes in AppKit, and Settings › Appearance.
@Suite("App themes", .serialized) @MainActor
struct AppThemeAppTests {
    init() { TestApp.start() }

    private let light = NSAppearance(named: .aqua)!
    private let dark = NSAppearance(named: .darkAqua)!

    private func resolved(_ color: NSColor, _ appearance: NSAppearance) -> NSColor? {
        var result: NSColor?
        appearance.performAsCurrentDrawingAppearance { result = color.usingColorSpace(.sRGB) }
        return result
    }

    /// Back to the defaults (System Light / Dark, Follow macOS) after a test that applied a theme.
    private func reset() { Theme.apply(from: ThemeStore(), force: true) }

    /// FR-002: System Light / Dark are today's macOS colours.
    @Test func systemThemesKeepMacOSColours() {
        reset()
        for appearance in [light, dark] {
            #expect(resolved(Theme.listText, appearance) == resolved(.labelColor, appearance))
            #expect(resolved(Theme.bar, appearance) == resolved(.windowBackgroundColor, appearance))
            #expect(resolved(Theme.accent, appearance) == resolved(.controlAccentColor, appearance))
            #expect(Theme.cursor(for: appearance) == nil)
        }
        #expect(NSApp.appearance == nil)
    }

    /// FR-003, FR-012: Follow macOS resolves each appearance to its own theme; Always forces the theme's appearance.
    @Test func themesResolvePerAppearance() throws {
        defer { reset() }
        let store = ThemeStore()
        AppearanceSettingsStore.save(AppearanceSettings(lightID: "solarized", darkID: "nord"), to: store)
        Theme.apply(from: store)
        let nord = try #require(AppThemes.theme(id: "nord")?.colors)
        let solarized = try #require(AppThemes.theme(id: "solarized")?.colors)
        #expect(resolved(Theme.listBackground, dark) == Theme.hex(nord.listBackground))
        #expect(resolved(Theme.listBackground, light) == Theme.hex(solarized.listBackground))
        #expect(Theme.cursor(for: dark) == Theme.hex(nord.cursor))
        #expect(NSApp.appearance == nil)

        AppearanceSettingsStore.save(AppearanceSettings(followsSystem: false, fixedID: "amber"), to: store)
        Theme.apply(from: store)
        #expect(NSApp.appearance?.name == .darkAqua)
        #expect(Theme.listFont(size: 13, weight: .regular, for: dark).isFixedPitch)
        #expect(Theme.listFont(size: 13, weight: .regular, for: light).isFixedPitch, "Always: one theme in both")
        reset()
        #expect(!Theme.listFont(size: 13, weight: .regular, for: dark).isFixedPitch)
    }

    /// FR-010, FR-015: the pane lists every theme as a card; a click saves and applies; the cards read as radios.
    @Test func appearancePane() {
        defer { reset() }
        let store = ThemeStore()
        let pane = AppearanceSettingsViewController(store: store)
        _ = pane.view
        #expect(pane.cards.map(\.theme.id) == AppThemes.all.map(\.id))
        #expect(pane.cards.allSatisfy { $0.accessibilityRole() == .radioButton && $0.accessibilityLabel() == $0.theme.name })
        #expect(pane.cards.filter(\.chosen).map(\.theme.id) == [AppThemes.systemLightID, AppThemes.systemDarkID])
        #expect(pane.followRadio.state == .on && pane.lightPopup.isEnabled)

        let paper = pane.cards.first { $0.theme.id == "paper" }!
        pane.cardClicked(paper)
        #expect(store.values[AppearanceSettingsStore.lightKey] as? String == "paper")
        #expect(paper.chosen && Theme.settings.lightID == "paper")

        pane.fixedRadio.performClick(nil)
        #expect(store.values[AppearanceSettingsStore.followsSystemKey] as? Bool == false)
        #expect(!pane.lightPopup.isEnabled && !pane.darkPopup.isEnabled)
        let dracula = pane.cards.first { $0.theme.id == "dracula" }!
        pane.cardClicked(dracula)
        #expect(store.values[AppearanceSettingsStore.fixedKey] as? String == "dracula")
        #expect(pane.cards.filter(\.chosen).map(\.theme.id) == ["dracula"])
        #expect(NSApp.appearance?.name == .darkAqua)
        let missing = TooltipAudit.missing(in: pane.view)
        #expect(missing.isEmpty, "Settings › Appearance: \(missing)")
    }

    /// 044: Graphite's marked rows have their own background and name colour on the bar; other themes keep the tint.
    @Test func graphiteMarkedRows() {
        defer { reset() }
        let store = ThemeStore()
        AppearanceSettingsStore.save(AppearanceSettings(followsSystem: false, fixedID: "graphite"), to: store)
        Theme.apply(from: store)
        #expect(resolved(Theme.markedTint, light) == Theme.hex(0xEAE3D6))
        #expect(resolved(Theme.markedOnCursor, light) == Theme.hex(0xF6E3C8))
        #expect(resolved(Theme.marked, light) == Theme.hex(0x5A4026))
        #expect(Theme.cursor(for: light) == Theme.hex(0x737983))

        AppearanceSettingsStore.save(AppearanceSettings(followsSystem: false, fixedID: "paper"), to: store)
        Theme.apply(from: store)
        let paper = AppThemes.theme(id: "paper")!.colors!
        #expect(resolved(Theme.markedTint, light) == resolved(Theme.hex(paper.marked).withAlphaComponent(0.16), light))
    }

    /// FR-016: the Settings window opens on Appearance, between General and Terminal.
    @Test func settingsWindowHasTheAppearancePane() {
        #expect(SettingsPane.allCases == [.general, .appearance, .terminal, .archives])
    }
}
