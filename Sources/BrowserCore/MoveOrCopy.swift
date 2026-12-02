import Foundation

// 021: the F6 dialog offers Copy next to Move (Option B). Pure: which action is the default and the
// footer's wording, as a function of the ⌥ key. The AppKit sheet only feeds it the modifier state.

/// The footer of the "move or copy" dialog (spec 021 FR-002–FR-005, data-model.md `MoveOrCopyFooter`).
public struct MoveOrCopyFooter: Sendable, Equatable {
    /// The rightmost, blue button: what ↩ does.
    public let primary: TransferKind
    /// The bordered button left of it, one click away.
    public let secondary: TransferKind
    /// The small grey hint on the left of the footer.
    public let hint: String
    /// The hint for VoiceOver, in words.
    public let hintAccessibility: String

    /// Normally Move is the default and Copy the secondary; while ⌥ is held they swap.
    public init(optionHeld: Bool) {
        if optionHeld {
            primary = .copy
            secondary = .move
            hint = MoveOrCopyText.optionHint
            hintAccessibility = MoveOrCopyText.optionHintSpoken
        } else {
            primary = .move
            secondary = .copy
            hint = MoveOrCopyText.hint
            hintAccessibility = MoveOrCopyText.hintSpoken
        }
    }

    /// What a Return does with these modifiers: ⌥↩ always copies (FR-005); a plain ↩ the default.
    public static func returnAction(optionHeld: Bool) -> TransferKind {
        MoveOrCopyFooter(optionHeld: optionHeld).primary
    }
}

/// Every user-visible string of the move-or-copy form (contracts/move-or-copy-ui.md).
public enum MoveOrCopyText {
    public static let hint = L10n.tr("moc.hint")
    public static let optionHint = L10n.tr("moc.optionHint")
    public static let hintSpoken = L10n.tr("moc.hintSpoken")
    public static let optionHintSpoken = L10n.tr("moc.optionHintSpoken")

    /// `Move or copy 1 file`, `Move or copy 2 files and 1 folder` (003/006 count wording).
    public static func dialogTitle(files: Int, folders: Int) -> String {
        CopyText.dialogTitle(files: files, folders: folders, verb: .moveOrCopy)
    }

    /// A button's title.
    public static func buttonTitle(_ kind: TransferKind) -> String {
        switch kind {
        case .copy: L10n.tr("moc.button.copy")
        case .move: L10n.tr("moc.button.move")
        }
    }

    /// A button's tooltip and VoiceOver help, which says how to reach it from the keyboard.
    public static func buttonHelp(_ kind: TransferKind, isDefault: Bool) -> String {
        switch (kind, isDefault) {
        case (.move, true): L10n.tr("moc.help.moveDefault")
        case (.move, false): L10n.tr("moc.help.move")
        case (.copy, _): L10n.tr("moc.help.copy")
        }
    }
}
