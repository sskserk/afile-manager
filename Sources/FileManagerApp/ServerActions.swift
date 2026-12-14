import AppKit
import BrowserCore

/// 031: the server commands behind the right-click menu and its keys (contracts/server-menu-ui.md). Each one is
/// reached from its key (menu bar selector) and from the menu (the same selector with the menu's targets); the
/// prompts and progress are here, the operations are `ServerOps` (BrowserCore), the same code the real-server
/// tests run.
@MainActor
final class ServerActions {
    private let connections: ConnectionManager
    var window: () -> NSWindow? = { nil }
    /// The pane on the other side.
    var otherPane: (PaneViewController) -> PaneViewController? = { _ in nil }
    var onBusyChange: (() -> Void)?
    /// F4 on the new file of ⇧F4.
    var edit: ((URL, PaneViewController) -> Void)?
    private(set) var isBusy = false {
        didSet { if isBusy != oldValue { onBusyChange?() } }
    }
    private var task: ServerTask?
    private var progress: OperationProgressSheet?
    /// ⌥F3 on a server (a notice, not a sheet: Esc or ⌥F3 stops it).
    private var sizeTask: ServerTask?
    /// 049 FR-022: the window's activity line, the running operation's item and the size's item.
    var activities: ActivityCenter?
    private var activity: ActivityID?
    private var sizeActivity: ActivityID?
    private var progressInBackground = false
    /// Tests: the operation's progress sheet.
    var shownProgress: OperationProgressSheet? { progress }

    init(connections: ConnectionManager) {
        self.connections = connections
    }

    var isCalculating: Bool { sizeTask != nil }

    // MARK: Helpers

    private struct Place {
        let pane: PaneViewController
        let ref: RemoteRef
        let connection: Connection
        let session: SFTPSession
    }

    /// The pane's server folder and its live session, or a notice saying why not.
    private func place(_ pane: PaneViewController) -> Place? {
        guard let ref = pane.model.remote, let connection = connections.connection(ref.connection) else { return nil }
        guard pane.model.remoteConnected, let session = connections.connectedSession(ref.connection) else {
            pane.model.showNotice(RemoteText.message(.connectionLost, connections.context(ref.connection)))
            return nil
        }
        return Place(pane: pane, ref: ref, connection: connection, session: session)
    }

    /// Every name in the shown folder, hidden ones included.
    private func names(_ pane: PaneViewController) -> Set<String> {
        Set((pane.model.listing?.entries ?? pane.model.rows.compactMap(\.entry)).map(\.name))
    }

    private func message(_ error: RemoteError, _ place: Place, path: String? = nil) -> String {
        RemoteText.message(error, connections.context(place.ref.connection, path: path))
    }

    /// A name `entries` can be refused on (030's unusable names).
    private func refuseUnusable(_ entries: [Entry], _ place: Place) -> Bool {
        guard let bad = entries.first(where: { $0.isUnusableName || !SFTPQuote.isUsable($0.name) }) else { return false }
        place.pane.model.showNotice(message(.unusableName(bad.name), place))
        return true
    }

    private func begin() -> Bool {
        guard !isBusy else { return false }
        isBusy = true
        return true
    }

    private func end() {
        task = nil
        progress?.close()
        progress = nil
        progressInBackground = false
        if let activity { activities?.finish(activity, .done(nil)) }
        activity = nil
        isBusy = false
    }

    private func path(_ entry: Entry) -> String { RemoteURL.ref(of: entry.url)?.path ?? "" }

    private func announce(_ text: String) {
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [
            .announcement: text, .priority: NSAccessibilityPriorityLevel.medium.rawValue,
        ])
    }

    private func showProgress(_ title: String, on window: NSWindow, sides: Set<Side>) {
        let sheet = OperationProgressSheet(title: title)
        sheet.onStop = { [weak self] in self?.stopOperation() }
        sheet.onBackground = { [weak self, weak window] in
            guard let self, let window else { return }
            self.operationToBackground(window: window)
        }
        sheet.present(on: window)
        progress = sheet
        progressInBackground = false
        activity = activities?.start(.serverOperation, text: title, sides: sides, stop: { [weak self] in self?.stopOperation() })
    }

    private func stopOperation() {
        task?.cancel()
        progress?.setStopping()
        if let activity { activities?.setStoppable(activity, false) }
    }

    /// 049 FR-022: the sheet goes; a click on the line brings it back.
    private func operationToBackground(window: NSWindow) {
        guard let sheet = progress, !progressInBackground else { return }
        progressInBackground = true
        sheet.close()
        if let activity {
            activities?.setOpen(activity) { [weak self, weak window] in
                guard let self, let window, self.progressInBackground, let sheet = self.progress,
                      window.attachedSheet == nil else { return }
                self.progressInBackground = false
                if let activity = self.activity { self.activities?.setOpen(activity, nil) }
                sheet.present(on: window)
            }
        }
        onBusyChange?()
    }

    private func report(done: Int, total: Int) {
        progress?.update(done: done, total: total)
        if let activity, let sheet = progress {
            activities?.update(activity, text: sheet.lineText, fraction: .some(sheet.lineFraction))
        }
    }

    /// "“name”" for one item, "3 items" for several.
    private func what(_ entries: [Entry]) -> String {
        entries.count == 1 ? L10n.tr("srv.quoted", entries[0].name) : CopyText.count(entries.count, .item)
    }

    // MARK: New Folder (F7), New File (⇧F4)

    func newFolder(in pane: PaneViewController) {
        guard let place = place(pane), let window = window(), window.attachedSheet == nil, begin() else { return }
        let existing = names(pane)
        let prompt = NamePrompt(title: L10n.tr("srv.newFolder.title", place.connection.name),
                                detail: L10n.tr("srv.in", place.ref.path), name: "", button: L10n.tr("srv.create")) {
            ServerNames.problem($0, existing: existing)
        }
        prompt.present(on: window) { [weak self] name in
            guard let self else { return }
            guard let name else { return self.end() }
            Task { @MainActor in
                let result = await ServerOps.makeFolder(place.session, in: place.ref.path, name: name)
                self.end()
                switch result {
                case .success: pane.model.refresh(placingCursorOn: name)
                case .failure(let error): pane.model.showNotice(self.message(error, place, path: RemotePath.appending(name, to: place.ref.path)))
                }
                pane.activate()
            }
        }
    }

    func newFile(in pane: PaneViewController) {
        guard let place = place(pane), let window = window(), window.attachedSheet == nil, begin() else { return }
        let existing = names(pane)
        let prompt = NamePrompt(title: L10n.tr("srv.newFile.title", place.connection.name),
                                detail: L10n.tr("srv.in", place.ref.path), name: "", button: L10n.tr("srv.create")) {
            ServerNames.problem($0, existing: existing)
        }
        prompt.present(on: window) { [weak self] name in
            guard let self else { return }
            guard let name else { return self.end() }
            Task { @MainActor in
                let target = RemotePath.appending(name, to: place.ref.path)
                var result: Result<Void, RemoteError> = .failure(.failed(target))
                if let folder = try? self.connections.makeCopyFolder() {
                    let empty = folder.appending(path: "empty", directoryHint: .notDirectory)
                    if FileManager.default.createFile(atPath: empty.path(percentEncoded: false), contents: Data()) {
                        result = await ServerOps.makeFile(place.session, in: place.ref.path, name: name, emptyFile: empty,
                                                          tag: ConnectionManager.randomTag(6))
                    }
                    try? FileManager.default.removeItem(at: folder)
                }
                self.end()
                switch result {
                case .success:
                    await pane.model.refresh(placingCursorOn: name)?.value
                    pane.activate()
                    // Far's Shift+F4: the new file opens in the editor.
                    self.edit?(RemoteURL.make(place.ref.with(path: target)), pane)
                case .failure(let error):
                    pane.model.showNotice(self.message(error, place, path: target))
                    pane.activate()
                }
            }
        }
    }

    // MARK: Rename (⇧F6)

    func rename(_ entry: Entry, in pane: PaneViewController) {
        guard let place = place(pane), let window = window(), window.attachedSheet == nil,
              !refuseUnusable([entry], place), begin() else { return }
        let existing = names(pane)
        let selection = RenameField.selection(path: entry.name, isFolder: entry.kind == .folder)
        let prompt = NamePrompt(title: L10n.tr("srv.rename.title", entry.name), detail: place.connection.name,
                                name: entry.name, button: L10n.tr("common.rename"),
                                selection: NSRange(location: selection.location, length: selection.length)) {
            ServerNames.problem($0, existing: existing, allowed: entry.name)
        }
        prompt.present(on: window) { [weak self] name in
            guard let self else { return }
            guard let name, name != entry.name else {
                self.end()
                return pane.activate()
            }
            Task { @MainActor in
                let from = self.path(entry)
                let to = RemotePath.appending(name, to: place.ref.path)
                let result = await ServerOps.rename(place.session, from: from, to: to)
                self.end()
                switch result {
                case .success:
                    pane.model.deselect(names: [entry.name])
                    pane.model.refresh(placingCursorOn: name)
                    self.refreshOther(of: pane, showing: place.ref)
                case .failure(let error): pane.model.showNotice(self.message(error, place, path: from))
                }
                pane.activate()
            }
        }
    }

    /// The other pane re-lists when it shows the same server folder.
    private func refreshOther(of pane: PaneViewController, showing ref: RemoteRef) {
        if let other = otherPane(pane), other.model.remote == ref { other.model.refresh() }
    }

    // MARK: New Link (⌥F6)

    func newLink(to entry: Entry, in pane: PaneViewController) {
        guard let place = place(pane), let window = window(), window.attachedSheet == nil,
              !refuseUnusable([entry], place), begin() else { return }
        // Far's Alt+F6: in the other pane's folder when it is a tab of this server, else here.
        var linkPane = pane
        if let other = otherPane(pane), let ref = other.model.remote, ref.connection == place.ref.connection,
           other.model.remoteConnected {
            linkPane = other
        }
        let folder = linkPane.model.remote?.path ?? place.ref.path
        let targetPath = path(entry)
        let sameFolder = RemotePath.normalize(folder) == RemotePath.normalize(place.ref.path)
        let relative = RemotePath.relative(targetPath, from: folder)
        var existing: [String: Bool] = [:]
        for item in linkPane.model.listing?.entries ?? [] { existing[item.name] = item.kind.isLink }
        let prompt = LinkPrompt(shownTarget: relative, folder: folder,
                                name: ServerNames.linkName(targetName: entry.name, sameFolder: sameFolder),
                                relativeTarget: relative, existing: existing)
        prompt.present(on: window) { [weak self] answer in
            guard let self else { return }
            guard let answer else {
                self.end()
                return pane.activate()
            }
            Task { @MainActor in
                let link = RemotePath.appending(answer.name, to: folder)
                let result = await ServerOps.makeLink(place.session, target: answer.relative ? relative : targetPath, link: link,
                                                      replace: answer.replace && existing[answer.name] == true,
                                                      tag: ConnectionManager.randomTag(6))
                self.end()
                switch result {
                case .success:
                    linkPane.model.refresh(placingCursorOn: answer.name)
                    if linkPane !== pane, pane.model.remote == linkPane.model.remote { pane.model.refresh() }
                case .failure(let error): pane.model.showNotice(self.message(error, place, path: link))
                }
                pane.activate()
            }
        }
    }

    // MARK: Duplicate on Server (⇧F5), same-server F5

    func duplicate(_ entries: [Entry], in pane: PaneViewController) {
        guard !entries.isEmpty, let place = place(pane), let window = window(), window.attachedSheet == nil,
              !refuseUnusable(entries, place) else { return }
        guard connections.shell(place.ref.connection) == .available else {
            return pane.model.showNotice(L10n.tr("sftp.term.noShell"))
        }
        guard begin() else { return }
        var taken = names(pane)
        if entries.count == 1, let entry = entries.first {
            let suggested = ServerNames.copyName(entry.name, isFolder: entry.kind == .folder, taken: taken)
            let existing = taken
            let prompt = NamePrompt(title: L10n.tr("srv.duplicate.title", place.connection.name), detail: "",
                                    label: L10n.tr("srv.duplicate.newName"), name: suggested,
                                    button: L10n.tr("srv.duplicate.button"), note: L10n.tr("srv.duplicate.note")) {
                ServerNames.problem($0, existing: existing)
            }
            prompt.present(on: window) { [weak self] name in
                guard let self else { return }
                guard let name else {
                    self.end()
                    return pane.activate()
                }
                self.copy([(entry, RemotePath.appending(name, to: place.ref.path))], place: place,
                          title: L10n.tr("srv.duplicate.progress", place.connection.name), destination: pane)
            }
            return
        }
        let plan: [(Entry, String)] = entries.map { entry in
            let name = ServerNames.copyName(entry.name, isFolder: entry.kind == .folder, taken: taken)
            taken.insert(name)
            return (entry, RemotePath.appending(name, to: place.ref.path))
        }
        confirm(title: L10n.tr("srv.duplicate.several", CopyText.count(entries.count, .item), place.connection.name),
                text: L10n.tr("srv.duplicate.severalNote"), button: L10n.tr("srv.duplicate.button"),
                tip: L10n.tr("tip.server.duplicate"), on: window) { [weak self] ok in
            guard let self else { return }
            guard ok else {
                self.end()
                return pane.activate()
            }
            self.copy(plan, place: place, title: L10n.tr("srv.duplicate.progress", place.connection.name), destination: pane)
        }
    }

    /// F5 between two tabs of one server: `cp -R` into the other pane's folder, never onto an existing name.
    func copyOnServer(_ entries: [Entry], from pane: PaneViewController, to destination: PaneViewController) {
        guard !entries.isEmpty, let place = place(pane), let window = window(), window.attachedSheet == nil,
              let folder = destination.model.remote, !refuseUnusable(entries, place) else { return }
        guard connections.shell(place.ref.connection) == .available else {
            return pane.model.showNotice(L10n.tr("sftp.copy.betweenServers"))
        }
        guard begin() else { return }
        let plan = entries.map { ($0, RemotePath.appending($0.name, to: folder.path)) }
        confirm(title: L10n.tr("srv.copy.confirm", what(entries), folder.path), text: place.connection.name,
                button: L10n.tr("keys.copy"), tip: L10n.tr("tip.server.copy"), on: window) { [weak self] ok in
            guard let self else { return }
            guard ok else {
                self.end()
                return pane.activate()
            }
            self.copy(plan, place: place, title: L10n.tr("srv.copy.progress", place.connection.name), destination: destination)
        }
    }

    private func copy(_ plan: [(Entry, String)], place: Place, title: String, destination: PaneViewController) {
        guard let window = window() else { return end() }
        let task = ServerTask()
        self.task = task
        if plan.count > 1 { showProgress(title, on: window, sides: Set([place.pane, destination].map(\.model.side))) }
        Task { @MainActor in
            var landed: String?
            var skipped: [String] = []
            var failure: String?
            var done = 0
            for (index, (entry, target)) in plan.enumerated() {
                self.report(done: index, total: plan.count)
                let result = await ServerOps.copyOnServer(place.session, source: self.path(entry), target: target, task: task)
                switch result {
                case .success(.done):
                    done += 1
                    if landed == nil { landed = RemotePath.lastComponent(target) }
                case .success(.exists): skipped.append(RemotePath.lastComponent(target))
                case .success(.failed(let reason)): failure = failure ?? reason
                case .failure(.cancelled): break
                case .failure(let error): failure = failure ?? self.message(error, place, path: target)
                }
                if task.isCancelled || failure != nil && (result == .failure(.connectionLost)) { break }
            }
            self.end()
            destination.model.refresh(placingCursorOn: landed)
            if destination !== place.pane { place.pane.model.refresh() }
            if let failure {
                place.pane.model.showNotice(failure)
            } else if let first = skipped.first {
                place.pane.model.showNotice(L10n.tr("srv.copy.exists", first))
            } else if done > 0 {
                place.pane.model.showNotice(L10n.tr("srv.copy.done", CopyText.count(done, .item)))
            }
            place.pane.activate()
        }
    }

    private func confirm(title: String, text: String, button: String, tip: String, destructive: Bool = false, on window: NSWindow,
                         done: @escaping (Bool) -> Void) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.alertStyle = destructive ? .critical : .informational
        let ok = alert.addButton(withTitle: button)
        let cancel = alert.addButton(withTitle: L10n.tr("common.cancel"))
        if destructive {
            // Delete: Return and Escape both go to Cancel (022).
            ok.keyEquivalent = ""
            cancel.keyEquivalent = "\r"
            ok.hasDestructiveAction = true
        } else {
            cancel.keyEquivalent = "\u{1b}"
        }
        alert.setTips(tip)
        alert.beginSheetModal(for: window) { response in
            MainActor.assumeIsolated { done(response == .alertFirstButtonReturn) }
        }
    }

    // MARK: Delete Permanently (F8, ⇧F8)

    func delete(_ entries: [Entry], in pane: PaneViewController) {
        guard !entries.isEmpty, let place = place(pane), let window = window(), window.attachedSheet == nil,
              !refuseUnusable(entries, place), begin() else { return }
        let oldRows = pane.model.rows
        let oldCursor = pane.model.cursor
        confirm(title: L10n.tr("srv.delete.title", what(entries), place.connection.name), text: L10n.tr("sftp.delete.noTrash"),
                button: L10n.tr("srv.delete.button"), tip: L10n.tr("tip.server.delete"), destructive: true, on: window) { [weak self] ok in
            guard let self else { return }
            guard ok else {
                self.end()
                return pane.activate()
            }
            let task = ServerTask()
            self.task = task
            self.showProgress(L10n.tr("srv.delete.progress", place.connection.name), on: window, sides: [pane.model.side])
            Task { @MainActor in
                let outcome = await ServerOps.delete(place.session, tops: entries, task: task) { done, total in
                    self.report(done: done, total: total)
                }
                self.end()
                let names = entries.map(\.name)
                pane.model.deselect(names: names)
                pane.model.refresh(placingCursorOn: DeleteRules.cursorName(rows: oldRows, cursor: oldCursor, removing: Set(names)))
                self.refreshOther(of: pane, showing: place.ref)
                if let error = outcome.firstError {
                    pane.model.showNotice(L10n.tr("srv.delete.failed", CopyText.count(outcome.failed, .item),
                                                  self.message(error, place)))
                } else if !outcome.stopped {
                    pane.model.showNotice(L10n.tr("srv.delete.done", self.what(entries)))
                }
                pane.activate()
            }
        }
    }

    // MARK: Permissions and Info (⌘I)

    func permissions(_ entries: [Entry], in pane: PaneViewController) {
        guard !entries.isEmpty, let place = place(pane), let window = window(), window.attachedSheet == nil,
              !refuseUnusable(entries, place), begin() else { return }
        Task { @MainActor in
            let owners = (try? await ServerOps.owners(place.session, folder: place.ref.path).get()) ?? [:]
            let facts = self.facts(entries, place: place, owners: owners)
            let modes = entries.filter { !$0.kind.isLink }.compactMap { $0.permissions.map { $0 & 0o7777 } }
            let sheet = PermissionsSheet(facts: facts, modes: modes)
            sheet.onCalculate = { [weak self] fill in
                guard let self else { return }
                Task { @MainActor in
                    let result = await ServerOps.size(place.session, tops: entries)
                    switch result {
                    case .success(let size): fill(Self.sizeText(size))
                    case .failure(let error): fill(self.message(error, place))
                    }
                }
            }
            guard window.attachedSheet == nil else { return self.end() }
            sheet.present(on: window) { [weak self] answer in
                guard let self else { return }
                guard let answer else {
                    self.end()
                    return pane.activate()
                }
                self.applyPermissions(answer, to: entries, place: place, on: window)
            }
        }
    }

    private func facts(_ entries: [Entry], place: Place, owners: [String: OwnerFacts]) -> PermissionsSheet.Facts {
        let several = entries.count > 1
        let folders = entries.filter { $0.kind == .folder }.count
        let files = entries.count - folders
        let title = several
            ? L10n.tr("srv.perm.titleSeveral", CopyText.count(entries.count, .item),
                      CopyText.phrase(files: files, folders: folders) ?? "")
            : entries[0].name
        var size: String?
        if !several, let bytes = entries[0].size, entries[0].kind == .file {
            size = L10n.tr("srv.perm.sizeBytes", SizeText.string(bytes: bytes), L10n.number(Int(bytes)))
        }
        let modified = several ? nil : DateText.string(entries[0].modified, precision: entries[0].modifiedPrecision)
        let found = Set(entries.compactMap { owners[$0.name] })
        let owner = found.count == 1 ? found.first!.display : (found.isEmpty ? "—" : L10n.tr("srv.perm.ownerMixed"))
        return PermissionsSheet.Facts(title: title, place: connections.headerText(place.ref) ?? place.ref.path, size: size,
                                      modified: modified, owner: owner, hasFolders: folders > 0,
                                      hasLinks: entries.contains { $0.kind.isLink }, several: several, count: entries.count)
    }

    private func applyPermissions(_ answer: PermissionsSheet.Answer, to entries: [Entry], place: Place, on window: NSWindow) {
        let task = ServerTask()
        self.task = task
        let targets = entries.filter { !$0.kind.isLink }
        if answer.recursive || targets.count > 1 {
            showProgress(L10n.tr("srv.perm.progress", place.connection.name), on: window, sides: [place.pane.model.side])
        }
        Task { @MainActor in
            let outcome = await ServerOps.changeMode(place.session, tops: targets, edit: answer.edit,
                                                     recursive: answer.recursive, onlyFoldersX: answer.onlyFoldersX,
                                                     task: task) { done, total in
                self.report(done: done, total: total)
            }
            self.end()
            let pane = place.pane
            pane.model.refresh()
            self.refreshOther(of: pane, showing: place.ref)
            if let error = outcome.firstError {
                pane.model.showNotice(L10n.tr("srv.perm.failed", CopyText.count(outcome.failed, .item), self.message(error, place)))
            } else if !outcome.stopped {
                pane.model.showNotice(L10n.tr("srv.perm.done", CopyText.count(outcome.done, .item)))
            }
            pane.activate()
        }
    }

    static func sizeText(_ size: RemoteSize) -> String {
        let counts = CopyText.phrase(files: size.files, folders: size.folders) ?? CopyText.count(0, .file)
        return L10n.tr("srv.size.value", SizeText.string(bytes: size.bytes), counts)
    }

    // MARK: Calculate Size (⌥F3)

    /// Starts, or (while one runs) stops, the size of `entries`.
    func calculateSize(_ entries: [Entry], in pane: PaneViewController) {
        if let sizeTask {
            sizeTask.cancel()
            self.sizeTask = nil
            return
        }
        guard !entries.isEmpty, let place = place(pane) else { return NSSound.beep() }
        let task = ServerTask()
        sizeTask = task
        // 049 FR-022: "Calculating the size on …" is the activity line now; its result the notice.
        let calculating = L10n.tr("srv.size.calculating", place.connection.name)
        let id = activities?.start(.size, text: calculating, sides: [pane.model.side], stop: { [weak self] in self?.stopSize() })
        if id == nil { pane.model.showNotice(calculating, lasting: .untilReplaced) }
        sizeActivity = id
        Task { @MainActor in
            let result = await ServerOps.size(place.session, tops: entries, task: task)
            let stopped: Bool
            if case .failure(.cancelled) = result { stopped = true } else { stopped = false }
            guard self.sizeTask === task || stopped else { return }
            if self.sizeTask === task { self.sizeTask = nil }
            let text: String
            let end: ActivityEnd
            switch result {
            case .success(let size):
                text = L10n.tr("srv.size.result", self.what(entries), Self.sizeText(size))
                end = .done(text)
            case .failure(.cancelled):
                text = L10n.tr("srv.size.stopped")
                end = .stopped(text)
            case .failure(let error):
                text = self.message(error, place)
                end = .failed(text)
            }
            if let id {
                self.activities?.finish(id, end)
                if self.sizeActivity == id { self.sizeActivity = nil }
            } else {
                pane.model.showNotice(text)
            }
            self.announce(text)
        }
    }

    func stopSize() {
        sizeTask?.cancel()
        sizeTask = nil
    }

    // MARK: Copy as user@host:/path

    func copyAddresses(_ entries: [Entry], in pane: PaneViewController) {
        guard let ref = pane.model.remote, let connection = connections.connection(ref.connection) else { return }
        let resolved = connections.resolvedUser(ref.connection)
        let paths = entries.isEmpty ? [ref.path] : entries.map(path)
        ItemActions.copy(paths.map { RemoteText.headerText(connection, path: $0, resolvedUser: resolved) }.joined(separator: "\n"))
    }

    // MARK: Open SSH Terminal Here (⌥⌘T)

    func openTerminal(in pane: PaneViewController, folder: String? = nil) {
        guard let place = place(pane) else { return }
        guard connections.shell(place.ref.connection) == .available else {
            return pane.model.showNotice(L10n.tr("sftp.term.noShell"))
        }
        let user = place.connection.user ?? connections.resolvedUser(place.ref.connection)
        let title = (user.map { "\($0)@" } ?? "") + SFTPAddress.hostText(place.connection.host)
        SSHTerminalWindow.open(session: place.session, title: title, folder: folder ?? place.ref.path) { refusal in
            pane.model.showNotice(refusal)
        }
    }
}
