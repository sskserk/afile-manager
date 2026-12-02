import Foundation
import Testing
@testable import BrowserCore

@Suite struct DirectoryReaderTests {
    func byName(_ listing: FolderListing) -> [String: Entry] {
        Dictionary(uniqueKeysWithValues: listing.entries.map { ($0.name, $0) })
    }

    @Test func readsKindsSizesAndHiddenFlags() async throws {
        let tree = try TempTree()
        try tree.file("one.txt", bytes: 1)
        try tree.file("k1.bin", bytes: 1000)
        try tree.file(".zshrc", bytes: 3)
        try tree.file("archive.tar.gz")
        try tree.folder("sub")
        try tree.folder("Example.app/Contents")
        let flagged = try tree.file("system-hidden.txt")
        var values = URLResourceValues()
        values.isHidden = true
        var flaggedURL = flagged
        try flaggedURL.setResourceValues(values)
        try tree.link("link-to-folder", to: "sub")
        try tree.link("link-to-file", to: "k1.bin")
        try tree.link("broken-link", to: "nowhere")

        let listing = try await DirectoryReader.read(tree.root)
        let e = byName(listing)
        #expect(e.count == 10)
        #expect(e["one.txt"]?.kind == .file)
        #expect(e["one.txt"]?.size == 1)
        #expect(e["one.txt"]?.modified != nil)
        #expect(e["k1.bin"]?.size == 1000)
        #expect(e[".zshrc"]?.isHidden == true)
        #expect(e[".zshrc"]?.ext == "")
        #expect(e["system-hidden.txt"]?.isHidden == true)
        #expect(e["one.txt"]?.isHidden == false)
        #expect(e["archive.tar.gz"]?.ext == "tar.gz")
        #expect(e["sub"]?.kind == .folder)
        #expect(e["sub"]?.size == nil)
        #expect(e["Example.app"]?.kind == .package)
        #expect(e["Example.app"]?.ext == "app")
        #expect(e["link-to-folder"]?.kind == .linkToFolder)
        #expect(e["link-to-folder"]?.url.path == tree.root.appending(path: "link-to-folder").path)
        #expect(e["link-to-file"]?.kind == .linkToFile)
        #expect(e["link-to-file"]?.size == 1000)
        #expect(e["broken-link"]?.kind == .brokenLink)
        #expect(e["broken-link"]?.size == nil)
        #expect(listing.parent?.path == tree.root.deletingLastPathComponent().path)
    }

    @Test func linkToFolderCanBeReadThroughTheLinkPath() async throws {
        let tree = try TempTree()
        try tree.folder("real")
        try tree.file("inside.txt", in: "real")
        try tree.link("via", to: "real")
        let via = tree.root.appending(path: "via", directoryHint: .isDirectory)
        let listing = try await DirectoryReader.read(via)
        #expect(listing.entries.map(\.name) == ["inside.txt"])
        #expect(listing.parent?.standardizedFileURL.path == tree.root.standardizedFileURL.path)
        #expect(listing.entries[0].url.path.hasPrefix(via.path))
    }

    @Test func errors() async throws {
        let tree = try TempTree()
        let locked = try tree.folder("locked")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
        await #expect(throws: ListingError.noPermission) { try await DirectoryReader.read(locked) }
        await #expect(throws: ListingError.notFound) {
            try await DirectoryReader.read(tree.root.appending(path: "missing"))
        }
        let file = try tree.file("plain.txt")
        await #expect(throws: ListingError.notAFolder) { try await DirectoryReader.read(file) }
        #expect(ListingError.noPermission.message(folderName: "locked") == "Can’t open “locked”: no permission.")
    }

    @Test func emptyFolder() async throws {
        let tree = try TempTree()
        let listing = try await DirectoryReader.read(tree.root)
        #expect(listing.entries.isEmpty)
        #expect(listing.rows(showHidden: false, sort: .default).names == [".."])
    }

    /// FR-033 / SC-008: reading changes nothing on disk.
    @Test func readingDoesNotChangeTheTree() async throws {
        let tree = try TempTree()
        try tree.file("a.txt", bytes: 10)
        try tree.folder("sub")
        try tree.file("b.txt", bytes: 5, in: "sub")
        func snapshot() throws -> [String] {
            let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
            let items = FileManager.default.enumerator(at: tree.root, includingPropertiesForKeys: keys)!
            return try items.compactMap { $0 as? URL }.map { url in
                let v = try url.resourceValues(forKeys: Set(keys))
                return "\(url.path) \(v.fileSize ?? -1) \(v.contentModificationDate?.timeIntervalSince1970 ?? 0)"
            }.sorted()
        }
        let before = try snapshot()
        _ = try await DirectoryReader.read(tree.root)
        _ = try await DirectoryReader.read(tree.root.appending(path: "sub"))
        #expect(try snapshot() == before)
    }
}
