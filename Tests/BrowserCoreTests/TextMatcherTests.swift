import Foundation
import Testing
@testable import BrowserCore

/// 029 FR-007, FR-008: the text matcher and the file scanner (temp files only).
@Suite struct TextMatcherTests {
    func matcher(_ text: String, caseSensitive: Bool = false, wholeWords: Bool = false, regex: Bool = false) throws
        -> TextMatcher {
        try TextMatcher.make(text: text, caseSensitive: caseSensitive, wholeWords: wholeWords, regex: regex).get()
    }

    @Test func plainTextIgnoresCaseByDefault() throws {
        let m = try matcher("api_key")
        #expect(m.matches("x = API_KEY"))
        #expect(m.matches("api_key"))
        #expect(!m.matches("apikey"))
        // Regex characters in plain text are literal.
        #expect(try matcher("a.b").matches("a.b"))
        #expect(!(try matcher("a.b").matches("axb")))
    }

    @Test func caseSensitive() throws {
        #expect(!(try matcher("API_KEY", caseSensitive: true).matches("api_key")))
        #expect(try matcher("API_KEY", caseSensitive: true).matches("API_KEY="))
    }

    @Test func wholeWordsTreatUnderscoreAndLettersAsWordCharacters() throws {
        let m = try matcher("api_key", wholeWords: true)
        #expect(m.matches("x = api_key"))
        #expect(m.matches("(api_key)"))
        #expect(!m.matches("my_api_keys"))
        #expect(!m.matches("api_key_2"))
        let unicode = try matcher("kód", wholeWords: true)
        #expect(unicode.matches("tento kód je"))
        #expect(!unicode.matches("kódy"))
        #expect(!unicode.matches("překód"))
    }

    @Test func regularExpressionsAndTheirErrors() throws {
        let m = try matcher(#"api_?key\s*="#, regex: true)
        #expect(m.matches("apikey ="))
        #expect(m.matches("api_key="))
        #expect(!m.matches("api-key ="))
        guard case .failure(.invalidRegex(let message)) = TextMatcher.make(text: "(", caseSensitive: false,
                                                                            wholeWords: false, regex: true) else {
            Issue.record("expected an invalid expression")
            return
        }
        #expect(!message.isEmpty)
        #expect(FindText.issue(.invalidRegex(message)).contains(message))
    }

    @Test func expressionsMatchWithinOneLine() throws {
        let m = try matcher(#"key\s*=\s*1"#, regex: true)
        #expect(!m.matchesLines("key\n= 1\n"))
        #expect(m.matchesLines("x\nkey = 1\n"))
    }

    // MARK: Scanner

    func scan(_ data: Data, text: String = "needle", limits: ScanLimits = .default, cancel: FindCancel = FindCancel())
        throws -> ContentResult {
        let tree = try TempTree()
        let url = tree.root.appending(path: "f.txt")
        try data.write(to: url)
        return FileContentScanner.scan(path: url.path, followLinks: false, matcher: try matcher(text), cancel: cancel,
                                       limits: limits)
    }

    @Test func utf8() throws {
        #expect(try scan(Data("one\ntwo needle three\n".utf8)) == .match)
        #expect(try scan(Data("one\ntwo\n".utf8)) == .noMatch)
        #expect(try scan(Data([0xEF, 0xBB, 0xBF] + Array("needle".utf8))) == .match)
        // Invalid bytes are replaced, the rest still searched.
        #expect(try scan(Data([0xC3, 0x28] + Array(" needle".utf8))) == .match)
    }

    @Test func utf16WithByteOrderMarks() throws {
        var little = Data([0xFF, 0xFE])
        little.append("a needle\n".data(using: .utf16LittleEndian)!)
        #expect(try scan(little) == .match)
        var big = Data([0xFE, 0xFF])
        big.append("a needle\n".data(using: .utf16BigEndian)!)
        #expect(try scan(big) == .match)
        var other = Data([0xFF, 0xFE])
        other.append("nothing here\n".data(using: .utf16LittleEndian)!)
        #expect(try scan(other) == .noMatch)
    }

    @Test func binaryAndTooLargeAreSkipped() throws {
        #expect(try scan(Data("needle\0\0bin".utf8)) == .skipped(.binary))
        #expect(try scan(Data((String(repeating: "x", count: 600) + "needle").utf8),
                         limits: ScanLimits(maxBytes: 500)) == .skipped(.tooLarge))
    }

    @Test func chunksAreSplitAtLineEnds() throws {
        // A match on a line that crosses the 64-byte read boundary is still found.
        let first = String(repeating: "a", count: 50) + "\n"
        let second = "bbbbbbbbbb needle bbbbbbbb\n"
        let limits = ScanLimits(sniffBytes: 16, chunkBytes: 64)
        #expect(try scan(Data((first + second + String(repeating: "c\n", count: 40)).utf8), limits: limits) == .match)
        // A line longer than a chunk is searched in pieces.
        let long = String(repeating: "z", count: 300) + "needle"
        #expect(try scan(Data(long.utf8), limits: ScanLimits(sniffBytes: 16, chunkBytes: 64)) == .match)
        // UTF-16 too.
        var utf16 = Data([0xFF, 0xFE])
        utf16.append((String(repeating: "q", count: 40) + "\nneedle\n" + String(repeating: "r\n", count: 30))
            .data(using: .utf16LittleEndian)!)
        #expect(try scan(utf16, limits: limits) == .match)
    }

    @Test func cancelBetweenChunks() throws {
        let cancel = FindCancel()
        cancel.cancel()
        #expect(try scan(Data("needle".utf8), cancel: cancel) == .cancelled)
    }

    @Test func notARegularFileIsUnreadable() throws {
        let tree = try TempTree()
        let folder = try tree.folder("dir")
        #expect(FileContentScanner.scan(path: folder.path, followLinks: false, matcher: try matcher("x"),
                                        cancel: FindCancel()) == .skipped(.unreadable))
        #expect(FileContentScanner.scan(path: tree.root.appending(path: "missing").path, followLinks: false,
                                        matcher: try matcher("x"), cancel: FindCancel()) == .skipped(.unreadable))
    }

    @Test func aLinkIsReadOnlyWhenFollowed() throws {
        let tree = try TempTree()
        try Data("needle".utf8).write(to: tree.root.appending(path: "real.txt"))
        try tree.link("link.txt", to: tree.root.appending(path: "real.txt").path)
        let path = tree.root.appending(path: "link.txt").path
        #expect(FileContentScanner.scan(path: path, followLinks: false, matcher: try matcher("needle"),
                                        cancel: FindCancel()) == .skipped(.unreadable))
        #expect(FileContentScanner.scan(path: path, followLinks: true, matcher: try matcher("needle"),
                                        cancel: FindCancel()) == .match)
    }

    @Test func aDatalessFileIsNeverOpenedThroughTheEngine() throws {
        // The flag can't be set on a temp file; the fake file system proves the engine never asks to read one.
        let fs = FakeFindFileSystem()
        fs.addRoot("/r")
        fs.add("/r/online.txt", dataless: true, text: "needle")
        let roots = FindRoots(roots: [URL(filePath: "/r")], displayRoot: URL(filePath: "/r"), recursive: true,
                              crossDevices: false)
        let summary = FindEngine.run(query: FindQuery(text: "needle", skipCloudOnly: false), roots: roots, fs: fs,
                                     home: URL(filePath: "/nonexistent-home"), cancel: FindCancel()) { _ in }
        #expect(fs.scannedFiles.isEmpty)
        #expect(summary.onlineOnlySkipped == 1)
        #expect(summary.found == 0)
    }
}
