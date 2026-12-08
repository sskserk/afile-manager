import AppKit
import BrowserCore

/// FileManager's "Select files…" / "Deselect files…" sheet (006 FR-007, contracts/selection-ui.md):
/// a `*` / `?` pattern, the number of matches as the user types, applied on Return. Nothing changes
/// until then; nothing is stored beyond this session's last pattern (in memory).
@MainActor
final class SelectPatternDialog: NSObject, NSTextFieldDelegate {
    /// The last pattern typed this session (FileManager keeps it across opens; never written).
    private static var lastPattern = "*"

    let panel: NSPanel
    private let adding: Bool
    private let countMatches: (String) -> Int
    private let completion: (String?) -> Void
    private let field = NSTextField()
    private let countLabel = NSTextField(labelWithString: "")
    private let applyButton: NSButton
    private let cancelButton = NSButton(title: L10n.tr("common.cancel"), target: nil, action: nil)
    private var finished = false

    init(adding: Bool, countMatches: @escaping (String) -> Int, completion: @escaping (String?) -> Void) {
        self.adding = adding
        self.countMatches = countMatches
        self.completion = completion
        applyButton = NSButton(title: SelectionText.patternAction(adding: adding), target: nil, action: nil)
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 420, height: 160),
                        styleMask: [.titled], backing: .buffered, defer: true)
        super.init()
        build()
    }

    private func build() {
        let titleText = SelectionText.patternTitle(adding: adding)
        panel.title = titleText
        let title = NSTextField(labelWithString: titleText)
        title.font = .boldSystemFont(ofSize: NSFont.systemFontSize + 2)

        field.stringValue = Self.lastPattern
        field.placeholderString = "*.jpg"
        field.delegate = self
        field.target = self
        field.action = #selector(apply(_:))
        field.setAccessibilityLabel(L10n.tr("sel.patternLabel"))
        field.toolTip = L10n.tr("tip.sel.field")
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        countLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        countLabel.textColor = .secondaryLabelColor

        cancelButton.target = self
        cancelButton.action = #selector(cancel(_:))
        cancelButton.keyEquivalent = "\u{1b}"
        applyButton.target = self
        applyButton.action = #selector(apply(_:))
        applyButton.keyEquivalent = "\r"
        cancelButton.setStandardTip()
        applyButton.setTip(adding ? L10n.tr("tip.sel.select") : L10n.tr("tip.sel.deselect"))
        let buttons = NSStackView(views: [NSView(), cancelButton, applyButton])
        buttons.spacing = 8

        let stack = NSStackView(views: [title, field, countLabel, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.setCustomSpacing(12, after: title)
        stack.setCustomSpacing(16, after: countLabel)
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false
        for view in [field, buttons] {
            view.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40).isActive = true
        }
        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            content.widthAnchor.constraint(equalToConstant: 420),
        ])
        panel.contentView = content
        panel.initialFirstResponder = field
        panel.autorecalculatesKeyViewLoop = true
        recount()
    }

    func present(on window: NSWindow) {
        panel.fitToContent()
        window.beginSheet(panel, keeping: self)
        panel.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)
    }

    func controlTextDidChange(_ obj: Notification) {
        recount()
    }

    private func recount() {
        let count = countMatches(field.stringValue)
        countLabel.stringValue = SelectionText.matchCount(count)
        field.setAccessibilityHelp(countLabel.stringValue)
        applyButton.isEnabled = count > 0
    }

    @objc private func apply(_ sender: Any?) {
        // Return in the box sends the field's action; only a Return counts, not focus loss.
        if sender as AnyObject? === field, NSApp.currentEvent?.type != .keyDown { return }
        guard applyButton.isEnabled else { return }
        Self.lastPattern = field.stringValue
        close(with: field.stringValue)
    }

    @objc private func cancel(_ sender: Any?) {
        close(with: nil)
    }

    private func close(with pattern: String?) {
        guard !finished else { return }
        finished = true
        panel.sheetParent?.endSheet(panel)
        completion(pattern)
    }
}
