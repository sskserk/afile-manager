import AppKit
import BrowserCore

/// 017's header colours (research R5): the mockup's light values, dark values chosen to match.
@MainActor
enum HeaderColors {
    nonisolated private static func dynamic(_ name: String, light: NSColor, dark: NSColor) -> NSColor {
        NSColor(name: NSColor.Name(name)) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        }
    }

    /// 043: `color` moved `fraction` towards white (a dark colour) or black (a light one).
    nonisolated static func step(_ color: NSColor, _ fraction: CGFloat) -> NSColor {
        color.blended(withFraction: fraction, of: isDark(color) ? .white : .black) ?? color
    }

    nonisolated static func isDark(_ color: NSColor) -> Bool {
        guard let rgb = color.usingColorSpace(.sRGB) else { return false }
        return 0.2126 * rgb.redComponent + 0.7152 * rgb.greenComponent + 0.0722 * rgb.blueComponent < 0.5
    }

    nonisolated private static func hex(_ value: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((value >> 16) & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255,
                blue: CGFloat(value & 0xFF) / 255, alpha: 1)
    }

    /// 018: the tab strip, a little darker than the list (Finder). 043: the theme's strip.
    static let strip = Theme.role("strip", fallback: dynamic("fm.header.strip", light: hex(0xE6E6E9), dark: hex(0x1B1B1D))) {
        Theme.hex($0.strip)
    }
    /// 018: an inactive tab under the pointer.
    static let tabHover = NSColor.labelColor.withAlphaComponent(0.07)
    /// The folder field's fill (#f2f2f4). 043: the row, a step towards the theme's contrast.
    static let recessed = Theme.role("recessed", fallback: dynamic("fm.header.recessed", light: hex(0xF2F2F4), dark: hex(0x2B2B2E))) {
        step(Theme.hex($0.row), 0.07)
    }
    /// The active tab and the ★▾ button (white). 043: a step lighter (dark themes) or darker than the row.
    static let raised = Theme.role("raised", fallback: dynamic("fm.header.raised", light: .white, dark: hex(0x3A3A3E))) {
        step(Theme.hex($0.row), 0.12)
    }
    /// The path row's own background, and 018's active tab (it joins the row below). 043: the theme's row.
    static let row = Theme.role("row", fallback: dynamic("fm.header.row", light: .white, dark: hex(0x232326))) {
        Theme.hex($0.row)
    }
    /// A chip (#eeeef1). 043: a step from the row.
    static let chip = Theme.role("chip", fallback: dynamic("fm.header.chip", light: hex(0xEEEEF1), dark: hex(0x333337))) {
        step(Theme.hex($0.row), 0.09)
    }
    /// The highlighted chip (#dbe9fb / #0a4fb0 in light; accent-based in dark). 043: the theme's accent.
    static let chipCurrent = Theme.role("chipCurrent", fallback: NSColor(name: NSColor.Name("fm.header.chipCurrent")) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor.controlAccentColor.withAlphaComponent(0.32) : hex(0xDBE9FB)
    }) { Theme.hex($0.accent).withAlphaComponent(0.32) }
    static let chipCurrentText = Theme.role("chipCurrentText", fallback: NSColor(name: NSColor.Name("fm.header.chipCurrentText")) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? (NSColor.controlAccentColor.blended(withFraction: 0.45, of: .white) ?? .white) : hex(0x0A4FB0)
    }) { colors in
        let row = Theme.hex(colors.row)
        return Theme.hex(colors.accent).blended(withFraction: 0.45, of: isDark(row) ? .white : .black) ?? row
    }
    /// A chip under the mouse button.
    static let pressed = NSColor.labelColor.withAlphaComponent(0.12)
}

/// 018: each pane's path row: the current folder at full width, then a ☆ / ★ toggle that adds the
/// folder to the favourites or removes it. The chips live in the window's `FavoritesBarView`.
/// 037: between the folder and ☆, three pane commands for the pane's shown tab: Show Hidden Files, Show as Tree and
/// Get Info. They never take the keyboard and never activate the pane (FR-004).
/// 024: a click (or ⇧⌘G / ⌘L) turns the folder field into a text field: Return goes to the typed path,
/// Tab completes it, Esc or a click elsewhere cancels.
@MainActor
final class PathBarView: NSView, NSTextFieldDelegate {
    static let height: CGFloat = 34
    private static let padding: CGFloat = 8
    private static let gap: CGFloat = 4
    private static let control: CGFloat = 24
    private static let starWidth: CGFloat = 26
    /// 037 FR-001: each command button's size.
    static let commandWidth: CGFloat = 28
    private static let commandGap: CGFloat = 2

    /// A click on the row or the field: the pane becomes active.
    var onActivate: (() -> Void)?
    /// Right-click on the folder field: 002's folder menu.
    var folderMenu: (() -> NSMenu?)?
    /// The ☆ / ★ toggle was clicked.
    var onToggleFavorite: (() -> Void)?
    /// 024: a click on the folder field asks to edit it (the pane answers with `beginEditing`).
    var onEditRequest: (() -> Void)?
    /// 024: Return with this text: whether the pane went there (false: "Not found", keep editing).
    var onSubmit: ((String) -> Bool)?
    /// 024: Tab with this text: what completing it does.
    var onComplete: ((String) -> PathCompletion.Step)?
    /// 024: the editing ended without going anywhere or after going; `refocus`: give the list the keyboard.
    var onEditingEnd: ((_ refocus: Bool) -> Void)?
    /// 037: the tree and ⓘ buttons were clicked (the pane acts on its shown tab; it is not activated).
    var onToggleThumbnails: (() -> Void)?
    var onToggleTree: (() -> Void)?
    /// 039: Ribbon Mode for this pane's shown tab.
    var onToggleRibbon: (() -> Void)?
    var onGetInfo: (() -> Void)?

    /// 037: the address row's pane commands (internal for the app-level tests).
    let thumbnailsButton = PaneCommandButton(symbol: "photo", toggle: true)
    let treeButton = PaneCommandButton(symbol: "list.bullet.indent", toggle: true)
    /// 039 FR-002: between the tree button and ⓘ; a preview over a strip.
    let ribbonButton = PaneCommandButton(symbol: PathBarView.ribbonSymbol, toggle: true)
    let infoButton = PaneCommandButton(symbol: "info.circle", toggle: false)
    static let ribbonSymbol = "rectangle.bottomthird.inset.filled"
    private(set) var commands: PaneCommandsState?

    private let field = FolderFieldView()
    private let star = FavoriteToggleView()
    /// 024: the text field shown over the folder field while editing.
    private let editor = PathEditorField()
    private(set) var isEditing = false
    /// Set while the bar itself ends the editing, so the field's end-editing notice is not a cancel.
    private var finishing = false
    /// The open matches menu, kept while it shows.
    private var choicesMenu: NSMenu?
    private var choices: [PathCompletion.Candidate] = []
    private var choicesHead = ""

    override init(frame: NSRect) {
        super.init(frame: frame)
        field.bar = self
        star.onPress = { [weak self] in
            self?.onActivate?()
            self?.onToggleFavorite?()
        }
        addSubview(field)
        configureCommands()
        addSubview(star)
        configureEditor()
        addSubview(editor)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(L10n.tr("panel.section.folder"))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: Self.height) }

    // MARK: State

    /// `isFavorite`: nil when there is no folder (the toggle is then disabled).
    func update(folder: URL?, home: URL, active: Bool, isFavorite: Bool?) {
        field.update(folder: folder, home: home, active: active)
        star.state = isFavorite
        if star.isHidden { needsLayout = true }
        star.isHidden = false
    }

    /// 030 FR-028: a server folder: the SFTP badge and `user@host:/path` (the tooltip adds the port and the
    /// connection's name); no favourite star. `badge: false` for the Connections list.
    func updateRemote(text: String, tooltip: String, active: Bool, badge: Bool = true) {
        field.updateRemote(text: text, tooltip: tooltip, active: active, badge: badge)
        star.state = nil
        if !star.isHidden { needsLayout = true }
        star.isHidden = true
    }

    override func layout() {
        super.layout()
        let y = ((bounds.height - 1 - Self.control) / 2).rounded() // the bottom hairline is not part of the row
        star.frame = NSRect(x: bounds.width - Self.padding + 2 - Self.starWidth, y: y, width: Self.starWidth,
                            height: Self.control)
        // 037: the buttons right before ☆ (or in its place when it is hidden); FR-007: they and ☆ keep their size,
        // the folder field shrinks.
        var right = star.isHidden ? star.frame.maxX : star.frame.minX - Self.commandGap
        for button in [infoButton, ribbonButton, treeButton, thumbnailsButton] where !button.isHidden {
            button.frame = NSRect(x: right - Self.commandWidth, y: y, width: Self.commandWidth, height: Self.control)
            right = button.frame.minX - Self.commandGap
        }
        let fieldEnd = right + Self.commandGap - Self.gap
        field.frame = NSRect(x: Self.padding, y: y, width: max(fieldEnd - Self.padding, 0), height: Self.control)
        layoutEditor()
    }

    override func draw(_ dirtyRect: NSRect) {
        HeaderColors.row.setFill()
        bounds.fill()
        NSColor.separatorColor.setFill()
        NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill()
    }

    override func mouseDown(with event: NSEvent) {
        onActivate?()
    }

    override func accessibilityChildren() -> [Any]? {
        let buttons: [Any] = [thumbnailsButton, treeButton, ribbonButton, infoButton].filter { !$0.isHidden }
        return [isEditing ? editor : field] + buttons + (star.isHidden ? [] : [star])
    }

    // MARK: 037: pane commands

    private func configureCommands() {
        for (button, action) in [(thumbnailsButton, #selector(thumbnailsPressed(_:))), (treeButton, #selector(treePressed(_:))),
                                 (ribbonButton, #selector(ribbonPressed(_:))), (infoButton, #selector(infoPressed(_:)))] {
            button.target = self
            button.action = action
            addSubview(button)
        }
        thumbnailsButton.toolTip = PaneCommandText.thumbnailsTooltip
        thumbnailsButton.setAccessibilityLabel(PaneCommandText.thumbnailsLabel)
        treeButton.toolTip = PaneCommandText.treeTooltip
        treeButton.setAccessibilityLabel(PaneCommandText.treeLabel)
        ribbonButton.toolTip = PaneCommandText.ribbonTooltip
        ribbonButton.setAccessibilityLabel(PaneCommandText.ribbonLabel)
        infoButton.toolTip = PaneCommandText.infoTooltip(onServer: false)
        infoButton.setAccessibilityLabel(PaneCommandText.infoLabel(onServer: false))
    }

    /// Shows the shown tab's state on the buttons (FR-002, FR-003, FR-005).
    func update(commands state: PaneCommandsState) {
        guard state != commands else { return }
        let relayout = state.visible != commands?.visible
        commands = state
        for button in [thumbnailsButton, treeButton, ribbonButton, infoButton] { button.isHidden = !state.visible }
        thumbnailsButton.state = state.thumbnailsOn ? .on : .off
        thumbnailsButton.isEnabled = state.thumbnailsEnabled
        treeButton.state = state.treeOn ? .on : .off
        treeButton.isEnabled = state.treeEnabled
        // 041 FR-012: no "Off in Ribbon Mode" note: they switch from the ribbon now.
        thumbnailsButton.toolTip = PaneCommandText.thumbnailsTooltip
        treeButton.toolTip = PaneCommandText.treeTooltip
        ribbonButton.state = state.ribbonOn ? .on : .off
        ribbonButton.isEnabled = state.ribbonEnabled
        ribbonButton.toolTip = PaneCommandText.tooltip(PaneCommandText.ribbonTooltip, note: state.ribbonEnabled ? nil : state.ribbonNote)
        infoButton.isEnabled = state.infoEnabled
        infoButton.toolTip = PaneCommandText.infoTooltip(onServer: state.onServer)
        infoButton.setAccessibilityLabel(PaneCommandText.infoLabel(onServer: state.onServer))
        if relayout { needsLayout = true }
    }

    @objc private func thumbnailsPressed(_ sender: Any?) { onToggleThumbnails?(); restoreCommandStates() }
    @objc private func treePressed(_ sender: Any?) { onToggleTree?(); restoreCommandStates() }
    @objc private func ribbonPressed(_ sender: Any?) { onToggleRibbon?(); restoreCommandStates() }
    @objc private func infoPressed(_ sender: Any?) { onGetInfo?() }

    /// A toggle flips itself on a click; the tab is the truth (a refused toggle shows its old state again).
    private func restoreCommandStates() {
        guard let commands else { return }
        thumbnailsButton.state = commands.thumbnailsOn ? .on : .off
        treeButton.state = commands.treeOn ? .on : .off
        ribbonButton.state = commands.ribbonOn ? .on : .off
    }

    // MARK: From the parts

    fileprivate func fieldClicked() {
        guard !isEditing else { return }
        onActivate?()
        onEditRequest?()
    }
    fileprivate func fieldMenu() -> NSMenu? {
        onActivate?()
        return folderMenu?()
    }
}

// MARK: - 024: editing

extension PathBarView {
    private func configureEditor() {
        editor.isHidden = true
        editor.isBordered = false
        editor.isBezeled = false
        editor.drawsBackground = false
        editor.focusRingType = .none
        editor.font = .systemFont(ofSize: 12)
        editor.textColor = .labelColor
        editor.usesSingleLineMode = true
        editor.lineBreakMode = .byClipping
        editor.cell?.isScrollable = true
        editor.cell?.wraps = false
        editor.isAutomaticTextCompletionEnabled = false
        editor.allowsEditingTextAttributes = false
        editor.placeholderString = PathEditText.placeholder
        editor.delegate = self
        editor.setAccessibilityLabel(PathEditText.label)
        editor.setAccessibilityHelp(PathEditText.help)
        editor.toolTip = PathEditText.help
    }

    private func layoutEditor() {
        let height = ceil(editor.intrinsicContentSize.height)
        let left = field.frame.minX + FolderFieldView.textX
        let right = field.frame.maxX - 8 - field.errorWidth
        editor.frame = NSRect(x: left, y: field.frame.minY + ((field.frame.height - height) / 2).rounded(),
                              width: max(right - left, 0), height: height)
    }

    /// Shows the text field with `text`, all selected, and gives it the keyboard.
    func beginEditing(text: String) {
        isEditing = true
        field.setError(nil)
        field.isEditing = true
        editor.stringValue = text
        editor.isHidden = false
        needsLayout = true
        layoutSubtreeIfNeeded()
        window?.makeFirstResponder(editor)
        editor.currentEditor()?.selectAll(nil)
        NSAccessibility.post(element: self, notification: .layoutChanged)
    }

    /// Whether the text field has the keyboard now.
    var editorHasKeyboard: Bool { isEditing && editor.currentEditor() != nil }

    /// Back to the plain path display. `refocus`: the pane gives its list the keyboard (Esc, Return);
    /// false when the keyboard already went elsewhere (a click outside).
    func endEditing(refocus: Bool) {
        guard isEditing else { return }
        isEditing = false
        finishing = true
        defer { finishing = false }
        choicesMenu?.cancelTracking()
        onEditingEnd?(refocus)
        if editor.currentEditor() != nil { window?.makeFirstResponder(nil) }
        editor.isHidden = true
        field.isEditing = false
        field.setError(nil)
        needsLayout = true
    }

    private func setError(_ message: String?) {
        field.setError(message)
        needsLayout = true
        if let message { NSAccessibility.post(element: editor, notification: .announcementRequested,
                                              userInfo: [.announcement: message, .priority: NSAccessibilityPriorityLevel.high.rawValue]) }
    }

    /// Replaces the text and puts the caret at its end.
    private func setText(_ text: String) {
        editor.stringValue = text
        editor.currentEditor()?.selectedRange = NSRange(location: (text as NSString).length, length: 0)
        setError(nil)
    }

    private func submit() {
        guard let onSubmit else { return endEditing(refocus: true) }
        if !onSubmit(editor.stringValue) { setError(PathEditText.notFound) }
    }

    private func complete() {
        guard let onComplete else { return }
        let text = editor.stringValue
        switch onComplete(text) {
        case .completed(let completed):
            if completed == text { NSSound.beep() } else { setText(completed) }
        case .noMatch:
            NSSound.beep()
        case .choices(let candidates):
            showChoices(candidates, text: text)
        }
    }

    /// The matches under the field (FR-008): folders first; a pick completes the text.
    private func showChoices(_ candidates: [PathCompletion.Candidate], text: String) {
        let head = text.lastIndex(of: "/").map { String(text[...$0]) } ?? ""
        choices = candidates
        choicesHead = head
        let menu = NSMenu(title: PathEditText.choicesTitle)
        menu.autoenablesItems = false
        let folderIcon = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
        let fileIcon = NSImage(systemSymbolName: "doc", accessibilityDescription: nil)
        for (index, candidate) in candidates.prefix(PathEditText.maxChoices).enumerated() {
            let item = NSMenuItem(title: candidate.name + (candidate.isFolder ? "/" : ""),
                                  action: #selector(choicePicked(_:)), keyEquivalent: "")
            item.target = self
            item.tag = index
            item.image = candidate.isFolder ? folderIcon : fileIcon
            menu.addItem(item)
        }
        if candidates.count > PathEditText.maxChoices {
            let more = NSMenuItem(title: PathEditText.more(candidates.count - PathEditText.maxChoices), action: nil,
                                  keyEquivalent: "")
            more.isEnabled = false
            menu.addItem(more)
        }
        choicesMenu = menu
        // The bar is flipped: below the field is its max Y.
        menu.popUp(positioning: nil, at: NSPoint(x: editor.frame.minX - 4, y: field.frame.maxY + 2), in: self)
        choicesMenu = nil
    }

    @objc private func choicePicked(_ sender: NSMenuItem) {
        guard isEditing, choices.indices.contains(sender.tag) else { return }
        let candidate = choices[sender.tag]
        setText(choicesHead + candidate.name + (candidate.isFolder ? "/" : ""))
    }

    // MARK: NSTextFieldDelegate

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        switch commandSelector {
        case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)):
            submit()
        case #selector(NSResponder.cancelOperation(_:)):
            endEditing(refocus: true)
        // F5 / ⌥Esc are AppKit's own "complete" keys: the same as Tab.
        case #selector(NSResponder.insertTab(_:)), #selector(NSResponder.insertTabIgnoringFieldEditor(_:)),
             #selector(NSResponder.complete(_:)):
            complete()
        case #selector(NSResponder.insertBacktab(_:)):
            break // FR-012: the keyboard stays in the field.
        default:
            return false
        }
        return true
    }

    func controlTextDidChange(_ obj: Notification) {
        if field.errorWidth > 0 { setError(nil) }
    }

    /// The field lost the keyboard (a click elsewhere): cancel.
    func controlTextDidEndEditing(_ obj: Notification) {
        guard isEditing, !finishing else { return }
        endEditing(refocus: false)
    }
}

/// 037: an address-row command (FR-001, FR-002): a borderless 16 pt symbol in secondary label colour; a toggle that is
/// on gets a soft accent tint (the accent at low opacity and an accent hairline) and the symbol in the accent colour.
/// Never takes the keyboard.
@MainActor
final class PaneCommandButton: NSButton {
    private let isToggle: Bool
    var symbol: String {
        didSet { if symbol != oldValue { refreshImage() } }
    }

    init(symbol: String, toggle: Bool) {
        self.symbol = symbol
        isToggle = toggle
        super.init(frame: NSRect(x: 0, y: 0, width: PathBarView.commandWidth, height: 24))
        // A toggle button, so VoiceOver reads its on / off value (FR-006).
        setButtonType(toggle ? .toggle : .momentaryChange)
        isBordered = false
        imagePosition = .imageOnly
        imageScaling = .scaleNone
        focusRingType = .none
        refusesFirstResponder = true
        if let cell = cell as? NSButtonCell {
            cell.highlightsBy = []
            cell.showsStateBy = []
        }
        title = ""
        refreshImage()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var acceptsFirstResponder: Bool { false }
    override var isFlipped: Bool { true }

    /// 041: recoloured on every set, even to the same value: a click changes the state through the cell (below), so
    /// an equal value doesn't mean the colour matches.
    override var state: NSControl.StateValue {
        didSet { refreshImage() }
    }

    /// 041: a click's own state change goes through the cell, not `state`'s setter.
    override func setNextState() {
        super.setNextState()
        refreshImage()
    }

    override var isHighlighted: Bool {
        didSet { if isHighlighted != oldValue { needsDisplay = true } }
    }

    var isOn: Bool { isToggle && state == .on }

    private func refreshImage() {
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 16, weight: .regular))
        contentTintColor = isOn ? Theme.accent : .secondaryLabelColor
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let box = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6)
        if isOn {
            // FR-002: soft, not a solid accent fill; light and dark follow the system accent.
            Theme.accent.withAlphaComponent(0.14).setFill()
            box.fill()
            Theme.accent.withAlphaComponent(0.35).setStroke()
            box.lineWidth = 1
            box.stroke()
        }
        if isHighlighted, isEnabled {
            HeaderColors.pressed.setFill()
            box.fill()
        }
        super.draw(dirtyRect)
    }
}

/// 024: the path field's text field. Its own class so the pane can tell it apart.
@MainActor
final class PathEditorField: NSTextField {}

/// The path row's ☆ / ★: outlined when the folder is not a favourite, filled orange when it is.
@MainActor
private final class FavoriteToggleView: NSView {
    var onPress: (() -> Void)?
    /// The folder's state: nil when there is no folder (dimmed, does nothing).
    var state: Bool? = false {
        didSet {
            guard state != oldValue else { return }
            let isFavorite = state == true
            toolTip = FavoriteText.starTooltip(isFavorite: isFavorite)
            setAccessibilityLabel(FavoriteText.starLabel(isFavorite: isFavorite))
            setAccessibilityValue(NSNumber(value: isFavorite))
            needsDisplay = true
        }
    }

    private var hovered = false { didSet { if hovered != oldValue { needsDisplay = true } } }
    private var pressed = false { didSet { needsDisplay = true } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.checkBox)
        toolTip = FavoriteText.starTooltip(isFavorite: false)
        setAccessibilityLabel(FavoriteText.starLabel(isFavorite: false))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    private var enabled: Bool { state != nil }

    override func draw(_ dirtyRect: NSRect) {
        if enabled, hovered || pressed {
            let box = NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6)
            (pressed ? HeaderColors.pressed : NSColor.labelColor.withAlphaComponent(0.06)).setFill()
            box.fill()
        }
        let isFavorite = state == true
        let color: NSColor = !enabled ? .tertiaryLabelColor : isFavorite ? .systemOrange : .secondaryLabelColor
        guard let image = NSImage(systemSymbolName: isFavorite ? "star.fill" : "star", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .regular).applying(.init(paletteColors: [color])))
        else { return }
        let size = image.size
        image.draw(in: NSRect(x: ((bounds.width - size.width) / 2).rounded(), y: ((bounds.height - size.height) / 2).rounded(),
                              width: size.width, height: size.height))
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }

    /// A plain tracking loop (no timers): released inside is a click.
    override func mouseDown(with event: NSEvent) {
        guard enabled, let window else { return }
        pressed = true
        var inside = true
        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            inside = bounds.contains(convert(next.locationInWindow, from: nil))
            pressed = inside
            if next.type == .leftMouseUp { break }
        }
        pressed = false
        if inside { onPress?() }
    }

    override func accessibilityPerformPress() -> Bool {
        guard enabled else { return false }
        onPress?()
        return true
    }
}

/// The current folder: icon, parent (secondary), name (semibold), truncated at the head.
@MainActor
private final class FolderFieldView: NSView {
    weak var bar: PathBarView?
    private var parent = ""
    private var name = ""
    private var active = false
    /// 019: inside a cloud drive the field shows a cloud instead of a folder.
    private var inCloud = false
    /// 030: a server folder: a server icon and the SFTP badge before the text.
    private var remote = false
    private var badge = false
    private static let badgeAttributes: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 9, weight: .bold),
        .foregroundColor: NSColor.white,
    ]
    /// 024: where the path text (and the editor) starts.
    static let textX: CGFloat = 26
    /// 024: the editor covers the text; only the box and the icon are drawn.
    var isEditing = false { didSet { if isEditing != oldValue { needsDisplay = true } } }
    /// 024: "Not found", drawn at the right end in red.
    private var error: String?
    private static let errorAttributes: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 11, weight: .medium),
        .foregroundColor: NSColor.systemRed,
    ]
    /// The room the error takes at the right end (0 without one).
    var errorWidth: CGFloat {
        guard let error else { return 0 }
        return ceil((error as NSString).size(withAttributes: Self.errorAttributes).width) + 8
    }

    func setError(_ message: String?) {
        guard message != error else { return }
        error = message
        needsDisplay = true
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(FavoriteText.pathLabel)
        setAccessibilityHelp(PathEditText.fieldHelp)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    func updateRemote(text: String, tooltip: String, active: Bool, badge: Bool) {
        // `user@host:/srv/` dimmed, `site` bold, as a local path.
        var head = text, tail = ""
        if let slash = text.lastIndex(of: "/"), text.index(after: slash) != text.endIndex {
            head = String(text[...slash])
            tail = String(text[text.index(after: slash)...])
        }
        guard !remote || head != parent || tail != name || active != self.active || toolTip != tooltip || badge != self.badge
        else { return }
        remote = true
        self.badge = badge
        inCloud = false
        parent = head
        name = tail
        self.active = active
        toolTip = tooltip
        setAccessibilityValue(badge ? RemoteText.badgeLabel + ", " + text : text)
        needsDisplay = true
    }

    func update(folder: URL?, home: URL, active: Bool) {
        let parts = folder.map { PathText.split($0, home: home) } ?? ("", "")
        let full = folder.map(PathText.fullPath) ?? ""
        let cloud = folder.map { CloudDrives.locate($0, home: home) != nil } ?? false
        guard remote || parts.0 != parent || parts.1 != name || active != self.active || toolTip != full || cloud != inCloud
        else { return }
        remote = false
        badge = false
        inCloud = cloud
        parent = parts.0
        name = parts.1
        self.active = active
        toolTip = full
        setAccessibilityValue(full)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let box = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6)
        HeaderColors.recessed.setFill()
        box.fill()
        if isEditing {
            // 024: an editing field gets a ring (red with an error) so it reads as a text box.
            if error != nil {
                NSColor.systemRed.withAlphaComponent(0.12).setFill()
                box.fill()
            }
            (error != nil ? NSColor.systemRed : NSColor.keyboardFocusIndicatorColor).setStroke()
            box.lineWidth = 1
            box.stroke()
        }
        // 018: no accent ring; the tab strip's top edge marks the focused pane. The icon stays tinted.
        let iconColor = active ? Theme.accent : NSColor.secondaryLabelColor
        if let icon = NSImage(systemSymbolName: remote ? "server.rack" : inCloud ? "icloud.fill" : "folder.fill",
                              accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .regular).applying(.init(paletteColors: [iconColor]))) {
            let size = icon.size
            icon.draw(in: NSRect(x: 8, y: (bounds.height - size.height) / 2, width: size.width, height: size.height))
        }
        if isEditing {
            if let error {
                let size = (error as NSString).size(withAttributes: Self.errorAttributes)
                (error as NSString).draw(at: NSPoint(x: bounds.width - 8 - ceil(size.width),
                                                     y: ((bounds.height - size.height) / 2).rounded()),
                                         withAttributes: Self.errorAttributes)
            }
            return
        }
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingHead
        let text = NSMutableAttributedString(string: parent, attributes: [
            .font: NSFont.systemFont(ofSize: 12),
            .foregroundColor: NSColor.secondaryLabelColor,
            .paragraphStyle: style,
        ])
        text.append(NSAttributedString(string: name, attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .semibold),
            .foregroundColor: active ? NSColor.labelColor : NSColor.secondaryLabelColor,
            .paragraphStyle: style,
        ]))
        let height = text.size().height
        var x = Self.textX
        if badge {
            // 030: the small SFTP capsule before the address.
            let label = RemoteText.badge as NSString
            let size = label.size(withAttributes: Self.badgeAttributes)
            let capsule = NSRect(x: x, y: ((bounds.height - size.height - 2) / 2).rounded(), width: ceil(size.width) + 8,
                                 height: ceil(size.height) + 2)
            NSColor.systemOrange.setFill()
            NSBezierPath(roundedRect: capsule, xRadius: capsule.height / 2, yRadius: capsule.height / 2).fill()
            label.draw(at: NSPoint(x: capsule.minX + 4, y: capsule.minY + 1), withAttributes: Self.badgeAttributes)
            x = capsule.maxX + 6
        }
        text.draw(in: NSRect(x: x, y: ((bounds.height - height) / 2).rounded(), width: max(bounds.width - x - 8, 0),
                             height: height))
    }

    override func mouseDown(with event: NSEvent) { bar?.fieldClicked() }
    override func menu(for event: NSEvent) -> NSMenu? { bar?.fieldMenu() }
}

