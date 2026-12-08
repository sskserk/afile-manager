import AppKit
import BrowserCore

/// The view model of one chip.
struct ChipItem: Equatable {
    let path: String
    let name: String
    /// The focused pane shows this folder.
    let current: Bool
    let status: FavoriteStatus
}

/// How a chip click opens its favourite (018 FR-003).
enum ChipClick {
    /// The focused pane (017's `here`, pinned rule included).
    case focused
    /// ⌥-click: the other pane.
    case otherPane
    /// ⌘-click: a new tab in the focused pane.
    case newTab

    init(_ flags: NSEvent.ModifierFlags) {
        if flags.contains(.option) {
            self = .otherPane
        } else if flags.contains(.command) {
            self = .newTab
        } else {
            self = .focused
        }
    }
}

/// 018's window-wide favourites bar (contracts/header-ui.md): the chips (no leading ★ glyph since 2026-12-02), a hint
/// (037: only while there are no chips) and the ★▾ button. Laid out by hand with `FavoritesBarLayout`, so a chip is never partly shown. It never
/// takes the keyboard: clicking it leaves the focused pane focused.
///
/// 034: a chip dragged sideways reorders the favourites (specs/034-favorite-chip-drag). The chip's tracking loop
/// feeds every event to `trackPress(_:)`; the rules are `ChipDrag`'s.
@MainActor
final class FavoritesBarView: NSView {
    static let height = CGFloat(FavoritesBarLayout.height)

    var onChip: ((_ path: String, _ click: ChipClick) -> Void)?
    var chipMenu: ((_ path: String) -> NSMenu?)?
    var onStar: (() -> Void)?
    /// 034: a chip was dropped at list position `index` (the window moves the favourite in the shared book).
    var onMoveChip: ((_ path: String, _ index: Int) -> Void)?

    /// 034: the press in progress (nil between presses).
    private(set) var dragState: ChipDrag?
    /// ⌥ / ⌘ held when the press began (a click reads them at press and release, as 018 did).
    private var pressFlags: NSEvent.ModifierFlags = []
    /// The chips' paths when the press began: a change cancels it (spec D14).
    private var pressPaths: [String] = []

    private let hint = NSTextField(labelWithString: "")
    private let star = StarButtonView()
    private var chips: [FavoriteChipView] = []
    private var fit = FavoritesBarFit(visibleChips: 0, showsHint: false)
    private(set) var items: [ChipItem] = []

    override init(frame: NSRect) {
        super.init(frame: frame)
        hint.font = .systemFont(ofSize: 11)
        hint.textColor = .secondaryLabelColor
        hint.lineBreakMode = .byClipping
        hint.stringValue = FavoriteText.barEmptyHint
        star.onPress = { [weak self] in self?.onStar?() }
        for view in [hint, star] as [NSView] { addSubview(view) }
        setAccessibilityElement(true)
        setAccessibilityRole(.toolbar)
        setAccessibilityLabel(FavoriteText.barLabel)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: Self.height) }
    override var acceptsFirstResponder: Bool { false }

    /// The ★▾ button's frame, for popping its menu up under it.
    var starFrame: NSRect { star.frame }

    // MARK: State

    func update(items: [ChipItem]) {
        guard items != self.items else { return }
        if dragState != nil, items.map(\.path) != pressPaths { finishPress(.none) }
        self.items = items
        if chips.count != items.count {
            for chip in chips { chip.removeFromSuperview() }
            chips = items.map { _ in
                let chip = FavoriteChipView()
                chip.bar = self
                addSubview(chip)
                return chip
            }
        }
        for (chip, item) in zip(chips, items) { chip.item = item }
        // 037 FR-020: only the empty bar has a hint; the chips' tooltips keep the clicks' help.
        if hint.stringValue != FavoriteText.barEmptyHint { hint.stringValue = FavoriteText.barEmptyHint }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let pad = CGFloat(FavoritesBarLayout.padding), gap = CGFloat(FavoritesBarLayout.gap)
        let control = CGFloat(FavoritesBarLayout.controlHeight)
        let y = ((bounds.height - 1 - control) / 2).rounded() // above the bottom hairline
        // 037 FR-020: no hint while the bar has chips; they use the room.
        let hintWidth = chips.isEmpty ? hint.intrinsicContentSize.width.rounded(.up) + gap : 0
        let widths = chips.map(\.preferredWidth)
        fit = FavoritesBarLayout.fit(barWidth: Double(bounds.width), chipWidths: widths.map(Double.init),
                                     hintWidth: Double(hintWidth))
        if !chips.isEmpty { fit = FavoritesBarFit(visibleChips: fit.visibleChips, showsHint: false) }

        let starWidth = CGFloat(FavoritesBarLayout.starButtonWidth)
        star.frame = NSRect(x: bounds.width - pad - starWidth, y: y, width: starWidth, height: control)

        var x = pad
        for (index, chip) in chips.enumerated() {
            guard index < fit.visibleChips else {
                chip.isHidden = true
                continue
            }
            chip.isHidden = false
            chip.frame = NSRect(x: x, y: y, width: widths[index], height: control)
            x = chip.frame.maxX + gap
        }
        if let drag = dragState {
            // The bar was laid out again during a drag: keep showing the drag, or end it if the chips changed.
            if drag.lefts.count == fit.visibleChips, drag.lefts.indices.allSatisfy({ Double(chips[$0].frame.minX) == drag.lefts[$0] }) {
                placeDraggedChips(animated: false)
            } else {
                finishPress(.none)
            }
        }
        hint.isHidden = !fit.showsHint
        if fit.showsHint {
            let height = hint.intrinsicContentSize.height
            hint.frame = NSRect(x: star.frame.minX - 2 * gap - hintWidth, y: ((bounds.height - 1 - height) / 2).rounded(),
                                width: hintWidth, height: height)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        HeaderColors.row.setFill()
        bounds.fill()
        NSColor.separatorColor.setFill()
        NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill()
    }

    override func accessibilityChildren() -> [Any]? {
        var children: [Any] = Array(chips.prefix(fit.visibleChips))
        if fit.showsHint { children.append(hint) }
        children.append(star)
        return children
    }

    // MARK: 034: pressing and dragging a chip

    /// The visible chips' frames, in order (tests, VoiceOver).
    var chipFrames: [NSRect] { chips.prefix(fit.visibleChips).map(\.frame) }
    var visibleChipCount: Int { fit.visibleChips }

    /// A left-button press on visible chip `index`. False (nothing to track) when there is no such chip.
    @discardableResult
    func beginPress(onChipAt index: Int, event: NSEvent) -> Bool {
        if dragState != nil { finishPress(.none) }
        guard index >= 0, index < fit.visibleChips else { return false }
        let visible = chips.prefix(fit.visibleChips)
        let point = convert(event.locationInWindow, from: nil)
        let chip = chips[index]
        dragState = ChipDrag(source: index, lefts: visible.map { Double($0.frame.minX) },
                             widths: visible.map { Double($0.frame.width) }, gap: FavoritesBarLayout.gap,
                             top: Double(chip.frame.minY), height: Double(chip.frame.height),
                             barHeight: Double(bounds.height), x: Double(point.x), y: Double(point.y))
        guard dragState != nil else { return false }
        pressFlags = event.modifierFlags.intersection([.option, .command])
        pressPaths = items.map(\.path)
        chip.pressed = true
        return true
    }

    /// One event of the press's tracking loop. False when the press is over: it has clicked, moved or cancelled.
    func trackPress(_ event: NSEvent) -> Bool {
        guard var drag = dragState else { return false }
        switch event.type {
        case .leftMouseDragged, .leftMouseUp:
            let point = convert(event.locationInWindow, from: nil)
            let wasDragging = drag.isDragging
            drag.move(x: Double(point.x), y: Double(point.y))
            dragState = drag
            if event.type == .leftMouseUp {
                finishPress(drag.release(), flags: event.modifierFlags)
                return false
            }
            let chip = chips[drag.source]
            if drag.isDragging {
                if !wasDragging {
                    chip.lifted = true
                    addSubview(chip, positioned: .above, relativeTo: nil) // over its neighbours
                }
                placeDraggedChips(animated: animates)
            } else {
                chip.pressed = drag.isInsideSource
            }
            return true
        case .keyDown where event.keyCode == 53: // Esc cancels
            finishPress(.none)
            return false
        case .appKitDefined where event.subtype == .applicationDeactivated:
            finishPress(.none)
            return false
        default:
            return true
        }
    }

    /// Short slides, unless Reduce Motion is on or the window isn't on screen (research R4).
    private var animates: Bool {
        window?.isVisible == true && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    /// The preview: the dragged chip under the pointer, the others around its landing gap.
    private func placeDraggedChips(animated: Bool) {
        guard let drag = dragState, drag.isDragging else { return }
        let preview = drag.previewLefts
        var slides: [(FavoriteChipView, CGFloat)] = []
        for index in drag.lefts.indices where index < chips.count {
            let chip = chips[index]
            if index == drag.source {
                chip.setFrameOrigin(NSPoint(x: CGFloat(drag.draggedLeft), y: chip.frame.minY))
            } else if chip.frame.minX != CGFloat(preview[index]) {
                slides.append((chip, CGFloat(preview[index])))
            }
        }
        slide(slides, animated: animated)
    }

    private func slide(_ slides: [(FavoriteChipView, CGFloat)], animated: Bool) {
        guard !slides.isEmpty else { return }
        guard animated else {
            for (chip, x) in slides { chip.setFrameOrigin(NSPoint(x: x, y: chip.frame.minY)) }
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.15
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            for (chip, x) in slides { chip.animator().setFrameOrigin(NSPoint(x: x, y: chip.frame.minY)) }
        }
    }

    /// Ends the press: the chips go home, then the click or the move (if any) is reported.
    private func finishPress(_ outcome: ChipDragOutcome, flags: NSEvent.ModifierFlags = []) {
        guard let drag = dragState else { return }
        dragState = nil
        let path = drag.source < items.count ? items[drag.source].path : nil
        if drag.source < chips.count {
            chips[drag.source].pressed = false
            chips[drag.source].lifted = false
        }
        // Home places; a cancelled drag slides back.
        var slides: [(FavoriteChipView, CGFloat)] = []
        for index in drag.lefts.indices where index < chips.count && chips[index].frame.minX != CGFloat(drag.lefts[index]) {
            slides.append((chips[index], CGFloat(drag.lefts[index])))
        }
        slide(slides, animated: animates && outcome == .none)
        guard let path else { return }
        switch outcome {
        case .click: onChip?(path, ChipClick(flags.union(pressFlags)))
        case .move(let index): onMoveChip?(path, index)
        case .none: break
        }
    }

    fileprivate func chipIndex(_ chip: FavoriteChipView) -> Int? {
        chips.firstIndex { $0 === chip }
    }

    // MARK: From the chips

    fileprivate func chipClicked(_ chip: FavoriteChipView, _ click: ChipClick) {
        guard let item = chip.item else { return }
        onChip?(item.path, click)
    }

    fileprivate func chipMenu(_ chip: FavoriteChipView) -> NSMenu? {
        guard let item = chip.item else { return nil }
        return chipMenu?(item.path)
    }
}

/// One favourite: a capsule with a folder icon and the name (017 FR-006, FR-025; 018 FR-002).
@MainActor
private final class FavoriteChipView: NSView {
    weak var bar: FavoritesBarView?
    var item: ChipItem? {
        didSet {
            guard item != oldValue, let item else { return }
            toolTip = FavoriteText.barChipTooltip(path: item.path, status: item.status)
            setAccessibilityLabel(FavoriteText.chipLabel(item.name, current: item.current,
                                                         available: item.status.isAvailable))
            setAccessibilityHelp(item.path)
            preferredWidth = CGFloat(FavoritesBarLayout.chipWidth(textWidth: Double(
                NSAttributedString(string: item.name, attributes: [.font: Self.font]).size().width)))
            needsDisplay = true
        }
    }

    /// Measured with the medium weight always, so a highlight never re-flows the bar (017 research R4).
    private static let font = NSFont.systemFont(ofSize: 12, weight: .medium)
    private(set) var preferredWidth = CGFloat(FavoritesBarLayout.minChipWidth)
    fileprivate var pressed = false { didSet { if pressed != oldValue { needsDisplay = true } } }
    /// 034: being dragged: a soft shadow, the pressed tint.
    fileprivate var lifted = false {
        didSet {
            guard lifted != oldValue else { return }
            if lifted {
                let shadow = NSShadow()
                shadow.shadowBlurRadius = 4
                shadow.shadowOffset = NSSize(width: 0, height: -1)
                shadow.shadowColor = NSColor.black.withAlphaComponent(0.25)
                self.shadow = shadow
            } else {
                shadow = nil
            }
            needsDisplay = true
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        guard let item else { return }
        let capsule = NSBezierPath(roundedRect: bounds, xRadius: 12, yRadius: 12)
        let current = item.current && item.status.isAvailable
        (current ? HeaderColors.chipCurrent : HeaderColors.chip).setFill()
        capsule.fill()
        if pressed || lifted {
            HeaderColors.pressed.setFill()
            capsule.fill()
        }
        let color: NSColor = !item.status.isAvailable ? .tertiaryLabelColor
            : current ? HeaderColors.chipCurrentText : .labelColor
        let side = CGFloat(FavoritesBarLayout.chipSidePadding)
        let iconWidth = CGFloat(FavoritesBarLayout.iconWidth)
        let iconColor: NSColor = !item.status.isAvailable ? .tertiaryLabelColor
            : current ? HeaderColors.chipCurrentText : .secondaryLabelColor
        if let icon = NSImage(systemSymbolName: item.status.isAvailable ? "folder.fill" : "folder.badge.questionmark",
                              accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .regular).applying(.init(paletteColors: [iconColor]))) {
            let size = icon.size
            icon.draw(in: NSRect(x: side + (iconWidth - size.width) / 2, y: ((bounds.height - size.height) / 2).rounded(),
                                 width: size.width, height: size.height))
        }
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let text = NSAttributedString(string: item.name, attributes: [
            .font: current ? Self.font : NSFont.systemFont(ofSize: 12),
            .foregroundColor: color,
            .paragraphStyle: style,
        ])
        let height = text.size().height
        let x = side + iconWidth + CGFloat(FavoritesBarLayout.iconGap)
        text.draw(in: NSRect(x: x, y: ((bounds.height - height) / 2).rounded(),
                             width: max(bounds.width - x - side, 0), height: height))
    }

    /// A plain tracking loop (no timers): the app sleeps until the next event. Released inside without a drag is a
    /// click (⌥ the other pane, ⌘ a new tab); 034: dragged sideways, the chip reorders (the bar's `trackPress`).
    override func mouseDown(with event: NSEvent) {
        guard let window, let bar, let index = bar.chipIndex(self),
              bar.beginPress(onChipAt: index, event: event) else { return }
        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp, .keyDown, .appKitDefined]) {
            if !bar.trackPress(next) { break }
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? { bar?.chipMenu(self) }

    override func accessibilityPerformPress() -> Bool {
        bar?.chipClicked(self, .focused)
        return true
    }

    override func accessibilityPerformShowMenu() -> Bool {
        guard let menu = bar?.chipMenu(self) else { return false }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: bounds.maxY + 2), in: self)
        return true
    }
}

/// The ★▾ button: every favourite in a menu (017 FR-011).
@MainActor
private final class StarButtonView: NSView {
    var onPress: (() -> Void)?
    private var pressed = false { didSet { needsDisplay = true } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        toolTip = L10n.tr("fav.allTooltip", FavoriteText.allFavorites.capitalizedFirst)
        setAccessibilityElement(true)
        setAccessibilityRole(.popUpButton)
        setAccessibilityLabel(FavoriteText.allFavorites)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let box = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6)
        HeaderColors.raised.setFill()
        box.fill()
        if pressed {
            HeaderColors.pressed.setFill()
            box.fill()
        }
        NSColor.separatorColor.setStroke()
        box.lineWidth = 1
        box.stroke()
        let color = NSColor.secondaryLabelColor
        let starImage = NSImage(systemSymbolName: "star.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 10, weight: .regular).applying(.init(paletteColors: [color])))
        let chevron = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 7, weight: .semibold).applying(.init(paletteColors: [color])))
        guard let starImage, let chevron else { return }
        let total = starImage.size.width + 3 + chevron.size.width
        var x = ((bounds.width - total) / 2).rounded()
        starImage.draw(in: NSRect(x: x, y: (bounds.height - starImage.size.height) / 2,
                                  width: starImage.size.width, height: starImage.size.height))
        x += starImage.size.width + 3
        chevron.draw(in: NSRect(x: x, y: (bounds.height - chevron.size.height) / 2 + 0.5,
                                width: chevron.size.width, height: chevron.size.height))
    }

    override func mouseDown(with event: NSEvent) {
        pressed = true
        defer { pressed = false }
        onPress?()
    }

    override func accessibilityPerformPress() -> Bool {
        onPress?()
        return true
    }
}

private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
