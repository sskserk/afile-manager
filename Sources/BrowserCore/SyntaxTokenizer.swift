import Foundation

/// What a colored span is (009 data-model.md).
public enum SyntaxTokenKind: Sendable, Equatable, Hashable, CaseIterable {
    case comment, string, number, keyword, type, tag, attribute, key, heading, link, emphasis, code
}

/// A colored span of one line, in UTF-16 units from the line's start.
public struct SyntaxToken: Sendable, Equatable {
    public let start: Int
    public let length: Int
    public let kind: SyntaxTokenKind

    public init(_ start: Int, _ length: Int, _ kind: SyntaxTokenKind) {
        self.start = start
        self.length = length
        self.kind = kind
    }
}

/// What a line ends inside, so the next line starts right (009 research R4).
public enum LineState: Sendable, Equatable, Hashable {
    case normal
    /// Inside a block that ends at `end`: a block comment, a multi-line string, a code fence.
    case block(end: String, kind: SyntaxTokenKind)
    /// Inside a markup tag that continues on the next line.
    case tag
}

/// The app's own small, line-based highlighter (009 FR-005): good enough to read code, not a
/// parser. Pure; unit tested per language.
public enum SyntaxTokenizer {
    public static func tokenize(_ line: [UInt16], language: SyntaxLanguage,
                                state: LineState = .normal) -> (tokens: [SyntaxToken], end: LineState) {
        switch language {
        case .plain: return ([], .normal)
        case .markdown: return Markdown.scan(line, state)
        case .markup: return Markup.scan(line, state)
        case .css: return CSS.scan(line, state)
        case .yaml: return YAML.scan(line, state)
        default:
            guard let rules = Rules.for(language) else { return ([], .normal) }
            return Generic.scan(line, rules, state)
        }
    }

    /// Convenience for tests and callers holding a `String` line.
    public static func tokenize(_ line: String, language: SyntaxLanguage,
                                state: LineState = .normal) -> (tokens: [SyntaxToken], end: LineState) {
        tokenize(Array(line.utf16), language: language, state: state)
    }
}

// MARK: - Shared helpers

private extension UInt16 {
    var isDigit: Bool { self >= 0x30 && self <= 0x39 }
    var isLetter: Bool { (self >= 0x41 && self <= 0x5A) || (self >= 0x61 && self <= 0x7A) || self >= 0x80 }
    var isIdentStart: Bool { isLetter || self == 0x5F }
    var isIdent: Bool { isIdentStart || isDigit }
    var isSpace: Bool { self == 0x20 || self == 0x09 }
    var isUpper: Bool { self >= 0x41 && self <= 0x5A }
}

private func u(_ s: String) -> [UInt16] { Array(s.utf16) }

private struct Line {
    let units: [UInt16]
    var count: Int { units.count }

    subscript(_ i: Int) -> UInt16 { i >= 0 && i < units.count ? units[i] : 0 }

    func matches(_ pattern: [UInt16], at i: Int) -> Bool {
        guard !pattern.isEmpty, i >= 0, i + pattern.count <= units.count else { return false }
        for k in 0..<pattern.count where units[i + k] != pattern[k] { return false }
        return true
    }

    /// The index just past `close`, searching from `from`; backslash escapes skip a unit.
    func find(_ close: [UInt16], from: Int, escapes: Bool) -> Int? {
        var i = from
        while i < units.count {
            if escapes, units[i] == 0x5C { i += 2; continue }
            if matches(close, at: i) { return i + close.count }
            i += 1
        }
        return nil
    }

    func word(_ start: Int, _ end: Int) -> String { String(decoding: units[start..<end], as: UTF16.self) }

    func identEnd(from i: Int, extra: Set<UInt16> = []) -> Int {
        var j = i
        while j < units.count, units[j].isIdent || extra.contains(units[j]) { j += 1 }
        return j
    }

    /// The end of a number starting at `i` (hex, underscores, decimals, exponents, suffixes; a
    /// `..` range operator is not part of it).
    func numberEnd(from i: Int) -> Int {
        var j = i
        while j < units.count {
            let c = units[j]
            if c.isIdent { j += 1; continue }
            if c == 0x2E, self[j + 1] != 0x2E, self[j + 1].isDigit { j += 1; continue }
            if (c == 0x2B || c == 0x2D), j > i, units[j - 1] == 0x65 || units[j - 1] == 0x45,
               !(self[i + 1] == 0x78 || self[i + 1] == 0x58) { j += 1; continue }
            break
        }
        return j
    }

    func firstNonSpace() -> Int {
        var i = 0
        while i < units.count, units[i].isSpace { i += 1 }
        return i
    }

    func nextNonSpace(from i: Int) -> Int {
        var j = i
        while j < units.count, units[j].isSpace { j += 1 }
        return j
    }
}

/// Continues a `.block` state: the closing index, or the whole line.
private func continueBlock(_ line: Line, _ end: String, _ kind: SyntaxTokenKind, escapes: Bool,
                           into tokens: inout [SyntaxToken]) -> Int? {
    if let close = line.find(u(end), from: 0, escapes: escapes) {
        if close > 0 { tokens.append(SyntaxToken(0, close, kind)) }
        return close
    }
    if line.count > 0 { tokens.append(SyntaxToken(0, line.count, kind)) }
    return nil
}

// MARK: - Generic (C-like, Python, shell, JSON, TOML)

struct Rules {
    var lineComments: [[UInt16]] = []
    var blockComments: [([UInt16], [UInt16])] = []
    var multilineStrings: [([UInt16], [UInt16])] = []
    var quotes: Set<UInt16> = [0x22]
    var keywords: Set<String> = []
    var builtins: Set<String> = []
    var capitalizedTypes = false
    /// `@name`: Swift attributes, Python decorators (type); Objective-C `@interface` (keyword).
    var atKind: SyntaxTokenKind?
    /// `#if`, `#include`, `#available`.
    var hashDirectives = false
    /// Shell: `#` starts a comment only at the start or after a space.
    var hashCommentNeedsSpace = false
    var dollarVariables = false
    /// JSON: a string followed by `:` is a key.
    var colonKeys = false
    /// TOML: `name =` at the start of a line is a key; `[table]` a heading.
    var equalsKeys = false
    /// Rust: `'a` is a lifetime, not a character.
    var lifetimes = false
    /// Python: `r"…"`, `f'…'` string prefixes.
    var stringPrefixes: Set<String> = []

    static func `for`(_ language: SyntaxLanguage) -> Rules? {
        switch language {
        case .swift: swift
        case .javascript: javascript
        case .json: json
        case .python: python
        case .rust: rust
        case .go: go
        case .c: c
        case .shell: shell
        case .toml: toml
        case .markdown, .markup, .css, .yaml, .plain: nil
        }
    }

    private static func words(_ text: String) -> Set<String> { Set(text.split(separator: " ").map(String.init)) }

    static let swift = Rules(
        lineComments: [u("//")], blockComments: [(u("/*"), u("*/"))],
        multilineStrings: [(u("\"\"\""), u("\"\"\""))],
        keywords: words("""
        associatedtype class deinit enum extension fileprivate func import init inout internal let open operator \
        private precedencegroup protocol public rethrows static struct subscript typealias var break case catch \
        continue default defer do else fallthrough for guard if in repeat return throw switch where while as \
        await async false is nil self Self super throws true try some any actor nonisolated isolated consuming \
        borrowing mutating nonmutating lazy weak unowned override final required convenience dynamic optional \
        get set willSet didSet macro package sending
        """),
        capitalizedTypes: true, atKind: .type, hashDirectives: true)

    static let javascript = Rules(
        lineComments: [u("//")], blockComments: [(u("/*"), u("*/"))],
        multilineStrings: [(u("`"), u("`"))], quotes: [0x22, 0x27],
        keywords: words("""
        break case catch class const continue debugger default delete do else export extends finally for \
        function if import in instanceof new return super switch this throw try typeof var void while with \
        yield let static enum await implements package protected interface private public async of get set \
        from as type namespace declare abstract readonly keyof infer is satisfies true false null undefined
        """),
        builtins: words("NaN Infinity console window document globalThis Promise Array Object String Number Map Set JSON Math"),
        capitalizedTypes: true, atKind: .type)

    static let json = Rules(keywords: words("true false null"), colonKeys: true)

    static let python = Rules(
        lineComments: [u("#")],
        multilineStrings: [(u("\"\"\""), u("\"\"\"")), (u("'''"), u("'''"))], quotes: [0x22, 0x27],
        keywords: words("""
        False None True and as assert async await break class continue def del elif else except finally for \
        from global if import in is lambda nonlocal not or pass raise return try while with yield match case
        """),
        builtins: words("""
        self cls print len range str int float list dict set tuple bool object type isinstance super open \
        enumerate zip map filter sorted min max sum abs any all repr hasattr getattr setattr Exception
        """),
        atKind: .type, stringPrefixes: words("r b f u rb br fr rf R B F U Rb bR Br BR Fr fR RF RB"))

    static let rust = Rules(
        lineComments: [u("//")], blockComments: [(u("/*"), u("*/"))], quotes: [0x22, 0x27],
        keywords: words("""
        as async await break const continue crate dyn else enum extern false fn for if impl in let loop match \
        mod move mut pub ref return self Self static struct super trait true type unsafe use where while union
        """),
        builtins: words("i8 i16 i32 i64 i128 isize u8 u16 u32 u64 u128 usize f32 f64 bool char str"),
        capitalizedTypes: true, hashDirectives: true, lifetimes: true)

    static let go = Rules(
        lineComments: [u("//")], blockComments: [(u("/*"), u("*/"))],
        multilineStrings: [(u("`"), u("`"))], quotes: [0x22, 0x27],
        keywords: words("""
        break case chan const continue default defer else fallthrough for func go goto if import interface map \
        package range return select struct switch type var true false nil iota
        """),
        builtins: words("""
        int int8 int16 int32 int64 uint uint8 uint16 uint32 uint64 uintptr float32 float64 complex64 complex128 \
        string bool byte rune error any append len cap make new panic recover copy delete close print println
        """))

    static let c = Rules(
        lineComments: [u("//")], blockComments: [(u("/*"), u("*/"))], quotes: [0x22, 0x27],
        keywords: words("""
        auto break case char const continue default do double else enum extern float for goto if inline int long \
        register restrict return short signed sizeof static struct switch typedef union unsigned void volatile \
        while bool true false NULL nullptr class namespace template typename public private protected virtual \
        override final new delete this using try catch throw operator friend constexpr noexcept static_cast \
        dynamic_cast reinterpret_cast const_cast explicit mutable decltype nil YES NO self super id instancetype \
        nonatomic strong weak copy assign readonly readwrite atomic nullable nonnull
        """),
        capitalizedTypes: true, atKind: .keyword, hashDirectives: true)

    static let shell = Rules(
        lineComments: [u("#")], quotes: [0x22, 0x27],
        keywords: words("""
        if then else elif fi case esac for select while until do done in function time coproc return exit \
        export local readonly declare typeset unset shift source alias set break continue
        """),
        builtins: words("echo printf cd test read eval exec trap wait kill pwd pushd popd true false"),
        hashCommentNeedsSpace: true, dollarVariables: true)

    static let toml = Rules(
        lineComments: [u("#")],
        multilineStrings: [(u("\"\"\""), u("\"\"\"")), (u("'''"), u("'''"))], quotes: [0x22, 0x27],
        keywords: words("true false inf nan"), equalsKeys: true)
}

private enum Generic {
    static func scan(_ units: [UInt16], _ rules: Rules, _ state: LineState) -> ([SyntaxToken], LineState) {
        let line = Line(units: units)
        var tokens: [SyntaxToken] = []
        var i = 0
        if case .block(let end, let kind) = state {
            guard let close = continueBlock(line, end, kind, escapes: kind == .string, into: &tokens) else {
                return (tokens, state)
            }
            i = close
        }
        let first = line.firstNonSpace()
        var stringStart: Int?

        scanning: while i < line.count {
            let c = line[i]
            if c.isSpace { i += 1; continue }

            for comment in rules.lineComments where line.matches(comment, at: i) {
                if rules.hashCommentNeedsSpace, i > 0, !line[i - 1].isSpace { break }
                tokens.append(SyntaxToken(i, line.count - i, .comment))
                return (tokens, .normal)
            }
            for (open, close) in rules.blockComments where line.matches(open, at: i) {
                if let end = line.find(close, from: i + open.count, escapes: false) {
                    tokens.append(SyntaxToken(i, end - i, .comment))
                    i = end
                    continue scanning
                }
                tokens.append(SyntaxToken(i, line.count - i, .comment))
                return (tokens, .block(end: String(decoding: close, as: UTF16.self), kind: .comment))
            }
            for (open, close) in rules.multilineStrings where line.matches(open, at: i) {
                let start = stringStart ?? i
                stringStart = nil
                if let end = line.find(close, from: i + open.count, escapes: true) {
                    tokens.append(SyntaxToken(start, end - start, .string))
                    i = end
                    continue scanning
                }
                tokens.append(SyntaxToken(start, line.count - start, .string))
                return (tokens, .block(end: String(decoding: close, as: UTF16.self), kind: .string))
            }
            if rules.quotes.contains(c) {
                // Rust lifetime `'a` (not `'a'`).
                if rules.lifetimes, c == 0x27, line[i + 1].isIdentStart, line[i + 2] != 0x27 {
                    let end = line.identEnd(from: i + 1)
                    tokens.append(SyntaxToken(i, end - i, .type))
                    i = end
                    continue
                }
                let start = stringStart ?? i
                stringStart = nil
                let end = line.find([c], from: i + 1, escapes: c != 0x27 || !rules.dollarVariables) ?? line.count
                var kind = SyntaxTokenKind.string
                if rules.colonKeys, line[line.nextNonSpace(from: end)] == 0x3A { kind = .key }
                tokens.append(SyntaxToken(start, end - start, kind))
                i = end
                continue
            }
            stringStart = nil
            if c.isDigit || (c == 0x2E && line[i + 1].isDigit && !line[i - 1].isIdent) {
                let end = line.numberEnd(from: i)
                tokens.append(SyntaxToken(i, end - i, .number))
                i = end
                continue
            }
            if c == 0x2D, rules.colonKeys || rules.equalsKeys, line[i + 1].isDigit {
                let end = line.numberEnd(from: i + 1)
                tokens.append(SyntaxToken(i, end - i, .number))
                i = end
                continue
            }
            if c.isIdentStart {
                let extra: Set<UInt16> = rules.equalsKeys ? [0x2D] : []
                let end = line.identEnd(from: i, extra: extra)
                let word = line.word(i, end)
                if !rules.stringPrefixes.isEmpty, rules.stringPrefixes.contains(word), rules.quotes.contains(line[end]) {
                    stringStart = i
                    i = end
                    continue
                }
                if rules.equalsKeys, i == first, [0x3D, 0x2E].contains(line[line.nextNonSpace(from: end)]) {
                    tokens.append(SyntaxToken(i, end - i, .key))
                } else if rules.keywords.contains(word) {
                    tokens.append(SyntaxToken(i, end - i, .keyword))
                } else if rules.builtins.contains(word) || (rules.capitalizedTypes && c.isUpper) {
                    tokens.append(SyntaxToken(i, end - i, .type))
                }
                i = end
                continue
            }
            if c == 0x40, let kind = rules.atKind {
                if rules.quotes.contains(line[i + 1]) { stringStart = i; i += 1; continue } // @"…"
                if line[i + 1].isIdentStart {
                    let end = line.identEnd(from: i + 1)
                    tokens.append(SyntaxToken(i, end - i, kind))
                    i = end
                    continue
                }
            }
            if c == 0x23, rules.hashDirectives {
                var j = i + 1
                while line[j].isSpace { j += 1 }
                if line[j].isIdentStart || line[j] == 0x5B || line[j] == 0x21 {
                    let end = line[j] == 0x5B || line[j] == 0x21 ? line.count : line.identEnd(from: j)
                    tokens.append(SyntaxToken(i, end - i, .keyword))
                    i = end
                    continue
                }
            }
            if c == 0x24, rules.dollarVariables {
                var end = i + 1
                if line[end] == 0x7B {
                    end = line.find([0x7D], from: end, escapes: false) ?? line.count
                } else if line[end].isIdentStart {
                    end = line.identEnd(from: end)
                } else if end < line.count {
                    end += 1
                }
                tokens.append(SyntaxToken(i, end - i, .type))
                i = end
                continue
            }
            if c == 0x5B, rules.equalsKeys, i == first {
                let end = line.find([0x5D], from: i + 1, escapes: false) ?? line.count
                let close = line[end] == 0x5D ? end + 1 : end
                tokens.append(SyntaxToken(i, close - i, .heading))
                i = close
                continue
            }
            i += 1
        }
        return (tokens, .normal)
    }
}

// MARK: - Markdown

private enum Markdown {
    static func scan(_ units: [UInt16], _ state: LineState) -> ([SyntaxToken], LineState) {
        let line = Line(units: units)
        var tokens: [SyntaxToken] = []
        let first = line.firstNonSpace()
        let isFence = line.matches(u("```"), at: first) || line.matches(u("~~~"), at: first)

        if case .block(let end, let kind) = state {
            if kind == .code {
                if line.count > 0 { tokens.append(SyntaxToken(0, line.count, .code)) }
                return (tokens, isFence && line.matches(u(end), at: first) ? .normal : state)
            }
            guard let close = continueBlock(line, end, kind, escapes: false, into: &tokens) else { return (tokens, state) }
            return (tokens + inline(line, from: close), .normal)
        }
        if first <= 3, isFence {
            tokens.append(SyntaxToken(0, line.count, .code))
            return (tokens, .block(end: line.word(first, first + 3), kind: .code))
        }
        if first <= 3, line[first] == 0x23 {
            var j = first
            while line[j] == 0x23 { j += 1 }
            if j - first <= 6, j == line.count || line[j].isSpace {
                return ([SyntaxToken(0, line.count, .heading)], .normal)
            }
        }
        if line[first] == 0x3E { return ([SyntaxToken(0, line.count, .comment)], .normal) }
        let rule = String(decoding: units, as: UTF16.self).filter { !$0.isWhitespace }
        if rule.count >= 3, Set(rule).count == 1, ["-", "*", "_", "="].contains(rule.first) {
            return ([SyntaxToken(0, line.count, .keyword)], .normal)
        }
        var start = first
        if [0x2D, 0x2A, 0x2B].contains(line[first]), line[first + 1].isSpace {
            tokens.append(SyntaxToken(first, 1, .keyword))
            start = first + 2
        } else if line[first].isDigit {
            var j = first
            while line[j].isDigit { j += 1 }
            if line[j] == 0x2E || line[j] == 0x29, line[j + 1].isSpace {
                tokens.append(SyntaxToken(first, j + 1 - first, .keyword))
                start = j + 2
            }
        }
        let (more, end) = inlineWithComments(line, from: start)
        return (tokens + more, end)
    }

    private static func inlineWithComments(_ line: Line, from: Int) -> ([SyntaxToken], LineState) {
        if let open = (from..<max(from, line.count)).first(where: { line.matches(u("<!--"), at: $0) }) {
            var tokens = inline(line, from: from, to: open)
            if let close = line.find(u("-->"), from: open + 4, escapes: false) {
                tokens.append(SyntaxToken(open, close - open, .comment))
                let (rest, state) = inlineWithComments(line, from: close)
                return (tokens + rest, state)
            }
            tokens.append(SyntaxToken(open, line.count - open, .comment))
            return (tokens, .block(end: "-->", kind: .comment))
        }
        return (inline(line, from: from), .normal)
    }

    /// Code spans, links, emphasis.
    static func inline(_ line: Line, from: Int, to limit: Int? = nil) -> [SyntaxToken] {
        let end = limit ?? line.count
        var tokens: [SyntaxToken] = []
        var i = from
        while i < end {
            let c = line[i]
            if c == 0x60 {
                var ticks = i
                while line[ticks] == 0x60 { ticks += 1 }
                let fence = Array(repeating: UInt16(0x60), count: ticks - i)
                if let close = line.find(fence, from: ticks, escapes: false), close <= end {
                    tokens.append(SyntaxToken(i, close - i, .code))
                    i = close
                    continue
                }
                i = ticks
                continue
            }
            if c == 0x5B || (c == 0x21 && line[i + 1] == 0x5B) {
                let open = c == 0x21 ? i + 1 : i
                if let close = line.find([0x5D], from: open + 1, escapes: true), close <= end {
                    var stop = close
                    if line[close] == 0x28, let paren = line.find([0x29], from: close + 1, escapes: false), paren <= end {
                        stop = paren
                    }
                    tokens.append(SyntaxToken(i, stop - i, .link))
                    i = stop
                    continue
                }
            }
            if c == 0x3C, line.matches(u("<http"), at: i), let close = line.find([0x3E], from: i, escapes: false) {
                tokens.append(SyntaxToken(i, close - i, .link))
                i = close
                continue
            }
            if c == 0x2A || c == 0x5F {
                let double = line[i + 1] == c
                let marker: [UInt16] = double ? [c, c] : [c]
                let inner = i + marker.count
                if !line[inner].isSpace, inner < end, !(c == 0x5F && line[i - 1].isIdent),
                   let close = line.find(marker, from: inner + 1, escapes: true), close <= end {
                    tokens.append(SyntaxToken(i, close - i, .emphasis))
                    i = close
                    continue
                }
            }
            i += 1
        }
        return tokens
    }
}

// MARK: - HTML / XML

private enum Markup {
    static func scan(_ units: [UInt16], _ state: LineState) -> ([SyntaxToken], LineState) {
        let line = Line(units: units)
        var tokens: [SyntaxToken] = []
        var i = 0
        var inTag = false
        switch state {
        case .block(let end, let kind):
            guard let close = continueBlock(line, end, kind, escapes: false, into: &tokens) else { return (tokens, state) }
            i = close
        case .tag:
            inTag = true
        case .normal:
            break
        }
        while i < line.count {
            if inTag {
                let c = line[i]
                if c == 0x3E || (c == 0x2F && line[i + 1] == 0x3E) || (c == 0x3F && line[i + 1] == 0x3E) {
                    let length = c == 0x3E ? 1 : 2
                    tokens.append(SyntaxToken(i, length, .tag))
                    i += length
                    inTag = false
                    continue
                }
                if c == 0x22 || c == 0x27 {
                    let end = line.find([c], from: i + 1, escapes: false) ?? line.count
                    tokens.append(SyntaxToken(i, end - i, .string))
                    i = end
                    continue
                }
                if c.isIdentStart {
                    let end = line.identEnd(from: i, extra: [0x2D, 0x3A, 0x2E])
                    tokens.append(SyntaxToken(i, end - i, .attribute))
                    i = end
                    continue
                }
                i += 1
                continue
            }
            if line.matches(u("<!--"), at: i) {
                if let close = line.find(u("-->"), from: i + 4, escapes: false) {
                    tokens.append(SyntaxToken(i, close - i, .comment))
                    i = close
                    continue
                }
                tokens.append(SyntaxToken(i, line.count - i, .comment))
                return (tokens, .block(end: "-->", kind: .comment))
            }
            if line.matches(u("<![CDATA["), at: i) {
                if let close = line.find(u("]]>"), from: i + 9, escapes: false) {
                    tokens.append(SyntaxToken(i, close - i, .string))
                    i = close
                    continue
                }
                tokens.append(SyntaxToken(i, line.count - i, .string))
                return (tokens, .block(end: "]]>", kind: .string))
            }
            if line[i] == 0x3C, line[i + 1].isIdentStart || [0x2F, 0x21, 0x3F].contains(line[i + 1]) {
                var j = i + 1
                if [0x2F, 0x21, 0x3F].contains(line[j]) { j += 1 }
                let end = line.identEnd(from: j, extra: [0x2D, 0x3A, 0x2E])
                tokens.append(SyntaxToken(i, end - i, .tag))
                i = end
                inTag = true
                continue
            }
            if line[i] == 0x26, let close = line.find([0x3B], from: i + 1, escapes: false), close - i <= 12 {
                tokens.append(SyntaxToken(i, close - i, .type))
                i = close
                continue
            }
            i += 1
        }
        return (tokens, inTag ? .tag : .normal)
    }
}

// MARK: - CSS

private enum CSS {
    static func scan(_ units: [UInt16], _ state: LineState) -> ([SyntaxToken], LineState) {
        let line = Line(units: units)
        var tokens: [SyntaxToken] = []
        var i = 0
        if case .block(let end, let kind) = state {
            guard let close = continueBlock(line, end, kind, escapes: false, into: &tokens) else { return (tokens, state) }
            i = close
        }
        let first = line.firstNonSpace()
        let declarationLine = !units.contains(0x7B)
        while i < line.count {
            let c = line[i]
            if line.matches(u("/*"), at: i) {
                if let close = line.find(u("*/"), from: i + 2, escapes: false) {
                    tokens.append(SyntaxToken(i, close - i, .comment))
                    i = close
                    continue
                }
                tokens.append(SyntaxToken(i, line.count - i, .comment))
                return (tokens, .block(end: "*/", kind: .comment))
            }
            if c == 0x22 || c == 0x27 {
                let end = line.find([c], from: i + 1, escapes: true) ?? line.count
                tokens.append(SyntaxToken(i, end - i, .string))
                i = end
                continue
            }
            if c == 0x40 || (c == 0x21 && line[i + 1].isIdentStart) {
                let end = line.identEnd(from: i + 1, extra: [0x2D])
                tokens.append(SyntaxToken(i, end - i, .keyword))
                i = end
                continue
            }
            if (c == 0x23 || c == 0x2E) && line[i + 1].isIdent {
                let end = line.identEnd(from: i + 1, extra: [0x2D])
                tokens.append(SyntaxToken(i, end - i, .type))
                i = end
                continue
            }
            if c.isDigit || (c == 0x2D && line[i + 1].isDigit) {
                var end = line.numberEnd(from: c == 0x2D ? i + 1 : i)
                if line[end] == 0x25 { end += 1 }
                tokens.append(SyntaxToken(i, end - i, .number))
                i = end
                continue
            }
            if c.isIdentStart || c == 0x2D {
                let end = line.identEnd(from: i, extra: [0x2D])
                if i == first, declarationLine, line[line.nextNonSpace(from: end)] == 0x3A {
                    tokens.append(SyntaxToken(i, end - i, .key))
                }
                i = max(end, i + 1)
                continue
            }
            i += 1
        }
        return (tokens, .normal)
    }
}

// MARK: - YAML

private enum YAML {
    static let constants: Set<String> = ["true", "false", "null", "yes", "no", "on", "off", "True", "False", "Null",
                                         "TRUE", "FALSE", "NULL", "~"]

    static func scan(_ units: [UInt16], _ state: LineState) -> ([SyntaxToken], LineState) {
        let line = Line(units: units)
        var tokens: [SyntaxToken] = []
        var i = line.firstNonSpace()
        if line.matches(u("---"), at: 0) || line.matches(u("..."), at: 0) {
            return ([SyntaxToken(0, line.count, .keyword)], .normal)
        }
        if line[i] == 0x2D, line[i + 1].isSpace || i + 1 == line.count { i = line.nextNonSpace(from: i + 1) }
        // A key: up to `:` followed by a space or the end.
        var j = i
        if line[j] == 0x22 || line[j] == 0x27 { j = line.find([line[j]], from: j + 1, escapes: true) ?? line.count }
        while j < line.count, line[j] != 0x3A || !(line[j + 1].isSpace || j + 1 == line.count) {
            if line[j] == 0x23, j > 0, line[j - 1].isSpace { break }
            j += 1
        }
        if j < line.count, line[j] == 0x3A, j > i {
            tokens.append(SyntaxToken(i, j - i, .key))
            i = j + 1
        }
        while i < line.count {
            let c = line[i]
            if c.isSpace { i += 1; continue }
            if c == 0x23, i == 0 || line[i - 1].isSpace {
                tokens.append(SyntaxToken(i, line.count - i, .comment))
                break
            }
            if c == 0x22 || c == 0x27 {
                let end = line.find([c], from: i + 1, escapes: c == 0x22) ?? line.count
                tokens.append(SyntaxToken(i, end - i, .string))
                i = end
                continue
            }
            if c == 0x26 || c == 0x2A, line[i + 1].isIdent {
                let end = line.identEnd(from: i + 1, extra: [0x2D])
                tokens.append(SyntaxToken(i, end - i, .type))
                i = end
                continue
            }
            // A plain scalar: one word up to the next space or comment.
            var end = i
            while end < line.count, !line[end].isSpace { end += 1 }
            let word = line.word(i, end)
            if constants.contains(word) {
                tokens.append(SyntaxToken(i, end - i, .keyword))
            } else if c.isDigit || ((c == 0x2D || c == 0x2E) && line[i + 1].isDigit), Double(word) != nil || Int(word) != nil {
                tokens.append(SyntaxToken(i, end - i, .number))
            }
            i = end
        }
        return (tokens, .normal)
    }
}
