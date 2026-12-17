import Foundation
import Testing
@testable import BrowserCore

/// T040 / FR-100–FR-102: Settings › Archives keys and defaults (spec table), saved only when not the default.
@Suite struct ArchiveSettingsTests {
    @Test func defaultsMatchTheSpec() {
        let s = ArchiveSettingsStore.load(from: MemoryStore())
        #expect(s.format == .zip)
        #expect(s.level == .normal)
        #expect(s.naming == .item)
        #expect(s.leaveOut == ".DS_Store, __MACOSX, ._*")
        #expect(s.readBack && s.quickWithoutSheet && !s.solid7z && s.returnOpens && s.showCompressed)
    }

    @Test func keysAreTheListedOnes() {
        #expect(ArchiveSettingsStore.keys == ["ArchiveFormat", "ArchiveCompression", "ArchiveNameAfter", "ArchiveLeaveOut",
                                              "ArchiveReadBack", "ArchiveQuickWithoutSheet", "ArchiveSolid7z",
                                              "ArchiveReturnOpens", "ArchiveShowCompressed"])
    }

    @Test func savingTheDefaultsWritesNothing() {
        let store = MemoryStore()
        ArchiveSettingsStore.save(ArchiveSettings(), to: store)
        #expect(store.values.isEmpty)
        #expect(store.writes == 0)
    }

    @Test func changesRoundTripAndGoBackToNoKey() {
        let store = MemoryStore()
        var s = ArchiveSettings()
        s.format = .sevenZip
        s.level = .best
        s.naming = .folderAndDate
        s.leaveOut = "*.tmp"
        s.readBack = false
        s.quickWithoutSheet = false
        s.solid7z = true
        s.returnOpens = false
        s.showCompressed = false
        ArchiveSettingsStore.save(s, to: store)
        #expect(store.values.count == 9)
        #expect(store.values["ArchiveFormat"] as? String == "sevenZip")
        #expect(ArchiveSettingsStore.load(from: store) == s)
        ArchiveSettingsStore.save(ArchiveSettings(), to: store)
        #expect(store.values.isEmpty)
    }

    @Test func badValuesFallBackToDefaults() {
        let store = MemoryStore()
        store.values = ["ArchiveFormat": "rar", "ArchiveCompression": 3, "ArchiveReadBack": "no", "ArchiveSolid7z": 1]
        #expect(ArchiveSettingsStore.load(from: store) == ArchiveSettings())
    }
}
