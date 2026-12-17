import Foundation

/// An action a function key cell names (008 data-model.md): cmdr's F-key bar slots.
public enum FunctionKeyAction: Sendable, Equatable, Hashable, CaseIterable {
    case rename, view, edit, copy, move, newFolder, delete, newFile, deletePermanently, openTerminal
    // The viewer's and editor's own keys (009, 010: Norton Commander's bar per mode).
    case wrap, unwrap, quit, hex, text, media, search, save
    // F6 between the viewer and the editor (011, Far Manager).
    case switchToEditor, switchToViewer
    // 030 US3: the Connections tab's row (Far NetBox): F4 Edit, F5 Duplicate, F6 Rename, F7 New group, F8 Delete,
    // ⇧F4 New.
    case connectionEdit, connectionDuplicate, connectionRename, connectionNewGroup, connectionDelete, connectionNew
    /// 031: ⇧F5 on a server tab whose account has a shell (Far's Shift+F5, `cp -R` on the server).
    case duplicateOnServer
    // 048 FR-040: the Network list's row: F3 Info, F4 Edit, F5 Duplicate, F6 Rename, F7 Add, F8 Remove.
    case networkInfo, networkEdit, networkDuplicate, networkRename, networkAdd, networkRemove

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
        case .connectionEdit: L10n.tr("keys.edit")
        case .connectionDuplicate: L10n.tr("keys.duplicate")
        case .connectionRename: L10n.tr("common.rename")
        case .connectionNewGroup: L10n.tr("keys.newGroup")
        case .connectionDelete: L10n.tr("keys.delete")
        case .connectionNew: L10n.tr("keys.newConnection")
        case .duplicateOnServer: L10n.tr("keys.duplicate")
        case .networkInfo: L10n.tr("keys.info")
        case .networkEdit: L10n.tr("keys.edit")
        case .networkDuplicate: L10n.tr("keys.duplicate")
        case .networkRename: L10n.tr("common.rename")
        case .networkAdd: L10n.tr("keys.add")
        case .networkRemove: L10n.tr("keys.remove")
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
        // 031: F7 / ⇧F4 on server tabs; 049 FR-040/FR-041: on local tabs too.
        case .newFolder, .newFile: true
        case .duplicateOnServer: true
        case .wrap, .unwrap, .quit, .hex, .text, .media, .search, .save: true
        case .switchToEditor, .switchToViewer: true
        case .connectionEdit, .connectionDuplicate, .connectionRename, .connectionNewGroup, .connectionDelete,
             .connectionNew: true
        case .networkInfo, .networkEdit, .networkDuplicate, .networkRename, .networkAdd, .networkRemove: true
        }
    }

    /// 031: built on a server tab (F7, ⇧F4 there; everything built anywhere).
    public var isBuiltOnServer: Bool {
        switch self {
        case .newFolder, .newFile: true
        default: isBuilt
        }
    }

    /// F3 / F4 open the file inside the app: the viewer is 009, the editor 010.
    static let viewerBuilt = true
    static let editorBuilt = true
    /// 030: on a server tab F4, F7, ⇧F4, F8 and ⇧F6 (built by 031).
    static let remoteWritesBuilt = true
    /// 030 US2 (tasks Phase 4): F5 and F6 between a server tab and a local folder.
    static let remoteTransfersBuilt = true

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
        case .duplicateOnServer: .duplicateOnServer
        case .wrap, .unwrap, .quit, .hex, .text, .media, .search, .save: nil
        case .switchToEditor, .switchToViewer: nil
        case .connectionEdit, .connectionDuplicate, .connectionRename, .connectionNewGroup, .connectionDelete,
             .connectionNew: nil
        case .networkInfo, .networkEdit, .networkDuplicate, .networkRename, .networkAdd, .networkRemove: nil
        }
    }

    /// 030: the Connections tab key each connection action stands for.
    public var connectionsKey: ConnectionsKey? {
        switch self {
        case .connectionEdit: .edit
        case .connectionDuplicate: .duplicate
        case .connectionRename: .rename
        case .connectionNewGroup: .newGroup
        case .connectionDelete: .delete
        case .connectionNew: .new
        default: nil
        }
    }

    /// 048: the Network list's key each network action stands for.
    public var networkKey: NetworkKey? {
        switch self {
        case .networkInfo: .properties
        case .networkEdit: .edit
        case .networkDuplicate: .duplicate
        case .networkRename: .rename
        case .networkAdd: .add
        case .networkRemove: .remove
        default: nil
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
    /// 030: the active pane shows a server folder (or its placeholder).
    public var isRemote: Bool
    /// 030: …and its connection is up (not stale, not a placeholder).
    public var remoteConnected: Bool
    /// 030 FR-074: the other pane shows a connected server tab (F5 reads Upload on a local tab).
    public var otherRemoteConnected = false
    /// 031: the active server tab's account has a shell (⇧F5 Duplicate, same-server F5).
    public var remoteShell = false
    /// 031: the other pane is a connected tab of the active tab's server (F5 reads Copy, needs a shell).
    public var otherSameServer = false
    /// 035 FR-014: the other pane shows a tree with no single target folder: F5 / F6 towards it are off.
    public var otherTreeNeedsFolder = false
    /// 050: the active pane shows a folder inside an archive.
    public var archive: ArchiveKeyFacts?
    /// 050: the other pane shows a folder inside an archive (F5 / F6 add / move in).
    public var otherArchive: ArchiveKeyFacts?

    public init(hasFolder: Bool, cursorOnItem: Bool, cursorOnFile: Bool = false, hasCommandItems: Bool,
                canStartTransfer: Bool, isRemote: Bool = false, remoteConnected: Bool = false) {
        self.hasFolder = hasFolder
        self.cursorOnItem = cursorOnItem
        self.cursorOnFile = cursorOnFile && cursorOnItem
        self.hasCommandItems = hasCommandItems
        self.canStartTransfer = canStartTransfer
        self.isRemote = isRemote
        self.remoteConnected = isRemote && remoteConnected
    }

    /// No active pane: everything off.
    public static let none = FunctionKeyContext(hasFolder: false, cursorOnItem: false, hasCommandItems: false,
                                                canStartTransfer: false)

    /// The context of a pane model.
    @MainActor
    public init(pane: PaneModel, canStartTransfer: Bool) {
        let kind = pane.cursorRow?.entry?.kind
        self.init(hasFolder: pane.folder != nil, cursorOnItem: kind != nil,
                  cursorOnFile: kind == .file || kind == .linkToFile, hasCommandItems: !pane.commandEntries.isEmpty,
                  canStartTransfer: canStartTransfer, isRemote: pane.showsRemote, remoteConnected: pane.remoteConnected)
        archive = ArchiveKeyFacts(pane: pane)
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
    /// A label other than the action's (030: Download / Upload on F5).
    public let labelOverride: String?
    /// 031: whether the action is built where the cell is (F7 / ⇧F4 on a server tab); nil: `action.isBuilt`.
    public let builtHere: Bool?
    /// 035: why the cell is dimmed, as its tooltip ("Choose one folder in the tree"); nil otherwise.
    public let note: String?

    public init(number: Int, shift: Bool, action: FunctionKeyAction?, enabled: Bool, label: String? = nil,
                builtHere: Bool? = nil, note: String? = nil) {
        self.number = number
        self.shift = shift
        self.action = action
        self.enabled = enabled
        labelOverride = label
        self.builtHere = builtHere
        self.note = note
    }

    /// "F5", or "⇧F6" in the Shift row.
    public var keyText: String { (shift ? "⇧" : "") + "F\(number)" }

    /// The action's label; empty for an empty slot.
    public var label: String { labelOverride ?? action?.label ?? "" }

    /// An unbuilt action or an empty slot: never enabled.
    public var isPlaceholder: Bool { !(builtHere ?? action?.isBuilt ?? false) }

    /// What VoiceOver says (FR-016): "F5, Copy", "Shift-F6, Rename", "F3, View, not available
    /// yet", "Shift-F3, no action".
    public var accessibilityLabel: String {
        let key = shift ? L10n.tr("keys.shiftF", String(number)) : "F\(number)"
        guard let action else { return L10n.tr("keys.noAction", key) }
        return L10n.tr(isPlaceholder ? "keys.spokenNotYet" : "keys.spoken", key, label)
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
        // 050 FR-120–FR-125: inside an archive, and towards one, the capability table decides.
        if let archive = context.archive { return archiveVerdict(action, archive, in: context) == .allowed }
        if let other = context.otherArchive, action == .copy || action == .move, !context.isRemote {
            return archiveVerdict(action, other, towards: true, in: context) == .allowed
        }
        if context.isRemote { return action.isBuiltOnServer && isEnabledOnServer(action, in: context) }
        guard action.isBuilt else { return false }
        return switch action {
        // 022: delete follows F5/F6: items to act on, no file operation open or running.
        case .copy, .move: context.hasCommandItems && context.canStartTransfer && !context.otherTreeNeedsFolder
        case .delete, .deletePermanently: context.hasCommandItems && context.canStartTransfer
        case .rename: context.cursorOnItem && context.canStartTransfer
        case .openTerminal: context.hasFolder
        case .view, .edit: context.cursorOnFile
        // The viewer's and editor's keys are decided by their own rows below.
        case .wrap, .unwrap, .quit, .hex, .text, .media, .search, .save: true
        case .switchToEditor, .switchToViewer: true
        // 049 FR-043: a folder shown (not a Found tab) and no file operation running.
        case .newFolder, .newFile: context.hasFolder && context.canStartTransfer
        // 031: server tabs only.
        case .duplicateOnServer: false
        // Only on the Connections tab's own row (`connectionCells`).
        case .connectionEdit, .connectionDuplicate, .connectionRename, .connectionNewGroup, .connectionDelete,
             .connectionNew: false
        // 048: only on the Network list's own row (`networkCells`).
        case .networkInfo, .networkEdit, .networkDuplicate, .networkRename, .networkAdd, .networkRemove: false
        }
    }

    /// 030: a server tab. Nothing runs without a live connection; F9 (a local terminal) never; F3 views a file
    /// through a private copy. The writing keys follow `remoteWritesBuilt`.
    static func isEnabledOnServer(_ action: FunctionKeyAction, in context: FunctionKeyContext) -> Bool {
        guard context.remoteConnected else {
            return switch action {
            case .wrap, .unwrap, .quit, .hex, .text, .media, .search, .save, .switchToEditor, .switchToViewer: true
            default: false
            }
        }
        return switch action {
        case .view: context.cursorOnFile
        case .openTerminal: false
        case .edit: FunctionKeyAction.remoteWritesBuilt && context.cursorOnFile
        case .copy:
            // 031: between two tabs of one server F5 copies with `cp -R`, which needs a shell.
            FunctionKeyAction.remoteTransfersBuilt && context.hasCommandItems && context.canStartTransfer
                && (!context.otherSameServer || context.remoteShell)
        case .move:
            FunctionKeyAction.remoteTransfersBuilt && context.hasCommandItems && context.canStartTransfer
        case .delete, .deletePermanently:
            FunctionKeyAction.remoteWritesBuilt && context.hasCommandItems && context.canStartTransfer
        case .rename: FunctionKeyAction.remoteWritesBuilt && context.cursorOnItem && context.canStartTransfer
        case .newFolder, .newFile: FunctionKeyAction.remoteWritesBuilt && context.canStartTransfer
        case .duplicateOnServer: context.remoteShell && context.hasCommandItems && context.canStartTransfer
        case .wrap, .unwrap, .quit, .hex, .text, .media, .search, .save, .switchToEditor, .switchToViewer: true
        case .connectionEdit, .connectionDuplicate, .connectionRename, .connectionNewGroup, .connectionDelete,
             .connectionNew: false
        // 048: only on the Network list's own row (`networkCells`).
        case .networkInfo, .networkEdit, .networkDuplicate, .networkRename, .networkAdd, .networkRemove: false
        }
    }

    /// The seven cells of the plain or Shift row, in key order. 030 FR-074: F5 reads Download on a server tab and
    /// Upload on a local tab facing a connected server tab.
    public static func cells(shift: Bool, context: FunctionKeyContext) -> [FunctionKeyCell] {
        keys.map { key in
            var action = action(key: key, shift: shift)
            // 031: ⇧F5 Duplicate on a server tab with a shell.
            if shift, key == 5, context.isRemote, context.remoteShell { action = .duplicateOnServer }
            var label: String?
            if action == .copy {
                if context.isRemote {
                    label = L10n.tr(context.otherSameServer ? "keys.copy" : "keys.download")
                } else if context.otherRemoteConnected {
                    label = L10n.tr("keys.upload")
                }
            }
            // 035: F5 / F6 towards a tree with no single folder say why they are off.
            var note = (action == .copy || action == .move) && context.otherTreeNeedsFolder && !context.isRemote
                ? TreeText.chooseOneFolder : nil
            // 050 FR-121: Extract / Move out inside an archive, Add / Move in towards one; a dimmed key says why.
            if let action, let facts = context.archive ?? (action == .copy || action == .move ? context.otherArchive : nil) {
                let towards = context.archive == nil
                label = ArchiveKeys.label(action, facts, towards: towards) ?? label
                if case .refused(let reason) = archiveVerdict(action, facts, towards: towards, in: context) { note = reason }
            }
            return FunctionKeyCell(number: key, shift: shift, action: action,
                                   enabled: action.map { isEnabled($0, in: context) } ?? false, label: label,
                                   builtHere: context.isRemote ? action?.isBuiltOnServer : nil, note: note)
        }
    }
}

/// 050: what a function key needs to know about an open archive.
public struct ArchiveKeyFacts: Sendable, Equatable {
    public var format: ArchiveFormat
    public var state: ArchiveState

    public init(format: ArchiveFormat, state: ArchiveState) {
        self.format = format
        self.state = state
    }

    /// The pane's open archive, if it shows a folder inside one (cheap: the kept listing and one `access`).
    @MainActor
    public init?(pane: PaneModel) {
        guard let ref = pane.archiveRef, let listing = pane.archiveListing else { return nil }
        var state = listing.state
        state.insideArchive = ref.outer != nil
        state.onReadOnlyVolume = access(ref.archive.deletingLastPathComponent().path, W_OK) != 0
        self.init(format: listing.format, state: state)
    }
}

/// 050 FR-121: the keys' archive words.
public enum ArchiveKeys {
    public static func command(_ action: FunctionKeyAction, towards: Bool) -> ArchiveCommand? {
        if towards {
            return switch action {
            case .copy: .add
            case .move: .add
            default: nil
            }
        }
        return switch action {
        case .view: .view
        case .edit: .view
        case .copy: .extract
        case .move: .moveOut
        case .newFolder: .makeFolder
        case .rename: .rename
        case .delete, .deletePermanently: .delete
        default: nil
        }
    }

    public static func label(_ action: FunctionKeyAction, _ facts: ArchiveKeyFacts, towards: Bool) -> String? {
        switch (action, towards) {
        case (.copy, false): ArchiveText.keyExtract
        case (.move, false): ArchiveText.keyMoveOut
        case (.copy, true):
            ArchiveCapabilities.offersArchiveAgain(format: facts.format, state: facts.state) ? ArchiveText.keyArchive
                : ArchiveText.keyAdd
        case (.move, true): ArchiveText.keyMoveIn
        default: nil
        }
    }
}

extension FunctionKeyBar {
    /// 050 FR-125: a key against the open archive (`towards`: the other pane's, for F5 / F6).
    public static func archiveVerdict(_ action: FunctionKeyAction, _ facts: ArchiveKeyFacts, towards: Bool = false,
                                      in context: FunctionKeyContext) -> ArchiveVerdict {
        let busy = ArchiveVerdict.refused(ArchiveText.busyArchive)
        switch action {
        case .wrap, .unwrap, .quit, .hex, .text, .media, .search, .save, .switchToEditor, .switchToViewer: return .allowed
        default: break
        }
        guard let command = ArchiveKeys.command(action, towards: towards) else { return .refused(ArchiveText.notInArchive) }
        switch action {
        case .view, .edit: guard context.cursorOnFile else { return .refused("") }
        case .rename: guard context.cursorOnItem else { return .refused("") }
        case .copy, .move, .delete, .deletePermanently: guard context.hasCommandItems else { return .refused("") }
        default: break
        }
        if action != .view, action != .edit, !context.canStartTransfer { return busy }
        // F5 into a compressed tar archives again (FR-063).
        if towards, action == .copy, ArchiveCapabilities.offersArchiveAgain(format: facts.format, state: facts.state) {
            return .allowed
        }
        return ArchiveCapabilities.verdict(command, format: facts.format, state: facts.state)
    }
}

extension FunctionKeyBar {
    /// 030 US3 (FR-023): the Connections tab's row, F3 to F9 like the panes' row. Plain: F4 Edit, F5 Duplicate,
    /// F6 Rename, F7 New group, F8 Delete; Shift: ⇧F4 New, ⇧F6 Rename, ⇧F8 Delete. A cell is enabled when its
    /// key does something on the cursor row (`available`, from `ConnectionsBrowser.availableKeys`) and
    /// `canAct` (no sheet on the window).
    public static func connectionCells(shift: Bool, available: Set<ConnectionsKey>, canAct: Bool) -> [FunctionKeyCell] {
        keys.map { key in
            let action: FunctionKeyAction? = if shift {
                switch key {
                case 4: .connectionNew
                case 6: .connectionRename
                case 8: .connectionDelete
                default: nil
                }
            } else {
                switch key {
                case 4: .connectionEdit
                case 5: .connectionDuplicate
                case 6: .connectionRename
                case 7: .connectionNewGroup
                case 8: .connectionDelete
                default: nil
                }
            }
            let enabled = canAct && (action?.connectionsKey.map(available.contains) ?? false)
            return FunctionKeyCell(number: key, shift: shift, action: action, enabled: enabled)
        }
    }
}

extension FunctionKeyBar {
    /// 048 FR-040: the Network list's row, F3 to F9. A cell is enabled when its key does something on the cursor row
    /// (`available`, from `NetworkBrowser.availableKeys`) and `canAct` (no sheet on the window). Shift: ⇧F6 Rename.
    public static func networkCells(shift: Bool, available: Set<NetworkKey>, canAct: Bool) -> [FunctionKeyCell] {
        keys.map { key in
            let action: FunctionKeyAction? = switch (shift, key) {
            case (false, 3): .networkInfo
            case (false, 4): .networkEdit
            case (false, 5): .networkDuplicate
            case (_, 6): .networkRename
            case (false, 7): .networkAdd
            case (false, 8): .networkRemove
            default: nil
            }
            let enabled = canAct && (action?.networkKey.map(available.contains) ?? false)
            return FunctionKeyCell(number: key, shift: shift, action: action, enabled: enabled)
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
