import AppKit
import BrowserCore

/// 027: the quick search box, drawn over the pane's status bar (023) while open. It never takes the
/// keyboard: the list keeps it and feeds this view the text (`PaneViewController`).
@MainActor
final class QuickSearchBar: NSView {
    private static let font = NSFont.systemFont(ofSize: 11)
    private static let textFont = NSFont.systemFont(ofSize: 11, weight: .semibold)

    private let label = NSTextField(labelWithString: QuickSearchText.label)
    private let field = NSTextField(labelWithString: "")
    private let box = NSView()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        // 045 FR-006: layers for the bar's colour and the box's rounded border (shown only while searching).
        wantsLayer = true
        box.wantsLayer = true
        box.layer?.cornerRadius = 4
        box.layer?.borderWidth = 1
        label.font = Self.font
        label.textColor = .secondaryLabelColor
        field.font = Self.textFont
        field.lineBreakMode = .byTruncatingHead
        field.usesSingleLineMode = true
        field.cell?.truncatesLastVisibleLine = true
        for view in [label, field, box] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            view.setAccessibilityElement(false)
        }
        label.setContentHuggingPriority(.required, for: .horizontal)
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        addSubview(label)
        addSubview(box)
        box.addSubview(field)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            box.leadingAnchor.constraint(equalTo: label.trailingAnchor, constant: 6),
            box.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -10),
            box.widthAnchor.constraint(greaterThanOrEqualToConstant: 120),
            box.topAnchor.constraint(equalTo: topAnchor, constant: 3),
            box.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -3),
            field.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 6),
            field.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -6),
            field.centerYAnchor.constraint(equalTo: box.centerYAnchor),
        ])
        toolTip = QuickSearchText.help
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(QuickSearchText.accessibilityLabel)
        setAccessibilityHelp(QuickSearchText.help)
        show(QuickSearch())
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    /// The accepted text, then the rejected text in red (Far keeps only the first; the red part shows
    /// what found nothing until the next key).
    func show(_ search: QuickSearch) {
        let text = NSMutableAttributedString(string: search.pattern, attributes: [
            .font: Self.textFont, .foregroundColor: NSColor.labelColor,
        ])
        if let rejected = search.rejected {
            text.append(NSAttributedString(string: rejected, attributes: [
                .font: Self.textFont, .foregroundColor: NSColor.systemRed,
                .underlineStyle: NSUnderlineStyle.single.rawValue, .underlineColor: NSColor.systemRed,
            ]))
        }
        field.attributedStringValue = text
        setAccessibilityValue(search.pattern)
        updateColors(failed: search.failed)
    }

    private var failed = false

    private func updateColors(failed: Bool) {
        self.failed = failed
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = Theme.bar.cgColor
            box.layer?.backgroundColor = (failed ? NSColor.systemRed.withAlphaComponent(0.15) : HeaderColors.recessed).cgColor
            box.layer?.borderColor = (failed ? NSColor.systemRed : Theme.accent).cgColor
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors(failed: failed)
    }

    /// 043: layer colours are copies; a theme change (same appearance) sets them again.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let themeObserver { NotificationCenter.default.removeObserver(themeObserver) }
        themeObserver = window == nil ? nil : NotificationCenter.default.addObserver(
            forName: Theme.didChange, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self.map { $0.updateColors(failed: $0.failed) } } }
    }

    private var themeObserver: NSObjectProtocol?

    /// Clicks on the box do nothing (the list keeps the keyboard); they don't fall through to the bar.
    override func mouseDown(with event: NSEvent) {}

    override func draw(_ dirtyRect: NSRect) {
        NSColor.separatorColor.setFill()
        NSRect(x: 0, y: bounds.maxY - 1, width: bounds.width, height: 1).fill()
    }

}
