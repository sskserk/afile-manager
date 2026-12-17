import AppKit
import BrowserCore

// 050 T020–T025: the window's archive work. Every job runs once, on a background queue, as 049 work (the activity
// line, Stop); questions (names that exist, a likely bomb, a password) are sheets on the main thread while the job's
// thread waits. Nothing runs while no archive work is asked for (no timers, no watching).

@MainActor
final class ArchiveCoordinator {
    let activities: ActivityCenter
    let sessions: ArchiveSessions
    let store: PreferenceStore
    weak var window: NSWindow?
    /// The panes to refresh after a change (left, right).
    var panes: () -> [PaneViewController] = { [] }
    var onBusyChange: (() -> Void)?

    private(set) var isBusy = false {
        didSet { if isBusy != oldValue { onBusyChange?() } }
    }
    private var prompt: AnyObject?
    /// F3 / F4 copies: the private folder of each, and for F4 what to put back (FR-007).
    private struct FileCopy {
        let folder: URL
        let ref: ArchiveRef
        let edit: Bool
        let modified: Date?
    }
    private var copies: [String: FileCopy] = [:]

    init(activities: ActivityCenter, sessions: ArchiveSessions = .shared, store: PreferenceStore = UserDefaults.standard) {
        self.activities = activities
        self.sessions = sessions
        self.store = store
    }

    var settings: ArchiveSettings { ArchiveSettingsStore.load(from: store) }

    /// The entry list of `archive`: the one a pane of this window shows (it holds it; the sessions' limit may have
    /// dropped it from the cache), else the kept one.
    func listing(of archive: URL) -> ArchiveListing? {
        let path = archive.standardizedFileURL.path
        for pane in panes() {
            if let shown = pane.model.archiveListing, shown.archive.standardizedFileURL.path == path { return shown }
        }
        return sessions.kept(archive)
    }

    /// This window's run folder (042), made on first use; private archive copies go inside it (FR-112). Per window,
    /// not per process: a released run folder is removed, and another window's work must not point at it (T060).
    var runFolder: (() -> URL?)?

    /// Where this window's private archive folders go, read on the main actor when a job starts.
    var tempRoot: URL? { runFolder?() }

    /// The 7z engine's own private folder (a password change) goes in the run folder of the window that starts the work.
    private func ensureTemp() {
        if let root = tempRoot { ArchiveTemp.base = root }
    }

    // MARK: - Running work

    private static let queue = DispatchQueue(label: "afm.archive", qos: .userInitiated)

    /// Runs `body` off the main thread; `done` gets its result on the main actor.
    private func run<T: Sendable>(_ kind: ActivityKind, text: String, sides: Set<Side>, stop: ArchiveStop,
                                  _ body: @escaping @Sendable (_ activity: ActivityID) throws(ArchiveError) -> T,
                                  done: @escaping @MainActor (Result<T, ArchiveError>) -> Void) {
        isBusy = true
        let activity = activities.start(kind, text: text, sides: sides, stop: { stop.stop() })
        Self.queue.async {
            let result: Result<T, ArchiveError>
            do throws(ArchiveError) { result = .success(try body(activity)) } catch { result = .failure(error) }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.isBusy = false
                    switch result {
                    case .success: self.activities.finish(activity, .done(nil))
                    case .failure(.stopped): self.activities.finish(activity, .stopped(nil))
                    case .failure: self.activities.finish(activity, .done(nil))
                    }
                    done(result)
                }
            }
        }
    }

    /// A progress callback for the activity line (already throttled by the engines).
    private nonisolated func progress(_ activity: ActivityID, text: @escaping @Sendable (ArchiveProgress) -> String)
        -> @Sendable (ArchiveProgress) -> Void
    {
        { [weak self] p in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.activities.update(activity, text: text(p), fraction: .some(p.fraction)) }
            }
        }
    }

    /// Asks on the main thread while the job's thread waits (no CPU while waiting).
    private nonisolated func ask<T: Sendable>(_ initial: T, _ body: @escaping @MainActor (@escaping (T) -> Void) -> Void) -> T {
        let handoff = Handoff(initial)
        DispatchQueue.main.async { MainActor.assumeIsolated { body { handoff.give($0) } } }
        return handoff.take()
    }

    private nonisolated func resolver() -> @Sendable (Clash) -> ConflictAnswer {
        { [weak self] clash in
            guard let self else { return .cancel }
            return self.ask(ConflictAnswer.cancel) { answer in
                guard let window = self.window else { return answer(.cancel) }
                let prompt = ClashPrompt(clash) { [weak self] choice in
                    self?.prompt = nil
                    answer(choice)
                }
                self.prompt = prompt
                prompt.present(on: window)
            }
        }
    }

    private nonisolated func bombQuestion(_ name: String) -> @Sendable (Int64) -> Bool {
        { [weak self] written in
            guard let self else { return false }
            return self.ask(false) { answer in
                guard let window = self.window else { return answer(false) }
                let alert = NSAlert()
                alert.messageText = ArchiveText.bombQuestion(name: name, size: written)
                alert.addButton(withTitle: L10n.tr("common.stop"))
                alert.addButton(withTitle: ArchiveText.bombGoOn)
                alert.beginSheetModal(for: window) { answer($0 == .alertSecondButtonReturn) }
            }
        }
    }

    private func notice(_ text: String, in pane: PaneViewController?, lasts: Bool = true) {
        pane?.model.showNotice(text)
    }

    private func refreshAll(landing name: String? = nil, in folder: URL? = nil) {
        for pane in panes() {
            if let name, let folder, pane.model.folder?.standardizedFileURL == folder.standardizedFileURL {
                pane.model.refresh(placingCursorOn: name)
            } else {
                pane.model.refresh()
            }
        }
    }

    // MARK: - Passwords (FR-081–FR-085)

    /// FR-082: "‹name› is protected", one field, Open / Cancel. The password goes into memory only.
    func askPassword(for archive: URL, name: String? = nil, wrong: Bool, then: @escaping (ArchiveSecret?) -> Void) {
        guard let window, window.attachedSheet == nil else { return then(nil) }
        let alert = NSAlert()
        alert.messageText = ArchiveText.protectedTitle(name ?? archive.lastPathComponent)
        var notes: [String] = []
        if wrong { notes.append(ArchiveText.wrongPassword) }
        if NSEvent.modifierFlags.contains(.capsLock) { notes.append(ArchiveText.capsLock) }
        alert.informativeText = notes.joined(separator: "\n")
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.setAccessibilityLabel(ArchiveText.passwordLabel)
        alert.accessoryView = field
        alert.addButton(withTitle: ArchiveText.openButton)
        alert.addButton(withTitle: L10n.tr("common.cancel"))
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { response in
            let text = field.stringValue
            field.stringValue = ""
            guard response == .alertFirstButtonReturn, !text.isEmpty else { return then(nil) }
            then(ArchiveSecret(text))
        }
    }

    /// The pane's archive needs its password (PaneModel.onArchivePassword).
    func paneNeedsPassword(_ pane: PaneViewController, target: URL, wrong: Bool) {
        guard let ref = ArchiveURL.ref(of: target) else { return }
        askPassword(for: ref.archive, wrong: wrong) { [weak self, weak pane] secret in
            guard let self, let pane, let secret else { return }
            self.sessions.passwords.remember(secret, for: ref.archive)
            pane.model.open(folder: target)
        }
    }

    /// The archive's remembered password, or asks for one (checked on a small entry first) when it's protected.
    func withPassword(_ listing: ArchiveListing, wrong: Bool = false, then: @escaping @MainActor (ArchiveSecret?) -> Void) {
        guard listing.isProtected else { return then(nil) }
        if let known = sessions.passwords.password(for: listing.archive), !wrong { return then(known) }
        askPassword(for: listing.archive, wrong: wrong) { [weak self] secret in
            guard let self, let secret else { return }
            Self.queue.async {
                let works = ArchiveReader.passwordWorks(listing, password: secret)
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard works else { return self.withPassword(listing, wrong: true, then: then) }
                        self.sessions.passwords.remember(secret, for: listing.archive)
                        then(secret)
                    }
                }
            }
        }
    }

    /// Lists an archive file in the background (for commands on archives in a folder), asking for a password when
    /// the names are hidden.
    func readListing(_ archive: URL, in pane: PaneViewController?, wrong: Bool = false,
                     then: @escaping @MainActor (ArchiveListing) -> Void) {
        let sessions = sessions
        Self.queue.async {
            let result: Result<ArchiveListing, ArchiveError>
            do throws(ArchiveError) { result = .success(try sessions.listing(for: archive)) } catch { result = .failure(error) }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    switch result {
                    case .success(let listing): then(listing)
                    case .failure(let error) where error == .needsPassword || error == .wrongPassword:
                        self.askPassword(for: archive, wrong: error == .wrongPassword) { secret in
                            guard let secret else { return }
                            self.sessions.passwords.remember(secret, for: archive)
                            self.readListing(archive, in: pane, then: then)
                        }
                    case .failure(let error):
                        self.notice(error.message(archive: archive.lastPathComponent), in: pane)
                    }
                }
            }
        }
    }

    // MARK: - F3 / F4 and archives inside archives (FR-007, FR-009, FR-112)

    /// Extracts one entry into a private folder and hands the copy on.
    private func extractCopy(_ url: URL, from pane: PaneViewController, then: @escaping (URL, URL) -> Void) {
        ensureTemp()
        guard let ref = ArchiveURL.ref(of: url), let listing = listing(of: ref.archive),
              let index = listing.items.lastIndex(where: { $0.path == ref.inner && !$0.isFolder }) else { return }
        withPassword(listing) { [weak self] password in
            guard let self else { return }
            let stop = ArchiveStop()
            let name = ArchivePath.lastComponent(ref.inner)
            let root = self.tempRoot
            self.run(.extract, text: ArchiveText.reading(name), sides: [pane.model.side], stop: stop, { _ throws(ArchiveError) -> URL in
                let folder = try ArchiveTemp.makeFolder(in: root)
                let plan = ExtractPlan(listing: listing, picks: [ExtractPick(item: index, relative: name, isFolder: false)],
                                       root: folder, existing: .skip)
                let report = try ArchiveExtractor.run(plan, password: password, stop: stop)
                if let failure = report.damaged.first { ArchiveTemp.remove(folder); throw failure.error }
                return folder
            }, done: { [weak pane] result in
                switch result {
                case .success(let folder): then(folder.appending(path: name), folder)
                case .failure(.stopped): break
                case .failure(let error): pane?.model.showNotice(error.message(archive: listing.archive.lastPathComponent))
                }
            })
        }
    }

    /// F3 (or F4) on a file in an open archive: the viewer gets a private copy, removed when it closes.
    func viewFile(_ url: URL, edit: Bool, from pane: PaneViewController, present: @escaping (URL) -> Void) {
        guard let ref = ArchiveURL.ref(of: url) else { return }
        extractCopy(url, from: pane) { [weak self] copy, folder in
            let modified = (try? copy.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            self?.copies[copy.standardizedFileURL.path] = FileCopy(folder: folder, ref: ref, edit: edit, modified: modified)
            present(copy)
        }
    }

    /// Return on a file inside an archive: an inner archive opens in the pane (FR-009); another file opens in its
    /// app from a private copy (left for the run folder's clean-up, as the app may still read it).
    func openFile(_ url: URL, from pane: PaneViewController) {
        extractCopy(url, from: pane) { [weak pane] copy, _ in
            guard let pane else { return }
            if ArchiveDetection.format(of: copy) != nil, let outer = pane.model.folder {
                pane.model.openArchive(copy, outer: outer)
            } else {
                NSWorkspace.shared.open(copy)
            }
        }
    }

    /// The viewer or editor closed: its copy goes; an edited copy can go back into the archive (FR-007).
    func closed(_ url: URL) {
        guard let copy = copies.removeValue(forKey: url.standardizedFileURL.path) else { return }
        let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        guard copy.edit, modified != copy.modified, let listing = listing(of: copy.ref.archive), let window,
              ArchiveCapabilities.verdict(.edit, format: listing.format, state: listing.state).isAllowed else {
            return ArchiveTemp.remove(copy.folder)
        }
        let alert = NSAlert()
        alert.messageText = L10n.tr("arc.edit.putBack", url.lastPathComponent, listing.archive.lastPathComponent)
        alert.addButton(withTitle: L10n.tr("arc.edit.putBackButton"))
        alert.addButton(withTitle: L10n.tr("arc.edit.discard"))
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .alertFirstButtonReturn else { return ArchiveTemp.remove(copy.folder) }
            let source = ArchiveSource(path: copy.ref.inner, kind: .file(url),
                                       size: (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).flatMap { $0 }.map(Int64.init) ?? 0,
                                       modified: modified, permissions: listing.item(at: copy.ref.inner)?.permissions ?? 0o644)
            let items = ArchiveChanges.delete(listing, paths: [copy.ref.inner]) + [.add(source)]
            self.change(listing, items: items, pane: nil) { _ in ArchiveTemp.remove(copy.folder) }
        }
    }

    // MARK: - Extract (FR-020–FR-026)

    /// F5 / F6 in an open archive: the chosen rows into `folder` (the other pane's), keeping their paths; F6 then
    /// removes them from the archive.
    /// 050 FR-026: a drag to the other pane passes the dragged items' inner paths (`paths`); F5 / F6 the chosen rows.
    func extract(from pane: PaneViewController, into folder: URL, move: Bool, destination: PaneViewController,
                 paths given: [String]? = nil) {
        guard let listing = pane.model.archiveListing, let ref = pane.model.archiveRef else { return }
        let paths = given ?? pane.model.commandEntries.compactMap { ArchiveURL.ref(of: $0.url)?.inner }
        guard !paths.isEmpty else { return }
        withPassword(listing) { [weak self] password in
            guard let self else { return }
            let plan = ExtractPlan.selection(listing, folder: ref.inner, paths: paths, destination: folder)
            self.runExtract(plan, password: password, sides: [pane.model.side, destination.model.side], landing: destination) { [weak self] report in
                guard move, report.complete, let self else { return }
                self.change(listing, items: ArchiveChanges.delete(listing, paths: paths), pane: pane)
            }
        }
    }

    // MARK: - Drag out (FR-026)

    /// Whether `entry` (an item of an open archive) may start a drag: its password, if it needs one, must already
    /// be in memory (a drag never stops to ask); a protected RAR can't be read.
    func dragVerdict(_ entry: Entry) -> ArchiveVerdict {
        guard let ref = ArchiveURL.ref(of: entry.url), let listing = listing(of: ref.archive) else { return .refused("") }
        return ArchiveDropRules.dragVerdict(listing, paths: [ref.inner],
                                            passwordKnown: sessions.passwords.password(for: listing.archive) != nil)
    }

    /// A drop on Finder, the Desktop or another app asked for promised items (`items`, internal URLs of one archive)
    /// in `folder`: they are extracted there now, as 049 work, with the password in memory (never asked here) and
    /// the same safety rules as F5; names that exist are kept and the new ones numbered. `finished` gets nil, or the
    /// reason the receiving app is told.
    func extractPromised(_ items: [URL], into folder: URL, finished: @escaping (String?) -> Void) {
        let refs = items.compactMap(ArchiveURL.ref(of:))
        guard let first = refs.first, let listing = listing(of: first.archive) else {
            return finished(L10n.tr("arc.error.cantRead", items.first?.lastPathComponent ?? ""))
        }
        let name = listing.archive.lastPathComponent
        let paths = refs.map(\.inner)
        let password = sessions.passwords.password(for: listing.archive)
        if case .refused(let reason) = ArchiveDropRules.dragVerdict(listing, paths: paths, passwordKnown: password != nil) {
            return finished(reason)
        }
        let plan = ExtractPlan.promised(listing, paths: paths, destination: folder)
        let pane = panes().first { $0.model.archiveRef?.archive == listing.archive }
        if let problem = plan.spaceProblem(available: FreeSpace.available) {
            let text = problem.message(archive: name)
            pane?.model.showNotice(text)
            return finished(text)
        }
        let stop = ArchiveStop()
        let total = plan.itemCount
        let callbacks = ExtractCallbacks(resolve: { _ in .skip }, confirmBomb: bombQuestion(name), progress: { _ in })
        run(.extract, text: ArchiveText.extracting(name, done: 0, total: total), sides: pane.map { [$0.model.side] } ?? [.left],
            stop: stop, { [weak self] activity throws(ArchiveError) in
                var callbacks = callbacks
                if let self {
                    callbacks.progress = self.progress(activity) { p in ArchiveText.extracting(name, done: p.itemsDone, total: total) }
                }
                return try ArchiveExtractor.run(plan, password: password, stop: stop, callbacks: callbacks)
            }, done: { [weak self, weak pane] result in
                switch result {
                case .success(let report):
                    pane?.model.showNotice(report.text(archive: name, folder: folder.lastPathComponent))
                    self?.refreshAll()
                    if let failure = report.damaged.first ?? report.unsafe.first {
                        finished(ArchiveText.entryError(entry: ArchivePath.lastComponent(failure.path), archive: name,
                                                        reason: failure.error.reason))
                    } else {
                        finished(nil)
                    }
                case .failure(.stopped):
                    finished(ArchiveText.stoppedExtract(done: 0, total: total))
                case .failure(let error):
                    let text = error.message(archive: name)
                    pane?.model.showNotice(text)
                    finished(text)
                }
            })
    }

    private func runExtract(_ plan: ExtractPlan, password: ArchiveSecret?, sides: Set<Side>, landing: PaneViewController?,
                            then: ((ExtractReport) -> Void)? = nil) {
        let stop = ArchiveStop()
        let name = plan.listing.archive.lastPathComponent
        let total = plan.itemCount
        let callbacks = ExtractCallbacks(resolve: resolver(), confirmBomb: bombQuestion(name),
                                         progress: { _ in })
        run(.extract, text: ArchiveText.extracting(name, done: 0, total: total), sides: sides, stop: stop, { [weak self] activity throws(ArchiveError) in
            var callbacks = callbacks
            if let self {
                callbacks.progress = self.progress(activity) { p in ArchiveText.extracting(name, done: p.itemsDone, total: total) }
            }
            return try ArchiveExtractor.run(plan, password: password, stop: stop, callbacks: callbacks)
        }, done: { [weak self, weak landing] result in
            guard let self else { return }
            switch result {
            case .success(let report):
                let text = report.text(archive: name, folder: plan.root.lastPathComponent)
                landing?.model.showNotice(text)
                self.refreshAll(landing: report.landed.first, in: plan.root)
                then?(report)
            case .failure(.stopped): self.refreshAll()
            case .failure(let error): landing?.model.showNotice(error.message(archive: name))
            }
        })
    }

    /// ⌥F9 / ⇧F2: the Extract sheet for the archives chosen in a folder (FR-021, FR-022).
    func extractSheet(_ archives: [URL], from pane: PaneViewController, to folder: URL, destination: PaneViewController) {
        guard let window, window.attachedSheet == nil, let first = archives.first else { return }
        readListing(first, in: pane) { [weak self] listing in
            guard let self else { return }
            let sheet = ExtractSheet(archives: archives, listing: listing, to: folder)
            self.prompt = sheet
            sheet.present(on: window) { [weak self] choice in
                guard let self else { return }
                self.prompt = nil
                guard let choice else { return }
                self.extractArchives(archives, choice: choice, from: pane, destination: destination)
            }
        }
    }

    private func extractArchives(_ archives: [URL], choice: ExtractSheet.Choice, from pane: PaneViewController,
                                 destination: PaneViewController) {
        guard let archive = archives.first else { return }
        let rest = Array(archives.dropFirst())
        readListing(archive, in: pane) { [weak self] listing in
            guard let self else { return }
            self.withPassword(listing) { [weak self] password in
                guard let self else { return }
                if choice.testOnly { return self.test(listing, password: password, in: pane) }
                let plan = ExtractPlan.whole(listing, destination: choice.to, into: choice.into, keepPaths: choice.keepPaths,
                                             existing: choice.existing)
                if let problem = plan.spaceProblem(available: FreeSpace.available) {
                    return destination.model.showNotice(problem.message(archive: archive.lastPathComponent))
                }
                self.runExtract(plan, password: password, sides: [pane.model.side, destination.model.side],
                                landing: destination) { [weak self] report in
                    if choice.deleteAfter, report.complete {
                        try? FileManager.default.trashItem(at: archive, resultingItemURL: nil)
                        self?.refreshAll()
                    }
                    if !rest.isEmpty { self?.extractArchives(rest, choice: choice, from: pane, destination: destination) }
                }
            }
        }
    }

    /// FR-024: reads every entry; the result stays until replaced.
    func test(_ listing: ArchiveListing, password: ArchiveSecret?, in pane: PaneViewController) {
        let stop = ArchiveStop()
        let name = listing.archive.lastPathComponent
        run(.extract, text: ArchiveText.testing(name), sides: [pane.model.side], stop: stop, { [weak self] activity throws(ArchiveError) in
            let report = self?.progress(activity) { _ in ArchiveText.testing(name) }
            return try ArchiveReader.test(listing, password: password, stop: stop, progress: report)
        }, done: { [weak pane] result in
            switch result {
            case .success(let test):
                var text = test.text
                if let first = test.damaged.first {
                    text += " · " + ArchiveText.entryError(entry: ArchivePath.lastComponent(first.path), archive: name,
                                                           reason: first.error.reason)
                }
                pane?.model.showNotice(text)
            case .failure(.stopped): break
            case .failure(let error): pane?.model.showNotice(error.message(archive: name))
            }
        })
    }

    func test(archive: URL, in pane: PaneViewController) {
        readListing(archive, in: pane) { [weak self] listing in
            self?.withPassword(listing) { password in self?.test(listing, password: password, in: pane) }
        }
    }

    // MARK: - Archive (FR-040–FR-045, FR-080)

    /// ⌥F5 / ⇧F1: the Archive sheet for `items` (in `pane`), the new archive in `folder` (the other pane's).
    func archiveSheet(_ items: [URL], from pane: PaneViewController, to folder: URL, destination: PaneViewController) {
        guard let window, window.attachedSheet == nil, !items.isEmpty else { return }
        let s = settings
        let base = s.naming.baseName(cursorItem: pane.model.cursorRow?.entry?.url, folder: pane.model.folder ?? folder)
        let sheet = ArchiveSheet(items: items, settings: s, target: folder.appending(path: base + "." + s.format.fileExtension),
                                 hint: ArchiveScanner.mostlyCompressed((try? ArchiveScanner.sources(items)) ?? []))
        prompt = sheet
        sheet.present(on: window) { [weak self] choice in
            guard let self else { return }
            self.prompt = nil
            guard let choice else { return }
            // The last choice is what Quick Archive uses (FR-041).
            var saved = self.settings
            saved.format = choice.options.format
            saved.level = choice.options.level
            ArchiveSettingsStore.save(saved, to: self.store)
            self.create(items, choice: choice, from: pane, destination: destination)
        }
    }

    /// ⌥⇧F5 (FR-041): at once with the last settings, as ZIP named after the item; the sheet when Settings say so.
    func quickArchive(_ items: [URL], from pane: PaneViewController, to folder: URL, destination: PaneViewController,
                      eachOwn: Bool = false, forceZip: Bool = false) {
        let s = settings
        guard s.quickWithoutSheet || eachOwn else { return archiveSheet(items, from: pane, to: folder, destination: destination) }
        let format = forceZip ? .zip : s.format
        let base = s.naming.baseName(cursorItem: pane.model.cursorRow?.entry?.url, folder: pane.model.folder ?? folder)
        var options = ArchiveWriteOptions(format: format, level: s.level)
        options.solid = s.solid7z
        let choice = ArchiveSheet.Choice(target: folder.appending(path: base + "." + format.fileExtension), options: options,
                                         keepPaths: true, eachOwn: eachOwn, moveInto: false, leaveOut: s.leaveOut,
                                         password: nil)
        create(items, choice: choice, from: pane, destination: destination)
    }

    private func create(_ items: [URL], choice: ArchiveSheet.Choice, from pane: PaneViewController,
                        destination: PaneViewController) {
        let folder = choice.target.deletingLastPathComponent()
        // FR-040: an existing archive that can take the items gets them added.
        if !choice.eachOwn, FileManager.default.fileExists(atPath: choice.target.path) {
            return readListing(choice.target, in: pane) { [weak self] listing in
                let verdict = ArchiveCapabilities.verdict(.add, format: listing.format, state: listing.state)
                guard case .allowed = verdict else {
                    if case .refused(let reason) = verdict { pane.model.showNotice(ArchiveText.nameCantTake(reason)) }
                    return
                }
                self?.add(items, to: listing, folder: "", rule: .ask, move: choice.moveInto, from: pane, archivePane: nil)
            }
        }
        let jobs: [(URL, [URL])] = choice.eachOwn
            ? items.map { item in
                let base = item.hasDirectoryPath ? item.lastPathComponent : UniqueName.split(name: item.lastPathComponent, isFolder: false).stem
                return (UniqueName.firstFreeArchive(folder.appending(path: base + "." + choice.options.format.fileExtension)), [item])
            }
            : [(choice.target, items)]
        let stop = ArchiveStop()
        let readBack = settings.readBack
        let name = choice.target.lastPathComponent
        let password = choice.password
        let leaveOut = LeaveOut(patterns: choice.leaveOut)
        let keepPaths = choice.keepPaths
        let options = choice.options
        run(.archive, text: ArchiveText.archiving(name, done: 0, total: items.count), sides: [pane.model.side, destination.model.side],
            stop: stop, { [weak self] activity throws(ArchiveError) in
                var reports: [ArchiveWriteReport] = []
                for (target, sources) in jobs {
                    let scanned = try ArchiveScanner.sources(sources, keepPaths: keepPaths, leaveOut: leaveOut, stop: stop)
                    let total = scanned.count
                    let report = self?.progress(activity) { p in ArchiveText.archiving(target.lastPathComponent, done: p.itemsDone, total: total) }
                    reports.append(try ArchiveWriter.create(target, sources: scanned, options: options, password: password,
                                                            readBack: readBack, stop: stop, progress: report))
                }
                return reports
            }, done: { [weak self, weak destination] result in
                guard let self else { return }
                switch result {
                case .success(let reports):
                    if choice.moveInto { for item in items { try? FileManager.default.trashItem(at: item, resultingItemURL: nil) } }
                    let first = reports.first
                    let text = ArchiveText.archived(items: items.count, into: first?.archive.lastPathComponent ?? name,
                                                    from: reports.reduce(0) { $0 + $1.inputBytes },
                                                    to: reports.reduce(0) { $0 + $1.outputBytes })
                    destination?.model.showNotice(text)
                    // FR-044: the other pane shows the new archive with the cursor on it.
                    if let first, let destination {
                        if destination.model.folder?.standardizedFileURL == folder.standardizedFileURL {
                            destination.model.refresh(placingCursorOn: first.archive.lastPathComponent)
                        } else {
                            destination.model.open(folder: folder, placingCursorOn: first.archive.lastPathComponent)
                        }
                    }
                    self.refreshAll()
                case .failure(.stopped): destination?.model.showNotice(ArchiveText.stoppedArchive)
                case .failure(let error): destination?.model.showNotice(error.message(archive: name))
                }
            })
    }

    // MARK: - Changing archives (FR-060–FR-064, FR-085)

    /// One checked rewrite of `listing` with `items` (FR-061); the panes showing it read it again.
    func change(_ listing: ArchiveListing, items: [RewriteItem], options: ArchiveWriteOptions? = nil,
                newPassword: ArchiveSecret?? = nil, pane: PaneViewController?, landing: String? = nil,
                then: ((_ succeeded: Bool) -> Void)? = nil) {
        ensureTemp()
        withPassword(listing) { [weak self] old in
            guard let self else { return }
            let stop = ArchiveStop()
            let name = listing.archive.lastPathComponent
            let readBack = self.settings.readBack
            let new: ArchiveSecret? = newPassword ?? old
            let sides: Set<Side> = Set(self.panes().filter { $0.model.archiveRef?.archive == listing.archive }.map(\.model.side))
            self.run(.archive, text: ArchiveText.changing(name), sides: sides.isEmpty ? [.left] : sides, stop: stop, { [weak self] activity throws(ArchiveError) in
                let report = self?.progress(activity) { _ in ArchiveText.changing(name) }
                return try ArchiveWriter.rewrite(listing, items: items, options: options, oldPassword: old, newPassword: new,
                                                 readBack: readBack, stop: stop, progress: report)
            }, done: { [weak self] result in
                guard let self else { return }
                self.sessions.forget(listing.archive)
                if newPassword != nil {
                    if let new { self.sessions.passwords.remember(new, for: listing.archive) } else { self.sessions.passwords.forget(listing.archive) }
                }
                switch result {
                case .success: pane?.model.showNotice(ArchiveText.changed(name))
                case .failure(.stopped): pane?.model.showNotice(ArchiveText.stoppedChange)
                case .failure(let error): pane?.model.showNotice(error.message(archive: name))
                }
                for p in self.panes() where p.model.archiveRef?.archive == listing.archive {
                    if let landing, p === pane { p.model.refresh(placingCursorOn: landing) } else { p.model.refresh() }
                }
                if case .success = result { then?(true) } else { then?(false) }
            })
        }
    }

    /// F5 / F6 / a drop into an open archive (FR-060): `items` go into the archive pane's folder.
    func add(_ items: [URL], into archivePane: PaneViewController, move: Bool, from pane: PaneViewController,
             folder: String? = nil) {
        guard let listing = archivePane.model.archiveListing, let ref = archivePane.model.archiveRef else { return }
        addSheet(items, to: listing, folder: folder ?? ref.inner, move: move, from: pane, archivePane: archivePane)
    }

    /// 050 FR-060: files dropped on an archive file row (or on a tab showing an archive no pane lists now): the archive
    /// is read, the capability table asked again with what was read (a renamed file's real format), and then the
    /// same Add sheet as F5 into an open archive.
    func addDropped(_ items: [URL], toArchive archive: URL, folder: String, move: Bool, from pane: PaneViewController,
                    noticePane: PaneViewController) {
        readListing(archive, in: noticePane) { [weak self] listing in
            guard let self else { return }
            var state = listing.state
            state.onReadOnlyVolume = access(archive.deletingLastPathComponent().path, W_OK) != 0
            let again = ArchiveCapabilities.offersArchiveAgain(format: listing.format, state: state)
            if !again, case .refused(let reason) = ArchiveCapabilities.verdict(.add, format: listing.format, state: state) {
                return noticePane.model.showNotice(reason)
            }
            if again, move { return noticePane.model.showNotice(ArchiveText.compressedTar) }
            self.addSheet(items, to: listing, folder: folder, move: move, from: pane, archivePane: nil, noticePane: noticePane)
        }
    }

    /// The Add sheet (FR-060): names that exist, then the checked rewrite; a compressed tar archives again (FR-063).
    private func addSheet(_ items: [URL], to listing: ArchiveListing, folder: String, move: Bool, from pane: PaneViewController,
                          archivePane: PaneViewController?, noticePane: PaneViewController? = nil) {
        if ArchiveCapabilities.offersArchiveAgain(format: listing.format, state: listing.state) {
            return archiveAgain(listing, adding: items, from: pane, archivePane: archivePane ?? noticePane ?? pane)
        }
        guard let window, window.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.messageText = ArchiveText.addTitle(listing.archive.lastPathComponent)
        let popup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 240, height: 26))
        for rule in [ExistingRule.ask, .replaceOlder, .skip, .keepBoth] {
            popup.addItem(withTitle: rule.label)
            popup.lastItem?.representedObject = rule.rawValue
        }
        popup.setAccessibilityLabel(ArchiveText.existingLabel)
        alert.informativeText = ArchiveText.existingLabel
        alert.accessoryView = popup
        alert.addButton(withTitle: move ? ArchiveText.keyMoveIn : ArchiveText.keyAdd)
        alert.addButton(withTitle: L10n.tr("common.cancel"))
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .alertFirstButtonReturn else { return }
            let rule = (popup.selectedItem?.representedObject as? String).flatMap(ExistingRule.init(rawValue:)) ?? .ask
            self.add(items, to: listing, folder: folder, rule: rule, move: move, from: pane,
                     archivePane: archivePane ?? noticePane)
        }
    }

    private func add(_ items: [URL], to listing: ArchiveListing, folder: String, rule: ExistingRule, move: Bool,
                     from pane: PaneViewController, archivePane: PaneViewController?) {
        let resolve = resolver()
        let sessions = sessions
        Self.queue.async {
            let result: Result<([RewriteItem], [URL]), ArchiveError>
            do throws(ArchiveError) {
                let sources = try ArchiveScanner.sources(items)
                let rewrite = try ArchiveChanges.add(listing, sources: sources, into: folder, rule: rule, resolve: resolve)
                // A move: only the items that went in whole go to the Trash (a skipped name stays where it is).
                result = .success((rewrite, move ? ArchiveDropRules.fullyAdded(items, sources: sources, rewrite: rewrite) : []))
            } catch { result = .failure(error) }
            _ = sessions
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    switch result {
                    case .success(let (rewrite, moved)):
                        self.change(listing, items: rewrite, pane: archivePane ?? pane, landing: items.first?.lastPathComponent) { succeeded in
                            // FR-060 / FR-064: the originals go to the Trash only after the rewrite read back.
                            if succeeded { for item in moved { try? FileManager.default.trashItem(at: item, resultingItemURL: nil) } }
                            self.refreshAll()
                        }
                    case .failure(.stopped): break
                    case .failure(let error): pane.model.showNotice(error.message(archive: listing.archive.lastPathComponent))
                    }
                }
            }
        }
    }

    /// FR-063: "Archive again as tar.gz with the new items…": the whole archive and the new items, made again.
    private func archiveAgain(_ listing: ArchiveListing, adding items: [URL], from pane: PaneViewController,
                              archivePane: PaneViewController) {
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = ArchiveText.archiveAgain(listing.format.displayName)
        alert.addButton(withTitle: ArchiveText.archiveButton)
        alert.addButton(withTitle: L10n.tr("common.cancel"))
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .alertFirstButtonReturn else { return }
            self.ensureTemp()
            let stop = ArchiveStop()
            let name = listing.archive.lastPathComponent
            let readBack = self.settings.readBack
            let root = self.tempRoot
            self.run(.archive, text: ArchiveText.changing(name), sides: [archivePane.model.side], stop: stop, { _ throws(ArchiveError) -> Void in
                let folder = try ArchiveTemp.makeFolder(in: root)
                defer { ArchiveTemp.remove(folder) }
                let report = try ArchiveExtractor.run(ExtractPlan.whole(listing, destination: folder, into: .straight),
                                                      password: nil, stop: stop)
                guard report.complete else { throw ArchiveError.damaged(name) }
                let old = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
                let sources = try ArchiveScanner.sources(old + items, stop: stop)
                let next = listing.archive.deletingLastPathComponent().appending(path: ".afm-again-" + name)
                unlink(next.path)
                _ = try ArchiveWriter.create(next, sources: sources, options: ArchiveWriteOptions(format: listing.format),
                                             password: nil, readBack: readBack, stop: stop)
                guard Darwin.rename(next.path, listing.archive.path) == 0 else {
                    unlink(next.path)
                    throw ArchiveError.io(String(cString: strerror(errno)))
                }
                return ()
            }, done: { [weak self] result in
                self?.sessions.forget(listing.archive)
                switch result {
                case .success: archivePane.model.showNotice(ArchiveText.changed(name))
                case .failure(.stopped): archivePane.model.showNotice(ArchiveText.stoppedChange)
                case .failure(let error): archivePane.model.showNotice(error.message(archive: name))
                }
                self?.refreshAll()
            })
        }
    }

    /// F7 in an open archive.
    func newFolder(in pane: PaneViewController) {
        guard let listing = pane.model.archiveListing, let ref = pane.model.archiveRef else { return }
        askName(L10n.tr("arc.name.newFolder", ref.inner.isEmpty ? listing.archive.lastPathComponent : ArchivePath.lastComponent(ref.inner)),
                initial: "", button: ArchiveText.keyAdd) { [weak self] name in
            do throws(ArchiveError) {
                let items = try ArchiveChanges.makeFolder(listing, in: ref.inner, name: name)
                self?.change(listing, items: items, pane: pane, landing: name)
            } catch { pane.model.showNotice(error.reason) }
        }
    }

    /// ⇧F6 in an open archive.
    func rename(in pane: PaneViewController) {
        guard let listing = pane.model.archiveListing, let entry = pane.model.cursorRow?.entry,
              let inner = ArchiveURL.ref(of: entry.url)?.inner else { return }
        askName(L10n.tr("arc.name.rename", entry.name), initial: entry.name, button: L10n.tr("common.rename")) { [weak self] name in
            guard name != entry.name else { return }
            do throws(ArchiveError) {
                let items = try ArchiveChanges.rename(listing, path: inner, to: name)
                self?.change(listing, items: items, pane: pane, landing: name)
            } catch { pane.model.showNotice(error.reason) }
        }
    }

    /// F8 in an open archive: asks, as for files; there is no Trash inside an archive.
    func delete(in pane: PaneViewController) {
        guard let listing = pane.model.archiveListing, let window else { return }
        let entries = pane.model.commandEntries
        let paths = entries.compactMap { ArchiveURL.ref(of: $0.url)?.inner }
        guard !paths.isEmpty else { return }
        let alert = NSAlert()
        alert.messageText = entries.count == 1
            ? L10n.tr("arc.delete.one", entries[0].name, listing.archive.lastPathComponent)
            : L10n.tr("arc.delete.many", L10n.number(entries.count), listing.archive.lastPathComponent)
        alert.informativeText = L10n.tr("arc.delete.noTrash")
        alert.addButton(withTitle: L10n.tr("arc.delete.button"))
        alert.addButton(withTitle: L10n.tr("common.cancel"))
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            self?.change(listing, items: ArchiveChanges.delete(listing, paths: paths), pane: pane)
        }
    }

    private func askName(_ title: String, initial: String, button: String, then: @escaping (String) -> Void) {
        guard let window, window.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.messageText = title
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = initial
        alert.accessoryView = field
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: L10n.tr("common.cancel"))
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { response in
            let text = field.stringValue.trimmingCharacters(in: .whitespaces)
            guard response == .alertFirstButtonReturn, !text.isEmpty else { return }
            then(text)
        }
    }

    // MARK: - Password commands (FR-085)

    enum PasswordChange { case add, change, remove }

    func passwordCommand(_ kind: PasswordChange, archive: URL, pane: PaneViewController) {
        readListing(archive, in: pane) { [weak self] listing in
            guard let self, let window = self.window else { return }
            switch kind {
            case .remove:
                let alert = NSAlert()
                alert.messageText = ArchiveText.removeTitle(listing.archive.lastPathComponent)
                alert.informativeText = ArchiveText.removeWarning
                alert.addButton(withTitle: ArchiveText.removeButton)
                alert.addButton(withTitle: L10n.tr("common.cancel"))
                alert.beginSheetModal(for: window) { [weak self] response in
                    guard response == .alertFirstButtonReturn else { return }
                    self?.change(listing, items: ArchiveChanges.keepAll(listing), newPassword: .some(nil), pane: pane)
                }
            case .add, .change:
                let sheet = PasswordSheet(format: listing.format, change: kind == .change)
                self.prompt = sheet
                sheet.present(on: window) { [weak self] result in
                    guard let self else { return }
                    self.prompt = nil
                    guard let result else { return }
                    var options = ArchiveWriteOptions(format: listing.format)
                    options.encryption = result.encryption
                    options.hideNames = result.hideNames
                    self.change(listing, items: ArchiveChanges.keepAll(listing), options: options,
                                newPassword: .some(result.password), pane: pane)
                }
            }
        }
    }
}

extension UniqueName {
    /// A free name for a new archive (`photos.zip`, `photos (1).zip`…); `x.tar.gz` keeps its double extension.
    static func firstFreeArchive(_ url: URL) -> URL {
        guard FileCopier.exists(url) else { return url }
        let name = url.lastPathComponent
        let folder = url.deletingLastPathComponent()
        let lower = name.lowercased()
        for ext in [".tar.gz", ".tar.xz", ".tar.zst"] where lower.hasSuffix(ext) {
            let stem = String(name.dropLast(ext.count))
            var n = 1
            while true {
                let candidate = folder.appending(path: "\(stem) (\(n))\(name.suffix(ext.count))")
                if !FileCopier.exists(candidate) { return candidate }
                n += 1
            }
        }
        return firstFree(for: name, isFolder: false, in: folder)
    }
}
