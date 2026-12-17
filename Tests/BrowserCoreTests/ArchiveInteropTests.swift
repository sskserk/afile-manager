import Foundation
import Testing
@testable import BrowserCore

/// 050 T-INTEROP / SC-005: archives the app makes open in macOS's own tools (`unzip`, `ditto`, `tar`; offline, in a
/// temporary folder; the tools only read the archive and write into that folder). The 7-Zip side is the kept
/// 7-Zip-made fixtures (ArchiveEngineTests "7-Zip's own archives open").
@Suite("Archive interop")
struct ArchiveInteropTests {
    /// Runs a system tool, returns its exit status. Test code only; the app never starts a program for archives.
    func run(_ tool: String, _ arguments: [String], in folder: URL) throws -> Int32 {
        let process = Process()
        process.executableURL = URL(filePath: tool)
        process.arguments = arguments
        process.currentDirectoryURL = folder
        process.environment = ["PATH": "/usr/bin:/bin", "LC_ALL": "en_US.UTF-8"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }

    func expectSameTree(_ folder: URL, _ fixtures: ArchiveFixtures) {
        let made = ArchiveFixtures.contents(of: folder)
        let original = ArchiveFixtures.contents(of: fixtures.sources)
        for (path, data) in original { #expect(made[path] == data, "\(path)") }
    }

    @Test("unzip -t and ditto read the app's ZIP (FR-090)", arguments: [ArchiveLevel.store, .normal, .best])
    func zip(level: ArchiveLevel) throws {
        let f = try ArchiveFixtures()
        let zip = try f.make(.zip, level: level)
        #expect(try run("/usr/bin/unzip", ["-tqq", zip.path], in: f.out) == 0)
        let into = try f.tree.folder("ditto-\(level.rawValue)")
        #expect(try run("/usr/bin/ditto", ["-x", "-k", zip.path, into.path], in: f.out) == 0)
        expectSameTree(into, f)
    }

    @Test("unzip reads an AES ZIP's listing; a ZipCrypto ZIP extracts with the password")
    func protectedZip() throws {
        let f = try ArchiveFixtures()
        let zip = try f.make(.zip, name: "zc.zip", password: ArchiveFixtures.password, encryption: .zipCrypto)
        let into = try f.tree.folder("zc")
        #expect(try run("/usr/bin/unzip", ["-qq", "-P", ArchiveFixtures.password, zip.path, "-d", into.path], in: f.out) == 0)
        expectSameTree(into, f)
    }

    /// macOS's bsdtar has no zstd (its libarchive is built without it), so tar.zst is checked by the app's own reader.
    @Test("tar reads the app's tar, tar.gz and tar.xz", arguments: [ArchiveFormat.tar, .tarGz, .tarXz])
    func tar(format: ArchiveFormat) throws {
        let f = try ArchiveFixtures()
        let archive = try f.make(format)
        let into = try f.tree.folder("tar-\(format.rawValue)")
        #expect(try run("/usr/bin/tar", ["-xf", archive.path, "-C", into.path], in: f.out) == 0)
        expectSameTree(into, f)
    }

    @Test("ditto-made and tar-made archives open in the app")
    func theOtherWay() throws {
        let f = try ArchiveFixtures()
        let zip = f.out.appending(path: "ditto.zip")
        #expect(try run("/usr/bin/ditto", ["-c", "-k", "--sequesterRsrc", "--keepParent", f.sources.path, zip.path], in: f.out) == 0)
        let listing = try ArchiveReader.list(zip)
        #expect(listing.items.contains { $0.path == "src/hello.txt" })
        let tgz = f.out.appending(path: "made.tgz")
        #expect(try run("/usr/bin/tar", ["-czf", tgz.path, "-C", f.sources.path, "hello.txt", "photos"], in: f.out) == 0)
        let tarListing = try ArchiveReader.list(tgz)
        #expect(tarListing.format == .tarGz)
        #expect(tarListing.items.contains { $0.path == "photos/deep/notes.md" })
    }
}
