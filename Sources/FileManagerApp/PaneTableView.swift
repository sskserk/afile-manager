import AppKit
import BrowserCore

/// The pane's list. Adds the commander keys AppKit's table does not handle the way the spec
/// needs (research.md R12): Page Up/Down and Home/End move the cursor (not just the scroll),
/// Return opens, Backspace goes up, Tab switches panes.
@MainActor
final class PaneTableView: NSTableView {
    var onOpen: (() -> Void)?
    var onParent: (() -> Void)?
    /// 022: F8 / ⌦ (false) and ⇧F8 / ⇧⌦ (true, permanently), Far's delete keys.
    var onDelete: ((_ permanently: Bool) -> Void)?
    /// 049 FR-030: F5 / F6 reached the list (their menu items are off): true when a running file operation said so.
    var onBusyKey: (() -> Bool)?
    var onMoveCursor: ((Int) -> Void)?
    var onSwitchPane: ((_ backwards: Bool) -> Void)?
    var onFocusChange: ((Bool) -> Void)?
    /// The menu for a right-click on `row` (−1: the empty area), 002 FR-001/FR-002.
    var menuForRow: ((Int) -> NSMenu?)?
    /// Shift-F10 or the menu key (002 FR-003).
    var onMenuKey: (() -> Void)?
    /// Escape: closes Quick Look if it is open.
    var onEscape: (() -> Void)?
    /// Next (`true`) / previous tab: ⌃Tab / ⌃⇧Tab and ⌥⌘→ / ⌥⌘← (004 FR-030, research R9).
    var onCycleTab: ((_ forward: Bool) -> Void)?
    /// 024: ⌘L: type a path into this pane's path field.
    var onGoToFolder: (() -> Void)?
    /// 031: ⌘↩ on a server folder: that folder in a new tab.
    var onOpenInNewTab: (() -> Void)?
    /// A file drag left this list or ended (005: clears the once-per-hover explanation).
    var onFileDragLeft: (() -> Void)?

    /// 043: under a theme, the list's ground and the zebra rows continued below the last row (036), in the theme's
    /// colours; macOS's alternating colours under System Light / Dark.
    override func drawBackground(inClipRect clipRect: NSRect) {
        guard Theme.colors(for: effectiveAppearance) != nil else { return super.drawBackground(inClipRect: clipRect) }
        Theme.listBackground.setFill()
        clipRect.fill()
        let step = rowHeight + intercellSpacing.height
        guard step > 0 else { return }
        Theme.listZebra.setFill()
        var row = 0
        var top: CGFloat = 0
        if numberOfRows > 0 {
            // Real rows draw their own ground; stripes continue after the last one.
            let last = rect(ofRow: numberOfRows - 1)
            top = last.maxY
            row = numberOfRows
        }
        if top < clipRect.minY {
            let skipped = Int(((clipRect.minY - top) / step).rounded(.down))
            top += CGFloat(skipped) * step
            row += skipped
        }
        while top < clipRect.maxY {
            if row % 2 == 1 { NSRect(x: clipRect.minX, y: top, width: clipRect.width, height: step).fill() }
            top += step
            row += 1
        }
    }

    /// 043 FR-005: Follow macOS may switch between a retro (monospaced) theme and another one with the system's
    /// appearance: the rows on screen are styled again in the other font.
    private var monospacedList = false

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        let mono = Theme.theme(for: effectiveAppearance).monospacedList
        guard mono != monospacedList else { return }
        monospacedList = mono
        Theme.restyle(self)
    }

    // 006: selection keys and clicks (contracts/selection-ui.md).
    /// Space (`false`) / Insert (`true`).
    var onToggleSelection: ((_ advance: Bool) -> Void)?
    /// Shift + a movement key.
    var onMoveSelecting: ((CursorMove) -> Void)?
    var onSelectAll: (() -> Void)?
    var onInvertSelection: (() -> Void)?
    var onSelectSameKind: (() -> Void)?
    /// `+` (`true`) / `-` (`false`).
    var onSelectFiles: ((_ adding: Bool) -> Void)?
    var onPlainClick: ((Int) -> Void)?
    /// 001 FR-C01: false in the pane without the keyboard: its rows draw no cursor bar (Far shows the cursor only in
    /// the active panel).
    var showsCursor = true {
        didSet {
            guard showsCursor != oldValue else { return }
            enumerateAvailableRowViews { rowView, _ in rowView.needsDisplay = true }
        }
    }
    /// 035 FR-D02/D03: a click in a tree folder row's disclosure slot (the row, ⌥ held). Returns whether it toggled.
    var onDisclosureClick: ((Int, Bool) -> Bool)?
    var onCommandClick: ((Int) -> Void)?
    var onShiftClick: ((Int) -> Void)?
    /// ⇧ released: the ⇧-click range ends.
    var onShiftReleased: (() -> Void)?
    /// Whether a row is selected (marked).
    var isRowMarked: ((Int) -> Bool)?
    /// Every selected item with its row, in list order, for a drag of the selection.
    var markedItems: (() -> [(row: Int, url: URL)])?
    /// 030 follow-up: what a dragged item puts on the pasteboard (a server item: a file promise); nil means its
    /// file URL (005).
    var pasteboardWriter: ((URL) -> (any NSPasteboardWriting)?)?

    /// 012: the command line under the panes sees each key first (typing, Return with text,
    /// insertion keys, ⌃O …); `true` means it took the key.
    var onCommandLineKey: ((NSEvent) -> Bool)?
    /// 012: ⌘V while the list has the keyboard pastes into the command line.
    var onPaste: (() -> Void)?
    /// 035: → ← ⌥→ ⌥← in a tree, after quick search and the command line had their turn; `true`: taken.
    var onTreeKey: ((NSEvent) -> Bool)?

    // 027: quick search (Far's fast find).
    /// Sees each key before the command line (opening keys, and every key while the box is open); `true`
    /// means it took the key.
    var onQuickSearchKey: ((NSEvent) -> Bool)?
    var isQuickSearchOpen: (() -> Bool)?
    /// A click or a context menu closes the box.
    var onQuickSearchClose: (() -> Void)?
    /// ⌘V while the box is open: the clipboard into the search.
    var onQuickSearchPaste: (() -> Void)?
    /// Edit › Find… / Find Next / Find Previous while this list has the keyboard.
    var onFind: ((NSTextFinder.Action) -> Void)?
    var canFind: ((NSTextFinder.Action) -> Bool)?

    override func keyDown(with event: NSEvent) {
        if onQuickSearchKey?(event) == true { return }
        if onCommandLineKey?(event) == true { return }
        keyAfterQuickSearchAndCommandLine(event)
    }

    /// The list's own keys, after quick search and the command line had their turn. 039: the ribbon, which stands
    /// in for the hidden list, sends its keys here once it has given those two their turn and taken its arrows.
    func keyAfterQuickSearchAndCommandLine(_ event: NSEvent) {
        if onTreeKey?(event) == true { return }
        if handleSelectionKey(event) { return }
        let keys = event.modifierFlags.intersection([.command, .option, .control, .shift])
        switch (event.keyCode, keys) {
        case (48, [.control]):
            onCycleTab?(true)
            return
        case (48, [.control, .shift]):
            onCycleTab?(false)
            return
        case (37, [.command]): // ⌘L (024)
            onGoToFolder?()
            return
        case (36, [.command]), (76, [.command]): // ⌘↩ (031)
            onOpenInNewTab?()
            return
        // 022: F8 and ⌦ (forward delete) move to the Trash, with ⇧ delete permanently. A non-empty
        // command line took ⌦ above (it edits the line).
        case (100, []), (117, []):
            onDelete?(false)
            return
        case (96, []), (97, []), (96, [.shift]), (97, [.shift]):
            if onBusyKey?() == true { return }
        case (100, [.shift]), (117, [.shift]):
            onDelete?(true)
            return
        default:
            break
        }
        let mods = event.modifierFlags.intersection([.command, .option, .control])
        guard mods.isEmpty else { return super.keyDown(with: event) }
        switch event.keyCode {
        case 36, 76: // Return, keypad Enter
            onOpen?()
        case 109 where event.modifierFlags.contains(.shift): // Shift-F10
            onMenuKey?()
        case 110: // the PC menu key (kVK_ContextualMenu)
            onMenuKey?()
        case 53: // Escape
            onEscape?()
        case 51: // Backspace (Delete)
            onParent?()
        case 48: // Tab
            onSwitchPane?(event.modifierFlags.contains(.shift))
        case 116: // Page Up
            onMoveCursor?(max(selectedRow, 0) - pageSize)
        case 121: // Page Down
            onMoveCursor?(max(selectedRow, 0) + pageSize)
        case 115: // Home
            onMoveCursor?(0)
        case 123 where !event.modifierFlags.contains(.shift): // ← : to the top, like Home (001 FR-L01)
            onMoveCursor?(0)
        case 119: // End
            onMoveCursor?(numberOfRows - 1)
        default:
            super.keyDown(with: event)
        }
    }

    /// FileManager's selection keys (006 research R5). Returns true when handled.
    private func handleSelectionKey(_ event: NSEvent) -> Bool {
        let keys = event.modifierFlags.intersection([.command, .option, .control, .shift])
        // ⌥⇧= on the main row, ⌥ + on the numpad: select all of the same kind.
        if (event.keyCode == 24 && keys == [.option, .shift]) || (event.keyCode == 69 && keys.subtracting(.shift) == [.option]) {
            onSelectSameKind?()
            return true
        }
        guard keys.isDisjoint(with: [.command, .option, .control]) else { return false }
        switch event.characters {
        case "*": onInvertSelection?(); return true
        case "+": onSelectFiles?(true); return true
        case "-": onSelectFiles?(false); return true
        default: break
        }
        if keys.isEmpty {
            switch event.keyCode {
            case 49: onToggleSelection?(false); return true // Space (⇧Space is Quick Look, a menu key)
            case 114: onToggleSelection?(true); return true // Insert (reported as Help on Apple keyboards)
            default: return false
            }
        }
        guard keys == [.shift] else { return false }
        let move: CursorMove? = switch event.keyCode {
        case 126: .up
        case 125: .down
        case 116: .pageUp(pageSize)
        case 121: .pageDown(pageSize)
        case 115: .home
        case 119: .end
        default: nil
        }
        guard let move else { return false }
        onMoveSelecting?(move)
        return true
    }

    override func flagsChanged(with event: NSEvent) {
        super.flagsChanged(with: event)
        if !event.modifierFlags.contains(.shift) { onShiftReleased?() }
    }

    /// ⌘A (Select menu): the pane's items, not the table's rows (006).
    override func selectAll(_ sender: Any?) {
        onSelectAll?()
    }

    /// 027: while the box is open, every key reaches it before menu key equivalents (`*`, `+`, `-`, F-keys,
    /// ⌘G), which the window offers its views first. A key that closes the box goes on its usual way.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if window?.firstResponder === self, isQuickSearchOpen?() == true, onQuickSearchKey?(event) == true {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    /// Edit › Paste: the clipboard's first line into the command line (012), or into an open quick search (027).
    @objc func paste(_ sender: Any?) {
        if isQuickSearchOpen?() == true {
            onQuickSearchPaste?()
            return
        }
        onPaste?()
    }

    /// 027: Edit › Find… opens the quick search; Find Next / Previous step through its matches. The
    /// viewer's and editor's text views answer these for themselves when they have the keyboard.
    override func performTextFinderAction(_ sender: Any?) {
        guard let tag = (sender as? NSValidatedUserInterfaceItem)?.tag,
              let action = NSTextFinder.Action(rawValue: tag) else { return }
        onFind?(action)
    }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(performTextFinderAction(_:)) {
            guard let action = NSTextFinder.Action(rawValue: item.tag) else { return false }
            return canFind?(action) ?? false
        }
        if item.action == #selector(selectAll(_:)) { return numberOfRows > 0 }
        if item.action == #selector(paste(_:)) {
            // 031: files copied in Finder upload on a server tab (⌘V).
            let files = Clipboard.board.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
            return onPaste != nil && (Clipboard.board.string(forType: .string) != nil || files)
        }
        return super.validateUserInterfaceItem(item)
    }

    // MARK: - Clicks (006 research R4)

    override func mouseDown(with event: NSEvent) {
        onQuickSearchClose?()
        let flags = event.modifierFlags
        // Control-click is the context menu (macOS); AppKit handles it.
        guard !flags.contains(.control) else { return super.mouseDown(with: event) }
        let row = self.row(at: convert(event.locationInWindow, from: nil))
        if row >= 0, !flags.contains(.shift), !flags.contains(.command), disclosureHit(event, row: row),
           onDisclosureClick?(row, flags.contains(.option)) == true {
            return
        }
        if flags.contains(.shift) || flags.contains(.command) {
            window?.makeFirstResponder(self)
            guard row >= 0 else { return }
            // ⇧ wins over ⌘ (FileManager, Finder).
            if flags.contains(.shift) { onShiftClick?(row) } else { onCommandClick?(row) }
            return
        }
        if row >= 0 { onPlainClick?(row) }
        if row >= 0, event.clickCount == 1, isRowMarked?(row) == true, trackSelectionDrag(from: event, row: row) {
            return
        }
        super.mouseDown(with: event)
    }

    /// Whether the click lands in the disclosure slot of an openable tree row (FR-D02).
    func disclosureHit(_ event: NSEvent, row: Int) -> Bool {
        let point = convert(event.locationInWindow, from: nil)
        let column = self.column(at: point)
        guard column >= 0,
              let cell = view(atColumn: column, row: row, makeIfNecessary: false) as? EntryCellView,
              let zone = cell.disclosureZone else { return false }
        return zone.contains(cell.convert(point, from: self).x)
    }

    /// A press on a selected row: a move of a few points drags every selected item; a release is
    /// a plain click (the cursor already moved).
    private func trackSelectionDrag(from down: NSEvent, row: Int) -> Bool {
        guard let window else { return false }
        window.makeFirstResponder(self)
        let start = down.locationInWindow
        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            if next.type == .leftMouseUp { return true }
            let point = next.locationInWindow
            if hypot(point.x - start.x, point.y - start.y) >= 4 {
                beginSelectionDrag(event: down, pressedRow: row)
                return true
            }
        }
        return true
    }

    private func beginSelectionDrag(event: NSEvent, pressedRow: Int) {
        let items = markedItems?() ?? []
        guard !items.isEmpty else { return }
        let fallback = snapshot(ofRow: pressedRow)
        let visible = rows(in: visibleRect)
        let dragging: [NSDraggingItem] = items.compactMap { item in
            // 050: an archive item the writer refuses (password not in memory) doesn't drag.
            guard let writer = pasteboardWriter?(item.url)
                ?? (item.url.isFileURL ? DragSupport.pasteboardItem(for: item.url) : nil) else { return nil }
            let dragItem = NSDraggingItem(pasteboardWriter: writer)
            let onScreen = visible.contains(item.row)
            let frame = rect(ofRow: onScreen ? item.row : pressedRow)
            dragItem.setDraggingFrame(frame, contents: onScreen ? snapshot(ofRow: item.row) : fallback)
            return dragItem
        }
        guard !dragging.isEmpty else { return }
        let session = beginDraggingSession(with: dragging, event: event, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = true
        session.draggingFormation = .pile
    }

    /// The row as drawn, for its drag image.
    private func snapshot(ofRow row: Int) -> NSImage? {
        guard let view = rowView(atRow: row, makeIfNecessary: false),
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)
        let image = NSImage(size: view.bounds.size)
        image.addRepresentation(rep)
        return image
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        onQuickSearchClose?()
        let point = convert(event.locationInWindow, from: nil)
        return menuForRow?(row(at: point))
    }

    /// Rows that fit in the visible area, at least 1.
    private var pageSize: Int {
        let rowStep = rowHeight + intercellSpacing.height
        guard rowStep > 0 else { return 1 }
        return max(Int(visibleRect.height / rowStep) - 1, 1)
    }

    // MARK: - Drag and drop (005)

    /// The held keys never narrow this list's offer (Copy + Move inside this app, 007); `DropRules`
    /// judges them instead (005 research R4), and other apps always see Copy only (007).
    override func ignoreModifierKeys(for session: NSDraggingSession) -> Bool { true }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        super.draggingExited(sender)
        onFileDragLeft?()
    }

    override func draggingEnded(_ sender: any NSDraggingInfo) {
        // NSTableView doesn't implement this optional NSDraggingDestination method: calling super
        // unconditionally raised "unrecognized selector" when a drag ended (crash seen 2026-12-01).
        if NSTableView.instancesRespond(to: #selector(NSDraggingDestination.draggingEnded(_:))) {
            super.draggingEnded(sender)
        }
        onFileDragLeft?()
    }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok { onFocusChange?(true) }
        return ok
    }

    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok { onFocusChange?(false) }
        return ok
    }
}

extension KeyPress {
    /// An AppKit key event without AppKit (027; the command line builds its own, 012).
    init(_ event: NSEvent) {
        var modifiers: KeyModifiers = []
        let flags = event.modifierFlags
        if flags.contains(.command) { modifiers.insert(.command) }
        if flags.contains(.option) { modifiers.insert(.option) }
        if flags.contains(.control) { modifiers.insert(.control) }
        if flags.contains(.shift) { modifiers.insert(.shift) }
        self.init(keyCode: event.keyCode, characters: event.characters ?? "", modifiers: modifiers,
                  baseCharacters: event.charactersIgnoringModifiers ?? "")
    }
}
