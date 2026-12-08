import AppKit
import BrowserCore

/// 022: the delete confirmation sheet (contracts/delete-ui.md), in its trash form (F8) or its permanent
/// form (⇧F8, or F8 routed by the cloud rule). It reads the disk only for the cloud folder check; it
/// never writes. Keys are ignored for its first 0.4 s (and again after the cloud check changes its
/// meaning), so a repeated key can't confirm it.
@MainActor
final class DeleteDialog: NSObject {
    let panel: ArmedPanel
    private let items: [DeleteItem]
    private var routing: DeleteRouting
    private let folder: URL
    private let completion: (DeleteRoute?) -> Void
    private let checkCancel = CancelFlag()
    private var finished = false

    private let titleLabel = NSTextField(labelWithString: "")
    private let warning = NSTextField(wrappingLabelWithString: "")
    private let cloudNote = NSTextField(wrappingLabelWithString: "")
    private let checkingLabel = NSTextField(labelWithString: DeleteText.checkingCloud)
    private let spinner = NSProgressIndicator()
    private let checkingRow = NSStackView()
    private let confirmButton = NSButton(title: "", target: nil, action: nil)
    private let cancelButton = NSButton(title: L10n.tr("common.cancel"), target: nil, action: nil)
    private let content = NSView()
    private static let width: CGFloat = 500

    /// 029: each item's folder relative to a Found tab's search root (nil: the items share `folder`).
    private let relativeFolder: ((URL) -> String?)?

    /// `folder`: the folder the items are in (the From line); a Found tab's search root for found items.
    init(items: [DeleteItem], routing: DeleteRouting, folder: URL, relativeFolder: ((URL) -> String?)? = nil,
         completion: @escaping (DeleteRoute?) -> Void) {
        precondition(!items.isEmpty)
        self.relativeFolder = relativeFolder
        self.items = items
        self.routing = routing
        self.folder = folder
        self.completion = completion
        panel = ArmedPanel(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 240),
                           styleMask: [.titled], backing: .buffered, defer: true)
        super.init()
        build()
    }

    // MARK: - Layout

    private func build() {
        titleLabel.font = .boldSystemFont(ofSize: NSFont.systemFontSize + 2)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let paths = DisplayPaths.current(including: [folder])
        let fromText = paths.display(folder.standardizedFileURL.path(percentEncoded: false))
        let fromPath = NSTextField(labelWithString: fromText)
        fromPath.lineBreakMode = .byTruncatingMiddle
        fromPath.isSelectable = true
        fromPath.toolTip = fromText
        fromPath.setAccessibilityLabel(L10n.tr("dialog.from"))
        fromPath.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let list = NSStackView()
        list.orientation = .vertical
        list.alignment = .leading
        list.spacing = 2
        list.edgeInsets = NSEdgeInsets(top: 0, left: 12, bottom: 0, right: 0)
        for line in DeleteText.listLines(items, relativeFolder: relativeFolder) {
            let label = NSTextField(labelWithString: line)
            label.lineBreakMode = .byTruncatingMiddle
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            list.addArrangedSubview(label)
            label.widthAnchor.constraint(lessThanOrEqualTo: list.widthAnchor, constant: -12).isActive = true
        }
        list.setAccessibilityElement(true)
        list.setAccessibilityRole(.list)
        list.setAccessibilityLabel(L10n.tr("delete.itemsLabel", DeleteText.listLines(items, relativeFolder: relativeFolder)
            .joined(separator: L10n.tr("list.separator"))))

        for label in [warning, cloudNote] {
            label.preferredMaxLayoutWidth = Self.width - 40
        }
        cloudNote.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        cloudNote.textColor = .systemOrange

        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        checkingLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        checkingLabel.textColor = .secondaryLabelColor
        checkingRow.setViews([spinner, checkingLabel], in: .leading)
        checkingRow.spacing = 6

        cancelButton.target = self
        cancelButton.action = #selector(cancel(_:))
        cancelButton.keyEquivalent = "\u{1b}"
        cancelButton.setStandardTip()
        confirmButton.target = self
        confirmButton.action = #selector(confirm(_:))
        confirmButton.keyEquivalent = "\r"
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let buttons = NSStackView(views: [spacer, cancelButton, confirmButton])
        buttons.spacing = 8

        let stack = NSStackView(views: [titleLabel, sectionLabel(L10n.tr("dialog.from")), fromPath, list, warning, cloudNote,
                                        checkingRow, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.setCustomSpacing(12, after: titleLabel)
        stack.setCustomSpacing(10, after: fromPath)
        stack.setCustomSpacing(12, after: list)
        stack.setCustomSpacing(16, after: checkingRow)
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.setHuggingPriority(.defaultHigh, for: .vertical)
        for view in [titleLabel, fromPath, list, warning, cloudNote, buttons] {
            view.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40).isActive = true
        }
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            content.widthAnchor.constraint(equalToConstant: Self.width),
        ])
        panel.contentView = content
        panel.initialFirstResponder = confirmButton
        panel.autorecalculatesKeyViewLoop = true
        render()
    }

    private func sectionLabel(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
        label.textColor = .secondaryLabelColor
        return label
    }

    /// Title, warning, cloud note, button and the checking row, for the current routing.
    private func render() {
        let route = routing.route
        titleLabel.stringValue = DeleteText.title(items, route: route)
        panel.title = titleLabel.stringValue
        warning.stringValue = route == .trash ? "" : DeleteText.permanentWarning(items)
        warning.isHidden = route == .trash
        if case .deleteInDrive(let provider, let everything) = route {
            cloudNote.stringValue = DeleteText.cloudNote(provider: provider, everything: everything)
            cloudNote.isHidden = false
        } else {
            cloudNote.isHidden = true
        }
        checkingRow.isHidden = !routing.isChecking
        if routing.isChecking { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
        confirmButton.title = DeleteText.confirmButton(route)
        // HIG: a destructive action is drawn as one (red in macOS 26); it stays the ↩ default, see spec.
        confirmButton.hasDestructiveAction = route != .trash
        confirmButton.isEnabled = !routing.isChecking
        confirmButton.setAccessibilityHelp(route == .trash ? nil : DeleteText.permanentWarning(items))
        confirmButton.toolTip = TooltipText.delete(route)
        fitToContent()
    }

    private func fitToContent() {
        content.layoutSubtreeIfNeeded()
        let wanted = panel.frameRect(forContentRect: NSRect(origin: .zero, size: content.fittingSize)).size
        var frame = panel.frame
        guard abs(frame.height - wanted.height) > 0.5 || abs(frame.width - wanted.width) > 0.5 else { return }
        frame.origin.y += frame.height - wanted.height
        frame.size = wanted
        panel.setFrame(frame, display: true, animate: false)
    }

    // MARK: - Showing

    func present(on window: NSWindow) {
        arm()
        window.beginSheet(panel, keeping: self)
        panel.makeFirstResponder(confirmButton)
        announce(titleLabel.stringValue + (warning.isHidden ? "" : ". " + warning.stringValue))
        startFolderCheck()
    }

    private func arm() {
        panel.armedAt = ProcessInfo.processInfo.systemUptime + 0.4
    }

    private func announce(_ text: String) {
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [
            .announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue,
        ])
    }

    /// Closes without a choice (the app is quitting).
    func dismiss() {
        close(with: nil)
    }

    private func close(with route: DeleteRoute?) {
        guard !finished else { return }
        finished = true
        checkCancel.set()
        panel.sheetParent?.endSheet(panel)
        completion(route)
    }

    @objc private func cancel(_ sender: Any?) {
        close(with: nil)
    }

    @objc private func confirm(_ sender: Any?) {
        guard !finished, !routing.isChecking else { return }
        close(with: routing.route)
    }

    // MARK: - Cloud folder check (FR-007)

    /// Walks the selected folders inside a recoverable provider's drive for online-only files; Move to
    /// Trash waits for the answer. Stops at the first hit, or when the sheet closes.
    private func startFolderCheck() {
        guard routing.isChecking else { return }
        let folders = routing.foldersToCheck
        let flag = checkCancel
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var found = false
            for folder in folders where !flag.isSet {
                if OnlineOnlyScan.contains(in: folder, isCancelled: { flag.isSet }) {
                    found = true
                    break
                }
            }
            let answer = found
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.folderCheckEnded(found: answer) }
            }
        }
    }

    private func folderCheckEnded(found: Bool) {
        guard !finished else { return }
        let before = routing.route
        routing = routing.afterFolderCheck(found: found)
        render()
        if routing.route != before {
            // The button's meaning changed under the user's finger: re-arm and say so (cmdr hands it back).
            arm()
            panel.makeFirstResponder(confirmButton)
            announce(titleLabel.stringValue + ". " + cloudNote.stringValue)
        }
    }
}
