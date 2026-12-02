import Foundation

/// How much the viewer reads and colors (009 data-model.md `ViewerLimits`).
public enum ViewerLimits {
    /// Text shown: the first 16 MB.
    public static let textBytes = 16_000_000
    /// Hex shown: the first 1 MB.
    public static let hexBytes = 1_000_000
    /// Bytes looked at to classify a file.
    public static let sniffBytes = 8192
    /// Longer lines are shown but not colored.
    public static let maxColoredLine = 10_000
}

/// The viewer's three ways of showing a file (cmdr's Text / Hex / Media).
public enum ViewerMode: Sendable, Equatable {
    case text, hex, media

    public var label: String {
        switch self {
        case .text: L10n.tr("keys.text")
        case .hex: L10n.tr("panel.quick.hex")
        case .media: L10n.tr("keys.media")
        }
    }
}

public enum MediaKind: Sendable, Equatable {
    case image, pdf
}

/// cmdr's `classify_viewer_content` and `looks_binary`, simplified (009 research R5).
public enum ContentSniffer {
    static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "heic", "heif", "tif", "tiff", "bmp",
                                               "webp", "ico", "icns", "avif"]

    /// An image or a PDF, by its first bytes, else by its extension.
    public static func mediaKind(head: [UInt8], fileName: String) -> MediaKind? {
        func starts(_ magic: [UInt8], at offset: Int = 0) -> Bool {
            head.count >= offset + magic.count && Array(head[offset..<(offset + magic.count)]) == magic
        }
        if starts(Array("%PDF".utf8)) { return .pdf }
        if starts([0x89, 0x50, 0x4E, 0x47]) || starts([0xFF, 0xD8, 0xFF]) || starts(Array("GIF8".utf8))
            || starts([0x49, 0x49, 0x2A, 0x00]) || starts([0x4D, 0x4D, 0x00, 0x2A]) || starts(Array("icns".utf8))
            || starts([0x00, 0x00, 0x01, 0x00]) {
            return .image
        }
        if starts(Array("BM".utf8)), head.count >= 14 { return .image }
        if starts(Array("RIFF".utf8)), starts(Array("WEBP".utf8), at: 8) { return .image }
        if starts(Array("ftyp".utf8), at: 4), head.count >= 12 {
            let brand = String(decoding: head[8..<12], as: UTF8.self)
            if ["heic", "heix", "mif1", "msf1", "avif", "hevc", "heim", "heis"].contains(brand) { return .image }
        }
        let ext = (fileName as NSString).pathExtension.lowercased()
        if ext == "pdf" { return .pdf }
        // An extension alone doesn't make a text file an image.
        if imageExtensions.contains(ext), looksBinary(head: head) || head.isEmpty { return .image }
        return nil
    }

    /// Binary: no UTF-16 byte-order mark, and a NUL, or more than 30% control bytes (tab, line
    /// breaks, form feed and escape are text).
    public static func looksBinary(head: [UInt8]) -> Bool {
        if head.starts(with: [0xFF, 0xFE]) || head.starts(with: [0xFE, 0xFF]) { return false }
        if head.isEmpty { return false }
        var control = 0
        for byte in head {
            if byte == 0 { return true }
            if byte < 0x20, ![0x09, 0x0A, 0x0D, 0x0C, 0x1B].contains(byte) { control += 1 }
            if byte == 0x7F { control += 1 }
        }
        return control * 10 > head.count * 3
    }

    /// Media, else Hex for binary, else Text.
    public static func initialMode(head: [UInt8], fileName: String) -> ViewerMode {
        if mediaKind(head: head, fileName: fileName) != nil { return .media }
        return looksBinary(head: head) ? .hex : .text
    }
}

/// The start of a file, read once (off the main thread by the caller).
public struct FileHead: Sendable, Equatable {
    public let data: Data
    public let totalSize: Int64
    public var isTruncated: Bool { Int64(data.count) < totalSize }

    public init(data: Data, totalSize: Int64) {
        self.data = data
        self.totalSize = totalSize
    }

    /// At most `limit` bytes of `url` (links followed), and the file's size.
    public static func read(_ url: URL, limit: Int) throws -> FileHead {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let size = try handle.seekToEnd()
        try handle.seek(toOffset: 0)
        let data = try handle.read(upToCount: limit) ?? Data()
        return FileHead(data: data, totalSize: Int64(size))
    }
}

public enum TextEncoding: Sendable, Equatable {
    case utf8, utf8BOM, utf16LE, utf16BE, latin1

    public var label: String {
        switch self {
        case .utf8: "UTF-8"
        case .utf8BOM: L10n.tr("viewer.utf8BOM")
        case .utf16LE: "UTF-16 LE"
        case .utf16BE: "UTF-16 BE"
        case .latin1: "Latin-1"
        }
    }
}

public enum LineEnding: Sendable, Equatable {
    case lf, crlf, cr, mixed, none

    public var label: String {
        switch self {
        case .lf: "LF"
        case .crlf: "CRLF"
        case .cr: "CR"
        case .mixed: L10n.tr("viewer.mixedEndings")
        case .none: L10n.tr("viewer.noLineBreaks")
        }
    }

    /// Counts CRLF, lone LF and lone CR.
    public static func detect(_ text: String) -> LineEnding {
        var lf = 0, crlf = 0, cr = 0
        var previousCR = false
        for unit in text.utf16 {
            if unit == 0x0A {
                if previousCR { crlf += 1; cr -= 1 } else { lf += 1 }
            } else if unit == 0x0D {
                cr += 1
            }
            previousCR = unit == 0x0D
        }
        let kinds = [lf > 0, crlf > 0, cr > 0].filter { $0 }.count
        if kinds == 0 { return .none }
        if kinds > 1 { return .mixed }
        return lf > 0 ? .lf : (crlf > 0 ? .crlf : .cr)
    }
}

public struct DecodedText: Sendable, Equatable {
    public let text: String
    public let encoding: TextEncoding
    public let lineEnding: LineEnding
}

/// The viewer's decoding (009 FR-004): a byte-order mark, else strict UTF-8, else Latin-1.
public enum TextDecoding {
    /// `truncated`: the bytes were cut at a limit, so a partial UTF-8 character at the end is
    /// dropped instead of forcing Latin-1.
    public static func decode(_ data: Data, truncated: Bool = false) -> DecodedText {
        let bytes = [UInt8](data)
        let (text, encoding) = decodeText(bytes, truncated: truncated)
        return DecodedText(text: text, encoding: encoding, lineEnding: LineEnding.detect(text))
    }

    static func decodeText(_ bytes: [UInt8], truncated: Bool) -> (String, TextEncoding) {
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]), let text = utf8(Array(bytes.dropFirst(3)), truncated: truncated) {
            return (text, .utf8BOM)
        }
        if bytes.starts(with: [0xFF, 0xFE]) {
            return (utf16(Array(bytes.dropFirst(2)), littleEndian: true), .utf16LE)
        }
        if bytes.starts(with: [0xFE, 0xFF]) {
            return (utf16(Array(bytes.dropFirst(2)), littleEndian: false), .utf16BE)
        }
        if let text = utf8(bytes, truncated: truncated) { return (text, .utf8) }
        // ISO Latin-1 maps every byte to a character, so it always succeeds.
        return (String(bytes: bytes, encoding: .isoLatin1) ?? String(decoding: bytes, as: UTF8.self), .latin1)
    }

    private static func utf8(_ bytes: [UInt8], truncated: Bool) -> String? {
        let drops = truncated ? 0...3 : 0...0
        for drop in drops where drop <= bytes.count {
            if let text = String(validating: bytes.dropLast(drop), as: UTF8.self) { return text }
        }
        return nil
    }

    private static func utf16(_ bytes: [UInt8], littleEndian: Bool) -> String {
        var units: [UInt16] = []
        units.reserveCapacity(bytes.count / 2)
        var index = 0
        while index + 1 < bytes.count {
            let a = UInt16(bytes[index]), b = UInt16(bytes[index + 1])
            units.append(littleEndian ? (b << 8 | a) : (a << 8 | b))
            index += 2
        }
        return String(decoding: units, as: UTF16.self)
    }
}

/// cmdr's Hex view: offset, 16 bytes in two groups of eight, and their printable characters.
public enum HexFormatter {
    public static func format(_ data: Data, startOffset: Int = 0) -> String {
        let bytes = [UInt8](data)
        var out = ""
        out.reserveCapacity(bytes.count / 16 * 78 + 80)
        let digits: [Character] = Array("0123456789abcdef")
        var row = 0
        while row < bytes.count {
            let chunk = bytes[row..<min(row + 16, bytes.count)]
            let offset = String(startOffset + row, radix: 16)
            out += String(repeating: "0", count: max(0, 8 - offset.count)) + offset + "  "
            for column in 0..<16 {
                if column == 8 { out += " " }
                if column < chunk.count {
                    let byte = chunk[chunk.startIndex + column]
                    out.append(digits[Int(byte >> 4)])
                    out.append(digits[Int(byte & 0xF)])
                    out += " "
                } else {
                    out += "   "
                }
            }
            out += " |"
            for byte in chunk {
                out.append(byte >= 0x20 && byte < 0x7F ? Character(Unicode.Scalar(byte)) : ".")
            }
            out += "|\n"
            row += 16
        }
        return out
    }
}

/// Where each line starts, in UTF-16 offsets (lines end at LF, CR or CRLF).
public struct LineMap: Sendable, Equatable {
    public private(set) var starts: [Int]
    public let length: Int

    public init(_ text: NSString) {
        length = text.length
        var starts = [0]
        let count = text.length
        var buffer = [unichar](repeating: 0, count: 65_536)
        var base = 0
        var previousCR = false
        while base < count {
            let n = min(buffer.count, count - base)
            text.getCharacters(&buffer, range: NSRange(location: base, length: n))
            for i in 0..<n {
                let unit = buffer[i]
                if unit == 0x0A {
                    if previousCR { starts[starts.count - 1] = base + i + 1 } else { starts.append(base + i + 1) }
                } else if unit == 0x0D {
                    starts.append(base + i + 1)
                }
                previousCR = unit == 0x0D
            }
            base += n
        }
        self.starts = starts
    }

    public var count: Int { starts.count }

    /// The 0-based line holding `offset`.
    public func line(containing offset: Int) -> Int {
        var low = 0, high = starts.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if starts[mid] <= offset { low = mid } else { high = mid - 1 }
        }
        return low
    }

    /// Line `line`'s text without its line break.
    public func range(ofLine line: Int, in text: NSString) -> NSRange {
        let start = starts[line]
        var end = line + 1 < starts.count ? starts[line + 1] : length
        while end > start {
            let unit = text.character(at: end - 1)
            guard unit == 0x0A || unit == 0x0D else { break }
            end -= 1
        }
        return NSRange(location: start, length: end - start)
    }

    /// The offset of 1-based `line`, clamped to the file (Go to line).
    public func goTo(line: Int) -> Int {
        starts[min(max(line, 1), starts.count) - 1]
    }
}

/// The viewer's top status line (009 FR-008, Norton Commander's top line).
public enum ViewerStatus {
    /// "Line 12/4,210 (3%)": the top visible line of all lines.
    public static func position(topLine: Int, lines: Int) -> String {
        let total = max(lines, 1)
        let line = min(max(topLine, 1), total)
        let percent = total <= 1 ? 100 : Int((Double(line - 1) / Double(total - 1) * 100).rounded())
        return L10n.tr("viewer.position", L10n.number(line), L10n.number(total),
                       (Double(percent) / 100).formatted(.percent.precision(.fractionLength(0)).locale(L10n.locale)))
    }


    public static func line(totalSize: Int64, shownBytes: Int, lines: Int?, decoded: DecodedText?, language: String?,
                            mode: ViewerMode, wrap: Bool) -> String {
        var parts = [SizeText.string(bytes: totalSize)]
        if let lines { parts.append(L10n.plural("viewer.lines", lines)) }
        if let decoded, mode == .text {
            parts.append(decoded.encoding.label)
            parts.append(decoded.lineEnding.label)
        }
        if let language, mode == .text { parts.append(language) }
        parts.append(mode.label)
        if mode != .media { parts.append(L10n.tr(wrap ? "keys.wrap" : "viewer.noWrap")) }
        if Int64(shownBytes) < totalSize, mode != .media {
            parts.append(L10n.tr("viewer.showingFirst", SizeText.string(bytes: Int64(shownBytes)), SizeText.string(bytes: totalSize)))
        }
        return parts.joined(separator: " · ")
    }
}
