import Foundation

/// An action a function key cell names (008 data-model.md): cmdr's F-key bar slots.
public enum FunctionKeyAction: Sendable, Equatable, Hashable, CaseIterable {
    case rename, view, edit, copy, move, newFolder, delete, newFile, deletePermanently, openTerminal
    // The viewer's and editor's own keys (009, 010: Norton Commander's bar per mode).
    case wrap, unwrap, quit, hex, text, media, search, save
    // F6 between the viewer and the editor (011, Far Manager).
    case switchToEditor, switchToViewer

    /// cmdr's label (`fileExplorer.functionKeyBar.*Label`).
    public var label: String {
        switch self {
        case .rename: L10n.tr("common.rename")
        case .view: L10n.tr("keys.view")
        case .edit: L10n.tr("keys.edit")
        case .copy: L10n.tr("keys.copy")
        case .move: L10n.tr("keys.move")
        case .newFolder: L10n.tr("keys.newFolder")
        case .delete: L10n.tr("keys.delete")
        case .newFile: L10n.tr("keys.newFile")
        case .deletePermanently: L10n.tr("keys.permanently")
        case .openTerminal: L10n.tr("keys.terminal")
        case .wrap: L10n.tr("keys.wrap")
        case .unwrap: L10n.tr("keys.unwrap")
        case .quit: L10n.tr("keys.quit")
        case .hex: L10n.tr("panel.quick.hex")
        case .text: L10n.tr("keys.text")
        case .media: L10n.tr("keys.media")
        case .search: L10n.tr("keys.search")
        case .save: L10n.tr("keys.save")
        case .switchToEditor: L10n.tr("keys.edit")
        case .switchToViewer: L10n.tr("keys.view")
        }
    }

    /// Whether this app has the action yet. Unbuilt ones are dimmed placeholders (spec
    /// Clarifications). View is 009's viewer, Edit 010's editor.
    public var isBuilt: Bool {
        switch self {
        case .rename, .copy, .move, .openTerminal: true
        // 022: F8 Move to Trash, ⇧F8 Delete Permanently.
        case .delete, .deletePermanently: true
        case .view: Self.viewerBuilt
        case .edit: Self.editorBuilt
        case .newFolder, .newFile: false
        case .wrap, .unwrap, .quit, .hex, .text, .media, .search, .save: true
        case .switchToEditor, .switchToViewer: true
        }
    }

    /// F3 / F4 open the file inside the app: the viewer is 009, the editor 010.
    static let viewerBuilt = true
    static let editorBuilt = true

    /// The key its menu item shows.
    public var shortcut: Shortcut? {
        switch self {
        case .rename: .rename
        case .view: isBuilt ? .view : nil
        case .edit: isBuilt ? .edit : nil
        case .copy: .copy
        case .move: .move
        case .openTerminal: .openTerminalHere
        case .delete: .moveToTrash
        case .deletePermanently: .deletePermanently
        case .newFolder, .newFile: nil
        case .wrap, .unwrap, .quit, .hex, .text, .media, .search, .save: nil
        case .switchToEditor, .switchToViewer: nil
        }
    }
}

/// What the enabled rules read about the active pane and the window (data-model.md).
public struct FunctionKeyContext: Sendable, Equatable {
    /// The active pane shows a folder.
    public var hasFolder: Bool
    /// The cursor row is a real entry (not `..`, the list is not empty).
    public var cursorOnItem: Bool
    /// The cursor row is a file or a link to one (what View and Edit open).
    public var cursorOnFile: Bool
    /// The selection, else the cursor item, is not empty.
    public var hasCommandItems: Bool
    /// No copy or move is open or running and no sheet is on the window.
    public var canStartTransfer: Bool

    public init(hasFolder: Bool, cursorOnItem: Bool, cursorOnFile: Bool = false, hasCommandItems: Bool,
                canStartTransfer: Bool) {
        self.hasFolder = hasFolder
        self.cursorOnItem = cursorOnItem
        self.cursorOnFile = cursorOnFile && cursorOnItem
        self.hasCommandItems = hasCommandItems
        self.canStartTransfer = canStartTransfer
    }

    /// No active pane: everything off.
    public static let none = FunctionKeyContext(hasFolder: false, cursorOnItem: false, hasCommandItems: false,
                                                canStartTransfer: false)

    /// The context of a pane model.
    @MainActor
    public init(pane: PaneModel, canStartTransfer: Bool) {
        let kind = pane.cursorRow?.entry?.kind
        self.init(hasFolder: pane.folder != nil, cursorOnItem: kind != nil,
                  cursorOnFile: kind == .file || kind == .linkToFile, hasCommandItems: !pane.commandEntries.isEmpty, canStartTransfer: canStartTransfer)
    }
}

/// One cell of the bar (data-model.md).
public struct FunctionKeyCell: Sendable, Equatable {
    /// 3…9.
    public let number: Int
    public let shift: Bool
    /// Nil for an empty Shift slot.
    public let action: FunctionKeyAction?
    public let enabled: Bool

    public init(number: Int, shift: Bool, action: FunctionKeyAction?, enabled: Bool) {
        self.number = number
        self.shift = shift
        self.action = action
        self.enabled = enabled
    }

    /// "F5", or "⇧F6" in the Shift row.
    public var keyText: String { (shift ? "⇧" : "") + "F\(number)" }

    /// The action's label; empty for an empty slot.
    public var label: String { action?.label ?? "" }

    /// An unbuilt action or an empty slot: never enabled.
    public var isPlaceholder: Bool { !(action?.isBuilt ?? false) }

    /// What VoiceOver says (FR-016): "F5, Copy", "Shift-F6, Rename", "F3, View, not available
    /// yet", "Shift-F3, no action".
    public var accessibilityLabel: String {
        let key = shift ? L10n.tr("keys.shiftF", String(number)) : "F\(number)"
        guard let action else { return L10n.tr("keys.noAction", key) }
        return L10n.tr(action.isBuilt ? "keys.spoken" : "keys.spokenNotYet", key, action.label)
    }
}

/// The function key bar's slots and rules (008). The File menu's validation calls `isEnabled`
/// too, so a cell and its menu item always agree (FR-011).
public enum FunctionKeyBar {
    /// cmdr's slots F3 to F9 (F9 where "Open terminal here" exists, as here); cmdr's F2 Rename is
    /// left off (spec Clarifications: ⇧F6 renames).
    public static let keys = 3...9

    /// cmdr's plain and Shift rows (`defaultRow` / `shiftRow`).
    public static func action(key: Int, shift: Bool) -> FunctionKeyAction? {
        if shift {
            return switch key {
            case 4: .newFile
            case 6: .rename
            case 8: .deletePermanently
            default: nil
            }
        }
        return switch key {
        case 3: .view
        case 4: .edit
        case 5: .copy
        case 6: .move
        case 7: .newFolder
        case 8: .delete
        case 9: .openTerminal
        default: nil
        }
    }

    /// The one enabled rule for the bar and the menu (FR-007–FR-010).
    public static func isEnabled(_ action: FunctionKeyAction, in context: FunctionKeyContext) -> Bool {
        guard action.isBuilt else { return false }
        return switch action {
        // 022: delete follows F5/F6: items to act on, no file operation open or running.
        case .copy, .move, .delete, .deletePermanently: context.hasCommandItems && context.canStartTransfer
        case .rename: context.cursorOnItem && context.canStartTransfer
        case .openTerminal: context.hasFolder
        case .view, .edit: context.cursorOnFile
        // The viewer's and editor's keys are decided by their own rows below.
        case .wrap, .unwrap, .quit, .hex, .text, .media, .search, .save: true
        case .switchToEditor, .switchToViewer: true
        case .newFolder, .newFile: false
        }
    }

    /// The seven cells of the plain or Shift row, in key order.
    public static func cells(shift: Bool, context: FunctionKeyContext) -> [FunctionKeyCell] {
        keys.map { key in
            let action = action(key: key, shift: shift)
            return FunctionKeyCell(number: key, shift: shift, action: action,
                                   enabled: action.map { isEnabled($0, in: context) } ?? false)
        }
    }
}

/// What the viewer's key row reads (009).
public struct ViewerKeyState: Sendable, Equatable {
    public var mode: ViewerMode
    public var wrap: Bool
    /// The file is an image or a PDF (it has a Media view).
    public var hasMedia: Bool

    public init(mode: ViewerMode, wrap: Bool, hasMedia: Bool) {
        self.mode = mode
        self.wrap = wrap
        self.hasMedia = hasMedia
    }
}

extension FunctionKeyBar {
    /// Norton Commander's viewer row (009 Clarifications): F2 Wrap/Unwrap, F3 Quit, F4 Hex (or
    /// back to Text / Media), F6 Edit (011, Far Manager), F7 Search, F10 Quit. Shift changes
    /// nothing here. A read-only editor (010) shows this row with F6 View: it is the editor, and
    /// F6 goes to the viewer.
    public static func viewerCells(_ state: ViewerKeyState, switchTo: FileViewMode = .editor) -> [FunctionKeyCell] {
        let toggle: FunctionKeyAction = state.mode == .hex ? (state.hasMedia ? .media : .text) : .hex
        return [
            FunctionKeyCell(number: 2, shift: false, action: state.wrap ? .unwrap : .wrap, enabled: state.mode != .media),
            FunctionKeyCell(number: 3, shift: false, action: .quit, enabled: true),
            FunctionKeyCell(number: 4, shift: false, action: toggle, enabled: true),
            FunctionKeyCell(number: 6, shift: false, action: switchTo == .editor ? .switchToEditor : .switchToViewer,
                            enabled: true),
            FunctionKeyCell(number: 7, shift: false, action: .search, enabled: state.mode != .media),
            FunctionKeyCell(number: 10, shift: false, action: .quit, enabled: true),
        ]
    }

    /// Norton Commander's editor row (010): F2 Save, F6 View (011), F7 Search, F10 Quit.
    public static func editorCells(canSave: Bool) -> [FunctionKeyCell] {
        [
            FunctionKeyCell(number: 2, shift: false, action: .save, enabled: canSave),
            FunctionKeyCell(number: 6, shift: false, action: .switchToViewer, enabled: true),
            FunctionKeyCell(number: 7, shift: false, action: .search, enabled: true),
            FunctionKeyCell(number: 10, shift: false, action: .quit, enabled: true),
        ]
    }
}

/// The part of the Rename box selected when it opens (008 FR-013): the item's name without its
/// last extension (a folder, a dotfile or a name with no dot: the whole name).
public enum RenameField {
    /// `location` and `length` in UTF-16 units of `path`, for a text field's selected range.
    public static func selection(path: String, isFolder: Bool) -> (location: Int, length: Int) {
        let trimmed = path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
        let nameStart = trimmed.lastIndex(of: "/").map { trimmed.index(after: $0) } ?? trimmed.startIndex
        let name = trimmed[nameStart...]
        var nameEnd = trimmed.endIndex
        if !isFolder, let dot = name.lastIndex(of: "."), dot > name.startIndex {
            nameEnd = dot
        }
        let location = trimmed.utf16.distance(from: trimmed.startIndex, to: nameStart)
        let length = trimmed.utf16.distance(from: nameStart, to: nameEnd)
        return (location, length)
    }
}
