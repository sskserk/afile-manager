import Foundation
import Testing
@testable import BrowserCore

/// 050 T015: what extraction never does (FR-110–FR-113), and names that exist (FR-021).
@Suite("Archive safety")
struct ArchiveSafetyTests {
    static let file: UInt32 = 0o100000
    static let link: UInt32 = 0o120000
    static let fifo: UInt32 = 0o010000

    func run(_ archive: URL, into folder: URL, existing: ExistingRule = .ask, bomb: BombRule = BombRule(),
             confirm: Bool = false, resolve: @escaping @Sendable (Clash) -> ConflictAnswer = { _ in .skip }) throws -> ExtractReport {
        let listing = try ArchiveReader.list(archive)
        let plan = ExtractPlan.whole(listing, destination: folder, into: .straight, existing: existing)
        return try ArchiveExtractor.run(plan, password: nil,
                                        callbacks: ExtractCallbacks(resolve: resolve, confirmBomb: { _ in confirm }), bomb: bomb)
    }

    @Test("`..` and absolute paths stay inside the chosen folder")
    func pathsStayInside() throws {
        let f = try ArchiveFixtures()
        let tar = try f.craftedTar([
            ("../escape.txt", Self.file, "out", nil),
            ("/etc/absolute.txt", Self.file, "abs", nil),
            ("a/../../b.txt", Self.file, "b", nil),
        ])
        let target = try f.tree.folder("target")
        let report = try run(tar, into: target)
        #expect(!FileManager.default.fileExists(atPath: f.tree.root.appending(path: "escape.txt").path))
        #expect(!FileManager.default.fileExists(atPath: f.out.appending(path: "escape.txt").path))
        let inside = ArchiveFixtures.contents(of: target)
        #expect(inside.keys.contains("escape.txt"))
        #expect(inside.keys.contains("etc/absolute.txt"))
        #expect(inside.keys.contains("a/b.txt"))
        #expect(report.unsafe.count == 3)
    }

    @Test("A link is made as a link and never written through")
    func linksNotFollowed() throws {
        let f = try ArchiveFixtures()
        let outside = try f.tree.folder("outside")
        let tar = try f.craftedTar([
            ("evil", Self.link, "", outside.path),
            ("evil/planted.txt", Self.file, "planted", nil),
        ])
        let target = try f.tree.folder("target")
        let report = try run(tar, into: target)
        #expect(!FileManager.default.fileExists(atPath: outside.appending(path: "planted.txt").path))
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: target.appending(path: "evil").path)) == outside.path)
        #expect(!report.unsafe.isEmpty)
    }

    @Test("Device files and FIFOs are skipped")
    func devices() throws {
        let f = try ArchiveFixtures()
        let tar = try f.craftedTar([("pipe", Self.fifo, "", nil), ("ok.txt", Self.file, "ok", nil)])
        let target = try f.tree.folder("target")
        let report = try run(tar, into: target)
        #expect(!FileManager.default.fileExists(atPath: target.appending(path: "pipe").path))
        #expect(FileManager.default.contents(atPath: target.appending(path: "ok.txt").path) == Data("ok".utf8))
        #expect(report.unsafe.map(\.path) == ["pipe"])
    }

    @Test("A likely bomb pauses and asks; No stops and removes the half file")
    func bomb() throws {
        let f = try ArchiveFixtures()
        let big = try f.tree.file("zeros.bin", bytes: 4 << 20)
        let archive = f.out.appending(path: "bomb.tar.xz")
        _ = try ArchiveWriter.create(archive, sources: ArchiveScanner.sources([big]),
                                     options: ArchiveWriteOptions(format: .tarXz), password: nil)
        let target = try f.tree.folder("target")
        let rule = BombRule(ratio: 10, minimum: 1 << 20)
        let stopped = try run(archive, into: target, bomb: rule, confirm: false)
        #expect(stopped.stopped)
        #expect(!FileManager.default.fileExists(atPath: target.appending(path: "zeros.bin").path))
        #expect((try FileManager.default.contentsOfDirectory(atPath: target.path)).isEmpty)
        let target2 = try f.tree.folder("target2")
        let goOn = try run(archive, into: target2, bomb: rule, confirm: true)
        #expect(goOn.complete)
        #expect(FileManager.default.contents(atPath: target2.appending(path: "zeros.bin").path)?.count == 4 << 20)
    }

    @Test("Not enough free space: refused before anything is written, with the amount missing")
    func freeSpace() throws {
        let f = try ArchiveFixtures()
        let archive = try f.make(.zip)
        let listing = try ArchiveReader.list(archive)
        let target = try f.tree.folder("target")
        let plan = ExtractPlan.whole(listing, destination: target, into: .straight)
        #expect(throws: ArchiveError.noSpace(missing: plan.expectedSize - 10)) {
            try ArchiveExtractor.run(plan, password: nil, available: { _ in 10 })
        }
        #expect((try FileManager.default.contentsOfDirectory(atPath: target.path)).isEmpty)
    }

    @Test("The quarantine mark is carried to what comes out")
    func quarantine() throws {
        let f = try ArchiveFixtures()
        let archive = try f.make(.zip)
        let mark = Array("0083;00000000;Tests;".utf8)
        _ = mark.withUnsafeBytes { setxattr(archive.path, Quarantine.name, $0.baseAddress, $0.count, 0, 0) }
        let target = try f.tree.folder("target")
        _ = try run(archive, into: target)
        #expect(Quarantine.read(target.appending(path: "hello.txt")) == mark)
        #expect(Quarantine.read(target.appending(path: "photos/deep/notes.md")) == mark)
    }

    @Test("Names that exist: skip, keep both, replace older, ask")
    func existing() throws {
        let f = try ArchiveFixtures()
        let archive = try f.make(.zip)
        let target = try f.tree.folder("target")
        let existing = target.appending(path: "hello.txt")
        try "mine".write(to: existing, atomically: false, encoding: .utf8)
        f.setDate(existing, 1_800_000_000) // newer than the archive's
        _ = try run(archive, into: target, existing: .skip)
        #expect(try String(contentsOf: existing, encoding: .utf8) == "mine")
        _ = try run(archive, into: target, existing: .replaceOlder)
        #expect(try String(contentsOf: existing, encoding: .utf8) == "mine")
        _ = try run(archive, into: target, existing: .keepBoth)
        #expect(FileManager.default.contents(atPath: target.appending(path: "hello (1).txt").path) == Data(ArchiveFixtures.helloText.utf8))
        f.setDate(existing, 1_000_000_000) // now older
        _ = try run(archive, into: target, existing: .replaceOlder)
        #expect(try String(contentsOf: existing, encoding: .utf8) == ArchiveFixtures.helloText)
        let asked = LockedBox(0)
        try "again".write(to: existing, atomically: false, encoding: .utf8)
        let report = try run(archive, into: target, existing: .ask) { _ in asked.add(1); return .overwrite }
        #expect(asked.value >= 1)
        #expect(report.complete)
        #expect(try String(contentsOf: existing, encoding: .utf8) == ArchiveFixtures.helloText)
    }

    @Test("Stop leaves no half file")
    func stop() throws {
        let f = try ArchiveFixtures()
        let archive = try f.make(.sevenZip)
        let listing = try ArchiveReader.list(archive)
        let target = try f.tree.folder("target")
        let stop = ArchiveStop()
        stop.stop()
        let report = try ArchiveExtractor.run(ExtractPlan.whole(listing, destination: target, into: .straight),
                                              password: nil, stop: stop)
        #expect(report.stopped)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: target.path)) ?? []
        #expect(!names.contains { $0.hasPrefix(".afm-extract-") })
    }

    @Test("Into a folder named after the archive, unless it has a single top folder")
    func namedFolder() throws {
        let f = try ArchiveFixtures()
        let archive = try f.make(.tarGz, name: "bundle.tar.gz")
        let listing = try ArchiveReader.list(archive)
        let plan = ExtractPlan.whole(listing, destination: f.out)
        #expect(plan.root.lastPathComponent == "bundle")
        let single = try ArchiveWriter.create(f.out.appending(path: "one.zip"),
                                              sources: ArchiveScanner.sources([f.sources.appending(path: "photos")]),
                                              options: ArchiveWriteOptions(format: .zip), password: nil)
        let one = try ArchiveReader.list(single.archive)
        #expect(one.singleTopFolder == "photos")
        #expect(ExtractPlan.whole(one, destination: f.out).root == f.out.standardizedFileURL)
    }
}

/// A tiny thread-safe counter for callbacks.
final class LockedBox<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: T
    init(_ value: T) { stored = value }
    var value: T { lock.withLock { stored } }
    func set(_ value: T) { lock.withLock { stored = value } }
}

extension LockedBox where T == Int {
    func add(_ n: Int) { lock.withLock { stored += n } }
}
