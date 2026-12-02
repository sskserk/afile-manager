import Foundation
import Testing
@testable import BrowserCore

/// 025: Show file extensions in names — the Name column's text and the one preference behind it.
@Suite struct ShowExtensionsTests {
    @Test(arguments: [
        ("docker-compose.yaml", EntryKind.file, "docker-compose", "docker-compose.yaml"),
        (".env.example", .file, ".env", ".env.example"),
        (".zshrc", .file, ".zshrc", ".zshrc"),
        ("archive.tar.gz", .file, "archive", "archive.tar.gz"),
        ("noext", .file, "noext", "noext"),
        ("trailing.", .file, "trailing.", "trailing."),
        ("notes.md", .linkToFile, "notes", "notes.md"),
        ("gone.txt", .brokenLink, "gone", "gone.txt"),
        ("Example.app", .package, "Example", "Example.app"),
        ("my.folder", .folder, "my.folder", "my.folder"),
        ("photos.2024", .linkToFolder, "photos.2024", "photos.2024"),
    ])
    func visibleName(name: String, kind: EntryKind, off: String, on: String) {
        let item = Entry(url: URL(filePath: "/tmp/\(name)"), name: name, kind: kind,
                         size: nil, modified: nil, isHidden: false)
        #expect(NameRules.visibleName(of: item, showingExtensions: false) == off)
        #expect(NameRules.visibleName(of: item, showingExtensions: true) == on)
    }

    @Test func extColumnIsTheSameEitherWay() {
        let item = Entry(url: URL(filePath: "/tmp/docker-compose.yaml"), name: "docker-compose.yaml",
                         kind: .file, size: 1, modified: nil, isHidden: false)
        // The Ext column and sorting read `ext` / `name`, which the setting never changes.
        #expect(item.ext == "yaml")
        #expect(item.name == "docker-compose.yaml")
    }

    @Test func sortingDoesNotDependOnTheSetting() {
        let names = ["b.txt", "a.yaml", ".env.example", "c"]
        let entries = names.map { Entry(url: URL(filePath: "/tmp/\($0)"), name: $0, kind: .file,
                                        size: 1, modified: nil, isHidden: false) }
        let byExt = Sorting.sorted(entries, by: SortOrder(column: .ext, ascending: true)).map(\.name)
        let byName = Sorting.sorted(entries, by: SortOrder(column: .name, ascending: true)).map(\.name)
        #expect(byExt == ["c", ".env.example", "b.txt", "a.yaml"])
        #expect(byName == [".env.example", "a.yaml", "b.txt", "c"])
    }

    @Test func preferenceDefaultsToOffAndStoresOnlyOn() {
        let store = MemoryStore()
        #expect(!GeneralSettingsStore.showFileExtensions(in: store))
        GeneralSettingsStore.setShowFileExtensions(false, in: store)
        #expect(store.writes == 0)
        GeneralSettingsStore.setShowFileExtensions(true, in: store)
        #expect(GeneralSettingsStore.showFileExtensions(in: store))
        #expect(store.values[GeneralSettingsStore.showFileExtensionsKey] as? Bool == true)
        GeneralSettingsStore.setShowFileExtensions(true, in: store)
        #expect(store.writes == 1)
        GeneralSettingsStore.setShowFileExtensions(false, in: store)
        #expect(store.values[GeneralSettingsStore.showFileExtensionsKey] == nil)
        #expect(GeneralSettingsStore.keys.contains(GeneralSettingsStore.showFileExtensionsKey))
    }

    @Test func invalidValuesReadAsOff() {
        let store = MemoryStore()
        for value: Any in [1, "true", "YES", 1.0] {
            store.values[GeneralSettingsStore.showFileExtensionsKey] = value
            #expect(!GeneralSettingsStore.showFileExtensions(in: store))
        }
        store.values[GeneralSettingsStore.showFileExtensionsKey] = true
        #expect(GeneralSettingsStore.showFileExtensions(in: store))
    }
}
