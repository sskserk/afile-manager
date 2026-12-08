import AppKit
import BrowserCore
import Synchronization

/// Runs one delete (022) from the confirmation sheet to the result: the refusal check, the sheet, the
/// operation on a background queue, a progress sheet once it has run for 0.3 s, and the report.
@MainActor
final class DeleteCoordinator {
    /// True from the sheet until the result is shown (one file operation at a time, with 003's copier).
    private(set) var isBusy = false {
        didSet { if isBusy != oldValue { onBusyChange?() } }
    }
    /// Told when `isBusy` changes, so the function key bar can follow.
    var onBusyChange: (() -> Void)?

    private var dialog: DeleteDialog?
    private var operation: DeleteOperation?
    private var progressSheet: DeleteProgressSheet?
    private var quitting = false
    private var whenStopped: [() -> Void] = []
    private var refocus: (() -> Void)?

    /// How long an operation runs before its progress sheet appears (research R6).
    private static let progressDelay: DispatchTimeInterval = .milliseconds(300)

    /// Opens the sheet for `items` (all in `folder`). `finished` is called with the summary once the
    /// operation ends (not when the sheet is cancelled).
    func start(items: [DeleteItem], mode: DeleteMode, folder: URL, relativeFolder: ((URL) -> String?)? = nil,
               window: NSWindow, refocus: @escaping () -> Void,
               finished: @escaping @MainActor (DeleteSummary) -> Void) {
        guard !isBusy, !items.isEmpty else { return }
        isBusy = true
        self.refocus = refocus
        if case .homeFolder(let url) = DeleteRules.refusal(for: items.map(\.url)) {
            return showAlert(title: DeleteText.homeFolderTitle, text: DeleteText.homeFolderMessage(url), on: window)
        }
        let routing = mode == .trash ? DeleteRouting.forTrash(items) : .permanent
        let dialog = DeleteDialog(items: items, routing: routing, folder: folder,
                                  relativeFolder: relativeFolder) { [weak self] route in
            guard let self else { return }
            self.dialog = nil
            guard let route else { return self.stopped() }
            self.run(items.map(\.url), mode: route.mode, window: window, finished: finished)
        }
        self.dialog = dialog
        dialog.present(on: window)
    }

    // MARK: - Running

    private func run(_ urls: [URL], mode: DeleteMode, window: NSWindow, finished: @escaping @MainActor (DeleteSummary) -> Void) {
        let operation = DeleteOperation(items: urls, mode: mode)
        let sheet = DeleteProgressSheet(mode: mode)
        sheet.onCancel = { [weak self] in self?.cancel() }
        self.operation = operation
        progressSheet = sheet
        // One one-shot dispatch (no timer): a quick delete never flashes a sheet.
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.progressDelay) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.operation === operation, !self.quitting else { return }
                sheet.isShown = true
                window.beginSheet(sheet.panel, keeping: sheet)
            }
        }
        let latest = LatestProgress()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let summary = operation.run { progress in
                // Coalesced: at most one update waits on the main queue.
                guard latest.set(progress) else { return }
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { if let value = latest.take() { sheet.update(value) } }
                }
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.finish(summary, window: window)
                    finished(summary)
                }
            }
        }
    }

    private func cancel() {
        operation?.cancel()
        progressSheet?.setCancelling()
    }

    private func finish(_ summary: DeleteSummary, window: NSWindow) {
        if let sheet = progressSheet, sheet.isShown { window.endSheet(sheet.panel) }
        progressSheet = nil
        operation = nil
        if quitting || summary.isCleanSuccess { return stopped() }
        showAlert(title: DeleteText.reportTitle(summary), text: DeleteText.report(summary), on: window)
    }

    private func showAlert(title: String, text: String, on window: NSWindow) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.addButton(withTitle: L10n.tr("common.ok"))
        alert.setTips()
        alert.beginSheetModal(for: window) { [weak self] _ in
            MainActor.assumeIsolated { self?.stopped() }
        }
    }

    private func stopped() {
        isBusy = false
        if !quitting { refocus?() }
        refocus = nil
        let waiting = whenStopped
        whenStopped = []
        for action in waiting { action() }
    }

    // MARK: - Quitting

    /// Closes the sheet, or cancels a running delete. Returns true when nothing is left running;
    /// otherwise `done` is called once the operation has stopped (between two entries).
    func stopForQuit(_ done: @escaping () -> Void) -> Bool {
        guard isBusy else { return true }
        quitting = true
        if let dialog {
            dialog.dismiss()
            return true
        }
        guard let operation else { return true } // only a result alert is up
        whenStopped.append(done)
        operation.cancel()
        return false
    }
}

/// The newest progress, handed from the delete thread to the main thread without queueing every step.
private final class LatestProgress: Sendable {
    private let state = Mutex<(value: DeleteProgress?, scheduled: Bool)>((nil, false))

    /// Stores `value`; true when the caller must schedule a delivery.
    func set(_ value: DeleteProgress) -> Bool {
        state.withLock { state in
            state.value = value
            if state.scheduled { return false }
            state.scheduled = true
            return true
        }
    }

    func take() -> DeleteProgress? {
        state.withLock { state in
            state.scheduled = false
            defer { state.value = nil }
            return state.value
        }
    }
}

/// The delete's progress sheet (contracts/delete-ui.md "Progress").
@MainActor
final class DeleteProgressSheet: NSObject {
    let panel: NSPanel
    var onCancel: (() -> Void)?
    /// Whether the sheet was put on the window (after the 0.3 s delay).
    var isShown = false

    private let mode: DeleteMode
    private let titleLabel = NSTextField(labelWithString: "")
    private let current = NSTextField(labelWithString: "")
    private let bar = NSProgressIndicator()
    private let countLabel = NSTextField(labelWithString: "")
    private let cancelButton = NSButton(title: L10n.tr("common.cancel"), target: nil, action: nil)
    private var cancelling = false

    init(mode: DeleteMode) {
        self.mode = mode
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 460, height: 150), styleMask: [.titled],
                        backing: .buffered, defer: true)
        super.init()
        titleLabel.stringValue = DeleteText.progressTitle(mode)
        titleLabel.font = .boldSystemFont(ofSize: NSFont.systemFontSize + 2)
        panel.title = titleLabel.stringValue
        current.lineBreakMode = .byTruncatingMiddle
        current.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        bar.style = .bar
        bar.isIndeterminate = false
        bar.minValue = 0
        bar.maxValue = 1
        bar.setAccessibilityLabel(L10n.tr("progress.label"))
        countLabel.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        countLabel.textColor = .secondaryLabelColor
        cancelButton.target = self
        cancelButton.action = #selector(cancel(_:))
        cancelButton.keyEquivalent = "\u{1b}"
        cancelButton.setStandardTip()
        let buttons = NSStackView(views: [NSView(), cancelButton])

        let stack = NSStackView(views: [titleLabel, current, bar, countLabel, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.setCustomSpacing(12, after: titleLabel)
        stack.setCustomSpacing(16, after: countLabel)
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false
        for view in [current, bar, buttons] {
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
        panel.initialFirstResponder = cancelButton
    }

    func update(_ progress: DeleteProgress) {
        current.stringValue = progress.currentName
        bar.doubleValue = progress.total > 0 ? Double(progress.done) / Double(progress.total) : 0
        countLabel.stringValue = DeleteText.progressCount(done: progress.done, total: progress.total)
        bar.setAccessibilityValueDescription(countLabel.stringValue)
    }

    func setCancelling() {
        guard !cancelling else { return }
        cancelling = true
        cancelButton.isEnabled = false
        titleLabel.stringValue = DeleteText.progressTitle(mode, cancelling: true)
        panel.title = titleLabel.stringValue
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [
            .announcement: titleLabel.stringValue, .priority: NSAccessibilityPriorityLevel.medium.rawValue,
        ])
    }

    @objc private func cancel(_ sender: Any?) {
        guard !cancelling else { return }
        onCancel?()
    }
}
