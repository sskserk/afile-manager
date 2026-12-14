import Foundation
import Testing
@testable import BrowserCore

/// 008: the function key bar's slots, labels and enabled rules (spec FR-001–FR-016).
@Suite struct FunctionKeyTests {
    let idle = FunctionKeyContext(hasFolder: true, cursorOnItem: true, cursorOnFile: true, hasCommandItems: true,
                                  canStartTransfer: true)
    /// F3 / F4 are placeholders in 008 and real once 009 / 010 land.
    let viewBuilt = FunctionKeyAction.view.isBuilt
    let editBuilt = FunctionKeyAction.edit.isBuilt

    func enabled(_ cells: [FunctionKeyCell]) -> [String] {
        cells.filter(\.enabled).map(\.keyText)
    }

    // MARK: Rows

    @Test func plainRowIsCmdrsSlotsF3ToF9WithoutF2() {
        let cells = FunctionKeyBar.cells(shift: false, context: idle)
        #expect(cells.map(\.number) == Array(3...9))
        #expect(cells.map(\.keyText) == ["F3", "F4", "F5", "F6", "F7", "F8", "F9"])
        #expect(cells.map(\.label) == ["View", "Edit", "Copy", "Move", "New folder", "Delete", "Terminal"])
        #expect(FunctionKeyBar.action(key: 2, shift: false) == nil)
        #expect(cells.allSatisfy { !$0.shift })
    }

    @Test func shiftRowKeepsEightSlotsWithCmdrsShiftActions() {
        let cells = FunctionKeyBar.cells(shift: true, context: idle)
        #expect(cells.map(\.keyText) == ["⇧F3", "⇧F4", "⇧F5", "⇧F6", "⇧F7", "⇧F8", "⇧F9"])
        #expect(cells.map(\.action) == [nil, .newFile, nil, .rename, nil, .deletePermanently, nil])
        #expect(cells.map(\.label) == ["", "New file", "", "Rename", "", "Permanently", ""])
    }

    @Test func spokenLabels() {
        let plain = FunctionKeyBar.cells(shift: false, context: idle)
        #expect(plain[2].accessibilityLabel == "F5, Copy")
        #expect(plain[3].accessibilityLabel == "F6, Move")
        #expect(plain[0].accessibilityLabel == (viewBuilt ? "F3, View" : "F3, View, not available yet"))
        #expect(plain[4].accessibilityLabel == "F7, New folder")
        #expect(plain[6].accessibilityLabel == "F9, Terminal")
        let shift = FunctionKeyBar.cells(shift: true, context: idle)
        #expect(shift[3].accessibilityLabel == "Shift-F6, Rename")
        #expect(shift[0].accessibilityLabel == "Shift-F3, no action")
        #expect(shift[1].accessibilityLabel == "Shift-F4, New file")
    }

    @Test func outOfRangeKeysHaveNoAction() {
        for shift in [false, true] {
            #expect(FunctionKeyBar.action(key: 1, shift: shift) == nil)
            #expect(FunctionKeyBar.action(key: 10, shift: shift) == nil)
        }
    }

    // MARK: Enabled rules

    @Test func idleWithAFileEnablesOnlyBuiltActions() {
        let expected = (viewBuilt ? ["F3"] : []) + (editBuilt ? ["F4"] : []) + ["F5", "F6", "F7", "F8", "F9"]
        #expect(enabled(FunctionKeyBar.cells(shift: false, context: idle)) == expected)
        #expect(enabled(FunctionKeyBar.cells(shift: true, context: idle)) == ["⇧F4", "⇧F6", "⇧F8"])
    }

    @Test func placeholdersAndEmptySlotsAreNeverEnabled() {
        for shift in [false, true] {
            for cell in FunctionKeyBar.cells(shift: shift, context: idle) where cell.isPlaceholder {
                #expect(!cell.enabled)
            }
        }
        let placeholders = FunctionKeyAction.allCases.filter { !$0.isBuilt }
        // 049: F7 / ⇧F4 are built on local tabs too.
        #expect(!placeholders.contains(.newFolder) && !placeholders.contains(.newFile))
        // 022: F8 / ⇧F8 are built.
        #expect(!placeholders.contains(.delete) && !placeholders.contains(.deletePermanently))
        #expect(FunctionKeyAction.delete.shortcut == Shortcut(.f8))
        #expect(FunctionKeyAction.deletePermanently.shortcut == Shortcut(.f8, shift: true))
        #expect(FunctionKeyAction.delete.label == "Delete" && FunctionKeyAction.deletePermanently.label == "Permanently")
        for action in placeholders {
            #expect(!FunctionKeyBar.isEnabled(action, in: idle))
            #expect(action.shortcut == nil)
        }
    }

    @Test func noPaneDisablesEverything() {
        for shift in [false, true] {
            #expect(enabled(FunctionKeyBar.cells(shift: shift, context: .none)).isEmpty)
        }
    }

    @Test func parentRowWithNothingSelected() {
        let context = FunctionKeyContext(hasFolder: true, cursorOnItem: false, hasCommandItems: false,
                                         canStartTransfer: true)
        // 049: F7 / ⇧F4 need only a folder.
        #expect(enabled(FunctionKeyBar.cells(shift: false, context: context)) == ["F7", "F9"])
        #expect(enabled(FunctionKeyBar.cells(shift: true, context: context)) == ["⇧F4"])
    }

    @Test func parentRowWithASelectionAllowsCopyAndMoveButNotRename() {
        let context = FunctionKeyContext(hasFolder: true, cursorOnItem: false, hasCommandItems: true,
                                         canStartTransfer: true)
        #expect(enabled(FunctionKeyBar.cells(shift: false, context: context)) == ["F5", "F6", "F7", "F8", "F9"])
        #expect(enabled(FunctionKeyBar.cells(shift: true, context: context)) == ["⇧F4", "⇧F8"])
    }

    @Test func busyDisablesTransfersAndRenameButNotTerminalViewOrEdit() {
        var context = idle
        context.canStartTransfer = false
        let expected = (viewBuilt ? ["F3"] : []) + (editBuilt ? ["F4"] : []) + ["F9"]
        #expect(enabled(FunctionKeyBar.cells(shift: false, context: context)) == expected)
        #expect(enabled(FunctionKeyBar.cells(shift: true, context: context)).isEmpty)
    }

    @Test func menuAndBarAnswerTheSame() {
        // FR-011: every cell's enabled flag is `isEnabled` for its action, in every context.
        let flags = [false, true]
        for a in flags { for b in flags { for c in flags { for d in flags { for e in flags {
            let context = FunctionKeyContext(hasFolder: a, cursorOnItem: b, cursorOnFile: e, hasCommandItems: c,
                                             canStartTransfer: d)
            for shift in flags {
                for cell in FunctionKeyBar.cells(shift: shift, context: context) {
                    #expect(cell.enabled == (cell.action.map { FunctionKeyBar.isEnabled($0, in: context) } ?? false))
                }
            }
        } } } } }
    }

    @Test func viewAndEditNeedAFileUnderTheCursor() {
        let folder = FunctionKeyContext(hasFolder: true, cursorOnItem: true, cursorOnFile: false, hasCommandItems: true,
                                        canStartTransfer: true)
        #expect(!FunctionKeyBar.isEnabled(.view, in: folder) && !FunctionKeyBar.isEnabled(.edit, in: folder))
        // `..` is never a file, even if asked.
        let parent = FunctionKeyContext(hasFolder: true, cursorOnItem: false, cursorOnFile: true, hasCommandItems: false,
                                        canStartTransfer: true)
        #expect(!parent.cursorOnFile)
        #expect(FunctionKeyBar.isEnabled(.view, in: idle) == viewBuilt)
        #expect(FunctionKeyBar.isEnabled(.edit, in: idle) == editBuilt)
    }

    @Test func shortcuts() {
        #expect(FunctionKeyAction.copy.shortcut == Shortcut(.f5))
        #expect(FunctionKeyAction.move.shortcut == Shortcut(.f6))
        #expect(FunctionKeyAction.rename.shortcut == Shortcut(.f6, shift: true))
        #expect(FunctionKeyAction.openTerminal.shortcut == Shortcut(.f9))
        #expect(Shortcut.view == Shortcut(.f3) && Shortcut.edit == Shortcut(.f4))
        #expect(FunctionKeyAction.view.shortcut == (viewBuilt ? Shortcut(.f3) : nil))
    }

    // MARK: Rename field

    func selected(_ path: String, folder: Bool = false) -> String {
        let range = RenameField.selection(path: path, isFolder: folder)
        let units = Array(path.utf16)
        return String(decoding: units[range.location..<(range.location + range.length)], as: UTF16.self)
    }

    @Test func renameSelectsTheStem() {
        #expect(selected("/Users/me/notes.txt") == "notes")
        #expect(selected("/a/archive.tar.gz") == "archive.tar")
        #expect(selected("/a/README") == "README")
        #expect(selected("/a/.zshrc") == ".zshrc")
        #expect(selected("/a/.config.json") == ".config")
        #expect(selected("/a/Photos.library", folder: true) == "Photos.library")
        #expect(selected("/a/b/", folder: true) == "b")
        #expect(selected("name.txt") == "name")
    }

    @Test func renameSelectionCountsUTF16() {
        #expect(selected("/Fotos/Café 😀 plan.pdf") == "Café 😀 plan")
        let range = RenameField.selection(path: "/é/😀.txt", isFolder: false)
        #expect(range.location == 3 && range.length == 2)
    }
}

/// 008: the context read off a real pane (temp folders only).
@MainActor
@Suite struct FunctionKeyPaneTests {
    @Test func contextFollowsCursorAndSelection() async throws {
        let tree = try TempTree()
        try tree.file("a.txt")
        let model = PaneModel(side: .left, startFolder: tree.root, watchFolders: false)
        await model.start().value

        model.moveCursor(to: 0) // ..
        var context = FunctionKeyContext(pane: model, canStartTransfer: true)
        #expect(context == FunctionKeyContext(hasFolder: true, cursorOnItem: false, hasCommandItems: false,
                                              canStartTransfer: true))
        model.selectAll()
        context = FunctionKeyContext(pane: model, canStartTransfer: true)
        #expect(context.hasCommandItems && !context.cursorOnItem)

        model.deselectAll()
        model.moveCursor(to: 1) // a.txt
        context = FunctionKeyContext(pane: model, canStartTransfer: false)
        #expect(context.cursorOnItem && context.cursorOnFile && context.hasCommandItems && !context.canStartTransfer)
        #expect(!FunctionKeyBar.isEnabled(.copy, in: context))
    }

    /// 049: and New Folder.
    @Test func emptyFolderOffersOnlyTerminalAndNewFolder() async throws {
        let tree = try TempTree()
        let model = PaneModel(side: .left, startFolder: tree.root, watchFolders: false)
        await model.start().value
        let context = FunctionKeyContext(pane: model, canStartTransfer: true)
        let on = FunctionKeyBar.cells(shift: false, context: context).filter(\.enabled).map(\.keyText)
        #expect(on == ["F7", "F9"])
    }
}

/// 009 / 010: the bar's rows while the viewer or the editor covers the panes (Norton Commander).
@Suite struct FunctionKeyModeTests {
    func row(_ cells: [FunctionKeyCell]) -> [String] {
        cells.map { "\($0.keyText) \($0.label)\($0.enabled ? "" : " (off)")" }
    }

    @Test func viewerRowFollowsNortonCommander() {
        let text = FunctionKeyBar.viewerCells(ViewerKeyState(mode: .text, wrap: false, hasMedia: false))
        #expect(row(text) == ["F2 Wrap", "F3 Quit", "F4 Hex", "F6 Edit", "F7 Search", "F10 Quit"])
        #expect(text.map(\.accessibilityLabel) == ["F2, Wrap", "F3, Quit", "F4, Hex", "F6, Edit", "F7, Search", "F10, Quit"])
        let wrapped = FunctionKeyBar.viewerCells(ViewerKeyState(mode: .text, wrap: true, hasMedia: false))
        #expect(wrapped[0].label == "Unwrap")
        let hex = FunctionKeyBar.viewerCells(ViewerKeyState(mode: .hex, wrap: false, hasMedia: false))
        #expect(hex[2].label == "Text")
        let hexOfImage = FunctionKeyBar.viewerCells(ViewerKeyState(mode: .hex, wrap: false, hasMedia: true))
        #expect(hexOfImage[2].label == "Media")
        let media = FunctionKeyBar.viewerCells(ViewerKeyState(mode: .media, wrap: false, hasMedia: true))
        #expect(row(media) == ["F2 Wrap (off)", "F3 Quit", "F4 Hex", "F6 Edit", "F7 Search (off)", "F10 Quit"])
    }

    @Test func editorRowSavesSearchesQuits() {
        #expect(row(FunctionKeyBar.editorCells(canSave: true)) == ["F2 Save", "F6 View", "F7 Search", "F10 Quit"])
        #expect(row(FunctionKeyBar.editorCells(canSave: false)) == ["F2 Save (off)", "F6 View", "F7 Search", "F10 Quit"])
    }

    @Test func panesRowStillHasNoF2() {
        let context = FunctionKeyContext(hasFolder: true, cursorOnItem: true, cursorOnFile: true, hasCommandItems: true,
                                         canStartTransfer: true)
        #expect(!FunctionKeyBar.cells(shift: false, context: context).contains { $0.number == 2 })
    }
}

/// 009: panes hidden behind the viewer stop watching and come back as they were.
@MainActor
@Suite struct PaneSuspendTests {
    @Test func suspendStopsWatchingAndResumeRereadsKeepingCursorAndSelection() async throws {
        let tree = try TempTree()
        for name in ["a", "b", "c"] { try tree.file(name) }
        let model = PaneModel(side: .left, startFolder: tree.root)
        await model.start().value
        #expect(model.isWatching)
        model.moveCursor(to: 2)
        model.toggleSelection(advance: false)
        model.suspend()
        #expect(!model.isWatching && model.isSuspended)
        try tree.file("d")
        model.resume()
        #expect(model.isWatching && !model.isSuspended)
        // Let the re-read finish.
        for _ in 0..<200 where !model.rows.contains(where: { $0.entry?.name == "d" }) {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(model.rows.contains { $0.entry?.name == "d" })
        #expect(model.cursorName == "b")
        #expect(model.selectedEntries.map(\.name) == ["b"])
        model.stop()
    }
}

// MARK: - 030 remote tabs (T035)

@Suite struct RemoteFunctionKeyTests {
    func context(connected: Bool, onFile: Bool = true) -> FunctionKeyContext {
        FunctionKeyContext(hasFolder: false, cursorOnItem: true, cursorOnFile: onFile, hasCommandItems: true,
                           canStartTransfer: true, isRemote: true, remoteConnected: connected)
    }

    @Test func connectedServerTab() {
        let live = context(connected: true)
        #expect(FunctionKeyBar.isEnabled(.view, in: live))
        #expect(!FunctionKeyBar.isEnabled(.view, in: context(connected: true, onFile: false)))
        #expect(!FunctionKeyBar.isEnabled(.openTerminal, in: live))
        // US2: F5 / F6 work on a server; 031 builds F4, F7, ⇧F4, ⇧F6, F8 and ⇧F8 there.
        #expect(FunctionKeyBar.isEnabled(.copy, in: live))
        #expect(FunctionKeyBar.isEnabled(.move, in: live))
        var busy = live
        busy.canStartTransfer = false
        #expect(!FunctionKeyBar.isEnabled(.copy, in: busy))
        for action in [FunctionKeyAction.edit, .delete, .deletePermanently, .rename, .newFolder, .newFile] {
            #expect(FunctionKeyBar.isEnabled(action, in: live), "\(action)")
        }
        for action in [FunctionKeyAction.delete, .deletePermanently, .rename, .newFolder, .newFile] {
            #expect(!FunctionKeyBar.isEnabled(action, in: busy), "\(action)")
        }
        #expect(!FunctionKeyBar.isEnabled(.edit, in: context(connected: true, onFile: false)))
        #expect(FunctionKeyAction.remoteWritesBuilt)
    }

    /// 031: ⇧F5 Duplicate appears on a server tab only with a shell; F5 needs one between two tabs of one server
    /// and then reads Copy; F7 / ⇧F4 are real cells there and (049) on local tabs.
    @Test func serverShellKeys() {
        var live = context(connected: true)
        #expect(FunctionKeyBar.cells(shift: true, context: live).first { $0.number == 5 }?.action == nil)
        #expect(!FunctionKeyBar.isEnabled(.duplicateOnServer, in: live))
        live.remoteShell = true
        let shift = FunctionKeyBar.cells(shift: true, context: live)
        #expect(shift.first { $0.number == 5 }?.action == .duplicateOnServer)
        #expect(shift.first { $0.number == 5 }?.enabled == true)
        #expect(shift.first { $0.number == 5 }?.label == L10n.tr("keys.duplicate"))
        #expect(shift.first { $0.number == 4 }.map { $0.enabled && !$0.isPlaceholder } == true)
        #expect(FunctionKeyBar.cells(shift: false, context: live).first { $0.number == 7 }.map { $0.enabled && !$0.isPlaceholder } == true)
        var same = context(connected: true)
        same.otherSameServer = true
        #expect(!FunctionKeyBar.isEnabled(.copy, in: same))
        same.remoteShell = true
        #expect(FunctionKeyBar.isEnabled(.copy, in: same))
        #expect(FunctionKeyBar.cells(shift: false, context: same).first { $0.number == 5 }?.label == L10n.tr("keys.copy"))
        #expect(FunctionKeyBar.isEnabled(.move, in: same))
        let local = FunctionKeyContext(hasFolder: true, cursorOnItem: true, cursorOnFile: true, hasCommandItems: true,
                                       canStartTransfer: true)
        let f7 = FunctionKeyBar.cells(shift: false, context: local).first { $0.number == 7 }
        #expect(f7?.isPlaceholder == false && f7?.enabled == true)
        #expect(FunctionKeyBar.cells(shift: true, context: local).first { $0.number == 5 }?.action == nil)
    }

    /// FR-074: F5 reads Download on a server tab, Upload on a local tab facing a connected server tab.
    @Test func transferLabels() {
        let server = FunctionKeyBar.cells(shift: false, context: context(connected: true))
        #expect(server.first { $0.number == 5 }?.label == L10n.tr("keys.download"))
        var local = FunctionKeyContext(hasFolder: true, cursorOnItem: true, cursorOnFile: true, hasCommandItems: true,
                                       canStartTransfer: true)
        #expect(FunctionKeyBar.cells(shift: false, context: local).first { $0.number == 5 }?.label == L10n.tr("keys.copy"))
        local.otherRemoteConnected = true
        let upload = FunctionKeyBar.cells(shift: false, context: local).first { $0.number == 5 }
        #expect(upload?.label == L10n.tr("keys.upload"))
        #expect(upload?.accessibilityLabel.contains(L10n.tr("keys.upload")) == true)
        #expect(FunctionKeyBar.cells(shift: false, context: local).first { $0.number == 6 }?.label == L10n.tr("keys.move"))
    }

    @Test func notConnectedOrStaleTurnsEverythingOff() {
        let off = context(connected: false)
        for action in [FunctionKeyAction.view, .edit, .copy, .move, .delete, .deletePermanently, .rename, .openTerminal] {
            #expect(!FunctionKeyBar.isEnabled(action, in: off), "\(action)")
        }
        #expect(!FunctionKeyContext(hasFolder: false, cursorOnItem: true, hasCommandItems: true, canStartTransfer: true,
                                    isRemote: false, remoteConnected: true).remoteConnected)
        // Local folders are unchanged.
        let local = FunctionKeyContext(hasFolder: true, cursorOnItem: true, cursorOnFile: true, hasCommandItems: true,
                                       canStartTransfer: true)
        #expect(FunctionKeyBar.isEnabled(.openTerminal, in: local))
        #expect(FunctionKeyBar.isEnabled(.copy, in: local))
    }
}

// MARK: - 030 US3: the Connections tab's row (T066)

@Suite struct ConnectionFunctionKeyTests {
    @Test func plainRowHasNetBoxSlots() {
        let all = Set(ConnectionsKey.allCases)
        let cells = FunctionKeyBar.connectionCells(shift: false, available: all, canAct: true)
        #expect(cells.map(\.number) == Array(3...9))
        #expect(cells.map(\.action) == [nil, .connectionEdit, .connectionDuplicate, .connectionRename,
                                        .connectionNewGroup, .connectionDelete, nil])
        #expect(cells.map(\.label) == ["", "Edit", "Duplicate", "Rename", "New group", "Delete", ""])
        #expect(cells.map(\.enabled) == [false, true, true, true, true, true, false])
        #expect(cells.allSatisfy { !$0.shift })
    }

    @Test func shiftRowHasNewRenameDelete() {
        let cells = FunctionKeyBar.connectionCells(shift: true, available: Set(ConnectionsKey.allCases), canAct: true)
        #expect(cells.map(\.action) == [nil, .connectionNew, nil, .connectionRename, nil, .connectionDelete, nil])
        #expect(cells[1].label == "New")
        #expect(cells[1].keyText == "⇧F4")
        #expect(cells[1].accessibilityLabel == "Shift-F4, New")
    }

    @Test func cellsFollowTheCursorRowAndSheets() {
        // `..` inside a group: only New and New group.
        let cells = FunctionKeyBar.connectionCells(shift: false, available: [.new, .newGroup, .reload, .close], canAct: true)
        #expect(cells.filter(\.enabled).map(\.action) == [.connectionNewGroup])
        let none = FunctionKeyBar.connectionCells(shift: false, available: Set(ConnectionsKey.allCases), canAct: false)
        #expect(none.allSatisfy { !$0.enabled })
    }

    @Test func connectionActionsAreOffInFilePanes() {
        let context = FunctionKeyContext(hasFolder: true, cursorOnItem: true, cursorOnFile: true, hasCommandItems: true,
                                         canStartTransfer: true)
        let remote = FunctionKeyContext(hasFolder: false, cursorOnItem: true, cursorOnFile: true, hasCommandItems: true,
                                        canStartTransfer: true, isRemote: true, remoteConnected: true)
        for action in FunctionKeyAction.allCases where action.connectionsKey != nil {
            #expect(action.isBuilt)
            #expect(!FunctionKeyBar.isEnabled(action, in: context))
            #expect(!FunctionKeyBar.isEnabled(action, in: remote))
        }
        #expect(FunctionKeyAction.connectionEdit.connectionsKey == .edit)
        #expect(FunctionKeyAction.connectionNew.connectionsKey == .new)
        #expect(FunctionKeyAction.copy.connectionsKey == nil)
    }
}
