import AppKit
import BrowserCore

/// 047 FR-053: the small properties popover of a Network list row (design canvas SGXEhuKaoQEcKUsW6rUxGp): header,
/// label / value rows, the row's one or two actions. Transient: Esc or a click outside closes it. It draws a
/// `NetworkProperties` and sends its buttons' actions back; it keeps nothing once closed.
@MainActor
final class NetworkPropertiesPopover: NSObject, NSPopoverDelegate {
    let popover = NSPopover()
    private let controller = NSViewController()
    private(set) var properties: NetworkProperties
    /// A button (or the address's copy button) was pressed.
    var onAction: ((NetworkProperties.Action) -> Void)?
    /// 048 FR-030: the pencil (Edit…) and the ⋯ button (the row's right-click menu, shown under it).
    var onEdit: (() -> Void)?
    var onMore: ((NSView) -> Void)?
    /// It closed (Esc, a click outside, or `close()`).
    var onClose: (() -> Void)?

    static let width: CGFloat = 320

    init(_ properties: NetworkProperties) {
        self.properties = properties
        super.init()
        popover.behavior = .transient
        popover.animates = false
        popover.delegate = self
        controller.view = NSView(frame: NSRect(x: 0, y: 0, width: Self.width, height: 100))
        popover.contentViewController = controller
        render()
    }

    var isShown: Bool { popover.isShown }

    /// New facts (a lookup answered, the space was read): redrawn in place.
    func update(_ properties: NetworkProperties) {
        guard properties != self.properties else { return }
        self.properties = properties
        render()
    }

    func close() { popover.performClose(nil) }

    func popoverDidClose(_ notification: Notification) { onClose?() }

    // MARK: Drawing

    private func render() {
        let root = controller.view
        root.subviews.forEach { $0.removeFromSuperview() }
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 14, left: 16, bottom: 12, right: 16)
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: root.topAnchor),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            root.widthAnchor.constraint(equalToConstant: Self.width),
        ])
        let inner = Self.width - 32
        stack.addArrangedSubview(header())
        stack.addArrangedSubview(separator(inner))
        stack.addArrangedSubview(rows(inner))
        if let note = properties.note {
            let label = NSTextField(wrappingLabelWithString: note)
            label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            label.textColor = .secondaryLabelColor
            label.preferredMaxLayoutWidth = inner
            stack.addArrangedSubview(label)
        }
        stack.addArrangedSubview(separator(inner))
        stack.addArrangedSubview(buttons(inner))
        root.setAccessibilityLabel(properties.accessibilityLabel)
        root.layoutSubtreeIfNeeded()
        popover.contentSize = NSSize(width: Self.width, height: stack.fittingSize.height)
    }

    private func header() -> NSView {
        let (symbol, tint): (String, NSColor) = switch properties.icon {
        case .computer: ("desktopcomputer", .controlAccentColor)
        case .computerNotFound: ("desktopcomputer.trianglebadge.exclamationmark", .systemOrange)
        case .share: ("folder", .secondaryLabelColor)
        case .mountedShare: ("externaldrive.connected.to.line.below", .systemGreen)
        }
        let box = NSView()
        box.wantsLayer = true
        box.layer?.cornerRadius = 8
        box.layer?.backgroundColor = tint.withAlphaComponent(0.14).cgColor
        let image = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? NSImage())
        image.symbolConfiguration = .init(pointSize: 18, weight: .regular)
        image.contentTintColor = tint
        image.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(image)
        box.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            box.widthAnchor.constraint(equalToConstant: 36), box.heightAnchor.constraint(equalToConstant: 36),
            image.centerXAnchor.constraint(equalTo: box.centerXAnchor),
            image.centerYAnchor.constraint(equalTo: box.centerYAnchor),
        ])
        let title = NSTextField(labelWithString: properties.title)
        title.font = .boldSystemFont(ofSize: 14)
        title.lineBreakMode = .byTruncatingMiddle
        let subtitle = NSTextField(labelWithString: properties.subtitle)
        subtitle.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        subtitle.textColor = .secondaryLabelColor
        subtitle.lineBreakMode = .byTruncatingTail
        let texts = NSStackView(views: [title, subtitle])
        texts.orientation = .vertical
        texts.alignment = .leading
        texts.spacing = 1
        texts.setContentHuggingPriority(.defaultLow, for: .horizontal)
        texts.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for text in [title, subtitle] { text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal) }
        let row = NSStackView(views: [box, texts, NSView(),
                                      headerButton("pencil", NetworkText.editMenu, #selector(editPressed(_:))),
                                      headerButton("ellipsis.circle", NetworkText.moreActions, #selector(morePressed(_:)))])
        row.spacing = 10
        row.alignment = .centerY
        row.widthAnchor.constraint(equalToConstant: Self.width - 32).isActive = true
        return row
    }

    private func headerButton(_ symbol: String, _ label: String, _ action: Selector) -> NSButton {
        let button = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? NSImage(),
                              target: self, action: action)
        button.isBordered = false
        button.contentTintColor = .secondaryLabelColor
        button.toolTip = label
        button.setAccessibilityLabel(label)
        return button
    }

    private func rows(_ width: CGFloat) -> NSView {
        let grid = NSGridView(numberOfColumns: 2, rows: 0)
        grid.rowSpacing = 6
        grid.columnSpacing = 10
        grid.column(at: 0).xPlacement = .trailing
        grid.column(at: 0).width = 84
        for (index, row) in properties.rows.enumerated() {
            let label = NSTextField(labelWithString: row.label)
            label.font = .systemFont(ofSize: 12)
            label.textColor = .secondaryLabelColor
            let value = NSTextField(labelWithString: row.value)
            value.font = .systemFont(ofSize: 12)
            value.lineBreakMode = .byTruncatingMiddle
            value.isSelectable = true
            value.toolTip = row.value
            value.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            var cell: NSView = value
            if index == 0, properties.notFound { value.textColor = .systemOrange }
            if index == 0, let address = properties.address {
                // The address: monospaced, with its copy button.
                value.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
                let copy = NSButton(image: NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: nil) ?? NSImage(),
                                    target: self, action: #selector(copyPressed(_:)))
                copy.isBordered = false
                copy.contentTintColor = .secondaryLabelColor
                copy.toolTip = NetworkText.copyAddress
                copy.setAccessibilityLabel(NetworkText.copyAddress)
                copy.identifier = NSUserInterfaceItemIdentifier(address)
                let line = NSStackView(views: [value, copy])
                line.spacing = 6
                cell = line
            }
            grid.addRow(with: [label, cell])
        }
        grid.translatesAutoresizingMaskIntoConstraints = false
        grid.widthAnchor.constraint(equalToConstant: width).isActive = true
        return grid
    }

    private func buttons(_ width: CGFloat) -> NSView {
        var views: [NSView] = [NSView()]
        for (index, spec) in properties.buttons.enumerated() {
            let button = NSButton(title: spec.title, target: self, action: #selector(buttonPressed(_:)))
            button.bezelStyle = .push
            button.controlSize = .regular
            button.tag = index
            button.isEnabled = spec.enabled
            if spec.isDefault { button.keyEquivalent = "\r" }
            views.append(button)
        }
        let row = NSStackView(views: views)
        row.spacing = 8
        row.translatesAutoresizingMaskIntoConstraints = false
        row.widthAnchor.constraint(equalToConstant: width).isActive = true
        return row
    }

    private func separator(_ width: CGFloat) -> NSView {
        let line = NSBox()
        line.boxType = .separator
        line.translatesAutoresizingMaskIntoConstraints = false
        line.widthAnchor.constraint(equalToConstant: width).isActive = true
        return line
    }

    // MARK: Actions

    /// The buttons now (title, enabled), read by tests.
    var buttonTitles: [String] { properties.buttons.map(\.title) }

    /// Presses button `index` (tests, and the buttons themselves).
    func press(_ index: Int) {
        guard properties.buttons.indices.contains(index), properties.buttons[index].enabled else { return }
        onAction?(properties.buttons[index].action)
    }

    @objc private func buttonPressed(_ sender: NSButton) { press(sender.tag) }

    @objc func editPressed(_ sender: Any?) { onEdit?() }

    @objc private func morePressed(_ sender: NSButton) { onMore?(sender) }

    @objc private func copyPressed(_ sender: NSButton) {
        guard let address = properties.address else { return }
        onAction?(.copyAddress(address))
    }
}
