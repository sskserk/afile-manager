import AppKit
import BrowserCore

/// Find File for one window (029, data-model.md "State transitions"): the sheet, the one search that may
/// run, the last query (in memory only, FR-003), Go to, View / Edit with the results put aside, and Panel.
@MainActor
final class FindCoordinator {
    enum Phase: Equatable {
        case closed
        case form
        case running
        case finished
        /// The sheet is put aside while the viewer or editor shows a found file (FR-021).
        case aside
        /// 049 FR-026: the search runs with its sheet put away; the activity line counts.
        case background
    }

    /// What the window offers the coordinator.
    struct Host {
        /// The active pane's places, read when the sheet opens or Find is pressed.
        var context: @MainActor () -> FindScopeContext
        /// Go to: show the item's folder in the active pane with the cursor on it (FR-020).
        var goTo: @MainActor (FoundItem) -> Void
        /// Panel: the results as a Found tab in the active pane (FR-022).
        var panel: @MainActor (FoundList) -> Void
        var view: @MainActor (URL) -> Void
        var edit: @MainActor (URL) -> Void
        /// The keyboard back to the active pane.
        var refocus: @MainActor () -> Void
    }

    private(set) var phase = Phase.closed
    /// The last query of this run of the app (never written, FR-003).
    private(set) var lastQuery = FindQuery.default
    private let host: Host
    private weak var window: NSWindow?
    private var sheet: FindFileSheet?
    private var cancel: FindCancel?
    /// Drops batches of a search that was replaced.
    private var token = 0
    private var query = FindQuery.default
    private var roots: FindRoots?
    private var items: [FoundItem] = []
    private var summary = FindSummary()
    /// The state the results were in when put aside (running or finished).
    private var asideFrom = Phase.finished
    /// 049 FR-026: the window's activity line, the pane the search reports on and its item there.
    var activities: ActivityCenter?
    var side: () -> Side = { .left }
    private var activity: ActivityID?

    init(window: NSWindow, host: Host) {
        self.window = window
        self.host = host
    }

    /// Whether the sheet is on the window (form or results).
    var isShowing: Bool { phase == .form || phase == .running || phase == .finished }
    /// 049: a search runs with its sheet put away.
    var inBackground: Bool { phase == .background }
    var isActive: Bool { phase != .closed }
    var panelSheet: NSWindow? { sheet?.panel }

    // MARK: - Opening

    /// ⌥F7: the form with the last query; with the results open, they come to the front (FR-001).
    func open() {
        guard let window else { return }
        if isShowing {
            sheet?.panel.makeKeyAndOrderFront(nil)
            return
        }
        // 049: ⌥F7 brings a background search back.
        if phase == .background { return bringBack() }
        guard phase == .closed, window.attachedSheet == nil else { return }
        let sheet = makeSheet()
        phase = .form
        sheet.showForm(query: lastQuery, context: host.context())
        window.beginSheet(sheet.panel, keeping: sheet)
        sheet.announce(FindText.title)
    }

    /// Search again from a Found tab (FR-023): the same query and roots, straight into the results view.
    func searchAgain(_ list: FoundList) {
        guard let window, phase == .closed, window.attachedSheet == nil else { return }
        let sheet = makeSheet()
        lastQuery = list.query
        window.beginSheet(sheet.panel, keeping: sheet)
        start(list.query, roots: list.roots)
    }

    private func makeSheet() -> FindFileSheet {
        if let sheet { return sheet }
        let sheet = FindFileSheet()
        sheet.items = { [weak self] in self?.items ?? [] }
        sheet.onFind = { [weak self] query in self?.find(query) }
        sheet.onCancelForm = { [weak self] in self?.close() }
        sheet.onStopOrClose = { [weak self] in self?.stopOrClose() }
        sheet.onGoTo = { [weak self] row in self?.goTo(row) }
        sheet.onView = { [weak self] row in self?.viewOrEdit(row, edit: false) }
        sheet.onEdit = { [weak self] row in self?.viewOrEdit(row, edit: true) }
        sheet.onPanel = { [weak self] in self?.panel() }
        sheet.onNewSearch = { [weak self] in self?.newSearch() }
        sheet.onBackground = { [weak self] in self?.goToBackground() }
        self.sheet = sheet
        return sheet
    }

    // MARK: - Searching

    private func find(_ query: FindQuery) {
        lastQuery = query
        let context = host.context()
        let fitted = query.fitting(context)
        let volumes = fitted.scope == .allLocalDisks ? Self.mountedVolumes() : []
        guard let roots = FindRoots.make(scope: fitted.scope, context: context, volumes: volumes,
                                         startupDevice: Self.device(of: "/")) else { return }
        start(fitted, roots: roots)
    }

    /// Runs the walk on one background work item; batches come back to the main thread (research R6).
    private func start(_ query: FindQuery, roots: FindRoots) {
        guard let sheet else { return }
        cancel?.cancel()
        token += 1
        let token = token
        let cancel = FindCancel()
        self.cancel = cancel
        self.query = query
        self.roots = roots
        items = []
        summary = FindSummary()
        phase = .running
        sheet.showResults(header: FindText.header(query, roots: roots))
        sheet.announce(FindText.started)
        let home = FileManager.default.homeDirectoryForCurrentUser
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let final = FindEngine.run(query: query, roots: roots, home: home, cancel: cancel) { progress in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.receive(progress, token: token) } }
            }
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.ended(final, token: token) } }
        }
    }

    private func receive(_ progress: FindProgress, token: Int) {
        guard token == self.token else { return }
        let old = items.count
        items.append(contentsOf: progress.newItems)
        summary.checked = progress.checked
        summary.foldersFound = progress.foldersFound
        summary.filesFound = progress.filesFound
        if phase == .background, let activity {
            activities?.update(activity, text: lineText)
        }
        guard phase == .running, let sheet else { return }
        sheet.appendRows(from: old, to: items.count)
        sheet.setProgress(reading: progress.currentFolder,
                          counts: FindText.counts(checked: progress.checked, folders: progress.foldersFound,
                                                  files: progress.filesFound))
    }

    private func ended(_ final: FindSummary, token: Int) {
        guard token == self.token else { return }
        summary = final
        cancel = nil
        switch phase {
        case .running:
            phase = .finished
            sheet?.setEnded(line: FindText.endLine(final))
            sheet?.announce(FindText.endLine(final))
        case .aside:
            asideFrom = .finished
        case .background:
            // 049 FR-026: the results become a Found tab in the pane the search reports on; the end line is the
            // result.
            if let activity { activities?.finish(activity, .done(FindText.endLine(final))) }
            activity = nil
            let found = items
            phase = .closed
            items = []
            if let roots, !found.isEmpty {
                host.panel(FoundList(query: query, roots: roots, items: found, summary: final))
            }
        default:
            break
        }
    }

    private var lineText: String {
        "\(FindText.title) · \(FindText.counts(checked: summary.checked, folders: summary.foldersFound, files: summary.filesFound))"
    }

    /// 049 FR-026: the sheet goes; the search goes on; a click on the line brings the results back.
    private func goToBackground() {
        guard phase == .running, let window, let sheet else { return }
        phase = .background
        window.endSheet(sheet.panel)
        activity = activities?.start(.find, text: lineText, sides: [side()],
                                     stop: { [weak self] in self?.cancel?.cancel() },
                                     open: { [weak self] in self?.bringBack() })
        host.refocus()
    }

    private func bringBack() {
        guard phase == .background, let window, let sheet, window.attachedSheet == nil else { return }
        if let activity { activities?.finish(activity, .done(nil)) }
        activity = nil
        phase = .running
        window.beginSheet(sheet.panel, keeping: sheet)
        sheet.setProgress(reading: nil, counts: FindText.counts(checked: summary.checked, folders: summary.foldersFound,
                                                                files: summary.filesFound))
        sheet.reshowResults()
    }

    /// Esc / Stop while running; Esc / Close when finished (FR-019).
    private func stopOrClose() {
        if phase == .running {
            cancel?.cancel()
            return
        }
        close()
    }

    /// Stops a running search (Go to, Panel, New search, window closing; FR-010).
    private func stopSearch() {
        cancel?.cancel()
        cancel = nil
        token += 1
        if case .running = summary.state { summary.state = .stopped }
    }

    /// Ends the sheet and gives the keyboard back.
    private func close(refocus: Bool = true) {
        stopSearch()
        if let sheet, sheet.panel.sheetParent != nil { sheet.panel.sheetParent?.endSheet(sheet.panel) }
        phase = .closed
        items = []
        if refocus { host.refocus() }
    }

    private func newSearch() {
        stopSearch()
        phase = .form
        sheet?.showForm(query: lastQuery, context: host.context())
    }

    // MARK: - Acting on results

    private func goTo(_ row: Int) {
        guard items.indices.contains(row) else { return }
        let item = items[row]
        close(refocus: false)
        host.goTo(item)
    }

    private func panel() {
        guard let roots, !items.isEmpty else { return }
        var final = summary
        if case .running = final.state { final.state = .stopped }
        if phase == .running { stopSearch() }
        let list = FoundList(query: query, roots: roots, items: items, summary: final)
        close(refocus: false)
        host.panel(list)
    }

    private func viewOrEdit(_ row: Int, edit: Bool) {
        guard items.indices.contains(row), let window, let sheet else { return }
        let entry = items[row].entry
        guard entry.kind == .file || entry.kind == .linkToFile else { return }
        asideFrom = phase
        phase = .aside
        window.endSheet(sheet.panel)
        if edit { host.edit(entry.url) } else { host.view(entry.url) }
    }

    /// The viewer or editor closed: the results come back, with what was found meanwhile (FR-021).
    func fileViewClosed() {
        guard phase == .aside, let window, let sheet else { return }
        phase = asideFrom
        window.beginSheet(sheet.panel, keeping: sheet)
        if phase == .finished {
            sheet.setEnded(line: FindText.endLine(summary))
        } else {
            sheet.setProgress(reading: nil, counts: FindText.counts(checked: summary.checked,
                                                                    folders: summary.foldersFound,
                                                                    files: summary.filesFound))
        }
        sheet.reshowResults()
    }

    /// The window closes or the app quits: the search is cancelled, without asking.
    func cancelAll() {
        if let activity { activities?.finish(activity, .done(nil)) }
        activity = nil
        stopSearch()
        if let sheet, sheet.panel.sheetParent != nil { sheet.panel.sheetParent?.endSheet(sheet.panel) }
        phase = .closed
        items = []
    }

    // MARK: - Volumes (FR-013), read when Find is pressed

    private static func mountedVolumes() -> [FindVolume] {
        let keys: [URLResourceKey] = [.volumeIsLocalKey, .volumeIsBrowsableKey]
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: []) ?? []
        return urls.compactMap { url in
            guard url.path.hasPrefix("/Volumes/"), let values = try? url.resourceValues(forKeys: Set(keys)),
                  let device = device(of: url.path) else { return nil }
            return FindVolume(url: url, isLocal: values.volumeIsLocal ?? false,
                              isBrowsable: values.volumeIsBrowsable ?? false, device: device)
        }
    }

    private static func device(of path: String) -> UInt64? {
        var info = stat()
        guard stat(path, &info) == 0 else { return nil }
        return UInt64(UInt32(bitPattern: info.st_dev))
    }
}
