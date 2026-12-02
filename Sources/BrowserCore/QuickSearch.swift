import Foundation

/// 027: Far Manager's fast find in a pane. ⌥ + letters (or Edit › Find…) open a small box; the cursor goes
/// to the first name, from the cursor row down and wrapping, that starts with the text (case ignored,
/// `*` and `?` as in Far's masks). Text that would match nothing is not added (Far); it is kept aside as
/// `rejected` so the box can show it red until the next key. Transient: nothing is saved.
public struct QuickSearch: Sendable, Equatable {
    /// The accepted text: empty, or matched by at least one name when it was typed.
    public private(set) var pattern = ""
    /// The text whose addition found nothing (the last key only).
    public private(set) var rejected: String?

    public init() {}

    public var failed: Bool { rejected != nil }

    /// Adds `text`. Returns the row to put the cursor on, or nil when nothing matches (the text is then
    /// rejected and the pattern unchanged). `names`: each row's file name, nil for `..`.
    public mutating func type(_ text: String, names: [String?], cursor: Int) -> Int? {
        guard !text.isEmpty else { rejected = nil; return nil }
        let candidate = pattern + text
        guard let row = Self.find(candidate, in: names, from: cursor, forward: true, includingStart: true) else {
            rejected = text
            return nil
        }
        pattern = candidate
        rejected = nil
        return row
    }

    /// Backspace: the last character goes; the cursor stays (it still matches the shorter text).
    public mutating func deleteBackward() {
        rejected = nil
        if !pattern.isEmpty { pattern.removeLast() }
    }

    /// ⌥Backspace: the whole text goes.
    public mutating func clear() {
        rejected = nil
        pattern = ""
    }

    /// ⌃↩ / ⌘G (forward) and ⌃⇧↩ / ⇧⌘G: the next or previous match from the cursor, wrapping. Nil: none.
    public mutating func step(forward: Bool, names: [String?], cursor: Int) -> Int? {
        rejected = nil
        guard !pattern.isEmpty else { return nil }
        return Self.find(pattern, in: names, from: cursor, forward: forward, includingStart: false)
    }

    // MARK: - Matching

    /// Whether `name` starts with `pattern`, ignoring case, `*` matching any run and `?` any one character.
    public static func matches(_ name: String, pattern: String) -> Bool {
        glob(Array(name.lowercased()), Array(pattern.lowercased()) + ["*"])
    }

    /// The first row from `start` in the direction, wrapping, whose name matches. `includingStart`: the
    /// start row itself is tried first (typing); otherwise last (next / previous).
    public static func find(_ pattern: String, in names: [String?], from start: Int, forward: Bool,
                            includingStart: Bool) -> Int? {
        let count = names.count
        guard count > 0 else { return nil }
        let start = min(max(start, 0), count - 1)
        let offsets = includingStart ? Array(0..<count) : Array(1...count)
        for offset in offsets {
            let row = ((start + (forward ? offset : -offset)) % count + count) % count
            if let name = names[row], matches(name, pattern: pattern) { return row }
        }
        return nil
    }

    /// Iterative wildcard match with backtracking to the last `*`.
    static func glob(_ name: [Character], _ pattern: [Character]) -> Bool {
        var n = 0, p = 0, star = -1, mark = 0
        while n < name.count {
            if p < pattern.count, pattern[p] == "*" {
                star = p
                mark = n
                p += 1
            } else if p < pattern.count, pattern[p] == "?" || pattern[p] == name[n] {
                n += 1
                p += 1
            } else if star >= 0 {
                p = star + 1
                mark += 1
                n = mark
            } else {
                return false
            }
        }
        while p < pattern.count, pattern[p] == "*" { p += 1 }
        return p == pattern.count
    }
}

/// What a key does while the box is open (contracts/quick-search-ui.md).
public enum QuickSearchKey: Sendable, Equatable {
    /// Add this text to the search.
    case type(String)
    case deleteBackward
    case clear
    case next
    case previous
    /// Esc: close; the key does nothing else.
    case close
    /// Close, then the key acts as it always does (Return opens, arrows move, F5 copies…).
    case closeAndPass
    /// Keep the box; the key acts as usual (⌘V reaches the list's paste, which feeds the search).
    case pass
    /// Swallow the key (⌘F while open, a dead key).
    case ignore
}

/// 027: which keys open the box and what keys do while it is open. ⌥ is Far's Alt; plain typing stays the
/// command line's (012) while the box is closed.
public enum QuickSearchKeys {
    static let escape: UInt16 = 53, returnKey: UInt16 = 36, keypadEnter: UInt16 = 76, delete: UInt16 = 51
    static let equalKey: UInt16 = 24
    /// kVK_ANSI_Keypad*: never open the box (⌥ numpad + selects the same kind, 006).
    static let keypad: Set<UInt16> = [65, 67, 69, 71, 75, 76, 78, 81, 82, 83, 84, 85, 86, 87, 88, 89, 91, 92]

    /// With the box closed: the text to search for when this key opens it, or nil (the key keeps its job).
    /// ⌥ / ⌥⇧ + a key whose base character is printable and not a space; not a keypad key; not ⌥⇧=
    /// (Select Same Kind); not a key the layout needs ⌥ for to type an ASCII character (German ⌥L `@`).
    public static func opening(_ key: KeyPress) -> String? {
        guard key.modifiers.contains(.option), key.modifiers.isDisjoint(with: [.command, .control]) else { return nil }
        guard !keypad.contains(key.keyCode) else { return nil }
        if key.keyCode == equalKey, key.modifiers.contains(.shift) { return nil }
        guard layoutCharacter(key) == nil else { return nil }
        return baseCharacter(key)
    }

    /// With the box open: what the key does.
    public static func action(_ key: KeyPress) -> QuickSearchKey {
        let mods = key.modifiers
        let code = key.keyCode
        let isReturn = code == returnKey || code == keypadEnter
        if isReturn {
            switch mods {
            case [.control]: return .next
            case [.control, .shift]: return .previous
            default: return .closeAndPass
            }
        }
        if code == escape { return mods.isEmpty ? .close : .closeAndPass }
        if code == delete {
            switch mods {
            case [], [.shift]: return .deleteBackward
            case [.option]: return .clear
            default: return .closeAndPass
            }
        }
        if mods.contains(.command), !mods.contains(.control) {
            switch (key.baseCharacters.lowercased(), mods.subtracting(.option)) {
            case ("g", [.command]): return .next
            case ("g", [.command, .shift]): return .previous
            case ("f", [.command]): return .ignore
            case ("v", [.command]): return .pass
            default: return .closeAndPass
            }
        }
        guard mods.isDisjoint(with: [.command, .control]) else { return .closeAndPass }
        if mods.contains(.option) {
            if keypad.contains(code) || (code == equalKey && mods.contains(.shift)) { return .closeAndPass }
            if let typed = layoutCharacter(key) { return .type(typed) }
            if key.baseCharacters == " " { return .type(" ") }
            return baseCharacter(key).map(QuickSearchKey.type) ?? .closeAndPass
        }
        if key.characters.isEmpty { return .ignore } // a dead key: its next key brings the character
        return isPrintable(key.characters) ? .type(key.characters) : .closeAndPass
    }

    /// The base character (⌥ removed) when it is one printable, non-space character.
    static func baseCharacter(_ key: KeyPress) -> String? {
        let base = key.baseCharacters
        guard base.count == 1, isPrintable(base), !base.allSatisfy(\.isWhitespace) else { return nil }
        return base
    }

    /// The ASCII character ⌥ typed when the layout needs ⌥ for it (it differs from the base character):
    /// German ⌥L `@`, ⌥5 `[`. Nil on layouts where ⌥ gives symbols (`∂`) or nothing (dead keys).
    static func layoutCharacter(_ key: KeyPress) -> String? {
        let typed = key.characters
        guard typed.unicodeScalars.count == 1, let scalar = typed.unicodeScalars.first,
              (0x21...0x7E).contains(scalar.value),
              typed.lowercased() != key.baseCharacters.lowercased() else { return nil }
        return typed
    }

    /// No control characters, no AppKit function-key characters (arrows, F-keys: U+F700–U+F8FF).
    static func isPrintable(_ text: String) -> Bool {
        !text.isEmpty && text.unicodeScalars.allSatisfy { scalar in
            !ShellQuote.isControl(scalar) && !(0xF700...0xF8FF).contains(scalar.value)
        }
    }
}

/// 027's words.
public enum QuickSearchText {
    public static let label = L10n.tr("quickSearch.label")
    public static let accessibilityLabel = L10n.tr("quickSearch.axLabel")
    public static let help = L10n.tr("quickSearch.help")

    public static func noMatch(_ text: String) -> String {
        L10n.tr("quickSearch.noMatch", text)
    }
}
