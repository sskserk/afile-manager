import AppKit
import BrowserCore

// 039: Ribbon Mode's full screen (board "B · Ribbon mode, full screen", spec FR-030 – FR-035): a borderless black
// window over the main window's whole screen, showing the pane's cursor picture. It drives the same pane model, so the
// pane follows every move; the tab stays in ribbon mode behind it.

/// The full screen's window: borderless, and it can take the keyboard.
@MainActor
final class RibbonFullScreenWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

@MainActor
final class RibbonFullScreenController {
    /// Shows the window (tests replace it: nothing is ever ordered in there). The menu bar and Dock hide while it shows.
    static var present: @MainActor (NSWindow) -> Void = { window in
        NSApp.presentationOptions = [.hideDock, .hideMenuBar]
        window.makeKeyAndOrderFront(nil)
    }
    static var dismiss: @MainActor (NSWindow) -> Void = { window in
        window.orderOut(nil)
        NSApp.presentationOptions = []
    }
    /// The frame to cover: the whole screen the main window is on (tests give an offscreen one).
    static var screenFrame: @MainActor (NSWindow?) -> NSRect = { window in
        (window?.screen ?? NSScreen.main)?.frame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
    }

    let window: RibbonFullScreenWindow
    let content: RibbonFullScreenView
    private let model: PaneModel
    private let onClose: () -> Void
    private(set) var isOpen = true

    init(model: PaneModel, over main: NSWindow?, sourceTable: PaneTableView?, onClose: @escaping () -> Void) {
        self.model = model
        self.onClose = onClose
        let frame = Self.screenFrame(main)
        window = RibbonFullScreenWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.backgroundColor = .black
        window.animationBehavior = .none
        window.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
        content = RibbonFullScreenView(frame: NSRect(origin: .zero, size: frame.size))
        content.model = model
        content.strip.sourceTable = sourceTable
        window.contentView = content
        window.setFrame(frame, display: false)
        content.onExit = { [weak self] in self?.close() }
        content.reload()
        window.makeFirstResponder(content)
        Self.present(window)
    }

    /// The pane's model changed: the full screen follows.
    func render(_ change: PaneChange) {
        guard isOpen else { return }
        switch change {
        case .rows:
            if model.rows.isEmpty { return close() }
            content.reload()
        case .cursor:
            content.cursorChanged()
        case .selection:
            content.marksChanged()
        case .notice:
            break
        }
    }

    /// Leaves the full screen (Esc, ⌥⌘F, Exit); the pane gets the keyboard back (FR-035).
    func close() {
        guard isOpen else { return }
        isOpen = false
        content.canvas.cancel()
        Self.dismiss(window)
        onClose()
    }
}

/// The full screen's content: the picture, its top bar, the side arrows and the ribbon band. It takes the keys.
@MainActor
final class RibbonFullScreenView: NSView {
    weak var model: PaneModel? {
        didSet { strip.model = model }
    }
    var onExit: (() -> Void)?

    let canvas = RibbonCanvas()
    let topBar = RibbonBand()
    let exitButton = NSButton(title: "", target: nil, action: nil)
    let nameLabel = NSTextField(labelWithString: "")
    let detailLabel = NSTextField(labelWithString: "")
    let positionLabel = NSTextField(labelWithString: "")
    let fitButton = NSButton(title: "", target: nil, action: nil)
    let actualButton = NSButton(title: "", target: nil, action: nil)
    let ribbonButton = NSButton(title: "", target: nil, action: nil)
    let previousButton = NSButton()
    let nextButton = NSButton()
    let ribbonBand = RibbonBand()
    let scroll = RibbonScrollView()
    let strip = RibbonStripView()
    private(set) var ribbonHidden = false
    // 040 (board C): the zoom group at the ribbon band's right end.
    let zoomBand = RibbonBand()
    let zoomOutButton = NSButton()
    let zoomInButton = NSButton()
    let zoomSlider = RibbonZoomSlider(value: 0, minValue: 0, maxValue: 1, target: nil, action: nil)
    let zoomLabel = NSTextField(labelWithString: "")

    static let barHeight: CGFloat = 48
    static let zoomWidth: CGFloat = 260
    static let hiddenZoomHeight: CGFloat = 40

    override init(frame: NSRect) {
        super.init(frame: frame)
        appearance = NSAppearance(named: .darkAqua)
        canvas.background = .black
        canvas.margin = 0
        canvas.allowsZoom = true
        canvas.onZoom = { [weak self] in self?.renderZoom() }
        canvas.toolTip = RibbonText.exitTip
        canvas.onDoubleClick = { [weak self] in self?.onExit?() }
        canvas.onFacts = { [weak self] in self?.renderInfo() }
        canvas.setAccessibilityElement(true)
        canvas.setAccessibilityRole(.image)
        canvas.setAccessibilityLabel(RibbonText.previewLabel)
        addSubview(canvas)

        topBar.radius = 0
        topBar.alpha = 0.6
        addSubview(topBar)
        configure(exitButton, title: RibbonText.exit, tip: RibbonText.exitTip, action: #selector(exitPressed(_:)))
        configure(fitButton, title: RibbonText.fit, tip: RibbonText.fitTip, action: #selector(fitPressed(_:)))
        configure(actualButton, title: RibbonText.actualSize, tip: RibbonText.actualSizeTip, action: #selector(actualPressed(_:)))
        configure(ribbonButton, title: RibbonText.hideRibbon, tip: RibbonText.ribbonTip(hidden: false),
                  action: #selector(ribbonPressed(_:)))
        fitButton.setButtonType(.pushOnPushOff)
        actualButton.setButtonType(.pushOnPushOff)
        for label in [nameLabel, detailLabel, positionLabel] {
            label.textColor = .white
            label.lineBreakMode = .byTruncatingMiddle
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            topBar.addSubview(label)
        }
        nameLabel.font = .boldSystemFont(ofSize: 13)
        detailLabel.font = .systemFont(ofSize: 11)
        detailLabel.textColor = NSColor.white.withAlphaComponent(0.75)
        positionLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        positionLabel.alignment = .right

        for (button, symbol, tip, label, action) in [
            (previousButton, "chevron.left", RibbonText.previousTip, RibbonText.previous, #selector(previousPressed(_:))),
            (nextButton, "chevron.right", RibbonText.nextTip, RibbonText.next, #selector(nextPressed(_:))),
        ] {
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)?
                .withSymbolConfiguration(.init(pointSize: 28, weight: .semibold))
            button.isBordered = false
            button.bezelStyle = .regularSquare
            button.contentTintColor = NSColor.white.withAlphaComponent(0.85)
            button.refusesFirstResponder = true
            button.target = self
            button.action = action
            button.toolTip = tip
            button.setAccessibilityLabel(label)
            addSubview(button)
        }

        ribbonBand.radius = 0
        ribbonBand.alpha = 0.55
        addSubview(ribbonBand)
        scroll.documentView = strip
        scroll.hasHorizontalScroller = true
        scroll.hasVerticalScroller = false
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        scroll.onScroll = { [weak self] in self?.strip.visibleChanged() }
        ribbonBand.addSubview(scroll)
        strip.onDark = true
        strip.toolTip = RibbonText.stripTip
        strip.setAccessibilityElement(true)
        strip.setAccessibilityRole(.list)
        strip.setAccessibilityLabel(RibbonText.stripLabel)
        strip.onActivate = { [weak self] in self?.window?.makeFirstResponder(self) }
        strip.onClick = { [weak self] index, _ in self?.model?.plainClick(row: index) }
        strip.onOpen = { [weak self] index in self?.model?.moveCursor(to: index) }

        addSubview(zoomBand)
        zoomBand.toolTip = RibbonText.zoomTip
        for (button, side, tip, label, action) in [
            (zoomOutButton, CGFloat(11), RibbonText.zoomOutTip, RibbonText.zoomOut, #selector(zoomOutPressed(_:))),
            (zoomInButton, CGFloat(17), RibbonText.zoomInTip, RibbonText.zoomIn, #selector(zoomInPressed(_:))),
        ] {
            button.image = NSImage(systemSymbolName: "photo", accessibilityDescription: label)?
                .withSymbolConfiguration(.init(pointSize: side, weight: .regular))
            button.isBordered = false
            button.bezelStyle = .regularSquare
            button.contentTintColor = .white
            button.refusesFirstResponder = true
            button.target = self
            button.action = action
            button.toolTip = tip
            button.setAccessibilityLabel(label)
            zoomBand.addSubview(button)
        }
        zoomSlider.isContinuous = true
        zoomSlider.controlSize = .small
        zoomSlider.refusesFirstResponder = true
        zoomSlider.target = self
        zoomSlider.action = #selector(zoomSliderMoved(_:))
        zoomSlider.toolTip = RibbonText.zoomTip
        zoomSlider.setAccessibilityLabel(RibbonText.zoomLabel)
        zoomSlider.onStep = { [weak self] up in self?.perform(up ? .zoomIn : .zoomOut) }
        zoomBand.addSubview(zoomSlider)
        zoomLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        zoomLabel.textColor = .white
        zoomLabel.alignment = .right
        zoomLabel.toolTip = RibbonText.zoomTip
        zoomBand.addSubview(zoomLabel)
        renderModeButtons()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    private func configure(_ button: NSButton, title: String, tip: String, action: Selector) {
        button.title = title
        button.bezelStyle = .push
        button.controlSize = .small
        button.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        button.refusesFirstResponder = true
        button.target = self
        button.action = action
        button.toolTip = tip
        topBar.addSubview(button)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.setFill()
        bounds.intersection(dirtyRect).fill()
    }

    override func layout() {
        super.layout()
        canvas.frame = bounds
        let bar = Self.barHeight
        topBar.frame = NSRect(x: 0, y: 0, width: bounds.width, height: bar)
        let pad: CGFloat = 12
        exitButton.sizeToFit()
        exitButton.frame.origin = NSPoint(x: pad, y: ((bar - exitButton.frame.height) / 2).rounded())
        var right = bounds.width - pad
        for button in [ribbonButton, actualButton, fitButton] {
            button.sizeToFit()
            right -= button.frame.width
            button.frame.origin = NSPoint(x: right, y: ((bar - button.frame.height) / 2).rounded())
            right -= 6
        }
        positionLabel.sizeToFit()
        right -= positionLabel.frame.width + 6
        positionLabel.frame.origin = NSPoint(x: right, y: ((bar - positionLabel.frame.height) / 2).rounded())
        let left = exitButton.frame.maxX + pad
        let width = max(right - pad - left, 0)
        nameLabel.frame = NSRect(x: left, y: 6, width: width, height: 18)
        detailLabel.frame = NSRect(x: left, y: 25, width: width, height: 16)
        let zoomWidth = min(Self.zoomWidth, bounds.width)
        let scrollWidth = max(bounds.width - zoomWidth, 0)
        let stripHeight = RibbonScrollView.height(count: model?.rows.count ?? 0, width: scrollWidth) // 053
        ribbonBand.isHidden = ribbonHidden
        ribbonBand.frame = NSRect(x: 0, y: bounds.height - stripHeight, width: bounds.width, height: stripHeight)
        scroll.frame = NSRect(x: 0, y: 0, width: scrollWidth, height: stripHeight)
        layoutZoomBand(stripHeight: stripHeight, width: zoomWidth)
        let middleTop = bar
        let middleBottom = ribbonHidden ? bounds.height : ribbonBand.frame.minY
        let y = ((middleTop + middleBottom) / 2 - 30).rounded()
        previousButton.frame = NSRect(x: pad, y: y, width: 44, height: 60)
        nextButton.frame = NSRect(x: bounds.width - pad - 44, y: y, width: 44, height: 60)
        strip.resize()
        strip.scrollToCursor()
    }

    /// 040 FR-001, FR-006: over the ribbon band's right end (its own back off), or, with the ribbon hidden, a small
    /// band of its own at the bottom right.
    private func layoutZoomBand(stripHeight: CGFloat, width: CGFloat) {
        if ribbonHidden {
            let height = Self.hiddenZoomHeight
            zoomBand.frame = NSRect(x: bounds.width - width - 12, y: bounds.height - height - 12, width: width, height: height)
            zoomBand.radius = 8
            zoomBand.alpha = 0.6
        } else {
            zoomBand.frame = NSRect(x: bounds.width - width, y: bounds.height - stripHeight, width: width, height: stripHeight)
            zoomBand.radius = 0
            zoomBand.alpha = 0
        }
        let middle = zoomBand.bounds.height / 2
        let pad: CGFloat = 12
        zoomOutButton.frame = NSRect(x: pad, y: (middle - 11).rounded(), width: 22, height: 22)
        zoomLabel.sizeToFit()
        let labelWidth = max(zoomLabel.frame.width, 48)
        zoomLabel.frame = NSRect(x: width - pad - labelWidth, y: (middle - zoomLabel.frame.height / 2).rounded(),
                                 width: labelWidth, height: zoomLabel.frame.height)
        zoomInButton.frame = NSRect(x: zoomLabel.frame.minX - 6 - 26, y: (middle - 13).rounded(), width: 26, height: 26)
        let sliderX = zoomOutButton.frame.maxX + 6
        zoomSlider.sizeToFit()
        zoomSlider.frame = NSRect(x: sliderX, y: (middle - zoomSlider.frame.height / 2).rounded(),
                                  width: max(zoomInButton.frame.minX - 6 - sliderX, 0), height: zoomSlider.frame.height)
    }

    // MARK: From the pane

    func reload() {
        strip.reload()
        renderCursor()
    }

    func cursorChanged() {
        strip.cursorChanged()
        renderCursor()
    }

    func marksChanged() {
        strip.marksChanged()
        renderInfo()
    }

    private func renderCursor() {
        canvas.show(model?.cursorRow)
        renderInfo()
    }

    /// The top bar: the name ("marked" in the accent colour when marked), the folder and the details, the position.
    func renderInfo() {
        guard let model else { return }
        let row = model.cursorRow
        let name = NSMutableAttributedString(string: row?.entry?.name ?? "..", attributes: [
            .font: NSFont.boldSystemFont(ofSize: 13), .foregroundColor: NSColor.white,
        ])
        if let row, model.selection.isSelected(row) {
            name.append(NSAttributedString(string: "  " + RibbonText.marked, attributes: [
                .font: NSFont.boldSystemFont(ofSize: 12), .foregroundColor: NSColor.controlAccentColor,
            ]))
        }
        nameLabel.attributedStringValue = name
        let folder = RibbonInfo.folder(of: row, home: FileManager.default.homeDirectoryForCurrentUser)
        detailLabel.stringValue = ([folder] + RibbonInfo.details(for: row, facts: canvas.facts))
            .filter { !$0.isEmpty }.joined(separator: RibbonInfo.separator)
        positionLabel.stringValue = RibbonInfo.position(model.cursor, of: model.rows.count)
        setAccessibilityLabel(nameLabel.stringValue)
        needsLayout = true
    }

    /// 040 FR-002, FR-003: the slider and the percent show the zoom in use; Fit / 100% are on only in their mode.
    func renderZoom() {
        let zoom = canvas.zoom
        zoomSlider.doubleValue = RibbonZoom.sliderValue(for: zoom)
        zoomLabel.stringValue = RibbonText.percent(zoom)
        zoomSlider.setAccessibilityValueDescription(zoomLabel.stringValue)
        fitButton.state = canvas.zoomMode == .fit ? .on : .off
        actualButton.state = canvas.zoomMode == .actualSize ? .on : .off
    }

    private func renderModeButtons() {
        renderZoom()
        ribbonButton.title = ribbonHidden ? RibbonText.showRibbon : RibbonText.hideRibbon
        ribbonButton.toolTip = RibbonText.ribbonTip(hidden: ribbonHidden)
        needsLayout = true
    }

    // MARK: Actions

    func perform(_ action: RibbonFullScreenAction) {
        switch action {
        case .exit:
            onExit?()
        case .move(let key):
            guard let model, let target = RibbonRules.cursor(after: key, cursor: model.cursor, count: model.rows.count,
                                                             page: strip.page) else { return }
            model.moveCursor(to: target)
        case .toggleMark:
            model?.toggleSelection(advance: false)
        case .fit:
            canvas.setZoomMode(.fit)
        case .actualSize:
            canvas.setZoomMode(.actualSize)
        case .zoomIn:
            canvas.step(up: true)
        case .zoomOut:
            canvas.step(up: false)
        case .toggleRibbon:
            ribbonHidden.toggle()
            renderModeButtons()
        }
    }

    @objc private func exitPressed(_ sender: Any?) { perform(.exit) }
    @objc private func fitPressed(_ sender: Any?) { perform(.fit) }
    @objc private func actualPressed(_ sender: Any?) { perform(.actualSize) }
    @objc private func ribbonPressed(_ sender: Any?) { perform(.toggleRibbon) }
    @objc private func zoomInPressed(_ sender: Any?) { perform(.zoomIn) }
    @objc private func zoomOutPressed(_ sender: Any?) { perform(.zoomOut) }
    @objc private func zoomSliderMoved(_ sender: Any?) { canvas.zoom(to: RibbonZoom.zoom(forSlider: zoomSlider.doubleValue)) }
    @objc private func previousPressed(_ sender: Any?) { perform(.move(.previous)) }
    @objc private func nextPressed(_ sender: Any?) { perform(.move(.next)) }

    override func keyDown(with event: NSEvent) {
        if let action = RibbonFullScreenAction.action(for: KeyPress(event)) { return perform(action) }
        super.keyDown(with: event)
    }

    /// ⌥⌘F leaves (the menu bar's item belongs to the main window, which isn't key now); ⌘+ ⌘− ⌘0 zoom (040).
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.contains(.command), let action = RibbonFullScreenAction.action(for: KeyPress(event)) {
            perform(action)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func cancelOperation(_ sender: Any?) { perform(.exit) }
}

/// 040 FR-005: the zoom slider; VoiceOver's increment and decrement step the zoom.
@MainActor
final class RibbonZoomSlider: NSSlider {
    var onStep: ((Bool) -> Void)?

    override func accessibilityPerformIncrement() -> Bool {
        onStep?(true)
        return true
    }

    override func accessibilityPerformDecrement() -> Bool {
        onStep?(false)
        return true
    }
}
