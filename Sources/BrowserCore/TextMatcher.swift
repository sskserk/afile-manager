import Foundation

/// The "Containing text" test (029 FR-008, research R5): one ICU expression, a match lies within one line.
public struct TextMatcher: @unchecked Sendable {
    // NSRegularExpression is immutable and documented thread-safe.
    private let expression: NSRegularExpression
    /// A plain text can't span lines, so a whole chunk is searched at once; an expression is run line by line.
    private let lineByLine: Bool

    /// Plain text is escaped; Whole words guards the match with "not a letter, digit or `_`" on both sides.
    public static func make(text: String, caseSensitive: Bool, wholeWords: Bool, regex: Bool)
        -> Result<TextMatcher, FindQueryIssue>
    {
        var pattern = regex ? text : NSRegularExpression.escapedPattern(for: text)
        if wholeWords { pattern = "(?<![\\p{L}\\p{N}_])(?:" + pattern + ")(?![\\p{L}\\p{N}_])" }
        var options: NSRegularExpression.Options = []
        if !caseSensitive { options.insert(.caseInsensitive) }
        do {
            let expression = try NSRegularExpression(pattern: pattern, options: options)
            return .success(TextMatcher(expression: expression, lineByLine: regex))
        } catch {
            return .failure(.invalidRegex(Self.reason(error, pattern: text)))
        }
    }

    /// Whether `line` holds a match.
    public func matches(_ line: String) -> Bool {
        let ns = line as NSString
        return expression.firstMatch(in: line, options: [], range: NSRange(location: 0, length: ns.length)) != nil
    }

    /// Whether some line of `text` (complete lines) holds a match.
    public func matchesLines(_ text: String) -> Bool {
        guard lineByLine else { return matches(text) }
        var found = false
        text.enumerateLines { line, stop in
            if matches(line) {
                found = true
                stop = true
            }
        }
        return found
    }

    private static func reason(_ error: any Error, pattern: String) -> String {
        let ns = error as NSError
        if let reason = ns.localizedFailureReason, !reason.isEmpty { return reason }
        return ns.localizedDescription
    }
}

/// Why a file's contents were not searched (FR-007).
public enum ContentSkip: Sendable, Equatable {
    case binary
    case tooLarge
    case unreadable
    case onlineOnly
}

public enum ContentResult: Sendable, Equatable {
    case match
    case noMatch
    case skipped(ContentSkip)
    case cancelled
}

/// How much a scan reads (lowered in tests).
public struct ScanLimits: Sendable, Equatable {
    public var maxBytes: Int64
    public var sniffBytes: Int
    public var chunkBytes: Int

    public init(maxBytes: Int64 = FileContentScanner.maxBytes, sniffBytes: Int = FileContentScanner.sniffBytes,
                chunkBytes: Int = FileContentScanner.chunkBytes) {
        self.maxBytes = maxBytes
        self.sniffBytes = sniffBytes
        self.chunkBytes = chunkBytes
    }

    public static let `default` = ScanLimits()
}

/// Reads one file looking for the text (FR-007, FR-008, FR-010, research R5). Never memory-maps, never
/// reads an online-only file (its flag is checked before and after opening), checks the cancel flag
/// before every chunk.
public enum FileContentScanner {
    public static let maxBytes: Int64 = 64_000_000
    public static let sniffBytes = 8_192
    public static let chunkBytes = 1_048_576

    enum Encoding {
        case utf8
        case utf16(bigEndian: Bool)
    }

    public static func scan(path: String, followLinks: Bool, matcher: TextMatcher, cancel: FindCancel,
                            limits: ScanLimits = .default) -> ContentResult {
        if cancel.isCancelled { return .cancelled }
        // First the item's own flags, so an online-only file is never even opened.
        var before = stat()
        let statted = followLinks ? stat(path, &before) : lstat(path, &before)
        guard statted == 0 else { return .skipped(.unreadable) }
        if before.st_flags & UInt32(SF_DATALESS) != 0 { return .skipped(.onlineOnly) }
        guard before.st_mode & S_IFMT == S_IFREG else { return .skipped(.unreadable) }
        if Int64(before.st_size) > limits.maxBytes { return .skipped(.tooLarge) }

        let fd = open(path, O_RDONLY | O_CLOEXEC | (followLinks ? 0 : O_NOFOLLOW))
        guard fd >= 0 else { return .skipped(.unreadable) }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return .skipped(.unreadable) }
        if info.st_flags & UInt32(SF_DATALESS) != 0 { return .skipped(.onlineOnly) }
        if Int64(info.st_size) > limits.maxBytes { return .skipped(.tooLarge) }

        guard let head = read(fd, upTo: max(limits.sniffBytes, 4)) else { return .skipped(.unreadable) }
        if ContentSniffer.looksBinary(head: head) { return .skipped(.binary) }
        let encoding: Encoding
        var start = 0
        if head.count >= 2, head[0] == 0xFF, head[1] == 0xFE {
            encoding = .utf16(bigEndian: false)
            start = 2
        } else if head.count >= 2, head[0] == 0xFE, head[1] == 0xFF {
            encoding = .utf16(bigEndian: true)
            start = 2
        } else {
            encoding = .utf8
            if head.count >= 3, head[0] == 0xEF, head[1] == 0xBB, head[2] == 0xBF { start = 3 }
        }
        let unit: Int = if case .utf16 = encoding { 2 } else { 1 }

        var pending = Array(head[start...])
        var atEnd = head.count < max(limits.sniffBytes, 4)
        let chunk = max(limits.chunkBytes, unit * 2)
        while true {
            if cancel.isCancelled { return .cancelled }
            if !atEnd, pending.count < chunk {
                guard let more = read(fd, upTo: chunk) else { return .skipped(.unreadable) }
                if more.count < chunk { atEnd = true }
                pending.append(contentsOf: more)
                if !atEnd, pending.count < chunk { continue }
            }
            if atEnd {
                return search(pending, encoding: encoding, matcher: matcher) ? .match : .noMatch
            }
            // A piece of complete lines; the tail waits for the next read. A line longer than a chunk is
            // searched as it is (a match split across that cut can be missed: spec Edge Cases).
            let cut = lastLineEnd(in: pending, limit: chunk, encoding: encoding) ?? chunk - chunk % unit
            if search(Array(pending[..<cut]), encoding: encoding, matcher: matcher) { return .match }
            pending.removeFirst(cut)
        }
    }

    /// Up to `count` bytes, fewer only at the end of the file; nil on a read error.
    private static func read(_ fd: Int32, upTo count: Int) -> [UInt8]? {
        var buffer = [UInt8](repeating: 0, count: count)
        var filled = 0
        while filled < count {
            let got = buffer.withUnsafeMutableBytes { raw in
                Darwin.read(fd, raw.baseAddress! + filled, count - filled)
            }
            if got < 0 {
                if errno == EINTR { continue }
                return nil
            }
            if got == 0 { break }
            filled += got
        }
        buffer.removeLast(count - filled)
        return buffer
    }

    /// The end (just past the line feed) of the last whole line within the first `limit` bytes.
    private static func lastLineEnd(in bytes: [UInt8], limit: Int, encoding: Encoding) -> Int? {
        let end = min(limit, bytes.count)
        switch encoding {
        case .utf8:
            guard let index = bytes[..<end].lastIndex(of: 0x0A) else { return nil }
            return index + 1
        case .utf16(let bigEndian):
            var index = end - end % 2 - 2
            while index >= 0 {
                let isFeed = bigEndian ? (bytes[index] == 0 && bytes[index + 1] == 0x0A)
                    : (bytes[index] == 0x0A && bytes[index + 1] == 0)
                if isFeed { return index + 2 }
                index -= 2
            }
            return nil
        }
    }

    private static func search(_ bytes: [UInt8], encoding: Encoding, matcher: TextMatcher) -> Bool {
        guard !bytes.isEmpty else { return false }
        let text: String
        switch encoding {
        case .utf8:
            text = String(decoding: bytes, as: UTF8.self)
        case .utf16(let bigEndian):
            var units: [UInt16] = []
            units.reserveCapacity(bytes.count / 2)
            var index = 0
            while index + 1 < bytes.count {
                let pair = bigEndian ? UInt16(bytes[index]) << 8 | UInt16(bytes[index + 1])
                    : UInt16(bytes[index + 1]) << 8 | UInt16(bytes[index])
                units.append(pair)
                index += 2
            }
            text = String(decoding: units, as: UTF16.self)
        }
        return matcher.matchesLines(text)
    }
}
