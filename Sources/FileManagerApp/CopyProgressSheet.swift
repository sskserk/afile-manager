import AppKit
import BrowserCore

/// The progress sheet (spec FR-038–FR-040, contracts/copy-dialogs.md).
@MainActor
final class CopyProgressSheet: NSObject {
    let panel: NSPanel
    var onCancel: (() -> Void)?
    /// 049 FR-020: In Background hides the sheet; the copy goes on and reports on the activity line.
    var onBackground: (() -> Void)?

    private let titleLabel = NSTextField(labelWithString: "")
    /// Move wording (007).
    private let moving: Bool
    private let current = NSTextField(labelWithString: "")
    private let sizeBar = NSProgressIndicator()
    private let sizeLabel = NSTextField(labelWithString: "")
    private let filesBar = NSProgressIndicator()
    private let filesLabel = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")
    private let cancelButton = NSButton(title: L10n.tr("common.cancel"), target: nil, action: nil)
    private let backgroundButton = NSButton(title: ActivityText.inBackground, target: nil, action: nil)
    private var cancelling = false
    /// 049: what the activity line says (the title, the counts).
    private(set) var lineText = ""
    private(set) var lineFraction: Double?

    /// `route`: `‹source› → ‹target›` for one item, `‹source folder› → ‹destination folder›` for
    /// several (006).
    init(route: String, moving: Bool = false) {
        self.moving = moving
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 520, height: 220),
                        styleMask: [.titled], backing: .buffered, defer: true)
        super.init()
        titleLabel.stringValue = CopyText.progressTitle(.scanning, moving: moving)
        titleLabel.font = .boldSystemFont(ofSize: NSFont.systemFontSize + 2)
        panel.title = titleLabel.stringValue
        lineText = titleLabel.stringValue

        let route = NSTextField(labelWithString: route)
        route.lineBreakMode = .byTruncatingMiddle
        route.toolTip = route.stringValue
        route.textColor = .secondaryLabelColor
        route.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        current.lineBreakMode = .byTruncatingMiddle
        for (bar, name) in [(sizeBar, L10n.tr("progress.size")), (filesBar, L10n.tr("progress.files"))] {
            bar.style = .bar
            bar.isIndeterminate = false
            bar.minValue = 0
            bar.maxValue = 1
            bar.setAccessibilityLabel(name)
        }
        for label in [sizeLabel, filesLabel, detail] {
            label.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
            label.textColor = .secondaryLabelColor
        }
        cancelButton.target = self
        cancelButton.action = #selector(cancel(_:))
        cancelButton.keyEquivalent = "\u{1b}"
        cancelButton.setStandardTip()
        backgroundButton.target = self
        backgroundButton.action = #selector(goBackground(_:))
        backgroundButton.toolTip = L10n.tr("tip.transfer.background")
        backgroundButton.setAccessibilityIdentifier("copy.background")
        let buttons = NSStackView(views: [NSView(), backgroundButton, cancelButton])

        let stack = NSStackView(views: [titleLabel, route, current, sizeBar, sizeLabel, filesBar, filesLabel, detail, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.setCustomSpacing(12, after: titleLabel)
        stack.setCustomSpacing(12, after: sizeLabel)
        stack.setCustomSpacing(16, after: detail)
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false
        for view in [route, current, sizeBar, filesBar, buttons] {
            view.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40).isActive = true
        }
        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            content.widthAnchor.constraint(equalToConstant: 520),
        ])
        panel.contentView = content
        panel.initialFirstResponder = cancelButton
    }

    func update(_ progress: CopyProgress) {
        let phase = cancelling ? .cancelling : progress.phase
        setTitle(CopyText.progressTitle(phase, moving: moving))
        current.stringValue = progress.phase == .copying || progress.phase == .removingOriginals ? progress.currentName : ""
        let bytes = progress.bytesTotal > 0 ? Double(progress.bytesDone) / Double(progress.bytesTotal) : (progress.phase == .copying ? 1 : 0)
        let files = progress.filesTotal > 0 ? Double(progress.filesDone) / Double(progress.filesTotal) : (progress.phase == .copying ? 1 : 0)
        sizeBar.doubleValue = bytes
        filesBar.doubleValue = files
        sizeLabel.stringValue = CopyText.bytesOf(done: progress.bytesDone, total: progress.bytesTotal)
        filesLabel.stringValue = CopyText.filesOf(done: progress.filesDone, total: progress.filesTotal)
        sizeBar.setAccessibilityValueDescription(sizeLabel.stringValue)
        filesBar.setAccessibilityValueDescription(filesLabel.stringValue)
        detail.stringValue = CopyText.detailLine(progress)
        lineText = progress.filesTotal > 0 && (progress.phase == .copying || progress.phase == .removingOriginals)
            ? "\(titleLabel.stringValue) · \(filesLabel.stringValue) · \(sizeLabel.stringValue)" : titleLabel.stringValue
        lineFraction = progress.bytesTotal > 0 ? bytes : (progress.filesTotal > 0 ? files : nil)
    }

    func setCancelling() {
        cancelling = true
        cancelButton.isEnabled = false
        backgroundButton.isEnabled = false
        lineText = CopyText.progressTitle(.cancelling, moving: moving)
        setTitle(CopyText.progressTitle(.cancelling, moving: moving))
    }

    private func setTitle(_ text: String) {
        guard titleLabel.stringValue != text else { return }
        titleLabel.stringValue = text
        panel.title = text
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [
            .announcement: text, .priority: NSAccessibilityPriorityLevel.medium.rawValue,
        ])
    }

    /// Tests: the In Background button.
    func pressBackground() { goBackground(nil) }

    @objc private func goBackground(_ sender: Any?) {
        guard !cancelling else { return }
        onBackground?()
    }

    @objc private func cancel(_ sender: Any?) {
        guard !cancelling else { return }
        onCancel?()
    }
}

/// A sheet that ignores keys pressed in its first 0.4 s, so a keystroke meant for something else
/// can't answer it (spec FR-024, research R12). Compares event timestamps; no timer.
final class ArmedPanel: NSPanel {
    var armedAt: TimeInterval = 0

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, event.timestamp < armedAt { return }
        super.sendEvent(event)
    }
}

/// The clash prompt (spec FR-023–FR-026), shown as a sheet on the progress sheet.
@MainActor
final class ClashPrompt: NSObject {
    let panel: ArmedPanel
    private let answers: [ConflictAnswer]
    private var completion: ((ConflictAnswer) -> Void)?

    init(_ clash: Clash, completion: @escaping (ConflictAnswer) -> Void) {
        self.completion = completion
        answers = ConflictAnswer.offered(for: clash.shape)
        panel = ArmedPanel(contentRect: NSRect(x: 0, y: 0, width: 460, height: 260),
                           styleMask: [.titled], backing: .buffered, defer: true)
        super.init()
        panel.title = CopyText.promptTitle

        let title = NSTextField(labelWithString: CopyText.promptTitle)
        title.font = .boldSystemFont(ofSize: NSFont.systemFontSize + 2)
        let name = NSTextField(labelWithString: clash.name)
        name.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        name.lineBreakMode = .byTruncatingMiddle
        let facts = NSGridView(views: [
            [NSTextField(labelWithString: CopyText.existingLabel(clash.existing)),
             NSTextField(labelWithString: CopyText.factsLine(clash.existing, comparedWith: clash.incoming))],
            [NSTextField(labelWithString: CopyText.incomingLabel),
             NSTextField(labelWithString: CopyText.factsLine(clash.incoming, comparedWith: clash.existing))],
        ])
        facts.rowSpacing = 4
        facts.columnSpacing = 8

        var views: [NSView] = [title, name, facts]
        if clash.shape == .crossKind {
            let note = NSTextField(wrappingLabelWithString: CopyText.crossKindNote(existingIsFolder: clash.existing.kind == .folder))
            note.textColor = .systemOrange
            views.append(note)
        }

        var rows: [[NSView]] = []
        var row: [NSView] = []
        for answer in answers where answer != .cancel {
            row.append(button(for: answer))
            if row.count == 2 { rows.append(row); row = [] }
        }
        if !row.isEmpty { rows.append(row + [NSGridCell.emptyContentView]) }
        let grid = NSGridView(views: rows)
        grid.rowSpacing = 6
        grid.columnSpacing = 8
        views.append(grid)
        let cancel = button(for: .cancel)
        cancel.keyEquivalent = "\u{1b}"
        views.append(NSStackView(views: [NSView(), cancel]))

        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.setCustomSpacing(14, after: facts)
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false
        for view in views.dropFirst() where view !== grid && view !== facts {
            view.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40).isActive = true
        }
        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            content.widthAnchor.constraint(equalToConstant: 460),
        ])
        panel.contentView = content
        panel.autorecalculatesKeyViewLoop = true
    }

    private func button(for answer: ConflictAnswer) -> NSButton {
        let button = NSButton(title: CopyText.buttonTitle(answer), target: self, action: #selector(answered(_:)))
        button.tag = answers.firstIndex(of: answer) ?? 0
        if let letter = answer.letter {
            button.keyEquivalent = letter.lowercased()
            button.keyEquivalentModifierMask = []
            button.setAccessibilityHelp(L10n.tr("progress.key", letter))
        } else {
            button.setAccessibilityHelp(L10n.tr("progress.keyEscape"))
        }
        button.toolTip = TooltipText.conflict(answer)
        return button
    }

    func present(on window: NSWindow) {
        panel.armedAt = ProcessInfo.processInfo.systemUptime + 0.4
        window.beginSheet(panel, keeping: self)
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [
            .announcement: CopyText.promptTitle, .priority: NSAccessibilityPriorityLevel.high.rawValue,
        ])
    }

    /// Answers without a click (Cancel when the app quits).
    func answer(_ answer: ConflictAnswer) {
        guard let completion else { return }
        self.completion = nil
        panel.sheetParent?.endSheet(panel)
        completion(answer)
    }

    @objc private func answered(_ sender: NSButton) {
        guard answers.indices.contains(sender.tag) else { return }
        answer(answers[sender.tag])
    }
}
