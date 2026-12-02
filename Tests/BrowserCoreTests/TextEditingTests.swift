import Darwin
import Foundation
import Testing
@testable import BrowserCore

/// 010: what may be edited, byte-for-byte round-trips, and the atomic save (temp folders only).
@Suite struct TextEditingTests {
    func check(_ bytes: [UInt8], writable: Bool = true) -> Result<DecodedText, EditRefusal> {
        EditableText.check(data: Data(bytes), totalSize: Int64(bytes.count), writable: writable)
    }

    // MARK: Editability

    @Test func refusals() {
        #expect(check([0x41, 0x00, 0x42]) == .failure(.binary))
        #expect(check(Array("café".utf8).dropLast() + [0xE9]) == .failure(.notUnicode))
        #expect(check([0xFF, 0xFE, 0x41, 0x00, 0x42]) == .failure(.wouldChange)) // odd UTF-16
        #expect(check(Array("ok".utf8), writable: false) == .failure(.notWritable))
        let big = EditableText.check(data: Data("x".utf8), totalSize: Int64(EditLimits.maxBytes) + 1, writable: true)
        #expect(big == .failure(.tooLarge(limit: EditLimits.maxBytes)))
        #expect(EditRefusal.tooLarge(limit: EditLimits.maxBytes).reason == "Read-only: larger than 4.00 MB")
        #expect(EditRefusal.binary.reason == "Read-only: binary file")
    }

    @Test func unchangedTextRoundTripsByteForByte() throws {
        let samples: [[UInt8]] = [
            Array("a\nb\n".utf8), Array("a\r\nb\r\n".utf8), Array("a\rb\r".utf8), Array("a\r\nb\nc".utf8),
            Array("no break".utf8), [], [0xEF, 0xBB, 0xBF] + Array("bom\r\n".utf8),
            [0xFF, 0xFE, 0x68, 0x00, 0x0D, 0x00, 0x0A, 0x00], [0xFE, 0xFF, 0x00, 0x68, 0x00, 0x0A],
            Array("emoji 😀 é\n".utf8),
        ]
        for bytes in samples {
            let decoded = try check(bytes).get()
            #expect(EditableText.encode(decoded.text, encoding: decoded.encoding, lineEnding: decoded.lineEnding) == Data(bytes))
        }
    }

    @Test func newLinesFollowTheFile() {
        #expect(EditableText.adaptNewLines("a\r\nb\nc", to: .crlf) == "a\r\nb\r\nc")
        #expect(EditableText.adaptNewLines("a\rb\nc", to: .cr) == "a\rb\rc")
        #expect(EditableText.adaptNewLines("a\nb", to: .lf) == "a\nb")
        #expect(EditableText.adaptNewLines("a\r\nb\n", to: .mixed) == "a\r\nb\n")
        #expect(EditableText.adaptNewLines("a\nb", to: .none) == "a\nb")
        let data = EditableText.encode("x\r\ny\nz", encoding: .utf8BOM, lineEnding: .crlf)
        #expect(data == Data([0xEF, 0xBB, 0xBF] + Array("x\r\ny\r\nz".utf8)))
        let le = EditableText.encode("h\n", encoding: .utf16LE, lineEnding: .lf)
        #expect(le == Data([0xFF, 0xFE, 0x68, 0x00, 0x0A, 0x00]))
    }

    // MARK: Save

    func leftovers(_ tree: TempTree) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: tree.root.path).filter { $0.contains(".fm-save-") }
    }

    @Test func savesContentKeepsModeAndExtendedAttributes() throws {
        let tree = try TempTree()
        let url = try tree.file("notes.txt")
        try Data("old".utf8).write(to: url)
        chmod(url.path, 0o640)
        let value = Array("tagged".utf8)
        #expect(setxattr(url.path, "com.example.fm-test", value, value.count, 0, 0) == 0)
        let stamp = try #require(FileStamp.read(url))

        let newStamp = try AtomicSave.save(Data("new text".utf8), to: url, expected: stamp)
        #expect(try String(contentsOf: url, encoding: .utf8) == "new text")
        var info = stat()
        stat(url.path, &info)
        #expect(info.st_mode & 0o777 == 0o640)
        var buffer = [UInt8](repeating: 0, count: 32)
        let length = getxattr(url.path, "com.example.fm-test", &buffer, buffer.count, 0, 0)
        #expect(length == value.count && Array(buffer.prefix(length)) == value)
        #expect(newStamp == FileStamp.read(url))
        #expect(newStamp.size == 8)
        #expect(try leftovers(tree).isEmpty)
    }

    @Test func changedOrMissingFileIsNotOverwrittenUnlessForced() throws {
        let tree = try TempTree()
        let url = try tree.file("a.txt")
        try Data("one".utf8).write(to: url)
        let stamp = try #require(FileStamp.read(url))
        try Data("changed by another app".utf8).write(to: url)
        #expect(throws: SaveError.changedOnDisk) { try AtomicSave.save(Data("mine".utf8), to: url, expected: stamp) }
        #expect(try String(contentsOf: url, encoding: .utf8) == "changed by another app")
        try AtomicSave.save(Data("mine".utf8), to: url, expected: stamp, force: true)
        #expect(try String(contentsOf: url, encoding: .utf8) == "mine")

        let stampNow = FileStamp.read(url)
        try FileManager.default.removeItem(at: url)
        #expect(throws: SaveError.missing) { try AtomicSave.save(Data("x".utf8), to: url, expected: stampNow) }
        try AtomicSave.save(Data("again".utf8), to: url, expected: nil, force: true)
        #expect(try String(contentsOf: url, encoding: .utf8) == "again")
        #expect(try leftovers(tree).isEmpty)
    }

    @Test func linkTargetIsSavedAndTheLinkStays() throws {
        let tree = try TempTree()
        let target = try tree.file("real.txt")
        try Data("real".utf8).write(to: target)
        try tree.link("alias.txt", to: "real.txt")
        let link = tree.root.appending(path: "alias.txt")
        try AtomicSave.save(Data("via link".utf8), to: link, expected: FileStamp.read(link))
        #expect(try String(contentsOf: target, encoding: .utf8) == "via link")
        let kind = try FileManager.default.attributesOfItem(atPath: link.path)[.type] as? FileAttributeType
        #expect(kind == .typeSymbolicLink)
    }

    @Test func failureLeavesTheOriginalAndNoTempFile() throws {
        let tree = try TempTree()
        let folder = try tree.folder("locked")
        let url = folder.appending(path: "f.txt")
        try Data("keep".utf8).write(to: url)
        let stamp = FileStamp.read(url)
        chmod(folder.path, 0o555)
        defer { chmod(folder.path, 0o755) }
        #expect {
            try AtomicSave.save(Data("lost".utf8), to: url, expected: stamp)
        } throws: { error in
            if case SaveError.failed = error { return true }
            return false
        }
        #expect(try String(contentsOf: url, encoding: .utf8) == "keep")
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["f.txt"])
    }

    @Test func readOnlyFileIsNotReplaced() throws {
        let tree = try TempTree()
        let url = try tree.file("ro.txt")
        try Data("ro".utf8).write(to: url)
        chmod(url.path, 0o444)
        #expect(throws: SaveError.notWritable) {
            try AtomicSave.save(Data("x".utf8), to: url, expected: FileStamp.read(url))
        }
        #expect(try String(contentsOf: url, encoding: .utf8) == "ro")
    }

    @Test func emptyFileSavesEmpty() throws {
        let tree = try TempTree()
        let url = try tree.file("e.txt", bytes: 5)
        try AtomicSave.save(Data(), to: url, expected: FileStamp.read(url))
        #expect(try Data(contentsOf: url).isEmpty)
    }
}
