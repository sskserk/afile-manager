import AppKit
import BrowserCore
import Synchronization

/// A value handed from the main thread to a waiting copy thread.
final class Handoff<Value: Sendable>: Sendable {
    private let value: Mutex<Value>
    private let ready = DispatchSemaphore(value: 0)

    init(_ initial: Value) {
        value = Mutex(initial)
    }

    func give(_ newValue: Value) {
        value.withLock { $0 = newValue }
        ready.signal()
    }

    /// Blocks the calling (copy) thread until `give` is called. Uses no CPU while waiting.
    func take() -> Value {
        ready.wait()
        return value.withLock { $0 }
    }
}

/// Runs one F5 copy from the confirmation sheet to the result (spec FR-001–FR-047): the copy runs
/// on a background queue; its questions are shown as sheets on the main thread while the copy
/// thread waits (research R6).
@MainActor
final class CopyCoordinator {
    /// True from the dialog until the result is shown (FR-046).
    private(set) var isBusy = false {
        didSet { if isBusy != oldValue { onBusyChange?() } }
    }
    /// Told when `isBusy` changes, so the function key bar can follow (008 FR-012).
    var onBusyChange: (() -> Void)?

    /// The open confirmation sheet (tests read it).
    private(set) var dialog: CopyDialog?
    private var operation: CopyOperation?
    private var progressSheet: CopyProgressSheet?
    private var prompt: ClashPrompt?
    private var lowSpaceAnswer: Handoff<Bool>?
    private var lowSpaceAlert: NSAlert?
    private var quitting = false
    private var whenStopped: [() -> Void] = []
    /// 049: the window's activity line; the running copy's item there.
    var activities: ActivityCenter?
    private var activity: ActivityID?
    private var refocusAtEnd = true
    /// 049 FR-020: the progress sheet was put away with In Background.
    private(set) var inBackground = false
    /// Tests: the progress sheet.
    var shownProgressSheet: CopyProgressSheet? { progressSheet }

    struct Panes: Sendable {
        let source: PaneModel
        let destination: PaneModel
        /// Gives the keyboard back to the source pane.
        let refocus: @MainActor @Sendable () -> Void
    }

    /// Told how a confirmed copy ended (006 FR-014: the source pane deselects what finished).
    typealias Finished = @MainActor (CopyOutcome) -> Void

    /// Opens the confirmation sheet for `sources` with To prefilled as `folder` (plus the name for
    /// one item). F5, with the selection or the cursor item, and drops (005 FR-014, FR-015, 006)
    /// all come here: one dialog, one copy engine. `panes.source` is the pane that is not the
    /// destination (refreshed when it shows the target folder). Items no longer on disk are left
    /// out; 003's dialog and copy report anything that vanishes later.
    /// `kind` (007): `.move` runs the same dialog, engine and sheets in their Move form.
    /// `renaming` (008): one item moved inside its own folder, with the dialog worded Rename.
    /// `offersCopy` (021): F6's "Move or copy" form; the user may pick Copy instead, which runs 003's copy.
    /// `found` (029): sources from a Found tab, from many folders (From line, notes, numbered same names).
    func start(sources: [URL], into folder: URL, kind: TransferKind = .copy, renaming: Bool = false,
               offersCopy: Bool = false, found: FoundTransferContext? = nil, tree: TreeTransferContext? = nil,
               panes: Panes, window: NSWindow, finished: Finished? = nil) {
        let present = sources.compactMap { url in CopyTarget.kind(of: url).map { (url: url, kind: $0) } }
        guard !isBusy, let first = present.first else { return }
        isBusy = true
        let dialog = CopyDialog(sources: present, sourceFolder: first.url.deletingLastPathComponent(),
                                destinationFolder: folder, kind: kind, renaming: renaming,
                                offersCopy: offersCopy, found: found, tree: tree) { [weak self] choice in
            guard let self else { return }
            self.dialog = nil
            guard let choice else { return self.stopped(panes) }
            self.run(CopyRequest(items: choice.items, policy: choice.policy, kind: choice.kind), panes: panes, window: window,
                     finished: finished)
        }
        self.dialog = dialog
        dialog.present(on: window)
    }

    // MARK: - Running

    private func run(_ request: CopyRequest, panes: Panes, window: NSWindow, finished: Finished?) {
        let operation = CopyOperation(request)
        let route = request.items.count == 1
            ? "\(request.source.path) → \(request.target.path)"
            : "\(request.source.deletingLastPathComponent().path) → \(request.target.deletingLastPathComponent().path)"
        let sheet = CopyProgressSheet(route: route, moving: request.kind == .move)
        sheet.onCancel = { [weak self] in self?.cancel() }
        self.operation = operation
        progressSheet = sheet
        inBackground = false
        window.beginSheet(sheet.panel, keeping: sheet)
        // 049 FR-020, FR-007: the copy's line in both panes; In Background puts the sheet away.
        activity = activities?.start(request.kind == .move ? .move : .copy, text: sheet.lineText,
                                     sides: [panes.source.side, panes.destination.side],
                                     stop: { [weak self] in self?.cancel() })
        sheet.onBackground = { [weak self, weak window] in
            guard let self, let window else { return }
            self.goToBackground(window: window, panes: panes)
        }

        let callbacks = CopyCallbacks(
            progress: { [weak self] progress in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        sheet.update(progress)
                        guard let self, let id = self.activity else { return }
                        self.activities?.update(id, text: sheet.lineText, fraction: .some(sheet.lineFraction))
                    }
                }
            },
            resolve: { [weak self] clash in
                let handoff = Handoff(ConflictAnswer.cancel)
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self, !self.quitting else { return handoff.give(.cancel) }
                        self.ask(clash, on: self.questionWindow(sheet, window)) { handoff.give($0) }
                    }
                }
                return handoff.take()
            },
            confirmLowSpace: { [weak self] needed, available in
                let handoff = Handoff(false)
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self, !self.quitting else { return handoff.give(false) }
                        self.askLowSpace(needed: needed, available: available, on: self.questionWindow(sheet, window),
                                         handoff: handoff)
                    }
                }
                return handoff.take()
            })

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let outcome = operation.run(callbacks)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.finish(outcome, request: request, panes: panes, window: window)
                    finished?(outcome)
                }
            }
        }
    }

    /// 049 FR-004: a question goes on the progress sheet, or on the window while the copy runs in the background,
    /// and the line says it waits.
    private func questionWindow(_ sheet: CopyProgressSheet, _ window: NSWindow) -> NSWindow {
        if let activity { activities?.setWaiting(activity, true) }
        return inBackground ? window : sheet.panel
    }

    private func answered() {
        if let activity { activities?.setWaiting(activity, false) }
    }

    /// 049 FR-020: the sheet goes; the window is free; a click on the line brings the sheet back.
    private func goToBackground(window: NSWindow, panes: Panes) {
        guard let sheet = progressSheet, !inBackground, prompt == nil, lowSpaceAlert == nil else { return }
        inBackground = true
        window.endSheet(sheet.panel)
        if let activity {
            activities?.setOpen(activity) { [weak self, weak window] in
                guard let self, let window else { return }
                self.bringBack(window: window)
            }
        }
        panes.refocus()
        onBusyChange?()
    }

    private func bringBack(window: NSWindow) {
        guard inBackground, let sheet = progressSheet, window.attachedSheet == nil else { return }
        inBackground = false
        if let activity { activities?.setOpen(activity, nil) }
        window.beginSheet(sheet.panel, keeping: sheet)
    }

    private func ask(_ clash: Clash, on window: NSWindow, answer: @escaping (ConflictAnswer) -> Void) {
        let prompt = ClashPrompt(clash) { [weak self] choice in
            self?.prompt = nil
            self?.answered()
            if choice == .cancel { self?.progressSheet?.setCancelling() }
            answer(choice)
        }
        self.prompt = prompt
        prompt.present(on: window)
    }

    private func askLowSpace(needed: Int64, available: Int64, on window: NSWindow, handoff: Handoff<Bool>) {
        let alert = NSAlert()
        alert.messageText = CopyText.lowSpaceTitle
        alert.informativeText = CopyText.lowSpaceMessage(needed: needed, available: available) + "\n\n" + CopyText.lowSpaceSuggestion
        alert.addButton(withTitle: L10n.tr("copy.lowSpace.anyway"))
        alert.addButton(withTitle: L10n.tr("common.close"))
        alert.setTips(L10n.tr("tip.lowSpace.anyway"))
        lowSpaceAnswer = handoff
        lowSpaceAlert = alert
        alert.beginSheetModal(for: window) { [weak self] response in
            MainActor.assumeIsolated {
                self?.lowSpaceAnswer = nil
                self?.lowSpaceAlert = nil
                self?.answered()
            }
            handoff.give(response == .alertFirstButtonReturn)
        }
    }

    /// Cancel on the progress sheet (FR-040).
    private func cancel() {
        operation?.cancel()
        progressSheet?.setCancelling()
        if let activity { activities?.setStoppable(activity, false) }
    }

    // MARK: - Ending

    private func finish(_ outcome: CopyOutcome, request: CopyRequest, panes: Panes, window: NSWindow) {
        if let sheet = progressSheet?.panel, sheet.sheetParent != nil { window.endSheet(sheet) }
        progressSheet = nil
        operation = nil
        let wasInBackground = inBackground
        inBackground = false
        // 049 FR-005: the results below are the copy's own notice and alerts (an alert can't be missed).
        if let activity { activities?.finish(activity, .done(nil)) }
        activity = nil
        if wasInBackground { refocusAtEnd = false }

        // FR-042: the destination re-reads, with the cursor on the copy when it shows its folder.
        let targetFolder = request.target.deletingLastPathComponent().standardizedFileURL.path
        var landed: String?
        switch outcome {
        case .completed(let summary): landed = summary.landedName
        case .cancelled, .declined, .failed: landed = nil
        }
        if panes.destination.folder?.standardizedFileURL.path == targetFolder {
            panes.destination.refresh(placingCursorOn: landed)
        } else {
            panes.destination.refresh()
        }
        // A move also changed the source folder (007 FR-008).
        let moving = request.kind == .move
        if panes.source !== panes.destination,
           moving || panes.source.folder?.standardizedFileURL.path == targetFolder {
            panes.source.refresh()
        }

        if quitting { return stopped(panes) }
        // "What's left where" for a move (007 FR-007).
        let sourceFolder = request.source.deletingLastPathComponent()
        let destinationFolder = request.target.deletingLastPathComponent()
        switch outcome {
        case .completed(let summary):
            panes.destination.showNotice(CopyText.summary(summary, moving: moving))
            if moving, !summary.keptOriginals.isEmpty {
                showAlert(title: MoveText.keptTitle,
                          text: MoveText.report(summary, source: sourceFolder, destination: destinationFolder),
                          button: L10n.tr("common.ok"), on: window, panes: panes)
            } else {
                stopped(panes)
            }
        case .declined:
            stopped(panes)
        case .cancelled(let summary):
            if moving {
                showAlert(title: MoveText.cancelledTitle,
                          text: MoveText.report(summary, source: sourceFolder, destination: destinationFolder),
                          button: L10n.tr("common.ok"), on: window, panes: panes)
            } else {
                showAlert(title: CopyText.cancelledTitle, text: CopyText.cancelledMessage, button: L10n.tr("common.ok"), on: window,
                          panes: panes)
            }
        case .failed(let failure, let summary):
            var text = "\(failure.message(moving: moving))\n\n\(failure.suggestion(moving: moving))"
            if moving { text += "\n\n" + MoveText.report(summary, source: sourceFolder, destination: destinationFolder) }
            text += "\n\n" + L10n.tr("failure.details", failure.details)
            showAlert(title: failure.title(moving: moving), text: text, button: L10n.tr("common.close"), on: window, panes: panes)
        }
    }

    private func showAlert(title: String, text: String, button: String, on window: NSWindow, panes: Panes) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.addButton(withTitle: button)
        alert.setTips()
        alert.beginSheetModal(for: window) { [weak self] _ in
            MainActor.assumeIsolated { self?.stopped(panes) }
        }
    }

    private func stopped(_ panes: Panes) {
        isBusy = false
        // 049: after a background copy the keyboard stays where the user put it.
        if !quitting, refocusAtEnd { panes.refocus() }
        refocusAtEnd = true
        let waiting = whenStopped
        whenStopped = []
        for action in waiting { action() }
    }

    // MARK: - Quitting (FR-047)

    /// Cancels whatever is open or running. Returns true when nothing is left running; otherwise
    /// `done` is called once the copy has stopped (no half-written file is left behind).
    func stopForQuit(_ done: @escaping () -> Void) -> Bool {
        guard isBusy else { return true }
        quitting = true
        if let dialog {
            dialog.panel.sheetParent?.endSheet(dialog.panel)
            self.dialog = nil
            isBusy = false
            return true
        }
        guard operation != nil else { return !isBusy } // only a result alert is up
        whenStopped.append(done)
        operation?.cancel()
        prompt?.answer(.cancel)
        if let alert = lowSpaceAlert, let window = alert.window.sheetParent { window.endSheet(alert.window) }
        lowSpaceAnswer?.give(false)
        lowSpaceAnswer = nil
        return false
    }
}
