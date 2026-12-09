import Foundation
import Testing
@testable import BrowserCore

// 043: the app colour themes and Settings › Appearance's rules.

@Suite struct AppThemesTests {
    @Test func twentyTwoThemesInThreeGroups() {
        let ids = AppThemes.all.map(\.id)
        #expect(ids.count == 22)
        #expect(Set(ids).count == 22)
        #expect(AppThemes.all.filter { $0.group == .light }.count == 7)
        #expect(AppThemes.all.filter { $0.group == .dark }.count == 11)
        #expect(AppThemes.all.filter { $0.group == .retro }.map(\.id) == ["far", "amber", "phosphor", "contrast"])
        // The groups are contiguous, in the pane's order.
        #expect(AppThemes.all.map(\.group.rawValue) == AppThemes.all.map(\.group.rawValue).sorted())
    }

    @Test func systemThemesUseMacOSColours() {
        #expect(AppThemes.theme(id: AppThemes.systemLightID)?.colors == nil)
        #expect(AppThemes.theme(id: AppThemes.systemDarkID)?.colors == nil)
        #expect(AppThemes.all.filter { $0.colors == nil }.count == 2)
    }

    @Test func everyColourIsAnRGBValue() {
        for theme in AppThemes.all {
            guard let c = theme.colors else { continue }
            for value in [c.listBackground, c.listZebra, c.listText, c.listSecondary, c.marked, c.cursor, c.cursorText,
                          c.bar, c.strip, c.row, c.field, c.chip, c.accent] {
                #expect(value <= 0xFFFFFF, "\(theme.id)")
            }
            // The text stands out from its ground.
            #expect(c.listText != c.listBackground && c.cursorText != c.cursor, "\(theme.id)")
        }
    }

    @Test func hybridsKeepTheirBaseWindowWithALightList() throws {
        for (hybrid, base) in [("nordlight", "nord"), ("tokyolight", "tokyo")] {
            let h = try #require(AppThemes.theme(id: hybrid)?.colors)
            let b = try #require(AppThemes.theme(id: base)?.colors)
            #expect(h.listBackground == 0xFFFFFF)
            #expect(h.bar == b.bar && h.row == b.row && h.cursor == b.cursor && h.strip == b.strip)
            #expect(AppThemes.theme(id: hybrid)?.kind == .dark)
            #expect(AppThemes.theme(id: hybrid)?.name.contains(AppThemes.theme(id: base)!.name) == true)
        }
    }

    @Test func retroThemesUseAMonospacedList() {
        #expect(AppThemes.all.filter(\.monospacedList).map(\.id) == ["far", "amber", "phosphor"])
    }

    @Test func popUpChoices() {
        let light = AppThemes.lightChoices.map(\.id)
        let dark = AppThemes.darkChoices.map(\.id)
        #expect(light.first == AppThemes.systemLightID && light.contains("contrast") && !light.contains("nord"))
        #expect(dark.first == AppThemes.systemDarkID && dark.contains("contrast") && dark.contains("far"))
        #expect(!dark.contains("paper"))
    }

    @Test func everyThemeHasAName() {
        for theme in AppThemes.all {
            #expect(!theme.name.isEmpty && !theme.name.hasPrefix("theme."), "\(theme.id)")
        }
    }
}

@Suite struct AppearanceSettingsTests {
    @Test func defaultsAreTodaysLook() {
        let settings = AppearanceSettingsStore.load(from: MemoryStore())
        #expect(settings == .defaults)
        #expect(settings.followsSystem)
        #expect(settings.theme(systemDark: false).id == AppThemes.systemLightID)
        #expect(settings.theme(systemDark: true).id == AppThemes.systemDarkID)
        #expect(settings.forcedKind == nil)
    }

    @Test func unknownValuesReadAsDefaults() {
        let store = MemoryStore()
        store.set("nope", forKey: AppearanceSettingsStore.fixedKey)
        store.set("nord", forKey: AppearanceSettingsStore.lightKey)  // a dark theme in the Light slot
        store.set("paper", forKey: AppearanceSettingsStore.darkKey)  // a light theme in the Dark slot
        store.set("yes", forKey: AppearanceSettingsStore.followsSystemKey)
        #expect(AppearanceSettingsStore.load(from: store) == .defaults)
    }

    @Test func alwaysUsesOneThemeAndForcesItsAppearance() {
        var settings = AppearanceSettings(followsSystem: false, fixedID: "nord")
        #expect(settings.theme(systemDark: false).id == "nord")
        #expect(settings.theme(systemDark: true).id == "nord")
        #expect(settings.forcedKind == .dark)
        settings.fixedID = "paper"
        #expect(settings.forcedKind == .light)
    }

    @Test func picksFollowTheCardsKind() {
        var settings = AppearanceSettings()
        settings.pick("paper", systemDark: true)
        #expect(settings.lightID == "paper" && settings.darkID == AppThemes.systemDarkID)
        settings.pick("tokyolight", systemDark: false)
        #expect(settings.darkID == "tokyolight" && settings.lightID == "paper")
        settings.pick("contrast", systemDark: false)
        #expect(settings.lightID == "contrast")
        settings.pick("contrast", systemDark: true)
        #expect(settings.darkID == "contrast")
        #expect(settings.isChosen("contrast") && !settings.isChosen("paper"))
        settings.followsSystem = false
        settings.pick("amber", systemDark: false)
        #expect(settings.fixedID == "amber" && settings.isChosen("amber") && !settings.isChosen("contrast"))
        settings.pick("nothing", systemDark: false)
        #expect(settings.fixedID == "amber")
    }

    @Test func savesOnlyWhatDiffersFromTheDefaults() {
        let store = MemoryStore()
        var settings = AppearanceSettings()
        AppearanceSettingsStore.save(settings, to: store)
        #expect(AppearanceSettingsStore.keys.allSatisfy { store.object(forKey: $0) == nil })
        settings.followsSystem = false
        settings.fixedID = "dracula"
        settings.darkID = "nord"
        AppearanceSettingsStore.save(settings, to: store)
        #expect(store.object(forKey: AppearanceSettingsStore.followsSystemKey) as? Bool == false)
        #expect(store.object(forKey: AppearanceSettingsStore.fixedKey) as? String == "dracula")
        #expect(store.object(forKey: AppearanceSettingsStore.darkKey) as? String == "nord")
        #expect(store.object(forKey: AppearanceSettingsStore.lightKey) == nil)
        #expect(AppearanceSettingsStore.load(from: store) == settings)
        AppearanceSettingsStore.save(.defaults, to: store)
        #expect(AppearanceSettingsStore.keys.allSatisfy { store.object(forKey: $0) == nil })
    }
}

/// 044: Graphite's lighter cursor bar and stone marked rows.
@Suite struct GraphiteMarksTests {
    @Test func graphitesListColours() throws {
        let c = try #require(AppThemes.theme(id: "graphite")?.colors)
        #expect(c.cursor == 0x737983 && c.cursorText == 0xFFFFFF)
        #expect(c.marked == 0x5A4026 && c.markedRow == 0xEAE3D6 && c.markedOnCursor == 0xF6E3C8)
        #expect(c.accent == 0x4A4F57, "FR-006: the window's accent stays")
    }

    @Test func onlyGraphiteSetsTheNewRoles() {
        let setting = AppThemes.all.filter { $0.colors?.markedRow != nil || $0.colors?.markedOnCursor != nil }
        #expect(setting.map(\.id) == ["graphite"])
    }
}
