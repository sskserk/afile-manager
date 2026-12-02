import Foundation
import Testing
@testable import BrowserCore

/// 009: sniffing, decoding, hex, the line map and the status line (temp folders only).
@Suite struct ViewerContentTests {
    // MARK: Sniffing

    @Test func mediaByMagicBytes() {
        #expect(ContentSniffer.mediaKind(head: Array("%PDF-1.7".utf8), fileName: "x") == .pdf)
        #expect(ContentSniffer.mediaKind(head: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A], fileName: "x.bin") == .image)
        #expect(ContentSniffer.mediaKind(head: [0xFF, 0xD8, 0xFF, 0xE0], fileName: "x") == .image)
        #expect(ContentSniffer.mediaKind(head: Array("GIF89a".utf8), fileName: "x") == .image)
        let heic: [UInt8] = [0, 0, 0, 0x18] + Array("ftypheic".utf8) + [0, 0, 0, 0]
        #expect(ContentSniffer.mediaKind(head: heic, fileName: "x") == .image)
        let webp: [UInt8] = Array("RIFF".utf8) + [1, 2, 3, 4] + Array("WEBP".utf8)
        #expect(ContentSniffer.mediaKind(head: webp, fileName: "x") == .image)
        #expect(ContentSniffer.mediaKind(head: [0x49, 0x49, 0x2A, 0x00], fileName: "x") == .image)
    }

    @Test func mediaByExtensionOnlyWhenNotText() {
        #expect(ContentSniffer.mediaKind(head: [], fileName: "doc.PDF") == .pdf)
        #expect(ContentSniffer.mediaKind(head: [0x00, 0x01, 0x02], fileName: "pic.png") == .image)
        // A text file named .png stays text; SVG is text.
        #expect(ContentSniffer.mediaKind(head: Array("hello".utf8), fileName: "fake.png") == nil)
        #expect(ContentSniffer.mediaKind(head: Array("<svg></svg>".utf8), fileName: "a.svg") == nil)
    }

    @Test func binarySniff() {
        #expect(ContentSniffer.looksBinary(head: [0x41, 0x00, 0x42]))
        #expect(!ContentSniffer.looksBinary(head: Array("plain\ttext\r\n\u{1b}[0m".utf8)))
        #expect(ContentSniffer.looksBinary(head: [1, 2, 3, 4, 0x41, 0x42]))
        #expect(!ContentSniffer.looksBinary(head: [0xFF, 0xFE, 0x41, 0x00]))
        #expect(!ContentSniffer.looksBinary(head: []))
        #expect(!ContentSniffer.looksBinary(head: Array("Grüße".utf8)))
    }

    @Test func initialMode() {
        #expect(ContentSniffer.initialMode(head: Array("let x = 1".utf8), fileName: "a.swift") == .text)
        #expect(ContentSniffer.initialMode(head: [0xCF, 0xFA, 0xED, 0xFE, 0x07, 0x00], fileName: "ls") == .hex)
        #expect(ContentSniffer.initialMode(head: Array("%PDF".utf8), fileName: "a") == .media)
    }

    // MARK: Decoding

    @Test func decodesUTF8AndBOMs() {
        #expect(TextDecoding.decode(Data("héllo\n".utf8)) == DecodedText(text: "héllo\n", encoding: .utf8, lineEnding: .lf))
        let bom = TextDecoding.decode(Data([0xEF, 0xBB, 0xBF] + Array("a\r\nb".utf8)))
        #expect(bom.text == "a\r\nb" && bom.encoding == .utf8BOM && bom.lineEnding == .crlf)
        let le = TextDecoding.decode(Data([0xFF, 0xFE, 0x68, 0x00, 0x69, 0x00]))
        #expect(le.text == "hi" && le.encoding == .utf16LE)
        let be = TextDecoding.decode(Data([0xFE, 0xFF, 0x00, 0x68, 0x00, 0x69]))
        #expect(be.text == "hi" && be.encoding == .utf16BE)
    }

    @Test func invalidUTF8FallsBackToLatin1() {
        let decoded = TextDecoding.decode(Data([0x63, 0x61, 0x66, 0xE9]))
        #expect(decoded.encoding == .latin1)
        #expect(decoded.text == "café")
    }

    @Test func truncatedMultiByteTailStaysUTF8() {
        let bytes = Array("ab€".utf8) // € is 3 bytes
        let cut = Data(bytes.dropLast(1))
        let decoded = TextDecoding.decode(cut, truncated: true)
        #expect(decoded.encoding == .utf8 && decoded.text == "ab")
        #expect(TextDecoding.decode(cut, truncated: false).encoding == .latin1)
    }

    @Test func lineEndings() {
        #expect(LineEnding.detect("a\nb\n") == .lf)
        #expect(LineEnding.detect("a\r\nb\r\n") == .crlf)
        #expect(LineEnding.detect("a\rb") == .cr)
        #expect(LineEnding.detect("a\r\nb\n") == .mixed)
        #expect(LineEnding.detect("abc") == .none)
    }

    // MARK: Hex

    @Test func hexLines() {
        let text = HexFormatter.format(Data("Hello world\n".utf8))
        #expect(text == "00000000  48 65 6c 6c 6f 20 77 6f  72 6c 64 0a              |Hello world.|\n")
        let two = HexFormatter.format(Data(repeating: 0x41, count: 17), startOffset: 0x100)
        let lines = two.split(separator: "\n")
        #expect(lines.count == 2)
        #expect(lines[0].hasPrefix("00000100  41 41"))
        #expect(lines[1].hasPrefix("00000110  41 "))
        #expect(lines[1].hasSuffix("|A|"))
        #expect(HexFormatter.format(Data()) == "")
    }

    // MARK: Line map

    @Test func lineMapHandlesAllBreaks() {
        let text = "one\ntwo\r\nthree\rfour" as NSString
        let map = LineMap(text)
        #expect(map.count == 4)
        #expect(map.starts == [0, 4, 9, 15])
        #expect(text.substring(with: map.range(ofLine: 1, in: text)) == "two")
        #expect(text.substring(with: map.range(ofLine: 3, in: text)) == "four")
        #expect(map.line(containing: 0) == 0)
        #expect(map.line(containing: 5) == 1)
        #expect(map.line(containing: 19) == 3)
        #expect(map.goTo(line: 3) == 9)
        #expect(map.goTo(line: 99) == 15)
        #expect(map.goTo(line: 0) == 0)
    }

    @Test func lineMapTrailingNewlineAndEmpty() {
        #expect(LineMap("a\n" as NSString).count == 2)
        #expect(LineMap("" as NSString).count == 1)
        // A CRLF split across the scan buffer is one break.
        let long = String(repeating: "x", count: 65_535) + "\r\n" + "y"
        let map = LineMap(long as NSString)
        #expect(map.count == 2 && map.starts[1] == 65_537)
    }

    // MARK: File head

    @Test func readsHeadWithLimit() throws {
        let tree = try TempTree()
        let url = try tree.file("big.txt", bytes: 5000)
        let full = try FileHead.read(url, limit: 10_000)
        #expect(full.data.count == 5000 && full.totalSize == 5000 && !full.isTruncated)
        let head = try FileHead.read(url, limit: 1000)
        #expect(head.data.count == 1000 && head.totalSize == 5000 && head.isTruncated)
        #expect(throws: (any Error).self) { try FileHead.read(tree.root.appending(path: "missing"), limit: 10) }
    }

    // MARK: Status

    @Test func topLinePosition() {
        #expect(ViewerStatus.position(topLine: 1, lines: 4210) == "Line 1/4,210 (0%)")
        #expect(ViewerStatus.position(topLine: 4210, lines: 4210) == "Line 4,210/4,210 (100%)")
        #expect(ViewerStatus.position(topLine: 99, lines: 3) == "Line 3/3 (100%)")
        #expect(ViewerStatus.position(topLine: 1, lines: 1) == "Line 1/1 (100%)")
    }

    @Test func statusLine() {
        let decoded = DecodedText(text: "", encoding: .utf8, lineEnding: .lf)
        #expect(ViewerStatus.line(totalSize: 2048, shownBytes: 2048, lines: 3, decoded: decoded, language: "Swift",
                                  mode: .text, wrap: false) == "2.05 kB · 3 lines · UTF-8 · LF · Swift · Text · No wrap")
        let cut = ViewerStatus.line(totalSize: 200_000_000, shownBytes: 16_000_000, lines: 1, decoded: decoded,
                                    language: nil, mode: .text, wrap: true)
        #expect(cut.hasSuffix("Wrap · Showing the first 16.00 MB of 200.00 MB"))
        #expect(cut.contains("1 line ·"))
        #expect(ViewerStatus.line(totalSize: 10, shownBytes: 10, lines: nil, decoded: nil, language: nil, mode: .media,
                                  wrap: false) == "10 bytes · Media")
    }
}
