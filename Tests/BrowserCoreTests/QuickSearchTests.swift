import Foundation
import Testing
@testable import BrowserCore

/// 027: Far's fast find in a pane.
@Suite struct QuickSearchTests {
    // MARK: Matching

    @Test func prefixIgnoringCase() {
        #expect(QuickSearch.matches("Documents", pattern: "doc"))
        #expect(QuickSearch.matches("documents", pattern: "DOC"))
        #expect(QuickSearch.matches("Documents", pattern: ""))
        #expect(!QuickSearch.matches("MyDocuments", pattern: "doc"))
        #expect(!QuickSearch.matches("Do", pattern: "doc"))
    }

    @Test func wildcards() {
        #expect(QuickSearch.matches("report-2024.pdf", pattern: "*.pdf"))
        #expect(QuickSearch.matches("report-2024.pdf", pattern: "*2024"))
        #expect(QuickSearch.matches("a3.txt", pattern: "*3"))
        #expect(!QuickSearch.matches("a3.txt", pattern: "*4"))
        #expect(QuickSearch.matches("a3.txt", pattern: "a?."))
        #expect(!QuickSearch.matches("a.txt", pattern: "a?."))
        #expect(QuickSearch.matches("abcabd", pattern: "*abd"))
        #expect(QuickSearch.matches("x", pattern: "**"))
        #expect(QuickSearch.matches("x", pattern: "?"))
        #expect(!QuickSearch.matches("", pattern: "?"))
    }

    @Test func nonLatinAndAccents() {
        #expect(QuickSearch.matches("Документы", pattern: "док"))
        #expect(QuickSearch.matches("ДОКУМЕНТЫ", pattern: "докум"))
        // APFS keeps names as typed; a decomposed é matches a composed one.
        #expect(QuickSearch.matches("Cafe\u{301} notes", pattern: "caf\u{E9}"))
        #expect(QuickSearch.matches("Caf\u{E9}", pattern: "cafe\u{301}"))
    }

    // MARK: Order and wrap

    static let names: [String?] = [nil, "a1.txt", "b.txt", "a2.txt", "c.txt", "a3.txt"]

    @Test func findStartsAtCursorAndWraps() {
        #expect(QuickSearch.find("a", in: Self.names, from: 0, forward: true, includingStart: true) == 1)
        #expect(QuickSearch.find("a", in: Self.names, from: 2, forward: true, includingStart: true) == 3)
        #expect(QuickSearch.find("a", in: Self.names, from: 3, forward: true, includingStart: true) == 3)
        #expect(QuickSearch.find("b", in: Self.names, from: 4, forward: true, includingStart: true) == 2)
        #expect(QuickSearch.find("z", in: Self.names, from: 0, forward: true, includingStart: true) == nil)
        #expect(QuickSearch.find("a", in: [], from: 0, forward: true, includingStart: true) == nil)
        // A stale cursor past the end counts as the last row.
        #expect(QuickSearch.find("b", in: Self.names, from: 99, forward: true, includingStart: true) == 2)
    }

    @Test func parentRowNeverMatches() {
        #expect(QuickSearch.find(".", in: [nil], from: 0, forward: true, includingStart: true) == nil)
        #expect(QuickSearch.find("*", in: [nil, "x"], from: 0, forward: true, includingStart: true) == 1)
    }

    @Test func nextAndPreviousWrap() {
        var search = QuickSearch()
        #expect(search.type("a", names: Self.names, cursor: 0) == 1)
        #expect(search.step(forward: true, names: Self.names, cursor: 1) == 3)
        #expect(search.step(forward: true, names: Self.names, cursor: 3) == 5)
        #expect(search.step(forward: true, names: Self.names, cursor: 5) == 1)
        #expect(search.step(forward: false, names: Self.names, cursor: 1) == 5)
        #expect(search.step(forward: false, names: Self.names, cursor: 5) == 3)
        // The only match: stays on it.
        var only = QuickSearch()
        #expect(only.type("c", names: Self.names, cursor: 0) == 4)
        #expect(only.step(forward: true, names: Self.names, cursor: 4) == 4)
        // Nothing typed: nothing moves.
        var empty = QuickSearch()
        #expect(empty.step(forward: true, names: Self.names, cursor: 1) == nil)
    }

    // MARK: Typing

    @Test func typingNarrowsAndRejectsLikeFar() {
        var search = QuickSearch()
        #expect(search.type("a", names: Self.names, cursor: 0) == 1)
        #expect(search.type("3", names: Self.names, cursor: 1) == 5)
        #expect(search.pattern == "a3")
        #expect(search.type("x", names: Self.names, cursor: 5) == nil)
        #expect(search.pattern == "a3")
        #expect(search.rejected == "x")
        #expect(search.failed)
        #expect(search.type(".", names: Self.names, cursor: 5) == 5)
        #expect(!search.failed)
        #expect(search.pattern == "a3.")
    }

    @Test func backspaceAndClear() {
        var search = QuickSearch()
        _ = search.type("a2", names: Self.names, cursor: 0)
        _ = search.type("q", names: Self.names, cursor: 3)
        search.deleteBackward()
        #expect(search.pattern == "a" && !search.failed)
        search.deleteBackward()
        search.deleteBackward()
        #expect(search.pattern == "")
        _ = search.type("b", names: Self.names, cursor: 0)
        search.clear()
        #expect(search.pattern == "" && !search.failed)
    }

    @Test func firstKeyWithNoMatch() {
        var search = QuickSearch()
        #expect(search.type("z", names: Self.names, cursor: 2) == nil)
        #expect(search.pattern == "" && search.rejected == "z")
        #expect(search.type("", names: Self.names, cursor: 2) == nil)
        #expect(!search.failed)
    }

    @Test func wildcardTypedOneByOne() {
        var search = QuickSearch()
        #expect(search.type("*", names: Self.names, cursor: 0) == 1)
        #expect(search.type("3", names: Self.names, cursor: 1) == 5)
        #expect(search.pattern == "*3")
    }

    // MARK: Keys that open the box

    static func key(_ code: UInt16, _ chars: String, _ base: String, _ mods: KeyModifiers) -> KeyPress {
        KeyPress(keyCode: code, characters: chars, modifiers: mods, baseCharacters: base)
    }

    @Test func optionLetterOpensWithBaseCharacter() {
        #expect(QuickSearchKeys.opening(Self.key(2, "∂", "d", [.option])) == "d")
        #expect(QuickSearchKeys.opening(Self.key(2, "Î", "D", [.option, .shift])) == "D")
        #expect(QuickSearchKeys.opening(Self.key(18, "¡", "1", [.option])) == "1")
        #expect(QuickSearchKeys.opening(Self.key(47, "≥", ".", [.option])) == ".")
        // A dead key (US ⌥E): no character, the base letter searches.
        #expect(QuickSearchKeys.opening(Self.key(14, "", "e", [.option])) == "e")
        // A layout where ⌥ changes nothing.
        #expect(QuickSearchKeys.opening(Self.key(0, "a", "a", [.option])) == "a")
    }

    @Test func russianLayoutSearchesCyrillic() {
        // The D key on the Russian layout: base `в`; ⌥ types some symbol.
        #expect(QuickSearchKeys.opening(Self.key(2, "ђ", "в", [.option])) == "в")
        #expect(QuickSearchKeys.opening(Self.key(2, "Ђ", "В", [.option, .shift])) == "В")
    }

    @Test func layoutsThatNeedOptionKeepTyping() {
        // German: ⌥L `@`, ⌥5 `[`, ⌥7 `|`, ⌥N `~` go to the command line, not the search.
        #expect(QuickSearchKeys.opening(Self.key(37, "@", "l", [.option])) == nil)
        #expect(QuickSearchKeys.opening(Self.key(23, "[", "5", [.option])) == nil)
        #expect(QuickSearchKeys.opening(Self.key(26, "|", "7", [.option])) == nil)
        #expect(QuickSearchKeys.opening(Self.key(45, "~", "n", [.option])) == nil)
        // The command line still types them.
        #expect(CommandLineKeys.action(for: Self.key(37, "@", "l", [.option]), lineHasText: false) == .type("@"))
    }

    @Test func otherKeysNeverOpen() {
        // Plain typing is the command line's.
        #expect(QuickSearchKeys.opening(Self.key(2, "d", "d", [])) == nil)
        #expect(QuickSearchKeys.opening(Self.key(2, "D", "D", [.shift])) == nil)
        // ⌘ / ⌃ combinations.
        #expect(QuickSearchKeys.opening(Self.key(2, "∂", "d", [.option, .command])) == nil)
        #expect(QuickSearchKeys.opening(Self.key(2, "\u{4}", "d", [.option, .control])) == nil)
        // ⌥⇧= Select Same Kind, ⌥ numpad +.
        #expect(QuickSearchKeys.opening(Self.key(24, "±", "+", [.option, .shift])) == nil)
        #expect(QuickSearchKeys.opening(Self.key(69, "+", "+", [.option])) == nil)
        // ⌥Space, ⌥F8, ⌥F1, ⌥←, ⌥⌫, ⌥Return, ⌥Tab.
        #expect(QuickSearchKeys.opening(Self.key(49, "\u{A0}", " ", [.option])) == nil)
        #expect(QuickSearchKeys.opening(Self.key(100, "\u{F70B}", "\u{F70B}", [.option])) == nil)
        #expect(QuickSearchKeys.opening(Self.key(122, "\u{F704}", "\u{F704}", [.option])) == nil)
        #expect(QuickSearchKeys.opening(Self.key(123, "\u{F702}", "\u{F702}", [.option])) == nil)
        #expect(QuickSearchKeys.opening(Self.key(51, "\u{7F}", "\u{7F}", [.option])) == nil)
        #expect(QuickSearchKeys.opening(Self.key(36, "\r", "\r", [.option])) == nil)
        #expect(QuickSearchKeys.opening(Self.key(48, "\t", "\t", [.option])) == nil)
    }

    // MARK: Keys while the box is open

    @Test func openBoxTakesTyping() {
        #expect(QuickSearchKeys.action(Self.key(2, "d", "d", [])) == .type("d"))
        #expect(QuickSearchKeys.action(Self.key(2, "D", "D", [.shift])) == .type("D"))
        #expect(QuickSearchKeys.action(Self.key(2, "∂", "d", [.option])) == .type("d"))
        #expect(QuickSearchKeys.action(Self.key(2, "ђ", "в", [.option])) == .type("в"))
        #expect(QuickSearchKeys.action(Self.key(37, "@", "l", [.option])) == .type("@"))
        #expect(QuickSearchKeys.action(Self.key(49, " ", " ", [])) == .type(" "))
        #expect(QuickSearchKeys.action(Self.key(49, "\u{A0}", " ", [.option])) == .type(" "))
        // Selection keys are search text while open; `*` is a wildcard.
        #expect(QuickSearchKeys.action(Self.key(28, "*", "*", [.shift])) == .type("*"))
        #expect(QuickSearchKeys.action(Self.key(27, "-", "-", [])) == .type("-"))
        #expect(QuickSearchKeys.action(Self.key(67, "*", "*", [])) == .type("*"))
        #expect(QuickSearchKeys.action(Self.key(44, "?", "?", [.shift])) == .type("?"))
        #expect(QuickSearchKeys.action(Self.key(14, "", "´", [])) == .ignore)
    }

    @Test func openBoxEditingAndCycling() {
        #expect(QuickSearchKeys.action(Self.key(51, "\u{7F}", "\u{7F}", [])) == .deleteBackward)
        #expect(QuickSearchKeys.action(Self.key(51, "\u{7F}", "\u{7F}", [.option])) == .clear)
        #expect(QuickSearchKeys.action(Self.key(36, "\r", "\r", [.control])) == .next)
        #expect(QuickSearchKeys.action(Self.key(76, "\u{3}", "\u{3}", [.control])) == .next)
        #expect(QuickSearchKeys.action(Self.key(36, "\r", "\r", [.control, .shift])) == .previous)
        #expect(QuickSearchKeys.action(Self.key(5, "g", "g", [.command])) == .next)
        #expect(QuickSearchKeys.action(Self.key(5, "G", "G", [.command, .shift])) == .previous)
        #expect(QuickSearchKeys.action(Self.key(3, "f", "f", [.command])) == .closeAndPass) // 029 FR-F4: ⌘F opens Find File
        #expect(QuickSearchKeys.action(Self.key(9, "v", "v", [.command])) == .pass)
    }

    @Test func openBoxClosingKeys() {
        #expect(QuickSearchKeys.action(Self.key(53, "\u{1B}", "\u{1B}", [])) == .close)
        #expect(QuickSearchKeys.action(Self.key(36, "\r", "\r", [])) == .closeAndPass)
        for code: UInt16 in [123, 124, 125, 126, 116, 121, 115, 119] {
            let char = String(Character(Unicode.Scalar(0xF700 + UInt32(code))!))
            #expect(QuickSearchKeys.action(Self.key(code, char, char, [])) == .closeAndPass)
        }
        #expect(QuickSearchKeys.action(Self.key(48, "\t", "\t", [])) == .closeAndPass)
        #expect(QuickSearchKeys.action(Self.key(96, "\u{F708}", "\u{F708}", [])) == .closeAndPass) // F5
        #expect(QuickSearchKeys.action(Self.key(51, "\u{7F}", "\u{7F}", [.command])) == .closeAndPass) // ⌘⌫
        #expect(QuickSearchKeys.action(Self.key(31, "\u{F}", "o", [.control])) == .closeAndPass) // ⌃O
        #expect(QuickSearchKeys.action(Self.key(0, "a", "a", [.command])) == .closeAndPass)
        #expect(QuickSearchKeys.action(Self.key(24, "±", "+", [.option, .shift])) == .closeAndPass)
        #expect(QuickSearchKeys.action(Self.key(123, "\u{F702}", "\u{F702}", [.option])) == .closeAndPass)
    }

    // MARK: Words

    @Test func textIsLocalized() {
        #expect(QuickSearchText.label == "Search:")
        #expect(QuickSearchText.accessibilityLabel == "Quick search")
        #expect(QuickSearchText.noMatch("docz") == "No match for “docz”")
        #expect(QuickSearchText.help.contains("⌘G"))
    }
}
