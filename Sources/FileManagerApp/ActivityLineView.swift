import AppKit
import BrowserCore

/// 049 FR-001–FR-011: a pane's top line while work runs: icon, text, a thin bar, "+N more" and Stop. It sits in the
/// notice's place and height and never takes the keyboard. Drawn from `ActivityCenter` events only.
@MainActor
final class ActivityLineView: NSView {
    var onStop: ((ActivityID) -> Void)?
    var onOpen: ((ActivityID) -> Void)?
    var onMore: ((NSView) -> Void)?

    private let icon = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private let bar = NSProgressIndicator()
    private let moreButton = NSButton(title: "", target: nil, action: nil)
    private let stopButton = NSButton(title: "", target: nil, action: nil)
    private(set) var shown: ActivityLine?

    /// What the line says (tests read it).
    var text: String { label.stringValue }
    var moreText: String? { moreButton.isHidden ? nil : moreButton.title }
    var stopEnabled: Bool { !stopButton.isHidden && stopButton.isEnabled }
    var barFraction: Double? { bar.isIndeterminate ? nil : bar.doubleValue }

    override init(frame: NSRect) {
        super.init(frame: frame)
        icon.imageScaling = .scaleProportionallyDown
        icon.contentTintColor = Theme.listSecondary
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.setContentHuggingPriority(.defaultLow, for: .horizontal)
        bar.style = .bar
        bar.controlSize = .mini
        bar.minValue = 0
        bar.maxValue = 1
        bar.isDisplayedWhenStopped = true
        moreButton.isBordered = false
        moreButton.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        moreButton.contentTintColor = Theme.accent
        moreButton.target = self
        moreButton.action = #selector(more(_:))
        moreButton.refusesFirstResponder = true
        moreButton.toolTip = ActivityText.listTitle
        stopButton.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: L10n.tr("common.stop"))?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .regular))
        stopButton.imagePosition = .imageOnly
        stopButton.isBordered = false
        stopButton.contentTintColor = Theme.listSecondary
        stopButton.target = self
        stopButton.action = #selector(stop(_:))
        stopButton.refusesFirstResponder = true
        stopButton.toolTip = ActivityText.stopTip
        stopButton.setAccessibilityLabel(L10n.tr("common.stop"))
        stopButton.setAccessibilityIdentifier("activity.stop")
        moreButton.setAccessibilityIdentifier("activity.more")
        for view in [icon, label, bar, moreButton, stopButton] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 13),
            icon.heightAnchor.constraint(equalToConstant: 13),
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 4),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            bar.leadingAnchor.constraint(equalTo: label.trailingAnchor, constant: 8),
            bar.centerYAnchor.constraint(equalTo: centerYAnchor),
            bar.widthAnchor.constraint(equalToConstant: 80),
            moreButton.leadingAnchor.constraint(equalTo: bar.trailingAnchor, constant: 6),
            moreButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            stopButton.leadingAnchor.constraint(equalTo: moreButton.trailingAnchor, constant: 4),
            stopButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            stopButton.trailingAnchor.constraint(equalTo: trailingAnchor),
            stopButton.widthAnchor.constraint(equalToConstant: 14),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(ActivityText.label)
        setAccessibilityIdentifier("activity.line")
        isHidden = true
        NotificationCenter.default.addObserver(self, selector: #selector(themeChanged), name: Theme.didChange, object: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Draws `line`; nil hides the view.
    func show(_ line: ActivityLine?) {
        shown = line
        guard let line else {
            isHidden = true
            bar.stopAnimation(nil)
            return
        }
        isHidden = false
        let activity = line.activity
        icon.image = NSImage(systemSymbolName: activity.kind.symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .regular))
        label.stringValue = ActivityText.line(activity)
        label.textColor = activity.waiting ? Theme.accent : Theme.listSecondary
        label.toolTip = activity.canOpen ? ActivityText.openTip : label.stringValue
        if let fraction = activity.fraction {
            if bar.isIndeterminate {
                bar.stopAnimation(nil)
                bar.isIndeterminate = false
            }
            bar.doubleValue = fraction
        } else if !bar.isIndeterminate {
            bar.isIndeterminate = true
            bar.startAnimation(nil)
        } else {
            bar.startAnimation(nil)
        }
        bar.setAccessibilityValueDescription(label.stringValue)
        moreButton.isHidden = line.others == 0
        moreButton.title = ActivityText.more(line.others)
        stopButton.isHidden = !activity.canStop && !activity.stopping
        stopButton.isEnabled = activity.canStop
        setAccessibilityValue(label.stringValue)
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let id = shown?.activity.id, shown?.activity.canOpen == true,
              label.frame.union(icon.frame).insetBy(dx: -2, dy: -2).contains(point) else { return super.mouseDown(with: event) }
        onOpen?(id)
    }

    override func resetCursorRects() {
        if shown?.activity.canOpen == true { addCursorRect(label.frame, cursor: .pointingHand) }
    }

    override func accessibilityPerformPress() -> Bool {
        guard let id = shown?.activity.id, shown?.activity.canOpen == true else { return false }
        onOpen?(id)
        return true
    }

    /// Tests: the clicks.
    func pressStop() { stop(nil) }
    func pressOpen() { if let id = shown?.activity.id, shown?.activity.canOpen == true { onOpen?(id) } }
    func pressMore() { more(nil) }

    @objc private func stop(_ sender: Any?) {
        guard let id = shown?.activity.id, stopButton.isEnabled else { return }
        stopButton.isEnabled = false
        onStop?(id)
    }

    @objc private func more(_ sender: Any?) { onMore?(moreButton) }

    @objc private func themeChanged() {
        icon.contentTintColor = Theme.listSecondary
        stopButton.contentTintColor = Theme.listSecondary
        moreButton.contentTintColor = Theme.accent
        show(shown)
    }
}

/// 049 FR-003: every running item of the window, each with its text, bar and Stop. Exists only while shown.
@MainActor
final class ActivityListPopover: NSObject, NSPopoverDelegate {
    private let popover = NSPopover()
    private let center: ActivityCenter
    private let stack = NSStackView()
    var onClose: (() -> Void)?

    init(center: ActivityCenter) {
        self.center = center
        super.init()
        popover.behavior = .transient
        popover.delegate = self
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        let controller = NSViewController()
        controller.view = stack
        popover.contentViewController = controller
    }

    var isShown: Bool { popover.isShown }
    /// Tests: the rows' texts.
    private(set) var rowTexts: [String] = []

    func show(relativeTo view: NSView) {
        refresh()
        popover.show(relativeTo: view.bounds, of: view, preferredEdge: .maxY)
    }

    /// Redraws from the center; closes when nothing runs any more.
    func refresh() {
        guard !center.isEmpty else { return close() }
        for view in stack.arrangedSubviews { view.removeFromSuperview() }
        let title = NSTextField(labelWithString: ActivityText.listTitle)
        title.font = .boldSystemFont(ofSize: NSFont.smallSystemFontSize)
        stack.addArrangedSubview(title)
        rowTexts = []
        for activity in center.items.reversed() {
            let row = ActivityLineView()
            row.isHidden = false
            row.show(ActivityLine(activity: activity, others: 0))
            row.onStop = { [weak self] in self?.center.stop($0) }
            row.onOpen = { [weak self] id in
                self?.close()
                self?.center.open(id)
            }
            row.translatesAutoresizingMaskIntoConstraints = false
            row.widthAnchor.constraint(equalToConstant: 380).isActive = true
            row.heightAnchor.constraint(equalToConstant: 18).isActive = true
            stack.addArrangedSubview(row)
            rowTexts.append(row.text)
        }
        stack.layoutSubtreeIfNeeded()
        popover.contentSize = stack.fittingSize
    }

    func close() {
        if popover.isShown { popover.performClose(nil) } else { onClose?() }
    }

    func popoverDidClose(_ notification: Notification) { onClose?() }
}
