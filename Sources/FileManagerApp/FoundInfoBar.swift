import AppKit
import BrowserCore

/// 029 FR-023: the line above a Found tab's list: "2 folders, 5 files in ~/dev/wheel/school" (plus
/// "stopped" / "first 10,000 shown") and a Search again button. Shown only on a Found tab.
@MainActor
final class FoundInfoBar: NSView {
    static let height: CGFloat = 24

    var onSearchAgain: (() -> Void)?

    private let label = NSTextField(labelWithString: "")
    private let button = NSButton(title: FindText.searchAgain, target: nil, action: nil)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        label.textColor = .secondaryLabelColor
        label.lineBreakMode = .byTruncatingMiddle
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.translatesAutoresizingMaskIntoConstraints = false
        button.bezelStyle = .accessoryBarAction
        button.controlSize = .small
        button.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        button.target = self
        button.action = #selector(searchAgain(_:))
        button.toolTip = L10n.tr("tip.found.searchAgain")
        button.translatesAutoresizingMaskIntoConstraints = false
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        addSubview(label)
        addSubview(button)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            button.leadingAnchor.constraint(greaterThanOrEqualTo: label.trailingAnchor, constant: 8),
            button.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            button.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    func show(_ list: FoundList) {
        let line = list.infoLine()
        label.stringValue = line
        label.toolTip = FindText.tabTooltip(list)
        setAccessibilityLabel(line)
    }

    /// Search again waits while another search or sheet is up.
    func setSearchEnabled(_ enabled: Bool) {
        button.isEnabled = enabled
    }

    @objc private func searchAgain(_ sender: Any?) {
        onSearchAgain?()
    }
}
