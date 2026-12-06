import Foundation

/// The modifier keys the command line reads (012).
public struct KeyModifiers: OptionSet, Sendable, Hashable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let command = KeyModifiers(rawValue: 1)
    public static let option = KeyModifiers(rawValue: 2)
    public static let control = KeyModifiers(rawValue: 4)
    public static let shift = KeyModifiers(rawValue: 8)
}

/// A key press, as AppKit reports it, without AppKit.
public struct KeyPress: Sendable, Equatable {
    /// The virtual key code (`kVK_*`).
    public var keyCode: UInt16
    /// The characters it produced (with modifiers applied).
    public var characters: String
    public var modifiers: KeyModifiers
    /// The layout's characters for the key without ⌥ (`charactersIgnoringModifiers`, ⇧ applied); 027's
    /// quick search reads it so ⌥D searches `d` (and a Russian layout's `в`), not `∂`.
    public var baseCharacters: String

    public init(keyCode: UInt16, characters: String, modifiers: KeyModifiers, baseCharacters: String = "") {
        self.keyCode = keyCode
        self.characters = characters
        self.modifiers = modifiers
        self.baseCharacters = baseCharacters
    }
}

/// What a key does to the shell's line while a pane's list has the keyboard (012).
public enum CommandLineAction: Sendable, Equatable {
    /// Type these characters into the line.
    case type(String)
    /// Send these bytes (an editing key). `marksText`: afterwards the line may hold text.
    case send([UInt8], marksText: Bool)
    /// Return: run the line.
    case run
    /// Esc / ⌃Y: clear the line.
    case clearLine
    /// A Far insertion key.
    case insert(CommandInsertion)
    /// ⌥F8: the terminal takes the keyboard and the shell's history search starts.
    case historySearch
    /// ⌃C.
    case interrupt
    /// ⌃O.
    case togglePanels
    /// ⌃P.
    case toggleOtherPane
    /// ⌃↑ (+1) / ⌃↓ (−1).
    case shiftPanels(Int)

    /// ⌃E ⌃U: to the end, then kill the whole line (zsh kill-whole-line; bash discards up to the end).
    public static let clearBytes: [UInt8] = [0x05, 0x15]
    public static let interruptBytes: [UInt8] = [0x03]
    /// ⌃R: the shell's incremental history search.
    public static let historySearchBytes: [UInt8] = [0x12]
}

/// Far Manager's command-line keys mapped to macOS (contracts/command-line-ui.md). Nil: the key stays
/// with the list.
public enum CommandLineKeys {
    // kVK_* codes.
    static let returnKey: UInt16 = 36, keypadEnter: UInt16 = 76, escape: UInt16 = 53
    static let delete: UInt16 = 51, forwardDelete: UInt16 = 117
    static let left: UInt16 = 123, right: UInt16 = 124, down: UInt16 = 125, up: UInt16 = 126
    static let keyJ: UInt16 = 38, keyF: UInt16 = 3, keyK: UInt16 = 40, keyY: UInt16 = 16
    static let keyE: UInt16 = 14, keyX: UInt16 = 7, keyC: UInt16 = 8, keyO: UInt16 = 31, keyP: UInt16 = 35
    static let semicolon: UInt16 = 41, leftBracket: UInt16 = 33, rightBracket: UInt16 = 30, f8: UInt16 = 100

    /// Characters that keep 006's selection meaning while nothing is typed.
    static let selectionKeys: Set<String> = [" ", "+", "-", "*"]

    public static func action(for key: KeyPress, lineHasText: Bool) -> CommandLineAction? {
        let mods = key.modifiers
        let code = key.keyCode
        let isReturn = code == returnKey || code == keypadEnter

        switch mods {
        case [.control]:
            switch code {
            case _ where isReturn, keyJ: return .insert(.activeName)
            case keyF: return .insert(.activeFullPath)
            case semicolon: return .insert(.otherFullPath)
            case leftBracket: return .insert(.leftFolder)
            case rightBracket: return .insert(.rightFolder)
            case keyE: return .send([0x1B, 0x5B, 0x41], marksText: true) // ↑: previous history entry
            case keyX: return .send([0x1B, 0x5B, 0x42], marksText: true) // ↓: next history entry
            case keyC: return .interrupt
            case keyO: return .togglePanels
            case keyP: return .toggleOtherPane
            case up: return .shiftPanels(1)
            case down: return .shiftPanels(-1)
            case keyK: return lineHasText ? .send([0x0B], marksText: true) : nil
            case keyY: return lineHasText ? .clearLine : nil
            default: return nil
            }
        case [.control, .shift]:
            switch code {
            case _ where isReturn: return .insert(.otherName)
            case leftBracket: return .insert(.activeFolder)
            case rightBracket: return .insert(.otherFolder)
            default: return nil
            }
        case [.option] where code == f8:
            return .historySearch
        default:
            break
        }

        if lineHasText, let bytes = editingBytes(code: code, modifiers: mods) {
            return .send(bytes, marksText: true)
        }
        if isReturn, mods.isDisjoint(with: [.command, .option, .control]) {
            return lineHasText ? .run : nil
        }
        if code == escape, mods.isEmpty {
            return lineHasText ? .clearLine : nil
        }
        return typed(key, lineHasText: lineHasText).map(CommandLineAction.type)
    }

    /// The shell's emacs-mode sequences for the editing keys.
    static func editingBytes(code: UInt16, modifiers: KeyModifiers) -> [UInt8]? {
        switch (code, modifiers) {
        case (delete, []): [0x7F]
        case (forwardDelete, []): [0x1B, 0x5B, 0x33, 0x7E]
        case (left, []): [0x1B, 0x5B, 0x44]
        case (right, []): [0x1B, 0x5B, 0x43]
        case (left, [.option]): [0x1B, 0x62]   // Esc b: word left
        case (right, [.option]): [0x1B, 0x66]  // Esc f: word right
        case (left, [.command]): [0x01]        // ⌃A: start of line
        case (right, [.command]): [0x05]       // ⌃E: end of line
        case (delete, [.option]): [0x1B, 0x7F] // delete word left
        case (forwardDelete, [.option]): [0x1B, 0x64] // Esc d: delete word right
        default: nil
        }
    }

    /// Printable characters to type, or nil.
    static func typed(_ key: KeyPress, lineHasText: Bool) -> String? {
        guard key.modifiers.isDisjoint(with: [.command, .control]), !key.characters.isEmpty else { return nil }
        let printable = key.characters.unicodeScalars.allSatisfy { scalar in
            !ShellQuote.isControl(scalar) && !(0xF700...0xF8FF).contains(scalar.value)
        }
        guard printable else { return nil }
        if !lineHasText, !key.modifiers.contains(.option), selectionKeys.contains(key.characters) { return nil }
        return key.characters
    }

    /// ⌘V from the panes: the clipboard's first line, control characters as spaces (nothing can
    /// run by pasting).
    public static func pasteText(_ clipboard: String) -> String {
        let firstLine = clipboard.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).first ?? ""
        return String(String.UnicodeScalarView(firstLine.unicodeScalars.map { ShellQuote.isControl($0) ? " " : $0 }))
    }
}

/// The command line's words (012): prompts, labels, announcements.
public enum CommandLineText {
    /// Far's `$p$g` before the shell starts: `~/dev/project>`.
    /// Far's `$p>` before the shell starts: the active pane's folder, home as `~` (012, 016 FR-008).
    /// With a `width` (in characters, at least 8), a longer prompt keeps the start of the path and
    /// its last folder with `…` between them (`~/dev/ve…/project>`), or only the end (`…oject>`)
    /// when the last folder alone is too long.
    public static func placeholderPrompt(folder: String?, home: String, width: Int? = nil) -> String {
        guard let folder else { return ">" }
        let home = home.trimmingTrailingSlash
        let text: String
        if folder == home {
            text = "~"
        } else if home != "/", folder.hasPrefix(home + "/") {
            text = "~" + folder.dropFirst(home.count)
        } else {
            text = folder
        }
        guard let width, width >= 8, text.count + 1 > width else { return text + ">" }
        let room = width - 1
        let lastSlash = text.lastIndex(of: "/")
        let last = lastSlash.map { String(text[$0...]) } ?? text
        if last.count + 2 <= room, last.count < text.count {
            return String(text.prefix(room - 1 - last.count)) + "…" + last + ">"
        }
        return "…" + String(text.suffix(room - 1)) + ">"
    }

    public static let terminalLabel = L10n.tr("keys.terminal")
    public static let commandLineLabel = L10n.tr("cmd.commandLine")
    public static let shellStarted = L10n.tr("cmd.shellStarted")
    public static let shellEnded = L10n.tr("cmd.shellEnded")
    public static let lineCleared = L10n.tr("cmd.lineCleared")
    public static let panelsHidden = L10n.tr("cmd.panelsHidden")
    public static let panelsShown = L10n.tr("cmd.panelsShown")
    public static let quitTitle = L10n.tr("cmd.quit.title")
    public static let quitMessage = L10n.tr("cmd.quit.message")

    public static func inserted(_ text: String) -> String {
        L10n.tr("cmd.inserted", text.trimmingCharacters(in: .whitespaces))
    }

    public static func commandFailed(status: Int) -> String {
        L10n.tr("cmd.failed", String(status))
    }

    /// After the pane followed the shell's `cd`: "Left pane: Documents".
    public static func paneFollowed(_ side: Side, folder: String) -> String {
        let name = folder == "/" ? "/" : (folder as NSString).lastPathComponent
        return L10n.tr(side == .left ? "cmd.followed.left" : "cmd.followed.right", name)
    }

    // View menu (Far Ctrl+O, Ctrl+Up / Ctrl+Down).
    public static let panelsMenuTitle = L10n.tr("cmd.panelsMenu")
    public static let growTerminal = L10n.tr("cmd.grow")
    public static let shrinkTerminal = L10n.tr("cmd.shrink")
    // 032: ⌥⌘← / ⌥⌘→ move the divider between the panels.
    public static let moveDividerLeft = L10n.tr("cmd.dividerLeft")
    public static let moveDividerRight = L10n.tr("cmd.dividerRight")
    public static let dividerLabel = L10n.tr("cmd.divider")

    /// The divider's VoiceOver value: "3 rows".
    public static func terminalRows(_ rows: Int) -> String {
        L10n.plural("cmd.rows", rows)
    }
}
