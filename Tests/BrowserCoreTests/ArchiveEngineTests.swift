import Foundation
import Testing
@testable import BrowserCore

/// 050 T011–T014: both engines, every creatable format round trip, the kept RAR / 7-Zip samples, passwords.
@Suite("Archive engines")
struct ArchiveEngineTests {
    static let creatable: [ArchiveFormat] = [.zip, .sevenZip, .tarGz, .tarXz, .tarZst, .tar]

    func extractAll(_ url: URL, password: String? = nil, into folder: URL) throws -> ExtractReport {
        let secret = password.map(ArchiveSecret.init)
        let listing = try ArchiveReader.list(url, password: secret)
        let plan = ExtractPlan.whole(listing, destination: folder, into: .straight)
        return try ArchiveExtractor.run(plan, password: secret)
    }

    @Test("Every creatable format round trips names, data, folders and links", arguments: creatable)
    func roundTrip(_ format: ArchiveFormat) throws {
        let f = try ArchiveFixtures()
        let archive = try f.make(format)
        let listing = try ArchiveReader.list(archive)
        #expect(listing.format == format)
        let paths = Set(listing.items.map(\.path))
        for expected in ["hello.txt", "photos/IMG_0412.jpg", "photos/deep/notes.md", "link"] { #expect(paths.contains(expected)) }
        #expect(listing.isFolder("empty"))
        let out = try f.tree.folder("x-\(format.rawValue)")
        let report = try extractAll(archive, into: out)
        #expect(report.complete)
        let original = ArchiveFixtures.contents(of: f.sources)
        let back = ArchiveFixtures.contents(of: out)
        #expect(back["hello.txt"] == original["hello.txt"])
        #expect(back["photos/IMG_0412.jpg"] == original["photos/IMG_0412.jpg"])
        #expect(back["photos/deep/notes.md"] == original["photos/deep/notes.md"])
        #expect(back["link"] == Data("→ hello.txt".utf8))
        #expect(back["empty/"] != nil)
        // FR-045: dates and permissions.
        let attributes = try FileManager.default.attributesOfItem(atPath: out.appending(path: "hello.txt").path)
        #expect(Int((attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0) == 1_700_000_000)
        #expect((attributes[.posixPermissions] as? Int) == 0o640)
    }

    @Test("Levels: Store makes the biggest, Best the smallest (zip and 7z)", arguments: [ArchiveFormat.zip, .sevenZip])
    func levels(_ format: ArchiveFormat) throws {
        let f = try ArchiveFixtures()
        let store = try f.make(format, level: .store)
        let best = try f.make(format, level: .best)
        let size = { (u: URL) in (try? FileManager.default.attributesOfItem(atPath: u.path)[.size] as? Int64) ?? 0 }
        #expect(size(store) > size(best))
    }

    @Test("ZIP and 7z with a password: needs it, refuses a wrong one, opens with the right one",
          arguments: [(ArchiveFormat.zip, ArchiveEncryption.aes256), (.zip, .zipCrypto), (.sevenZip, .aes256)])
    func passwords(_ format: ArchiveFormat, _ encryption: ArchiveEncryption) throws {
        let f = try ArchiveFixtures()
        let archive = try f.make(format, password: ArchiveFixtures.password, encryption: encryption)
        let listing = try ArchiveReader.list(archive)
        #expect(listing.isProtected)
        #expect(!ArchiveReader.passwordWorks(listing, password: ArchiveSecret("nope")))
        #expect(ArchiveReader.passwordWorks(listing, password: ArchiveSecret(ArchiveFixtures.password)))
        let out = try f.tree.folder("pw")
        #expect(throws: ArchiveError.wrongPassword) { try extractAll(archive, password: "nope", into: out) }
        let report = try extractAll(archive, password: ArchiveFixtures.password, into: out)
        #expect(report.complete)
        #expect(FileManager.default.contents(atPath: out.appending(path: "hello.txt").path) == Data(ArchiveFixtures.helloText.utf8))
    }

    @Test("7z with hidden names lists nothing without the password")
    func hiddenNames() throws {
        let f = try ArchiveFixtures()
        let archive = try f.make(.sevenZip, password: ArchiveFixtures.password, hideNames: true)
        #expect(throws: ArchiveError.needsPassword) { try ArchiveReader.list(archive) }
        #expect(throws: ArchiveError.wrongPassword) { try ArchiveReader.list(archive, password: ArchiveSecret("nope")) }
        let listing = try ArchiveReader.list(archive, password: ArchiveSecret(ArchiveFixtures.password))
        #expect(listing.namesHidden)
        #expect(listing.item(at: "hello.txt") != nil)
    }

    @Test("Split 7z: parts of the chosen size, opened from the first part")
    func split() throws {
        let f = try ArchiveFixtures()
        let first = try f.make(.sevenZip, name: "big.7z", level: .store, split: 64 * 1024)
        #expect(first.lastPathComponent == "big.7z.001")
        let parts = SplitParts.parts(first: first)
        #expect(parts.count >= 3)
        let listing = try ArchiveReader.list(first)
        #expect(listing.format == .sevenZipSplit)
        let out = try f.tree.folder("split")
        let report = try extractAll(first, into: out)
        #expect(report.complete)
        #expect(FileManager.default.contents(atPath: out.appending(path: "photos/IMG_0412.jpg").path)
                == FileManager.default.contents(atPath: f.sources.appending(path: "photos/IMG_0412.jpg").path))
    }

    @Test("7-Zip's own archives open (SC-005)")
    func sevenZipMade() throws {
        let tree = try TempTree()
        for name in ["sevenzip-plain.7z", "sevenzip-protected.7z", "sevenzip-hidden.7z"] {
            let url = ArchiveFixtures.keptFixture(name)
            let password = name == "sevenzip-plain.7z" ? nil : ArchiveFixtures.sevenZipPassword
            let out = tree.root.appending(path: name)
            let report = try extractAll(url, password: password, into: out)
            #expect(report.complete, "\(name)")
            #expect(FileManager.default.contents(atPath: out.appending(path: "hello.txt").path) == Data("hello from 7-Zip\n".utf8))
            #expect(FileManager.default.contents(atPath: out.appending(path: "folder/inner.txt").path) == Data("inside a folder\n".utf8))
        }
    }

    @Test("RAR 4 and RAR5 open read-only; a link and Unicode names come through")
    func rar() throws {
        let tree = try TempTree()
        let plain = try ArchiveReader.list(ArchiveFixtures.keptFixture("test_read_format_rar.rar"))
        #expect(plain.format.isRAR)
        #expect(plain.item(at: "testlink")?.isLink == true)
        #expect(ArchiveCapabilities.verdict(.add, format: plain.format, state: plain.state) != .allowed)
        let report = try extractAll(ArchiveFixtures.keptFixture("test_read_format_rar.rar"), into: tree.root)
        #expect(report.complete)
        #expect(FileManager.default.contents(atPath: tree.root.appending(path: "testdir/test.txt").path)?.count == 20)
        let unicode = try ArchiveReader.list(ArchiveFixtures.keptFixture("test_read_format_rar_unicode.rar"))
        #expect(unicode.isFolder("表だよ"))
        let five = try ArchiveReader.list(ArchiveFixtures.keptFixture("test_read_format_rar5_compressed.rar"))
        #expect(five.item(at: "test.bin")?.size == 1200)
    }

    @Test("Multi-part RAR opens from its first part")
    func rarParts() throws {
        let listing = try ArchiveReader.list(ArchiveFixtures.keptFixture("test_rar_multivolume_single_file.part1.rar"))
        #expect(listing.item(at: "LibarchiveAddingTest.html")?.size == 20111)
        let tree = try TempTree()
        let report = try extractAll(ArchiveFixtures.keptFixture("test_rar_multivolume_single_file.part1.rar"), into: tree.root)
        #expect(report.complete)
    }

    @Test("Protected RAR: refused with the FR-086 message", arguments: [
        "test_read_format_rar4_encrypted.rar", "test_read_format_rar5_encrypted.rar",
        "test_read_format_rar4_encrypted_filenames.rar", "test_read_format_rar5_encrypted_filenames.rar",
    ])
    func protectedRAR(_ name: String) {
        #expect(throws: ArchiveError.protectedRAR) { try ArchiveReader.list(ArchiveFixtures.keptFixture(name)) }
    }

    @Test("Single compressed files open as one entry", arguments: [ArchiveFormat.gz, .xz, .zst, .bz2])
    func singleFile(_ format: ArchiveFormat) throws {
        let f = try ArchiveFixtures()
        let content = Data(String(repeating: "abc", count: 1000).utf8)
        let url = try f.single(format, content: content)
        let listing = try ArchiveReader.list(url)
        #expect(listing.count == 1)
        #expect(listing.items[0].path == "single.txt")
        let out = try f.tree.folder("single")
        _ = try extractAll(url, into: out)
        #expect(FileManager.default.contents(atPath: out.appending(path: "single.txt").path) == content)
    }

    @Test("Not an archive and a damaged entry are reported, the good entries still come out")
    func damaged() throws {
        let f = try ArchiveFixtures()
        let junk = try f.tree.file("junk.zip", bytes: 4000)
        #expect(throws: ArchiveError.self) { try ArchiveReader.list(junk) }
        let zip = try f.rawZip("broken.zip", entries: [(Array("bad.txt".utf8), Array(repeating: 65, count: 400)),
                                                       (Array("good.txt".utf8), Array("fine".utf8))], damageFirst: true)
        let listing = try ArchiveReader.list(zip)
        let result = try ArchiveReader.test(listing, password: nil)
        #expect(result.damaged.map(\.path) == ["bad.txt"])
        #expect(result.good == 1)
        let out = try f.tree.folder("broken")
        let report = try extractAll(zip, into: out)
        #expect(report.damaged.map(\.path) == ["bad.txt"])
        #expect(FileManager.default.contents(atPath: out.appending(path: "good.txt").path) == Data("fine".utf8))
        #expect(!FileManager.default.fileExists(atPath: out.appending(path: "bad.txt").path))
    }

    @Test("Legacy ZIP names: code page guessed, and can be changed")
    func encodings() throws {
        let f = try ArchiveFixtures()
        // "Привет.txt" in CP866 and "Größe.txt" in CP437.
        let russian = NameEncoding.cp866
        let bytes = try #require("Привет.txt".data(using: String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.dosRussian.rawValue)))))
        let zip = try f.rawZip("ru.zip", entries: [(Array(bytes), Array("x".utf8))])
        let listing = try ArchiveReader.list(zip)
        #expect(listing.encoding == russian)
        #expect(listing.items[0].path == "Привет.txt")
        let again = try ArchiveReader.list(zip, encoding: .cp1251)
        #expect(again.encoding == .cp1251)
        #expect(again.items[0].path != "Привет.txt")
    }

    @Test("ZIP packed sizes come from the central directory")
    func packedSizes() throws {
        let f = try ArchiveFixtures()
        let archive = try f.make(.zip)
        let listing = try ArchiveReader.list(archive)
        let notes = try #require(listing.item(at: "photos/deep/notes.md"))
        #expect(notes.packed != nil)
        #expect((notes.packed ?? .max) < notes.size)
    }

    @Test("A wiped password is all zero bytes")
    func wipe() {
        let secret = ArchiveSecret("hunter2-secret")
        #expect(secret.matches("hunter2-secret"))
        secret.wipe()
        #expect(secret.isWiped)
        #expect(secret.allZero)
    }
}
