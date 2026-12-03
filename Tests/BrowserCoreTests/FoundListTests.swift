import Foundation
import Testing
@testable import BrowserCore

/// 029: the Found list a Found tab holds (FR-022, FR-023, FR-028).
@Suite struct FoundListTests {
    static let root = URL(filePath: "/p/school", directoryHint: .isDirectory)
    static let home = URL(filePath: "/p", directoryHint: .isDirectory)

    static func item(_ path: String, _ kind: EntryKind = .file) -> FoundItem {
        let node = FindNode(path: path, name: (path as NSString).lastPathComponent, kind: kind, size: kind.isFolderLike ? nil : 3)
        return FoundItem(node: node, displayRoot: root, home: home)
    }

    static func list(_ items: [FoundItem], state: FindState = .complete, masks: String = "*.json; deploy*") -> FoundList {
        let roots = FindRoots(roots: [root], displayRoot: root, recursive: true, crossDevices: false)
        let folders = items.count { $0.entry.kind.isFolderLike }
        return FoundList(query: FindQuery(masks: masks), roots: roots, items: items,
                         summary: FindSummary(state: state, foldersFound: folders, filesFound: items.count - folders))
    }

    @Test func titleUsesTheMasksAsTyped() {
        let list = Self.list([])
        #expect(list.title == "Found: *.json; deploy*")
        #expect(Self.list([], masks: "").title == "Found: *")
    }

    @Test func infoLineCountsAndState() {
        let items = [Self.item("/p/school/backend/deploy", .folder), Self.item("/p/school/a.json")]
        #expect(Self.list(items).infoLine(home: Self.home) == "1 folder, 1 file in ~/school")
        #expect(Self.list(items, state: .stopped).infoLine(home: Self.home) == "1 folder, 1 file in ~/school · stopped")
        let capped = Self.list(items, state: .capped).infoLine(home: Self.home)
        #expect(capped.hasPrefix("1 folder, 1 file in ~/school · first"))
    }

    @Test func relativeFolders() {
        #expect(Self.item("/p/school/a.json").relativeFolder == "./")
        #expect(Self.item("/p/school/backend/deploy/s.json").relativeFolder == "backend/deploy/")
        #expect(Self.item("/p/school/backend/deploy/s.json").entry.identity == "backend/deploy/s.json")
        #expect(FoundItem.relativeFolder(of: "/p/elsewhere", displayRoot: Self.root, home: Self.home) == "~/elsewhere/")
        #expect(FoundItem.relativeFolder(of: "/opt/x", displayRoot: nil, home: Self.home) == "/opt/x/")
        #expect(FoundItem.relativeFolder(of: "/", displayRoot: nil, home: Self.home) == "/")
        let list = Self.list([Self.item("/p/school/backend/x.txt")])
        #expect(list.relativeFolder(of: URL(filePath: "/p/school/backend/x.txt")) == "backend/")
    }

    @Test func removingMissingDropsGoneItemsAndBumpsTheRevision() {
        let items = [Self.item("/p/school/a.json"), Self.item("/p/school/b", .folder), Self.item("/p/school/c.json")]
        let list = Self.list(items)
        let same = list.removingMissing { url in items.first { $0.entry.url == url }?.entry }
        #expect(same.revision == list.revision)
        #expect(same == list)
        let pruned = list.removingMissing { url in url.lastPathComponent == "c.json" ? nil
            : items.first { $0.entry.url == url }?.entry }
        #expect(pruned.items.map(\.entry.name) == ["a.json", "b"])
        #expect(pruned.revision == list.revision + 1)
        #expect(pruned != list)
        #expect(pruned.id == list.id)
        #expect(pruned.summary.filesFound == 1)
        #expect(pruned.summary.foldersFound == 1)
        // Refreshed entries keep their identity.
        #expect(pruned.items[0].entry.identity == "./a.json")
    }

    @Test func equalityIsByIdAndRevisionOnly() {
        let a = Self.list([Self.item("/p/school/a.json")])
        let b = a.replacing(items: [], summary: FindSummary(state: .complete))
        #expect(a != b)
        #expect(b.id == a.id)
        #expect(b.revision == a.revision + 1)
    }

    @Test func liveEntryReadsMetadataOnly() throws {
        let tree = try TempTree()
        let file = try tree.file("a.txt", bytes: 5)
        let entry = try #require(FoundList.liveEntry(file))
        #expect(entry.size == 5)
        #expect(entry.kind == .file)
        #expect(FoundList.liveEntry(tree.root.appending(path: "gone")) == nil)
    }
}
