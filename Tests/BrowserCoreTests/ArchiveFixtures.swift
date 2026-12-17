import CArchive
import Foundation
@testable import BrowserCore

/// 050 T005 (spec "Offline tests"): builds every format from known files and known passwords in a temporary folder,
/// plus the kept samples in Tests/Fixtures/Archives (libarchive's RAR files, 7-Zip-made 7z files).
final class ArchiveFixtures {
    static let kept = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "Fixtures/Archives")
    static let password = "correct horse"
    static let sevenZipPassword = "fixture-pw"
    static let helloText = "hello, archive\n"

    let tree: TempTree
    /// The known source items (hello.txt, photos/, empty/, link) inside `sources`.
    let sources: URL
    let out: URL

    init() throws {
        tree = try TempTree()
        sources = try tree.folder("src")
        out = try tree.folder("out")
        try Self.helloText.write(to: sources.appending(path: "hello.txt"), atomically: false, encoding: .utf8)
        let photos = sources.appending(path: "photos/deep", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)
        var rng = SeededRandom(seed: 42)
        try Data((0..<150_000).map { _ in UInt8.random(in: 0...255, using: &rng) })
            .write(to: sources.appending(path: "photos/IMG_0412.jpg"))
        try String(repeating: "notes line\n", count: 300).write(to: photos.appending(path: "notes.md"), atomically: false, encoding: .utf8)
        try FileManager.default.createDirectory(at: sources.appending(path: "empty"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: sources.appending(path: "link").path, withDestinationPath: "hello.txt")
        // Dates and permissions to check (FR-045).
        chmod(sources.appending(path: "hello.txt").path, 0o640)
        setDate(sources.appending(path: "hello.txt"), 1_700_000_000)
        setDate(sources.appending(path: "photos/IMG_0412.jpg"), 1_600_000_000)
    }

    func setDate(_ url: URL, _ seconds: Int) {
        var times = [timespec(tv_sec: seconds, tv_nsec: 0), timespec(tv_sec: seconds, tv_nsec: 0)]
        utimensat(AT_FDCWD, url.path, &times, AT_SYMLINK_NOFOLLOW)
    }

    /// The top items of the source tree.
    var items: [URL] {
        ["hello.txt", "photos", "empty", "link"].map { sources.appending(path: $0) }
    }

    func scanned(leaveOut: String? = nil) throws -> [ArchiveSource] {
        try ArchiveScanner.sources(items, leaveOut: LeaveOut(patterns: leaveOut))
    }

    /// A new archive of `format` made by the app's own writer.
    func make(_ format: ArchiveFormat, name: String? = nil, level: ArchiveLevel = .normal, password: String? = nil,
              encryption: ArchiveEncryption = .aes256, hideNames: Bool = false, split: Int64? = nil) throws -> URL {
        let url = out.appending(path: name ?? "fixture-\(format.rawValue)-\(level.rawValue).\(format.fileExtension)")
        let options = ArchiveWriteOptions(format: format, level: level, encryption: encryption, hideNames: hideNames,
                                          splitBytes: split)
        let report = try ArchiveWriter.create(url, sources: try scanned(), options: options,
                                              password: password.map(ArchiveSecret.init))
        return report.archive
    }

    /// One compressed file (.gz, .xz, .zst, .bz2) through libarchive's raw writer.
    func single(_ format: ArchiveFormat, content: Data) throws -> URL {
        let url = out.appending(path: "single.txt.\(format.fileExtension)")
        guard let w = archive_write_new() else { throw CocoaError(.fileWriteUnknown) }
        defer { archive_write_free(w) }
        archive_write_set_format_raw(w)
        switch format {
        case .gz: archive_write_add_filter_gzip(w)
        case .xz: archive_write_add_filter_xz(w)
        case .zst: archive_write_add_filter_zstd(w)
        case .bz2: archive_write_add_filter_bzip2(w)
        default: throw CocoaError(.fileWriteUnknown)
        }
        guard archive_write_open_filename(w, url.path) == ARCHIVE_OK, let e = archive_entry_new() else { throw CocoaError(.fileWriteUnknown) }
        defer { archive_entry_free(e) }
        archive_entry_set_pathname(e, "single.txt")
        archive_entry_set_filetype(e, 0o100000)
        archive_entry_set_size(e, la_int64_t(content.count))
        archive_write_header(w, e)
        _ = content.withUnsafeBytes { archive_write_data(w, $0.baseAddress, $0.count) }
        archive_write_close(w)
        return url
    }

    /// A tar with crafted entries (`..`, absolute paths, links out, a device), straight through libarchive.
    func craftedTar(_ entries: [(path: String, type: UInt32, data: String, link: String?)]) throws -> URL {
        let url = out.appending(path: "crafted-\(UUID().uuidString.prefix(6)).tar")
        guard let w = archive_write_new() else { throw CocoaError(.fileWriteUnknown) }
        defer { archive_write_free(w) }
        archive_write_set_format_pax_restricted(w)
        guard archive_write_open_filename(w, url.path) == ARCHIVE_OK else { throw CocoaError(.fileWriteUnknown) }
        for item in entries {
            guard let e = archive_entry_new() else { continue }
            archive_entry_set_pathname(e, item.path)
            archive_entry_set_filetype(e, item.type)
            archive_entry_set_perm(e, 0o644)
            if let link = item.link { archive_entry_set_symlink(e, link) }
            let bytes = Array(item.data.utf8)
            archive_entry_set_size(e, item.type == 0o100000 ? la_int64_t(bytes.count) : 0)
            archive_write_header(w, e)
            if item.type == 0o100000 { _ = bytes.withUnsafeBytes { archive_write_data(w, $0.baseAddress, $0.count) } }
            archive_entry_free(e)
        }
        archive_write_close(w)
        return url
    }

    /// A stored ZIP written byte by byte: legacy-encoded names (no UTF-8 flag) and, optionally, a damaged entry.
    func rawZip(_ name: String, entries: [(name: [UInt8], data: [UInt8])], damageFirst: Bool = false) throws -> URL {
        var out: [UInt8] = []
        var central: [UInt8] = []
        func u16(_ v: Int) -> [UInt8] { [UInt8(v & 0xFF), UInt8(v >> 8 & 0xFF)] }
        func u32(_ v: UInt32) -> [UInt8] { [UInt8(v & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v >> 16 & 0xFF), UInt8(v >> 24 & 0xFF)] }
        for (n, entry) in entries.enumerated() {
            let crc = CRC32.of(entry.data)
            let offset = UInt32(out.count)
            let header: [UInt8] = [0x50, 0x4B, 3, 4] + u16(10) + u16(0) + u16(0) + u16(0) + u16(0x21) + u32(crc)
                + u32(UInt32(entry.data.count)) + u32(UInt32(entry.data.count)) + u16(entry.name.count) + u16(0)
            out += header + entry.name
            var data = entry.data
            if damageFirst, n == 0, !data.isEmpty { data[data.count / 2] ^= 0xFF }
            out += data
            central += [0x50, 0x4B, 1, 2] + u16(0x031E) + u16(10) + u16(0) + u16(0) + u16(0) + u16(0x21) + u32(crc)
                + u32(UInt32(entry.data.count)) + u32(UInt32(entry.data.count)) + u16(entry.name.count) + u16(0)
                + u16(0) + u16(0) + u16(0) + u32(0o100644 << 16) + u32(offset) + entry.name
        }
        let centralOffset = UInt32(out.count)
        out += central
        out += [0x50, 0x4B, 5, 6] + u16(0) + u16(0) + u16(entries.count) + u16(entries.count)
            + u32(UInt32(central.count)) + u32(centralOffset) + u16(0)
        let url = self.out.appending(path: name)
        try Data(out).write(to: url)
        return url
    }

    static func keptFixture(_ name: String) -> URL { kept.appending(path: name) }

    /// Every file under `folder` (relative path → bytes), links as "→ target".
    static func contents(of folder: URL) -> [String: Data] {
        var result: [String: Data] = [:]
        guard let walker = FileManager.default.enumerator(atPath: folder.path) else { return [:] }
        for case let relative as String in walker {
            let path = folder.appending(path: relative).path
            var info = stat()
            guard lstat(path, &info) == 0 else { continue }
            switch info.st_mode & S_IFMT {
            case S_IFREG: result[relative] = FileManager.default.contents(atPath: path)
            case S_IFLNK: result[relative] = Data(("→ " + ((try? FileManager.default.destinationOfSymbolicLink(atPath: path)) ?? "")).utf8)
            case S_IFDIR: result[relative + "/"] = Data()
            default: break
            }
        }
        return result
    }
}

/// A small deterministic generator for fixture bytes.
struct SeededRandom: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed &+ 0x9E37_79B9_7F4A_7C15 }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

enum CRC32 {
    static let table: [UInt32] = (0..<256).map { n -> UInt32 in
        var c = UInt32(n)
        for _ in 0..<8 { c = c & 1 != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }

    static func of(_ bytes: [UInt8]) -> UInt32 {
        var c: UInt32 = 0xFFFF_FFFF
        for b in bytes { c = table[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8) }
        return c ^ 0xFFFF_FFFF
    }
}

/// A sink that collects entries in memory (small archives only).
final class MemorySink: ArchiveEntrySink {
    var files: [String: [UInt8]] = [:]
    var errors: [String: ArchiveError] = [:]
    private var current = ""
    func begin(_ item: ArchiveItem, extras: [(name: String, value: [UInt8])]) -> Bool {
        current = item.path
        files[current] = []
        return !item.isFolder
    }
    func write(_ bytes: UnsafeRawBufferPointer, at offset: Int64) -> Bool {
        files[current, default: []].append(contentsOf: bytes)
        return true
    }
    func end(_ item: ArchiveItem, error: ArchiveError?) {
        if let error { errors[item.path] = error }
    }
}
