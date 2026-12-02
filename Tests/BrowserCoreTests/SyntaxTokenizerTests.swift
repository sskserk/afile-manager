import Foundation
import Testing
@testable import BrowserCore

/// 009: language detection and the tokenizers, per language (SC-003).
@Suite struct SyntaxTokenizerTests {
    /// The colored pieces of `line` as (text, kind).
    func pieces(_ line: String, _ language: SyntaxLanguage, _ state: LineState = .normal) -> [(String, SyntaxTokenKind)] {
        let units = Array(line.utf16)
        return SyntaxTokenizer.tokenize(units, language: language, state: state).tokens.map {
            (String(decoding: units[$0.start..<($0.start + $0.length)], as: UTF16.self), $0.kind)
        }
    }

    func kind(of text: String, in line: String, _ language: SyntaxLanguage, _ state: LineState = .normal) -> SyntaxTokenKind? {
        pieces(line, language, state).first { $0.0 == text }?.1
    }

    func end(_ line: String, _ language: SyntaxLanguage, _ state: LineState = .normal) -> LineState {
        SyntaxTokenizer.tokenize(line, language: language, state: state).end
    }

    // MARK: Detection

    @Test func detectsByExtensionNameAndShebang() {
        #expect(SyntaxLanguage.detect(fileName: "main.swift", firstLine: nil) == .swift)
        #expect(SyntaxLanguage.detect(fileName: "App.TSX", firstLine: nil) == .javascript)
        #expect(SyntaxLanguage.detect(fileName: "a.json", firstLine: nil) == .json)
        #expect(SyntaxLanguage.detect(fileName: "x.mm", firstLine: nil) == .c)
        #expect(SyntaxLanguage.detect(fileName: "Info.plist", firstLine: nil) == .markup)
        #expect(SyntaxLanguage.detect(fileName: ".zshrc", firstLine: nil) == .shell)
        #expect(SyntaxLanguage.detect(fileName: "Cargo.toml", firstLine: nil) == .toml)
        #expect(SyntaxLanguage.detect(fileName: "ci.yml", firstLine: nil) == .yaml)
        #expect(SyntaxLanguage.detect(fileName: "run", firstLine: "#!/usr/bin/env python3") == .python)
        #expect(SyntaxLanguage.detect(fileName: "run", firstLine: "#!/bin/zsh -e") == .shell)
        #expect(SyntaxLanguage.detect(fileName: "tool", firstLine: "#!/usr/bin/env -S node --no-warnings") == .javascript)
        #expect(SyntaxLanguage.detect(fileName: "README", firstLine: "hello") == .plain)
        #expect(SyntaxLanguage.detect(fileName: "notes.txt", firstLine: "#!/bin/sh") == .shell)
        for language in SyntaxLanguage.allCases { #expect(!language.displayName.isEmpty) }
    }

    // MARK: Swift

    @Test func swiftLine() {
        let line = #"@MainActor func load(_ n: Int = 0x1F) -> String { return "a\"b" } // done"#
        #expect(kind(of: "@MainActor", in: line, .swift) == .type)
        #expect(kind(of: "func", in: line, .swift) == .keyword)
        #expect(kind(of: "Int", in: line, .swift) == .type)
        #expect(kind(of: "0x1F", in: line, .swift) == .number)
        #expect(kind(of: #""a\"b""#, in: line, .swift) == .string)
        #expect(kind(of: "// done", in: line, .swift) == .comment)
        #expect(kind(of: "load", in: line, .swift) == nil)
        #expect(kind(of: "#if", in: "#if DEBUG", .swift) == .keyword)
        #expect(pieces("for i in 0..<10 {}", .swift).map(\.0) == ["for", "in", "0", "10"])
    }

    @Test func swiftBlockCommentAndMultilineStringCarryOver() {
        let open = end("let x = 1 /* start", .swift)
        #expect(open == .block(end: "*/", kind: .comment))
        #expect(pieces("still comment", .swift, open).map(\.1) == [.comment])
        #expect(pieces("end */ let y", .swift, open).map(\.1) == [.comment, .keyword])
        let string = end(#"let s = """"#, .swift)
        #expect(string == .block(end: "\"\"\"", kind: .string))
        #expect(end("text\"\"\"", .swift, string) == .normal)
    }

    // MARK: JavaScript / TypeScript

    @Test func javascriptLine() {
        let line = "export const x: number = await f('a', `b`) // c"
        #expect(kind(of: "export", in: line, .javascript) == .keyword)
        #expect(kind(of: "await", in: line, .javascript) == .keyword)
        #expect(kind(of: "'a'", in: line, .javascript) == .string)
        #expect(kind(of: "`b`", in: line, .javascript) == .string)
        #expect(kind(of: "// c", in: line, .javascript) == .comment)
        let template = end("const t = `line one", .javascript)
        #expect(template == .block(end: "`", kind: .string))
        #expect(end("two ${x}`;", .javascript, template) == .normal)
    }

    // MARK: JSON

    @Test func jsonKeysValues() {
        let line = #"  "name": "app", "n": -1.5e3, "ok": true, "x": null"#
        #expect(kind(of: #""name""#, in: line, .json) == .key)
        #expect(kind(of: #""app""#, in: line, .json) == .string)
        #expect(kind(of: "-1.5e3", in: line, .json) == .number)
        #expect(kind(of: "true", in: line, .json) == .keyword)
        #expect(kind(of: "null", in: line, .json) == .keyword)
    }

    // MARK: Python

    @Test func pythonLine() {
        let line = #"@cache def f(self, n=10): return r"x\d" + f'{n}'  # note"#
        #expect(kind(of: "@cache", in: line, .python) == .type)
        #expect(kind(of: "def", in: line, .python) == .keyword)
        #expect(kind(of: "self", in: line, .python) == .type)
        #expect(kind(of: "10", in: line, .python) == .number)
        #expect(kind(of: #"r"x\d""#, in: line, .python) == .string)
        #expect(kind(of: "f'{n}'", in: line, .python) == .string)
        #expect(kind(of: "# note", in: line, .python) == .comment)
        let doc = end(#"    """Docstring"#, .python)
        #expect(doc == .block(end: "\"\"\"", kind: .string))
        #expect(pieces(#"more""" x = 1"#, .python, doc).map(\.1) == [.string, .number])
    }

    // MARK: Rust

    @Test func rustLifetimesAndChars() {
        let line = "fn get<'a>(s: &'a str) -> char { 'x' } // r"
        #expect(kind(of: "fn", in: line, .rust) == .keyword)
        #expect(kind(of: "'a", in: line, .rust) == .type)
        #expect(kind(of: "str", in: line, .rust) == .type)
        #expect(kind(of: "'x'", in: line, .rust) == .string)
        #expect(kind(of: "#[derive", in: "#[derive(Debug)]", .rust) == nil)
        #expect(pieces("#[derive(Debug)]", .rust).first?.1 == .keyword)
    }

    // MARK: Go

    @Test func goRawStringsSpanLines() {
        #expect(kind(of: "func", in: "func main() { fmt.Println(\"hi\") }", .go) == .keyword)
        let raw = end("s := `first", .go)
        #expect(raw == .block(end: "`", kind: .string))
        #expect(end("last`", .go, raw) == .normal)
        #expect(kind(of: "string", in: "var s string", .go) == .type)
    }

    // MARK: C / Objective-C

    @Test func cPreprocessorAndObjC() {
        #expect(kind(of: "#include", in: "#include <stdio.h>", .c) == .keyword)
        #expect(kind(of: "int", in: "static int count = 0;", .c) == .keyword)
        #expect(kind(of: "@interface", in: "@interface Foo : NSObject", .c) == .keyword)
        #expect(kind(of: #"@"hi""#, in: #"NSString *s = @"hi";"#, .c) == .string)
        #expect(kind(of: "'c'", in: "char c = 'c';", .c) == .string)
    }

    // MARK: Shell

    @Test func shellCommentsAndVariables() {
        let line = #"if [ -f "$HOME/x" ]; then echo ${PATH} $1 # comment"#
        #expect(kind(of: "if", in: line, .shell) == .keyword)
        #expect(kind(of: "then", in: line, .shell) == .keyword)
        #expect(kind(of: #""$HOME/x""#, in: line, .shell) == .string)
        #expect(kind(of: "${PATH}", in: line, .shell) == .type)
        #expect(kind(of: "$1", in: line, .shell) == .type)
        #expect(kind(of: "# comment", in: line, .shell) == .comment)
        // `#` inside a word is not a comment.
        #expect(pieces("echo a#b", .shell).map(\.1) == [.type])
    }

    // MARK: TOML / YAML

    @Test func tomlKeysAndTables() {
        #expect(kind(of: "[package]", in: "[package]", .toml) == .heading)
        #expect(kind(of: "[[bin]]", in: "[[bin]]", .toml) == .heading)
        let line = #"name = "fm" # c"#
        #expect(kind(of: "name", in: line, .toml) == .key)
        #expect(kind(of: #""fm""#, in: line, .toml) == .string)
        #expect(kind(of: "# c", in: line, .toml) == .comment)
        #expect(kind(of: "serde-json", in: "serde-json = { version = \"1\" }", .toml) == .key)
    }

    @Test func yamlKeysAndScalars() {
        let line = "  - name: \"build\"  # step"
        #expect(kind(of: "name", in: line, .yaml) == .key)
        #expect(kind(of: "\"build\"", in: line, .yaml) == .string)
        #expect(kind(of: "# step", in: line, .yaml) == .comment)
        #expect(kind(of: "true", in: "enabled: true", .yaml) == .keyword)
        #expect(kind(of: "42", in: "retries: 42", .yaml) == .number)
        #expect(kind(of: "*base", in: "<<: *base", .yaml) == .type)
        #expect(pieces("---", .yaml).map(\.1) == [.keyword])
        #expect(kind(of: "url", in: "url: http://x.y:80/a", .yaml) == .key)
    }

    // MARK: Markdown

    @Test func markdownBlocksAndInline() {
        #expect(pieces("## Title", .markdown).map(\.1) == [.heading])
        #expect(pieces("#hashtag", .markdown).isEmpty)
        #expect(pieces("> quote", .markdown).map(\.1) == [.comment])
        let line = "- use `swift build` and see [docs](https://x.y) **now**"
        #expect(kind(of: "-", in: line, .markdown) == .keyword)
        #expect(kind(of: "`swift build`", in: line, .markdown) == .code)
        #expect(kind(of: "[docs](https://x.y)", in: line, .markdown) == .link)
        #expect(kind(of: "**now**", in: line, .markdown) == .emphasis)
        #expect(kind(of: "snake_case_name", in: "snake_case_name", .markdown) == nil)
        let fence = end("```swift", .markdown)
        #expect(fence == .block(end: "```", kind: .code))
        #expect(pieces("let x = 1", .markdown, fence).map(\.1) == [.code])
        #expect(end("```", .markdown, fence) == .normal)
        let comment = end("text <!-- hidden", .markdown)
        #expect(comment == .block(end: "-->", kind: .comment))
        #expect(end("still -->", .markdown, comment) == .normal)
    }

    // MARK: Markup

    @Test func markupTagsAttributesComments() {
        let line = #"<a href="x.html" class='c'>Tom &amp; Jerry</a>"#
        #expect(kind(of: "<a", in: line, .markup) == .tag)
        #expect(kind(of: "href", in: line, .markup) == .attribute)
        #expect(kind(of: #""x.html""#, in: line, .markup) == .string)
        #expect(kind(of: "'c'", in: line, .markup) == .string)
        #expect(kind(of: "&amp;", in: line, .markup) == .type)
        #expect(kind(of: "</a", in: line, .markup) == .tag)
        #expect(kind(of: "Tom", in: line, .markup) == nil)
        let open = end("<div class=\"x\"", .markup)
        #expect(open == .tag)
        #expect(pieces("  id=\"y\">", .markup, open).map(\.1) == [.attribute, .string, .tag])
        let comment = end("<!-- a", .markup)
        #expect(comment == .block(end: "-->", kind: .comment))
        #expect(end("b --> <p>", .markup, comment) == .normal)
        #expect(pieces("b --> <p>", .markup, comment).map(\.1) == [.comment, .tag, .tag])
        #expect(kind(of: "<?xml", in: #"<?xml version="1.0"?>"#, .markup) == .tag)
    }

    // MARK: CSS

    @Test func cssRulesAndDeclarations() {
        #expect(kind(of: ".btn", in: ".btn:hover, #main {", .css) == .type)
        #expect(kind(of: "#main", in: ".btn:hover, #main {", .css) == .type)
        let decl = "  color: #fff !important; margin: -4px 50%;"
        #expect(kind(of: "color", in: decl, .css) == .key)
        #expect(kind(of: "!important", in: decl, .css) == .keyword)
        #expect(kind(of: "-4px", in: decl, .css) == .number)
        #expect(kind(of: "50%", in: decl, .css) == .number)
        #expect(kind(of: "@media", in: "@media (max-width: 600px) {", .css) == .keyword)
        let comment = end("/* a", .css)
        #expect(comment == .block(end: "*/", kind: .comment))
    }

    @Test func plainTextHasNoTokens() {
        #expect(pieces("if let x = 1 // nothing", .plain).isEmpty)
    }

    @Test func tokensStayInsideTheLine() {
        let samples: [(String, SyntaxLanguage)] = [
            (#""unterminated"#, .swift), ("/*", .c), ("'", .rust), ("`", .markdown), ("<", .markup), ("[", .toml),
            ("@", .swift), ("#", .c), ("$", .shell), ("&", .markup), ("- ", .yaml), ("*", .markdown), ("é ü 😀 \"x\"", .python),
        ]
        for (line, language) in samples {
            let count = line.utf16.count
            for token in SyntaxTokenizer.tokenize(line, language: language).tokens {
                #expect(token.start >= 0 && token.length > 0 && token.start + token.length <= count, "\(language) \(line)")
            }
        }
    }
}

/// 009: lazy states, far jumps and invalidation.
@Suite struct HighlightDocumentTests {
    @Test func statesFlowAcrossLinesLazily() {
        let text = "let a = 1\n/* open\nstill\n*/ let b = \"s\"\n" as NSString
        let document = HighlightDocument(language: .swift, text: text)
        #expect(document.lineCount == 5)
        let spans = document.spans(lines: 2..<4, text: text)
        // Line 2 ("still") is inside the comment that line 1 opened.
        #expect(spans.first == HighlightSpan(range: NSRange(location: 18, length: 5), kind: .comment))
        #expect(spans.contains(HighlightSpan(range: NSRange(location: 27, length: 3), kind: .keyword)))
        #expect(document.knownLines == 4)
    }

    @Test func farJumpDoesNotScanEverything() {
        let lines = (0..<20_000).map { "let v\($0) = \($0)" }.joined(separator: "\n") as NSString
        let document = HighlightDocument(language: .swift, text: lines)
        let spans = document.spans(lines: 19_990..<19_991, text: lines)
        #expect(spans.map(\.kind) == [.keyword, .number])
        #expect(document.knownLines == 0) // nothing stored past an unknown gap
        _ = document.spans(lines: 0..<10, text: lines)
        #expect(document.knownLines == 10)
    }

    @Test func invalidateForgetsStatesAfterAnEdit() {
        let before = "let a = 1\nlet b = 2\nlet c = 3" as NSString
        let document = HighlightDocument(language: .swift, text: before)
        _ = document.spans(lines: 0..<3, text: before)
        #expect(document.knownLines == 3)
        let after = "let a = 1\n/* x\nlet b = 2\nlet c = 3" as NSString
        document.invalidate(from: 10, text: after)
        #expect(document.knownLines == 1)
        #expect(document.lineCount == 4)
        let spans = document.spans(lines: 2..<3, text: after)
        #expect(spans.map(\.kind) == [.comment])
    }

    @Test func longLinesAreNotColored() {
        let long = ("let x = \"" + String(repeating: "a", count: ViewerLimits.maxColoredLine) + "\"\nlet y = 1") as NSString
        let document = HighlightDocument(language: .swift, text: long)
        let spans = document.spans(lines: 0..<2, text: long)
        #expect(spans.map(\.kind) == [.keyword, .number])
    }

    @Test func plainLanguageHasNoSpans() {
        let text = "let a = 1" as NSString
        #expect(HighlightDocument(language: .plain, text: text).spans(lines: 0..<1, text: text).isEmpty)
    }
}
