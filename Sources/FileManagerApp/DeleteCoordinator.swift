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
    /// 049: the window's activity line, the pane the delete shows on and its item there.
    var activities: ActivityCenter?
    private var side: Side?
    private var activity: ActivityID?
    /// 049 FR-021: the progress sheet was put away with In Background.
    private(set) var inBackground = false
    /// Tests: the progress sheet.
    var shownProgressSheet: DeleteProgressSheet? { progressSheet }

    /// How long an operation runs before its progress sheet appears (research R6).
    private static let progressDelay: DispatchTimeInterval = .milliseconds(300)

    /// Opens the sheet for `items` (all in `folder`). `finished` is called with the summary once the
    /// operation ends (not when the sheet is cancelled).
    func start(items: [DeleteItem], mode: DeleteMode, folder: URL, relativeFolder: ((URL) -> String?)? = nil,
               window: NSWindow, side: Side? = nil, refocus: @escaping () -> Void,
               finished: @escaping @MainActor (DeleteSummary) -> Void) {
        guard !isBusy, !items.isEmpty else { return }
        isBusy = true
        self.refocus = refocus
        self.side = side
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
        sheet.onBackground = { [weak self, weak window] in
            guard let self, let window else { return }
            self.goToBackground(window: window)
        }
        self.operation = operation
        progressSheet = sheet
        inBackground = false
        // One one-shot dispatch (no timer): a quick delete never flashes a sheet, nor a line (049 FR-021).
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.progressDelay) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.operation === operation, !self.quitting else { return }
                sheet.isShown = true
                window.beginSheet(sheet.panel, keeping: sheet)
                if let side = self.side {
                    self.activity = self.activities?.start(mode == .trash ? .trash : .delete, text: sheet.lineText,
                                                           sides: [side], fraction: sheet.lineFraction,
                                                           stop: { [weak self] in self?.cancel() })
                }
            }
        }
        let latest = LatestProgress()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let summary = operation.run { progress in
                // Coalesced: at most one update waits on the main queue.
                guard latest.set(progress) else { return }
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let value = latest.take() else { return }
                        sheet.update(value)
                        if let self, let id = self.activity {
                            self.activities?.update(id, text: sheet.lineText, fraction: .some(sheet.lineFraction))
                        }
                    }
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
        if let activity { activities?.setStoppable(activity, false) }
    }

    /// 049 FR-021: the sheet goes; a click on the line brings it back.
    private func goToBackground(window: NSWindow) {
        guard let sheet = progressSheet, sheet.isShown, !inBackground else { return }
        inBackground = true
        window.endSheet(sheet.panel)
        if let activity {
            activities?.setOpen(activity) { [weak self, weak window] in
                guard let self, let window, self.inBackground, let sheet = self.progressSheet,
                      window.attachedSheet == nil else { return }
                self.inBackground = false
                if let activity = self.activity { self.activities?.setOpen(activity, nil) }
                window.beginSheet(sheet.panel, keeping: sheet)
            }
        }
        refocus?()
        onBusyChange?()
    }

    private func finish(_ summary: DeleteSummary, window: NSWindow) {
        if let sheet = progressSheet, sheet.isShown, sheet.panel.sheetParent != nil { window.endSheet(sheet.panel) }
        progressSheet = nil
        operation = nil
        if inBackground { refocus = nil }
        inBackground = false
        // 049 FR-005: the delete's own notice and report alert are its result.
        if let activity { activities?.finish(activity, .done(nil)) }
        activity = nil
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
    /// 049 FR-021: In Background.
    var onBackground: (() -> Void)?
    /// Whether the sheet was put on the window (after the 0.3 s delay).
    var isShown = false
    /// 049: what the activity line says.
    private(set) var lineText = ""
    private(set) var lineFraction: Double?

    private let mode: DeleteMode
    private let titleLabel = NSTextField(labelWithString: "")
    private let current = NSTextField(labelWithString: "")
    private let bar = NSProgressIndicator()
    private let countLabel = NSTextField(labelWithString: "")
    private let cancelButton = NSButton(title: L10n.tr("common.cancel"), target: nil, action: nil)
    private let backgroundButton = NSButton(title: ActivityText.inBackground, target: nil, action: nil)
    private var cancelling = false

    init(mode: DeleteMode) {
        self.mode = mode
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 460, height: 150), styleMask: [.titled],
                        backing: .buffered, defer: true)
        super.init()
        titleLabel.stringValue = DeleteText.progressTitle(mode)
        titleLabel.font = .boldSystemFont(ofSize: NSFont.systemFontSize + 2)
        panel.title = titleLabel.stringValue
        lineText = titleLabel.stringValue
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
        backgroundButton.target = self
        backgroundButton.action = #selector(goBackground(_:))
        backgroundButton.toolTip = L10n.tr("tip.transfer.background")
        let buttons = NSStackView(views: [NSView(), backgroundButton, cancelButton])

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
        if !cancelling { lineText = "\(titleLabel.stringValue) · \(countLabel.stringValue)" }
        lineFraction = progress.total > 0 ? bar.doubleValue : nil
    }

    func setCancelling() {
        guard !cancelling else { return }
        cancelling = true
        cancelButton.isEnabled = false
        backgroundButton.isEnabled = false
        titleLabel.stringValue = DeleteText.progressTitle(mode, cancelling: true)
        panel.title = titleLabel.stringValue
        lineText = titleLabel.stringValue
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [
            .announcement: titleLabel.stringValue, .priority: NSAccessibilityPriorityLevel.medium.rawValue,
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
