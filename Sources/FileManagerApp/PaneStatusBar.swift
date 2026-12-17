import AppKit
import BrowserCore

/// 023: the pane's status bar, a commander info line. Left: the item under the cursor (icon, name,
/// size · date · permissions). Right: the folder's totals, or the marked items. All text and the
/// fitting rule come from `StatusLine`; this view only measures, lays out and draws.
@MainActor
final class PaneStatusBar: NSView {
    static let height: CGFloat = 26

    private static let fontSize: CGFloat = 11
    private static let nameFont = NSFont.systemFont(ofSize: fontSize, weight: .medium)
    private static let detailFont = NSFont.systemFont(ofSize: fontSize)
    private static let totalsFont = NSFont.systemFont(ofSize: fontSize)
    private static let markedFont = NSFont.systemFont(ofSize: fontSize, weight: .semibold)
    private static let padding: CGFloat = 10
    private static let iconSize: CGFloat = 14
    private static let iconGap: CGFloat = 5
    private static let detailGap: CGFloat = 8
    private static let totalsGap: CGFloat = 14

    private let iconView = NSImageView()
    private let nameField = PaneStatusBar.label(font: nameFont, color: .labelColor, truncation: .byTruncatingMiddle)
    private let detailField = PaneStatusBar.label(font: detailFont, color: .secondaryLabelColor, truncation: .byTruncatingTail)
    private let totalsField = PaneStatusBar.label(font: totalsFont, color: .secondaryLabelColor, truncation: .byTruncatingTail)

    private var item: StatusItem?
    private var totals = StatusTotals(text: "", isSelection: false)
    /// 030 FR-028: a server tab's connection item, first; clickable when it offers Connect / Reconnect.
    private let connectionButton = NSButton(title: "", target: nil, action: nil)
    private var connection: ConnectionStatus?
    var onConnectionAction: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        iconView.imageScaling = .scaleProportionallyUpOrDown
        totalsField.alignment = .right
        for view in [iconView, nameField, detailField, totalsField] as [NSView] {
            view.setAccessibilityElement(false)
            addSubview(view)
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(StatusLine.accessibilityLabel)
        connectionButton.isBordered = false
        connectionButton.font = Self.nameFont
        connectionButton.target = self
        connectionButton.action = #selector(connectionClicked(_:))
        connectionButton.isHidden = true
        addSubview(connectionButton)
    }

    /// 030: the connection item (nil on local tabs).
    func setConnection(_ status: ConnectionStatus?) {
        guard status != connection else { return }
        connection = status
        connectionButton.isHidden = status == nil
        if let status {
            connectionButton.attributedTitle = NSAttributedString(string: status.text, attributes: [
                .font: Self.nameFont,
                .foregroundColor: status.isAction ? NSColor.linkColor : NSColor.secondaryLabelColor,
            ])
            connectionButton.isEnabled = status.isAction
            connectionButton.setAccessibilityLabel(status.text)
            connectionButton.toolTip = TooltipText.connection(status)
        }
        needsLayout = true
        updateAccessibility()
    }

    @objc private func connectionClicked(_ sender: Any?) {
        guard connection?.isAction == true else { return }
        onConnectionAction?()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    private static func label(font: NSFont, color: NSColor, truncation: NSLineBreakMode) -> NSTextField {
        let field = NSTextField(labelWithString: "")
        field.font = font
        field.textColor = color
        field.lineBreakMode = truncation
        field.usesSingleLineMode = true
        field.cell?.truncatesLastVisibleLine = true
        return field
    }

    // MARK: - Content

    /// The left part: the cursor item and its icon (nil: empty).
    func setItem(_ item: StatusItem?, icon: NSImage?) {
        self.item = item
        iconView.image = icon
        iconView.isHidden = item == nil || icon == nil
        nameField.stringValue = item?.name ?? ""
        needsLayout = true
        updateAccessibility()
    }

    /// The right part.
    func setTotals(_ totals: StatusTotals) {
        self.totals = totals
        totalsField.stringValue = totals.text
        totalsField.font = totals.isSelection ? Self.markedFont : Self.totalsFont
        totalsField.textColor = totals.isSelection ? .systemBlue : .secondaryLabelColor
        needsLayout = true
        updateAccessibility()
    }

    /// The right part's text (app tests).
    var totalsText: String { totals.text }

    private func updateAccessibility() {
        let value = StatusLine.accessibilityValue(item: item, totals: totals)
        setAccessibilityValue(connection.map { $0.text + StatusLine.separator + value } ?? value)
    }

    // MARK: - Layout and drawing

    private static func width(_ text: String, _ font: NSFont) -> CGFloat {
        guard !text.isEmpty else { return 0 }
        return ceil((text as NSString).size(withAttributes: [.font: font]).width) + 4
    }

    override func layout() {
        super.layout()
        let separator = 1 / max(1, window?.backingScaleFactor ?? 2)
        let contentHeight = bounds.height - separator
        let textHeight = ceil(Self.nameFont.ascender - Self.nameFont.descender + Self.nameFont.leading) + 2
        let textY = floor((contentHeight - textHeight) / 2)
        let right = bounds.width - Self.padding

        // The totals keep their width; the item takes the rest.
        let totalsWidth = min(Self.width(totals.text, totalsField.font ?? Self.totalsFont), max(0, right - Self.padding))
        totalsField.frame = NSRect(x: right - totalsWidth, y: textY, width: totalsWidth, height: textHeight)

        var x = Self.padding
        if let connection {
            let width = Self.width(connection.text, Self.nameFont)
            connectionButton.frame = NSRect(x: x, y: textY, width: width, height: textHeight)
            x += width + Self.detailGap
        }
        if !iconView.isHidden {
            iconView.frame = NSRect(x: x, y: floor((contentHeight - Self.iconSize) / 2),
                                    width: Self.iconSize, height: Self.iconSize)
            x += Self.iconSize + Self.iconGap
        }
        let leftEnd = right - totalsWidth - (totalsWidth > 0 ? Self.totalsGap : 0)
        guard let item else {
            nameField.frame = .zero
            detailField.frame = .zero
            return
        }
        let tiers = item.detailTiers
        let fit = StatusLine.fit(
            nameWidth: Double(Self.width(item.name, Self.nameFont)),
            detailWidths: tiers.map { Double(Self.width($0, Self.detailFont)) },
            gap: Double(Self.detailGap), available: Double(max(0, leftEnd - x)))
        detailField.stringValue = tiers.indices.contains(fit.tier) ? tiers[fit.tier] : ""
        nameField.frame = NSRect(x: x, y: textY, width: CGFloat(fit.nameWidth), height: textHeight)
        x += CGFloat(fit.nameWidth) + (fit.detailWidth > 0 ? Self.detailGap : 0)
        detailField.frame = NSRect(x: x, y: textY, width: CGFloat(fit.detailWidth), height: textHeight)
    }

    override func draw(_ dirtyRect: NSRect) {
        Theme.bar.setFill()
        bounds.fill()
        let line = 1 / max(1, window?.backingScaleFactor ?? 2)
        NSColor.separatorColor.setFill()
        NSRect(x: 0, y: bounds.maxY - line, width: bounds.width, height: line).fill(using: .sourceOver)
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsLayout = true
        needsDisplay = true
    }
}
