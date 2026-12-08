import AppKit
import BrowserCore

/// 030 FR-080: the upload / download / move dialog of the approved board 4.1: From, To, If exists, Keep
/// modification dates, Keep permissions; Cancel and Upload / Download / Move. Nothing is remembered.
@MainActor
final class TransferDialog {
    private let alert = NSAlert()
    private let exists = NSPopUpButton(frame: .zero, pullsDown: false)
    private let keepDates = NSButton(checkboxWithTitle: RemoteText.keepDates, target: nil, action: nil)
    private let keepPermissions = NSButton(checkboxWithTitle: RemoteText.keepPermissions, target: nil, action: nil)

    init(title: String, from: String, fromIsRemote: Bool, to: String, toIsRemote: Bool, button: String) {
        alert.messageText = title
        for policy in ExistsPolicy.allCases { exists.addItem(withTitle: RemoteText.existsLabel(policy)) }
        exists.selectItem(at: 0)
        exists.setAccessibilityLabel(RemoteText.ifExists)
        exists.toolTip = L10n.tr("tip.transfer.exists")
        keepDates.toolTip = L10n.tr("tip.transfer.keepDates")
        keepPermissions.toolTip = L10n.tr("tip.transfer.keepPermissions")
        keepDates.state = .on
        keepPermissions.state = .on
        let grid = NSGridView(views: [
            [label(RemoteText.fromLabel), place(from, remote: fromIsRemote)],
            [label(RemoteText.toLabel), place(to, remote: toIsRemote)],
            [label(RemoteText.ifExists), exists],
            [NSGridCell.emptyContentView, keepDates],
            [NSGridCell.emptyContentView, keepPermissions],
        ])
        grid.rowSpacing = 8
        grid.columnSpacing = 8
        grid.column(at: 0).xPlacement = .trailing
        grid.frame = NSRect(x: 0, y: 0, width: 420, height: grid.fittingSize.height)
        alert.accessoryView = grid
        alert.addButton(withTitle: button)
        let cancel = alert.addButton(withTitle: L10n.tr("common.cancel"))
        cancel.keyEquivalent = "\u{1b}"
        alert.setTips(L10n.tr("tip.transfer.start"))
    }

    private func label(_ text: String) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.textColor = .secondaryLabelColor
        return field
    }

    /// A local path, or the SFTP badge and `user@host:/path`.
    private func place(_ text: String, remote: Bool) -> NSView {
        let field = NSTextField(labelWithString: text)
        field.lineBreakMode = .byTruncatingMiddle
        field.toolTip = text
        field.widthAnchor.constraint(lessThanOrEqualToConstant: 340).isActive = true
        guard remote else { return field }
        let badge = NSTextField(labelWithString: RemoteText.badge)
        badge.font = .systemFont(ofSize: NSFont.smallSystemFontSize - 1, weight: .semibold)
        badge.textColor = .controlAccentColor
        badge.setAccessibilityLabel(RemoteText.badgeLabel)
        let row = NSStackView(views: [badge, field])
        row.spacing = 6
        return row
    }

    /// `done` gets the options, or nil for Cancel.
    func present(on window: NSWindow, done: @escaping (TransferOptions?) -> Void) {
        alert.beginSheetModal(for: window) { [self] response in
            guard response == .alertFirstButtonReturn else { return done(nil) }
            let policy = ExistsPolicy.allCases[max(0, exists.indexOfSelectedItem)]
            done(TransferOptions(exists: policy, keepDates: keepDates.state == .on,
                                 keepPermissions: keepPermissions.state == .on))
        }
    }
}

/// 030 FR-081: the progress sheet of board 4.1: "2 of 3 files · 14.1 of 24.6 MB", the current name, a bar,
/// "3.2 MB/s · about 4 s left", In background and Stop. Updated from transfer events only.
@MainActor
final class TransferProgressSheet: NSObject {
    let panel: NSPanel
    var onStop: (() -> Void)?
    var onBackground: (() -> Void)?
    private let counts = NSTextField(labelWithString: RemoteText.preparing)
    private let name = NSTextField(labelWithString: "")
    private let bar = NSProgressIndicator()
    private let rate = NSTextField(labelWithString: "")
    private let stopButton: NSButton
    private let backgroundButton: NSButton

    init(title: String) {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 440, height: 170), styleMask: [.titled],
                        backing: .buffered, defer: true)
        stopButton = NSButton(title: L10n.tr("common.stop"), target: nil, action: nil)
        backgroundButton = NSButton(title: RemoteText.inBackground, target: nil, action: nil)
        super.init()
        panel.title = title
        let heading = NSTextField(labelWithString: title)
        heading.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        counts.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        name.lineBreakMode = .byTruncatingMiddle
        rate.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        rate.textColor = .secondaryLabelColor
        bar.style = .bar
        bar.isIndeterminate = true
        bar.minValue = 0
        bar.maxValue = 1
        bar.setAccessibilityLabel(title)
        bar.startAnimation(nil)
        stopButton.target = self
        stopButton.action = #selector(stop(_:))
        stopButton.keyEquivalent = "\u{1b}"
        backgroundButton.target = self
        backgroundButton.action = #selector(goBackground(_:))
        stopButton.setTip(L10n.tr("tip.stop"))
        backgroundButton.toolTip = L10n.tr("tip.transfer.background")
        let buttons = NSStackView(views: [NSView(), backgroundButton, stopButton])
        let stack = NSStackView(views: [heading, counts, name, bar, rate, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false
        for view in [heading, counts, name, bar, rate, buttons] {
            view.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40).isActive = true
        }
        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            content.widthAnchor.constraint(equalToConstant: 440),
        ])
        panel.contentView = content
        panel.initialFirstResponder = stopButton
    }

    func present(on window: NSWindow) {
        window.beginSheet(panel, keeping: self)
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [
            .announcement: panel.title, .priority: NSAccessibilityPriorityLevel.medium.rawValue,
        ])
    }

    func update(_ progress: TransferProgress, rate text: String?) {
        guard progress.phase != .preparing else { return }
        if bar.isIndeterminate, progress.bytesTotal > 0 || progress.filesTotal > 0 {
            bar.stopAnimation(nil)
            bar.isIndeterminate = false
        }
        counts.stringValue = RemoteText.progressCounts(progress)
        name.stringValue = progress.currentName
        if progress.bytesTotal > 0 {
            bar.doubleValue = min(1, Double(progress.bytesDone) / Double(progress.bytesTotal))
        } else if progress.filesTotal > 0 {
            bar.doubleValue = Double(progress.filesDone) / Double(progress.filesTotal)
        }
        bar.setAccessibilityValueDescription(counts.stringValue)
        rate.stringValue = text ?? ""
    }

    func setStopping() {
        stopButton.isEnabled = false
        backgroundButton.isEnabled = false
    }

    func close() {
        panel.sheetParent?.endSheet(panel)
    }

    @objc private func stop(_ sender: Any?) { onStop?() }
    @objc private func goBackground(_ sender: Any?) { onBackground?() }
}

/// 030 FR-083: "“config.yaml” already exists on Build server", the two items side by side, "Do this for the
/// other N conflicts", and Replace (default) · Keep both · Skip · Stop (Esc), with where Keep both puts it.
@MainActor
final class TransferClashPrompt {
    private let alert = NSAlert()
    private let clash: TransferClash
    private var forOthers: NSButton?
    private var choices: [ClashChoice] = []

    init(_ clash: TransferClash, direction: TransferDirection, connection: String, localFolder: String, others: Int) {
        self.clash = clash
        alert.messageText = RemoteText.clashTitle(clash.name, direction: direction, connection: connection,
                                                  localFolder: TransferPath.parent(clash.target).isEmpty ? localFolder
                                                      : TransferPath.parent(clash.target))
        let labels = RemoteText.clashLabels(direction)
        let incoming = clash.incoming
        let existing = clash.existing
        let incomingNewer = TransferPlanner.isNewer((incoming.modified, incoming.precision),
                                                    than: (existing.modified, existing.precision))
        let existingNewer = TransferPlanner.isNewer((existing.modified, existing.precision),
                                                    than: (incoming.modified, incoming.precision))
        var views: [NSView] = [
            column(labels.existing, RemoteText.clashFacts(isFolder: existing.isFolder, size: existing.size,
                                                          modified: existing.modified, precision: existing.precision,
                                                          newer: existingNewer)),
            column(labels.incoming, RemoteText.clashFacts(isFolder: incoming.isFolder, size: incoming.size,
                                                          modified: incoming.modified, precision: incoming.precision,
                                                          newer: incomingNewer)),
        ]
        let columns = NSStackView(views: views)
        columns.orientation = .horizontal
        columns.distribution = .fillEqually
        columns.spacing = 16
        views = [columns]
        if others > 0 {
            let box = NSButton(checkboxWithTitle: RemoteText.forOthers(others), target: nil, action: nil)
            box.state = .off
            box.toolTip = L10n.tr("tip.clash.forOthers")
            forOthers = box
            views.append(box)
        }
        let note = NSTextField(wrappingLabelWithString: RemoteText.keepBothNote(clash.keepBothName))
        note.textColor = .secondaryLabelColor
        note.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        views.append(note)
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        for view in views { view.widthAnchor.constraint(equalToConstant: 380).isActive = true }
        stack.frame = NSRect(x: 0, y: 0, width: 380, height: stack.fittingSize.height)
        alert.accessoryView = stack
        if clash.canReplace {
            alert.addButton(withTitle: L10n.tr("sftp.transfer.replace"))
            choices.append(.replace)
        }
        alert.addButton(withTitle: RemoteText.keepBoth)
        choices.append(.keepBoth)
        alert.addButton(withTitle: L10n.tr("sftp.transfer.skip"))
        choices.append(.skip)
        let stop = alert.addButton(withTitle: L10n.tr("common.stop"))
        stop.keyEquivalent = "\u{1b}"
        let tips = (clash.canReplace ? [L10n.tr("tip.conflict.overwrite")] : [])
            + [L10n.tr("tip.conflict.rename"), L10n.tr("tip.conflict.skip"), L10n.tr("tip.stop")]
        for (button, tip) in zip(alert.buttons, tips) { button.setTip(tip) }
    }

    private func column(_ title: String, _ facts: String) -> NSView {
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
        label.textColor = .secondaryLabelColor
        let text = NSTextField(wrappingLabelWithString: facts)
        text.setAccessibilityLabel(title + ", " + facts)
        let column = NSStackView(views: [label, text])
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 2
        return column
    }

    /// `done` gets the choice (nil: Stop) and whether it applies to the other conflicts too.
    func present(on window: NSWindow, done: @escaping (ClashChoice?, Bool) -> Void) {
        alert.beginSheetModal(for: window) { [self] response in
            let index = response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
            let choice = index >= 0 && index < choices.count ? choices[index] : nil
            done(choice, choice != nil && forOthers?.state == .on)
        }
    }
}
