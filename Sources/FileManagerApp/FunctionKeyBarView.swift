import AppKit
import BrowserCore

/// The function key bar's palette. Originally the app icon's navy, cyan and yellow (008 research R3);
/// since 2026-12-02 (user request: "something more appropriate") macOS semantic colours, so the bar
/// reads like a native toolbar in light and dark mode and follows the user's accent colour.
@MainActor
enum FunctionKeyPalette {
    /// Same ground as the panes' status bars (023).
    static let bar = Theme.bar
    static let key = NSColor.secondaryLabelColor
    /// The Shift layer's keys: the accent colour, so ⇧ rows are told apart at a glance.
    static let shiftKey = Theme.accent
    static let block = NSColor.quaternarySystemFill
    static let blockHover = NSColor.tertiarySystemFill
    static let blockPressed = Theme.accent.withAlphaComponent(0.28)
    static let blockText = NSColor.labelColor
    static let blockDisabled = NSColor.clear
    static let textDisabled = NSColor.tertiaryLabelColor
}

/// Norton Commander's bottom row (008 contracts/function-key-bar.md): the panes' seven cells, F3 to
/// F9 in cmdr's slots, or the viewer's / editor's own keys (009, 010), each the key in plain text
/// and its action in a colored block. A toolbar that never takes the keyboard; its keys are the
/// keyboard path.
@MainActor
final class FunctionKeyBarView: NSView {
    static let height: CGFloat = 26

    private(set) var cells: [FunctionKeyCell] = []
    private var buttons: [FunctionKeyCellButton] = []

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(true)
        setAccessibilityRole(.toolbar)
        setAccessibilityLabel(L10n.tr("keys.barLabel"))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { false }

    /// Shows `cells` (the row for the current mode); does nothing when they are unchanged.
    func update(_ newCells: [FunctionKeyCell]) {
        guard newCells != cells else { return }
        if newCells.count != buttons.count {
            for button in buttons { button.removeFromSuperview() }
            buttons = newCells.map { _ in FunctionKeyCellButton() }
            for button in buttons { addSubview(button) }
            needsLayout = true
        }
        cells = newCells
        let widestKey = newCells.map(\.keyText).max { $0.count < $1.count } ?? "F9"
        for (button, cell) in zip(buttons, newCells) { button.cell(cell, keyColumn: widestKey) }
    }

    override func layout() {
        super.layout()
        let inset: CGFloat = 4
        let width = (bounds.width - inset * 2) / CGFloat(buttons.count)
        for (index, button) in buttons.enumerated() {
            let x = (inset + CGFloat(index) * width).rounded(.down)
            let next = (inset + CGFloat(index + 1) * width).rounded(.down)
            button.frame = NSRect(x: x, y: 1, width: next - x, height: bounds.height - 1)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        FunctionKeyPalette.bar.setFill()
        bounds.fill()
        NSColor.separatorColor.setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: 1).fill()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
        for button in buttons { button.needsDisplay = true }
    }

    /// cmdr's right-click menu: one item that hides the bar (View › Show Function Key Bar brings
    /// it back).
    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        menu.addItem(NSMenuItem(title: L10n.tr("keys.hideBar"), action: #selector(WindowCommands.hideFunctionKeyBar(_:)),
                                keyEquivalent: ""))
        return menu
    }

    /// The bar is never a drop target and never starts a window drag.
    override var mouseDownCanMoveWindow: Bool { false }
}

/// One cell: a borderless button drawn by hand. Its action is the same selector the File menu
/// item sends, with no target, so a click walks the responder chain from the active pane's list
/// exactly as the menu does (research R4). It refuses first responder, so the list keeps the
/// keyboard.
@MainActor
final class FunctionKeyCellButton: NSButton {
    private var model = FunctionKeyCell(number: 0, shift: false, action: nil, enabled: false)
    private var keyColumn = "F9"
    private var hovering = false
    private var tracking: NSTrackingArea?

    /// The app's own font (SF), as in the rest of the window (was monospaced until 2026-12-02); digits
    /// stay fixed-width so the key column lines up.
    private static let keyFont = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
    private static let labelFont = NSFont.systemFont(ofSize: 11)

    init() {
        super.init(frame: .zero)
        title = ""
        isBordered = false
        bezelStyle = .regularSquare
        setButtonType(.momentaryPushIn)
        refusesFirstResponder = true
        focusRingType = .none
        target = nil
        setAccessibilityRole(.button)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var acceptsFirstResponder: Bool { false }
    override var isFlipped: Bool { true }

    func cell(_ cell: FunctionKeyCell, keyColumn: String) {
        model = cell
        self.keyColumn = keyColumn
        action = cell.action.flatMap(Self.selector(for:))
        // Search asks the text view's find bar, which reads the sender's tag.
        // 030: a Connections tab cell names its key.
        if let key = cell.action?.connectionsKey {
            tag = ConnectionsKey.allCases.firstIndex(of: key) ?? 0
        } else if let key = cell.action?.networkKey {
            tag = NetworkKey.allCases.firstIndex(of: key) ?? 0
        } else {
            tag = cell.action == .search ? NSTextFinder.Action.showFindInterface.rawValue : 0
        }
        isEnabled = cell.enabled
        setAccessibilityLabel(cell.accessibilityLabel)
        toolTip = cell.tooltip
        if !cell.enabled { hovering = false }
        needsDisplay = true
    }

    /// The menu item's selector for each built action (contracts: Menus and keys).
    private static func selector(for action: FunctionKeyAction) -> Selector? {
        switch action {
        case .copy: #selector(ItemCommands.copyCommand(_:))
        case .move: #selector(ItemCommands.moveCommand(_:))
        case .rename: #selector(ItemCommands.renameCommand(_:))
        case .delete: #selector(ItemCommands.moveToTrashCommand(_:))
        case .deletePermanently: #selector(ItemCommands.deletePermanentlyCommand(_:))
        case .openTerminal: #selector(ItemCommands.openTerminalHereCommand(_:))
        case .view: #selector(ItemCommands.viewCommand(_:))
        case .edit: #selector(ItemCommands.editCommand(_:))
        case .wrap, .unwrap: #selector(ViewerCommands.toggleWrapCommand(_:))
        case .quit: #selector(ViewerCommands.quitViewerCommand(_:))
        case .hex, .text, .media: #selector(ViewerCommands.toggleHexCommand(_:))
        case .search: #selector(NSResponder.performTextFinderAction(_:))
        case .save: #selector(ViewerCommands.saveFileCommand(_:))
        case .switchToEditor, .switchToViewer: #selector(ViewerCommands.switchViewEditCommand(_:))
        // 031: server tabs (the pane dims them elsewhere).
        case .newFolder: #selector(ServerItemCommands.newFolderCommand(_:))
        case .newFile: #selector(ServerItemCommands.newFileCommand(_:))
        case .duplicateOnServer: #selector(ServerItemCommands.duplicateOnServerCommand(_:))
        case .connectionEdit, .connectionDuplicate, .connectionRename, .connectionNewGroup, .connectionDelete,
             .connectionNew: #selector(ConnectionCommands.connectionsKeyCommand(_:))
        // 048.
        case .networkInfo, .networkEdit, .networkDuplicate, .networkRename, .networkAdd, .networkRemove: #selector(NetworkCommands.networkKeyCommand(_:))
        }
    }

    // MARK: Hover

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        guard isEnabled else { return }
        hovering = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        hovering = false
        needsDisplay = true
    }

    /// VoiceOver's press: only an enabled cell runs.
    override func accessibilityPerformPress() -> Bool {
        guard isEnabled, action != nil else { return false }
        return sendAction(action, to: nil)
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        let area = bounds.insetBy(dx: 2, dy: 3)
        guard area.width > 4 else { return }
        let active = model.enabled
        let keyColor: NSColor = !active ? FunctionKeyPalette.textDisabled
            : (model.shift ? FunctionKeyPalette.shiftKey : FunctionKeyPalette.key)
        let key = NSAttributedString(string: model.keyText, attributes: [.font: Self.keyFont, .foregroundColor: keyColor])
        // A fixed key column (the widest key of the row) so every block starts at the same offset.
        let widest = NSAttributedString(string: keyColumn, attributes: [.font: Self.keyFont]).size().width
        let keySize = key.size()
        let keyX = area.minX + max(0, widest - keySize.width)
        key.draw(at: NSPoint(x: keyX, y: area.midY - keySize.height / 2))

        guard model.action != nil else { return } // empty Shift slot: the key only
        let blockRect = NSRect(x: area.minX + widest + 3, y: area.minY, width: area.width - widest - 3,
                               height: area.height)
        guard blockRect.width > 6 else { return }
        let fill: NSColor = if !active {
            FunctionKeyPalette.blockDisabled
        } else if isHighlighted {
            FunctionKeyPalette.blockPressed
        } else if hovering {
            FunctionKeyPalette.blockHover
        } else {
            FunctionKeyPalette.block
        }
        fill.setFill()
        NSBezierPath(roundedRect: blockRect, xRadius: 3, yRadius: 3).fill()

        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let label = NSAttributedString(string: model.label, attributes: [
            .font: Self.labelFont,
            .foregroundColor: active ? FunctionKeyPalette.blockText : FunctionKeyPalette.textDisabled,
            .paragraphStyle: style,
        ])
        let height = label.size().height
        let textRect = NSRect(x: blockRect.minX + 5, y: blockRect.midY - height / 2, width: blockRect.width - 8,
                              height: height)
        label.draw(with: textRect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }
}
