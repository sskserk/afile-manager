import Foundation
import Testing
@testable import BrowserCore

/// 050 T016: changing archives by one checked rewrite (FR-060–FR-064, FR-080–FR-085).
@Suite("Archive rewrite")
struct ArchiveRewriteTests {
    static let writable: [ArchiveFormat] = [.zip, .sevenZip, .tar]

    func names(_ url: URL, password: String? = nil) throws -> Set<String> {
        Set(try ArchiveReader.list(url, password: password.map(ArchiveSecret.init)).items.filter { !$0.isFolder }.map(\.path))
    }

    @Test("Add, rename, delete and new folder keep everything else", arguments: writable)
    func changes(_ format: ArchiveFormat) throws {
        let f = try ArchiveFixtures()
        let archive = try f.make(format)
        var listing = try ArchiveReader.list(archive)
        let extra = try f.tree.file("extra.txt", bytes: 300)
        let added = try ArchiveChanges.add(listing, sources: ArchiveScanner.sources([extra]), into: "photos", rule: .ask)
        _ = try ArchiveWriter.rewrite(listing, items: added, oldPassword: nil, newPassword: nil)
        #expect(try names(archive).contains("photos/extra.txt"))
        listing = try ArchiveReader.list(archive)
        _ = try ArchiveWriter.rewrite(listing, items: try ArchiveChanges.rename(listing, path: "photos", to: "pictures"),
                                      oldPassword: nil, newPassword: nil)
        listing = try ArchiveReader.list(archive)
        #expect(listing.item(at: "pictures/deep/notes.md") != nil)
        #expect(listing.item(at: "photos/IMG_0412.jpg") == nil)
        _ = try ArchiveWriter.rewrite(listing, items: ArchiveChanges.delete(listing, paths: ["hello.txt"]),
                                      oldPassword: nil, newPassword: nil)
        listing = try ArchiveReader.list(archive)
        #expect(listing.item(at: "hello.txt") == nil)
        _ = try ArchiveWriter.rewrite(listing, items: try ArchiveChanges.makeFolder(listing, in: "", name: "New"),
                                      oldPassword: nil, newPassword: nil)
        listing = try ArchiveReader.list(archive)
        #expect(listing.isFolder("New"))
        // The data of kept entries is unchanged.
        let target = try f.tree.folder("x")
        _ = try ArchiveExtractor.run(ExtractPlan.whole(listing, destination: target, into: .straight), password: nil)
        #expect(FileManager.default.contents(atPath: target.appending(path: "pictures/IMG_0412.jpg").path)
                == FileManager.default.contents(atPath: f.sources.appending(path: "photos/IMG_0412.jpg").path))
        // No temporary file left next to it.
        #expect(!(try FileManager.default.contentsOfDirectory(atPath: f.out.path)).contains { $0.hasPrefix(".afm-") })
    }

    @Test("A failed or stopped rewrite leaves the old archive as it was")
    func failureKeepsOld() throws {
        let f = try ArchiveFixtures()
        let archive = try f.make(.zip)
        let before = try Data(contentsOf: archive)
        let listing = try ArchiveReader.list(archive)
        let stop = ArchiveStop()
        stop.stop()
        #expect(throws: ArchiveError.stopped) {
            try ArchiveWriter.rewrite(listing, items: ArchiveChanges.delete(listing, paths: ["hello.txt"]),
                                      oldPassword: nil, newPassword: nil, stop: stop)
        }
        #expect(try Data(contentsOf: archive) == before)
        #expect(throws: ArchiveError.self) {
            try ArchiveWriter.rewrite(listing, items: ArchiveChanges.keepAll(listing), oldPassword: nil, newPassword: nil,
                                      available: { _ in 5 })
        }
        #expect(try Data(contentsOf: archive) == before)
        #expect(!(try FileManager.default.contentsOfDirectory(atPath: f.out.path)).contains { $0.hasPrefix(".afm-") })
    }

    @Test("A compressed tar is not changed in place (offered as archiving again)")
    func compressedTar() throws {
        let f = try ArchiveFixtures()
        let listing = try ArchiveReader.list(try f.make(.tarGz))
        #expect(throws: ArchiveError.refused(ArchiveText.compressedTar)) {
            try ArchiveWriter.rewrite(listing, items: ArchiveChanges.keepAll(listing), oldPassword: nil, newPassword: nil)
        }
        #expect(ArchiveCapabilities.offersArchiveAgain(format: .tarGz, state: listing.state))
    }

    @Test("Read-only kinds refuse changes with the reason", arguments: [
        "test_read_format_rar.rar", "test_read_format_rar5_compressed.rar",
    ])
    func refused(_ name: String) throws {
        let listing = try ArchiveReader.list(ArchiveFixtures.keptFixture(name))
        #expect(throws: ArchiveError.self) {
            try ArchiveWriter.rewrite(listing, items: ArchiveChanges.keepAll(listing), oldPassword: nil, newPassword: nil)
        }
    }

    @Test("Set, change and remove a password", arguments: [ArchiveFormat.zip, .sevenZip])
    func passwords(_ format: ArchiveFormat) throws {
        let f = try ArchiveFixtures()
        let archive = try f.make(format)
        var listing = try ArchiveReader.list(archive)
        #expect(!listing.isProtected)
        _ = try ArchiveWriter.rewrite(listing, items: ArchiveChanges.keepAll(listing), oldPassword: nil,
                                      newPassword: ArchiveSecret("first"))
        listing = try ArchiveReader.list(archive)
        #expect(listing.isProtected)
        #expect(ArchiveReader.passwordWorks(listing, password: ArchiveSecret("first")))
        _ = try ArchiveWriter.rewrite(listing, items: ArchiveChanges.keepAll(listing), oldPassword: ArchiveSecret("first"),
                                      newPassword: ArchiveSecret("second"))
        listing = try ArchiveReader.list(archive)
        #expect(!ArchiveReader.passwordWorks(listing, password: ArchiveSecret("first")))
        #expect(ArchiveReader.passwordWorks(listing, password: ArchiveSecret("second")))
        _ = try ArchiveWriter.rewrite(listing, items: ArchiveChanges.keepAll(listing), oldPassword: ArchiveSecret("second"),
                                      newPassword: nil)
        listing = try ArchiveReader.list(archive)
        #expect(!listing.isProtected)
        let target = try f.tree.folder("x")
        let report = try ArchiveExtractor.run(ExtractPlan.whole(listing, destination: target, into: .straight), password: nil)
        #expect(report.complete)
        #expect(FileManager.default.contents(atPath: target.appending(path: "hello.txt").path) == Data(ArchiveFixtures.helloText.utf8))
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: target.appending(path: "link").path)) == "hello.txt")
    }

    @Test("7z: hide names afterwards")
    func hideNamesLater() throws {
        let f = try ArchiveFixtures()
        let archive = try f.make(.sevenZip, password: "pw")
        let listing = try ArchiveReader.list(archive, password: ArchiveSecret("pw"))
        var options = ArchiveWriteOptions(format: .sevenZip)
        options.hideNames = true
        _ = try ArchiveWriter.rewrite(listing, items: ArchiveChanges.keepAll(listing), options: options,
                                      oldPassword: ArchiveSecret("pw"), newPassword: ArchiveSecret("pw"))
        #expect(throws: ArchiveError.needsPassword) { try ArchiveReader.list(archive) }
    }

    @Test("A name that exists in the archive: ask, keep both, skip")
    func addClash() throws {
        let f = try ArchiveFixtures()
        let archive = try f.make(.zip)
        let listing = try ArchiveReader.list(archive)
        let other = try f.tree.folder("other")
        try "new".write(to: other.appending(path: "hello.txt"), atomically: false, encoding: .utf8)
        let sources = try ArchiveScanner.sources([other.appending(path: "hello.txt")])
        let both = try ArchiveChanges.add(listing, sources: sources, into: "", rule: .keepBoth)
        #expect(both.contains { if case .add(let s) = $0 { s.path == "hello (1).txt" } else { false } })
        let skipped = try ArchiveChanges.add(listing, sources: sources, into: "", rule: .skip)
        #expect(skipped.count == listing.items.count)
        var asked = 0
        let replaced = try ArchiveChanges.add(listing, sources: sources, into: "", rule: .ask) { _ in asked += 1; return .overwrite }
        #expect(asked == 1)
        #expect(replaced.count == listing.items.count)
    }

    @Test("Leave out Mac extras when archiving")
    func leaveOut() throws {
        let f = try ArchiveFixtures()
        try f.tree.file(".DS_Store", bytes: 10, in: "src/photos")
        let sources = try f.scanned(leaveOut: LeaveOut.defaultPatterns)
        #expect(!sources.contains { $0.path.hasSuffix(".DS_Store") })
        #expect(try f.scanned().contains { $0.path.hasSuffix(".DS_Store") })
    }

    @Test("Create refuses a name that exists")
    func createRefuses() throws {
        let f = try ArchiveFixtures()
        let archive = try f.make(.zip, name: "same.zip")
        #expect(throws: ArchiveError.self) { _ = try f.make(.zip, name: "same.zip") }
        #expect(FileManager.default.fileExists(atPath: archive.path))
    }
}
