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

/// 018's window-wide favourites bar (contracts/header-ui.md): the chips (no leading ★ glyph since 2026-12-02), a hint and
/// the ★▾ button. Laid out by hand with `FavoritesBarLayout`, so a chip is never partly shown. It never
/// takes the keyboard: clicking it leaves the focused pane focused.
@MainActor
final class FavoritesBarView: NSView {
    static let height = CGFloat(FavoritesBarLayout.height)

    var onChip: ((_ path: String, _ click: ChipClick) -> Void)?
    var chipMenu: ((_ path: String) -> NSMenu?)?
    var onStar: (() -> Void)?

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
        let text = items.isEmpty ? FavoriteText.barEmptyHint : FavoriteText.barHint
        if hint.stringValue != text { hint.stringValue = text }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let pad = CGFloat(FavoritesBarLayout.padding), gap = CGFloat(FavoritesBarLayout.gap)
        let control = CGFloat(FavoritesBarLayout.controlHeight)
        let y = ((bounds.height - 1 - control) / 2).rounded() // above the bottom hairline
        let hintWidth = hint.intrinsicContentSize.width.rounded(.up) + gap
        let widths = chips.map(\.preferredWidth)
        fit = FavoritesBarLayout.fit(barWidth: Double(bounds.width), chipWidths: widths.map(Double.init),
                                     hintWidth: Double(hintWidth))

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
    private var pressed = false { didSet { needsDisplay = true } }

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
        if pressed {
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

    /// A plain tracking loop (no timers): released inside is a click; ⌥ the other pane, ⌘ a new tab.
    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        pressed = true
        var inside = true
        var flags = event.modifierFlags
        tracking: while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            inside = bounds.contains(convert(next.locationInWindow, from: nil))
            pressed = inside
            if next.type == .leftMouseUp {
                flags = next.modifierFlags
                break tracking
            }
        }
        pressed = false
        if inside { bar?.chipClicked(self, ChipClick(flags.union(event.modifierFlags.intersection([.option, .command])))) }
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
