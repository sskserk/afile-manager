import AppKit
import BrowserCore
import PDFKit

/// The panel's text view: read-only, selectable; Tab, Esc and F3 / F4 go to the panel first.
@MainActor
final class PanelTextView: NSTextView {
    var onKey: ((NSEvent) -> Bool)?
    var onFocus: ((Bool) -> Void)?

    override func keyDown(with event: NSEvent) {
        if onKey?(event) == true { return }
        super.keyDown(with: event)
    }

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became { onFocus?(true) }
        return became
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { onFocus?(false) }
        return resigned
    }
}

/// The panel's root view; it takes the keyboard while a picture or a PDF is shown.
@MainActor
final class PanelRootView: NSView {
    var onKey: ((NSEvent) -> Bool)?
    var onFocus: ((Bool) -> Void)?
    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) {
        if onKey?(event) == true { return }
        super.keyDown(with: event)
    }

    override func becomeFirstResponder() -> Bool {
        onFocus?(true)
        return true
    }

    override func resignFirstResponder() -> Bool {
        onFocus?(false)
        return true
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        super.mouseDown(with: event)
    }
}

/// Far Manager's Info and Quick View panels (013): shown in one side's slot in place of its pane,
/// about the other (file) pane. It draws what the window controller hands it and reads nothing
/// itself; nothing here is written or recorded.
@MainActor
final class SidePanelController: NSViewController {
    private(set) var kind: PanelKind
    var side: Side { didSet { updateLabels() } }

    /// Tab / ⇧Tab: back to the file pane.
    var onLeave: (() -> Void)?
    /// Esc: stop a running size calculation, else back to the file pane.
    var onEscape: (() -> Void)?
    /// F3 / F4 on the Info panel's description file (Far).
    var onViewDescription: (() -> Void)?
    var onEditDescription: (() -> Void)?

    private let topLine = TopLineView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let detailLabel = NSTextField(labelWithString: "")
    private let scrollView = NSScrollView()
    private let textView = PanelTextView(usingTextLayoutManager: true)
    private var mediaView: NSView?
    private var focused = false

    static let textFont = NSFont.systemFont(ofSize: 12)
    static let labelFont = NSFont.systemFont(ofSize: 12)
    static let titleFont = NSFont.systemFont(ofSize: 12, weight: .semibold)
    static let codeFont = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
    static let labelWidth: CGFloat = 96

    init(kind: PanelKind, side: Side) {
        self.kind = kind
        self.side = side
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    /// What should have the keyboard when the panel is entered.
    var focusView: NSView { mediaView == nil ? textView : view }

    var hasKeyboard: Bool {
        guard let responder = view.window?.firstResponder else { return false }
        return responder === textView || responder === view
    }

    // MARK: - Layout

    override func loadView() {
        let root = PanelRootView()
        root.onKey = { [weak self] event in self?.handleKey(event) ?? false }
        root.onFocus = { [weak self] focused in self?.setFocused(focused) }
        root.setAccessibilityElement(true)
        root.setAccessibilityRole(.group)

        topLine.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = .systemFont(ofSize: 11, weight: .semibold)
        detailLabel.font = .systemFont(ofSize: 11)
        detailLabel.textColor = .secondaryLabelColor
        detailLabel.lineBreakMode = .byTruncatingMiddle
        detailLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        detailLabel.setAccessibilityLabel(L10n.tr("panel.section.item"))
        for label in [titleLabel, detailLabel] {
            // Below the split view's holding priority, so the panel never pushes the divider.
            label.setContentHuggingPriority(.init(1), for: .horizontal)
            label.setContentCompressionResistancePriority(.init(1), for: .horizontal)
            label.translatesAutoresizingMaskIntoConstraints = false
            topLine.addSubview(label)
        }
        let separator = NSBox()
        separator.boxType = .separator
        separator.translatesAutoresizingMaskIntoConstraints = false

        configureTextView()
        scrollView.documentView = textView
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        for subview in [topLine, separator, scrollView] as [NSView] { root.addSubview(subview) }
        NSLayoutConstraint.activate([
            topLine.topAnchor.constraint(equalTo: root.topAnchor),
            topLine.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            topLine.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            topLine.heightAnchor.constraint(equalToConstant: TabBarView.height),
            titleLabel.leadingAnchor.constraint(equalTo: topLine.leadingAnchor, constant: 10),
            titleLabel.centerYAnchor.constraint(equalTo: topLine.centerYAnchor),
            detailLabel.leadingAnchor.constraint(equalTo: titleLabel.trailingAnchor, constant: 10),
            detailLabel.trailingAnchor.constraint(lessThanOrEqualTo: topLine.trailingAnchor, constant: -10),
            detailLabel.centerYAnchor.constraint(equalTo: topLine.centerYAnchor),
            separator.topAnchor.constraint(equalTo: topLine.bottomAnchor),
            separator.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: separator.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        view = root
        updateLabels()
    }

    private func configureTextView() {
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = true
        textView.importsGraphics = false
        textView.allowsUndo = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isAutomaticDataDetectionEnabled = false
        textView.backgroundColor = .textBackgroundColor
        textView.textContainerInset = NSSize(width: 6, height: 6)
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.autoresizingMask = [.width]
        textView.onKey = { [weak self] event in self?.handleKey(event) ?? false }
        textView.onFocus = { [weak self] focused in self?.setFocused(focused) }
        setWrap(true)
    }

    private func setWrap(_ wrap: Bool) {
        guard let container = textView.textContainer else { return }
        scrollView.hasHorizontalScroller = !wrap
        textView.isHorizontallyResizable = !wrap
        container.widthTracksTextView = wrap
        if wrap {
            textView.setFrameSize(NSSize(width: scrollView.contentSize.width, height: textView.frame.height))
            container.size = NSSize(width: scrollView.contentSize.width, height: CGFloat.greatestFiniteMagnitude)
        } else {
            container.size = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        }
    }

    /// Info ⇄ Quick View in place (Far: the other key switches the panel).
    func setKind(_ kind: PanelKind) {
        self.kind = kind
        updateLabels()
    }

    private func updateLabels() {
        titleLabel.stringValue = PanelText.title(kind)
        view.setAccessibilityLabel(PanelText.groupLabel(kind, side: side))
    }

    /// The top line marks the panel that has the keyboard, like the active pane's path bar.
    private func setFocused(_ focused: Bool) {
        self.focused = focused
        titleLabel.textColor = focused ? .controlAccentColor : .labelColor
    }

    // MARK: - Content

    /// The text shown now (Info's rows, a message); read by tests.
    var shownText: String { textView.string }

    func setDetail(_ text: String) {
        detailLabel.stringValue = text
        detailLabel.toolTip = text
        detailLabel.setAccessibilityValue(text)
    }

    /// Info sections, or Quick View's folder facts: label / value rows under section titles; an
    /// optional description file (Info) in monospace below.
    func showSections(_ sections: [PanelSection], description: (name: String, text: String, truncated: Bool)?,
                      descriptionMissing: Bool = false) {
        let out = NSMutableAttributedString()
        let paragraph = NSMutableParagraphStyle()
        paragraph.tabStops = [NSTextTab(textAlignment: .left, location: Self.labelWidth)]
        paragraph.headIndent = Self.labelWidth
        paragraph.lineBreakMode = .byWordWrapping
        let titleStyle = NSMutableParagraphStyle()
        titleStyle.paragraphSpacingBefore = 6
        for (index, section) in sections.enumerated() {
            if index > 0 { out.append(NSAttributedString(string: "\n")) }
            out.append(NSAttributedString(string: section.title + "\n", attributes: [
                .font: Self.titleFont, .foregroundColor: NSColor.labelColor, .paragraphStyle: titleStyle,
            ]))
            for row in section.rows {
                out.append(NSAttributedString(string: row.label + "\t", attributes: [
                    .font: Self.labelFont, .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: paragraph,
                ]))
                out.append(NSAttributedString(string: row.value + "\n", attributes: [
                    .font: Self.textFont, .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph,
                ]))
            }
        }
        if let description {
            out.append(NSAttributedString(string: "\n" + L10n.tr("panel.description", description.name) + "\n", attributes: [
                .font: Self.titleFont, .foregroundColor: NSColor.labelColor, .paragraphStyle: titleStyle,
            ]))
            var text = description.text
            if description.truncated { text += "\n" + L10n.tr("panel.descriptionTruncated") }
            out.append(NSAttributedString(string: text, attributes: [
                .font: Self.codeFont, .foregroundColor: NSColor.labelColor,
            ]))
        } else if descriptionMissing {
            out.append(NSAttributedString(string: "\n" + PanelText.noDescription, attributes: [
                .font: Self.labelFont, .foregroundColor: NSColor.tertiaryLabelColor, .paragraphStyle: titleStyle,
            ]))
        }
        showAttributed(out, wrap: true, label: PanelText.title(kind))
    }

    /// Quick View's text: monospaced, compact, no wrap, colored with 009's token colors.
    func showCode(_ text: String, spans: [HighlightSpan], label: String) {
        let out = NSMutableAttributedString(string: text, attributes: [
            .font: Self.codeFont, .foregroundColor: NSColor.textColor,
        ])
        let length = out.length
        out.beginEditing()
        for span in spans where NSMaxRange(span.range) <= length {
            out.addAttribute(.foregroundColor, value: SyntaxTheme.color(span.kind), range: span.range)
        }
        out.endEditing()
        showAttributed(out, wrap: false, label: label)
    }

    /// A short message in place of content ("Empty folder", "Broken link → …", a read error).
    func showMessage(_ text: String) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.paragraphSpacingBefore = 24
        let out = NSAttributedString(string: text, attributes: [
            .font: Self.textFont, .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: paragraph,
        ])
        showAttributed(out, wrap: true, label: text)
    }

    private func showAttributed(_ text: NSAttributedString, wrap: Bool, label: String) {
        let keepFocus = hasKeyboard
        removeMedia()
        scrollView.isHidden = false
        setWrap(wrap)
        textView.textStorage?.setAttributedString(text)
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        textView.scroll(.zero)
        textView.setAccessibilityLabel(label)
        if keepFocus { view.window?.makeFirstResponder(textView) }
    }

    /// A picture scaled down to fit, or a PDF (as 009 shows them).
    func showMedia(_ kind: MediaKind, url: URL) {
        let keepFocus = hasKeyboard
        removeMedia()
        let media: NSView
        switch kind {
        case .pdf:
            guard let document = PDFDocument(url: url) else {
                return showMessage(L10n.tr("viewer.cantShowPDF", url.lastPathComponent))
            }
            let pdf = PDFView()
            pdf.autoScales = true
            pdf.displayMode = .singlePageContinuous
            pdf.document = document
            pdf.setAccessibilityLabel(L10n.tr("viewer.ax.pdf", url.lastPathComponent))
            media = pdf
        case .image:
            let image = NSImage(byReferencing: url)
            guard image.isValid else {
                return showMessage(L10n.tr("viewer.cantShowPicture", url.lastPathComponent))
            }
            let imageView = NSImageView(image: image)
            imageView.imageScaling = .scaleProportionallyDown
            imageView.setAccessibilityLabel(L10n.tr("viewer.ax.picture", url.lastPathComponent))
            media = imageView
        }
        scrollView.isHidden = true
        media.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(media)
        NSLayoutConstraint.activate([
            media.topAnchor.constraint(equalTo: scrollView.topAnchor),
            media.leadingAnchor.constraint(equalTo: scrollView.leadingAnchor),
            media.trailingAnchor.constraint(equalTo: scrollView.trailingAnchor),
            media.bottomAnchor.constraint(equalTo: scrollView.bottomAnchor),
        ])
        mediaView = media
        if keepFocus { view.window?.makeFirstResponder(view) }
    }

    private func removeMedia() {
        let hadFocus = mediaView != nil && hasKeyboard
        mediaView?.removeFromSuperview()
        mediaView = nil
        if hadFocus { view.window?.makeFirstResponder(textView) }
    }

    // MARK: - Keys (contracts/panels-ui.md)

    private func handleKey(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control])
        guard modifiers.isEmpty else { return false }
        switch event.keyCode {
        case 48: // Tab, ⇧Tab
            onLeave?()
            return true
        case 53: // Esc
            onEscape?()
            return true
        default:
            break
        }
        let scalar = event.charactersIgnoringModifiers?.unicodeScalars.first.map { Int($0.value) } ?? 0
        guard kind == .info, !event.modifierFlags.contains(.shift) else { return false }
        switch scalar {
        case NSF3FunctionKey:
            if let onViewDescription { onViewDescription() } else { NSSound.beep() }
            return true
        case NSF4FunctionKey:
            if let onEditDescription { onEditDescription() } else { NSSound.beep() }
            return true
        default:
            return false
        }
    }
}
