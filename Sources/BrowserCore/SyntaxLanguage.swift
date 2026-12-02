import Foundation

/// The languages the viewer and editor color (009 FR-005), picked from the extension or a `#!`
/// first line.
public enum SyntaxLanguage: String, Sendable, CaseIterable {
    case swift, javascript, json, python, rust, go, c, shell, markdown, yaml, toml, markup, css, plain

    public var displayName: String {
        switch self {
        case .swift: "Swift"
        case .javascript: "JavaScript"
        case .json: "JSON"
        case .python: "Python"
        case .rust: "Rust"
        case .go: "Go"
        case .c: "C"
        case .shell: "Shell"
        case .markdown: "Markdown"
        case .yaml: "YAML"
        case .toml: "TOML"
        case .markup: "HTML/XML"
        case .css: "CSS"
        case .plain: L10n.tr("syntax.plain")
        }
    }

    static let byExtension: [String: SyntaxLanguage] = [
        "swift": .swift,
        "js": .javascript, "mjs": .javascript, "cjs": .javascript, "jsx": .javascript, "ts": .javascript,
        "tsx": .javascript, "mts": .javascript, "cts": .javascript,
        "json": .json, "jsonc": .json, "json5": .json, "geojson": .json,
        "py": .python, "pyw": .python, "pyi": .python,
        "rs": .rust,
        "go": .go,
        "c": .c, "h": .c, "cc": .c, "cpp": .c, "cxx": .c, "hpp": .c, "hh": .c, "hxx": .c, "m": .c, "mm": .c,
        "sh": .shell, "bash": .shell, "zsh": .shell, "fish": .shell, "command": .shell, "ksh": .shell,
        "md": .markdown, "markdown": .markdown, "mdown": .markdown, "mkd": .markdown,
        "yml": .yaml, "yaml": .yaml,
        "toml": .toml,
        "html": .markup, "htm": .markup, "xhtml": .markup, "xml": .markup, "svg": .markup, "plist": .markup,
        "xsd": .markup, "xsl": .markup, "storyboard": .markup, "xib": .markup, "vue": .markup, "svelte": .markup,
        "css": .css, "scss": .css, "less": .css,
    ]

    static let byFileName: [String: SyntaxLanguage] = [
        ".zshrc": .shell, ".bashrc": .shell, ".bash_profile": .shell, ".profile": .shell, ".zprofile": .shell,
        ".zshenv": .shell, "Package.swift": .swift, "Cargo.lock": .toml, "Pipfile": .toml,
    ]

    /// The extension first, then a few well-known names, then a `#!` interpreter.
    public static func detect(fileName: String, firstLine: String?) -> SyntaxLanguage {
        if let known = byFileName[fileName] { return known }
        let ext = (fileName as NSString).pathExtension.lowercased()
        if let byExt = byExtension[ext] { return byExt }
        if let firstLine, firstLine.hasPrefix("#!") { return shebang(firstLine) ?? .plain }
        return .plain
    }

    /// `#!/bin/zsh`, `#!/usr/bin/env python3`, `#!/usr/bin/env -S node --flag`.
    static func shebang(_ line: String) -> SyntaxLanguage? {
        let words = line.dropFirst(2).split(separator: " ").map(String.init).filter { !$0.hasPrefix("-") }
        guard var program = words.first.map({ ($0 as NSString).lastPathComponent }) else { return nil }
        if program == "env", words.count > 1 { program = (words[1] as NSString).lastPathComponent }
        if ["sh", "bash", "zsh", "ksh", "dash", "fish"].contains(program) { return .shell }
        if program.hasPrefix("python") { return .python }
        if ["node", "deno", "bun"].contains(program) { return .javascript }
        if program == "swift" { return .swift }
        return nil
    }
}
