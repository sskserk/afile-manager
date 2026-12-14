import AppKit
import BrowserCore

/// 030 US2: F5 / F6 between a server tab and a local folder (spec FR-033–FR-038, FR-080–FR-085; research R11),
/// and F6 between two tabs of one server (FR-037). Runs on the main actor: every step is an `sftp` client over
/// the connection's master or a short local file call, awaited in turn. Progress comes from the clients' echo
/// lines and, for downloads, from kqueue events on the growing temporary file: no timer, no polling.
@MainActor
final class RemoteTransferCoordinator {
    /// What the window gives a transfer.
    struct Request {
        let direction: TransferDirection
        let move: Bool
        let connection: Connection
        /// The server folder: the destination of an upload, the source folder of a download.
        let remoteFolder: RemoteRef
        /// The local folder: the source folder of an upload, the destination of a download.
        let localFolder: URL
        /// Upload: the local items; download: unused.
        let localSources: [URL]
        /// Download: the server items as listed; upload: unused.
        let remoteSources: [Entry]
    }

    /// How a transfer ended, for the panes (re-list, deselect).
    struct Outcome {
        /// Top-level sources fully done (deselected in the source pane).
        var finishedNames: [String] = []
        /// The first landed name at the destination (the cursor goes there).
        var landedName: String?
        /// Why it didn't finish (stopped, failed, not connected), in the user's words; nil when it finished.
        var failure: String?
    }

    private let connections: ConnectionManager
    private(set) var isBusy = false {
        didSet { if isBusy != oldValue { onBusyChange?() } }
    }
    var onBusyChange: (() -> Void)?

    private var current: SFTPOperation?
    /// The connection the running transfer uses (Disconnect stops it).
    private(set) var activeConnection: ConnectionID?
    private var stopping = false
    private var sheet: TransferProgressSheet?
    private var background = false
    private var progress = TransferProgress()
    private var started: ContinuousClock.Instant?
    private weak var noticePane: PaneModel?
    private var growth: FileGrowthWatch?
    private var lastDraw: ContinuousClock.Instant?
    /// 049 FR-022: the window's activity line and the transfer's item there.
    var activities: ActivityCenter?
    private var activity: ActivityID?
    private var sheetTitle = ""
    private weak var sheetWindow: NSWindow?

    init(connections: ConnectionManager) {
        self.connections = connections
    }

    // MARK: - Starting

    /// The approved dialog (FR-080), then the transfer. `finished` re-lists the panes.
    func start(_ request: Request, window: NSWindow, sourcePane: PaneModel, sides: Set<Side>? = nil,
               finished: @escaping (Outcome) -> Void) {
        guard !isBusy else { return sourcePane.showNotice(RemoteText.transferBusy) }
        let files: Int, folders: Int, bytes: Int64?
        let destinationText: String, sourceText: String
        let remoteText = connections.headerText(request.remoteFolder) ?? request.remoteFolder.path
        let localText = DisplayHome.abbreviate(request.localFolder.path(percentEncoded: false))
        switch request.direction {
        case .upload:
            let kinds = request.localSources.map { CopyTarget.kind(of: $0) }
            folders = kinds.filter { $0 == .folder }.count
            files = request.localSources.count - folders
            bytes = folders == 0 ? request.localSources.reduce(Int64(0)) { sum, url in
                sum + ((try? FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))[.size] as? Int64) ?? 0)
            } : nil
            sourceText = localText
            destinationText = remoteText
        case .download:
            folders = request.remoteSources.filter { $0.kind == .folder }.count
            files = request.remoteSources.count - folders
            bytes = folders == 0 ? request.remoteSources.reduce(Int64(0)) { $0 + ($1.size ?? 0) } : nil
            sourceText = remoteText
            destinationText = localText
        }
        guard files + folders > 0 else { return }
        isBusy = true
        let what = RemoteText.transferWhat(files: files, folders: folders, bytes: bytes)
        let dialog = TransferDialog(
            title: RemoteText.transferTitle(request.direction, move: request.move, what: what, connection: request.connection.name),
            from: sourceText, fromIsRemote: request.direction == .download,
            to: destinationText, toIsRemote: request.direction == .upload,
            button: RemoteText.transferButton(request.direction, move: request.move))
        dialog.present(on: window) { [weak self] options in
            guard let self else { return }
            guard var options else {
                self.isBusy = false
                return
            }
            options.move = request.move
            Task { @MainActor in
                self.activeConnection = request.connection.id
                let outcome = await self.run(request, options: options, window: window, sourcePane: sourcePane,
                                             sides: sides ?? [sourcePane.side])
                self.activeConnection = nil
                self.isBusy = false
                finished(outcome)
            }
        }
    }

    /// 030 follow-up FR-109: a download another app asked for by a file promise. No dialog and no questions (the
    /// receiving app is in front and the user chose the folder by dropping): every clash takes a Keep both name;
    /// dates and permissions are kept as the dialog's defaults. The progress sheet, Stop and the summary are F5's.
    func startPromised(_ request: Request, window: NSWindow, sourcePane: PaneModel, finished: @escaping (Outcome) -> Void) {
        guard !isBusy, !request.remoteSources.isEmpty else {
            var outcome = Outcome()
            outcome.failure = RemoteText.transferBusy
            sourcePane.showNotice(RemoteText.transferBusy)
            return finished(outcome)
        }
        isBusy = true
        Task { @MainActor in
            self.activeConnection = request.connection.id
            let outcome = await self.run(request, options: TransferOptions(keepBothAlways: true), window: window,
                                         sourcePane: sourcePane, sides: [sourcePane.side])
            self.activeConnection = nil
            self.isBusy = false
            finished(outcome)
        }
    }

    /// Stop on the sheet, Disconnect, window close and quit.
    func stop() {
        guard isBusy else { return }
        stopping = true
        sheet?.setStopping()
        if let activity { activities?.setStoppable(activity, false) }
        current?.cancel()
    }

    // MARK: - Running

    private enum Ending {
        case done
        case stopped
        case failed(String)
    }

    private func run(_ request: Request, options: TransferOptions, window: NSWindow, sourcePane: PaneModel,
                     sides: Set<Side>) async -> Outcome {
        stopping = false
        background = false
        progress = TransferProgress()
        started = nil
        noticePane = sourcePane
        sheetDirection = request.direction
        let connectionID = request.connection.id
        guard let session = connections.connectedSession(connectionID) else {
            var outcome = Outcome()
            outcome.failure = RemoteText.message(.connectionLost, connections.context(connectionID))
            sourcePane.showNotice(outcome.failure ?? "")
            return outcome
        }
        let hold = UserToken()
        session.retain(hold)
        defer { session.release(hold) }
        let sheet = TransferProgressSheet(title: RemoteText.progressTitle(request.direction, move: options.move,
                                                                          connection: request.connection.name))
        sheet.onStop = { [weak self] in self?.stop() }
        sheet.onBackground = { [weak self] in self?.goToBackground() }
        self.sheet = sheet
        sheet.present(on: window)
        sheetTitle = sheet.panel.title
        sheetWindow = window
        activity = activities?.start(request.direction == .upload ? .upload : .download, text: sheetTitle, sides: sides,
                                     stop: { [weak self] in self?.stop() })
        defer {
            closeSheet()
            if let activity { activities?.finish(activity, .done(nil)) }
            activity = nil
        }

        var outcome = Outcome()
        var summary = CopySummary()
        var kept = 0
        let ending: Ending
        do {
            let walk = try await walk(request, session: session)
            if let bad = walk.items.first(where: { !SFTPQuote.isUsable($0.name) }) {
                throw TransferError.message(RemoteText.message(.unusableName(bad.name), connections.context(connectionID)))
            }
            let destination = request.direction == .upload ? request.remoteFolder.path
                : request.localFolder.path(percentEncoded: false)
            let existing = try await destinationFacts(request, items: walk.items, destination: destination, session: session)
            let planner = TransferPlanner(direction: request.direction, items: walk.items, destination: destination,
                                          options: options, existing: { existing($0) })
            guard let answers = await ask(planner.clashes(), request: request, window: window) else {
                throw TransferError.stopped
            }
            let plan = planner.plan(answers: answers)
            summary.skipped = plan.skippedFiles + walk.skipped
            progress.filesTotal = plan.files.count
            progress.bytesTotal = plan.totalBytes
            progress.phase = .transferring
            started = ContinuousClock.now
            draw()
            let result = try await execute(plan, request: request, session: session, summary: &summary)
            kept = result
            // A selected item's name there (was the first planned file's: inside a folder, not in the list).
            outcome.landedName = plan.landedName(walk.items)
            outcome.finishedNames = walk.items.filter { $0.relative.count == 1 && plan.completeTops.contains($0.source) }
                .map(\.name)
            ending = .done
        } catch TransferError.stopped {
            ending = .stopped
        } catch TransferError.message(let text) {
            ending = .failed(text)
        } catch {
            ending = .failed(RemoteText.message(.failed(""), connections.context(connectionID)))
        }
        closeSheet()
        report(ending, summary: summary, kept: kept, move: options.move, window: window, pane: sourcePane)
        switch ending {
        case .done: break
        case .stopped: outcome.failure = options.move ? MoveText.cancelledTitle : CopyText.cancelledTitle
        case .failed(let reason): outcome.failure = reason
        }
        return outcome
    }

    private enum TransferError: Error {
        case stopped
        case message(String)
    }

    /// The error of a client, as the user reads it; Stop (cancelled) as `.stopped`.
    private func failure(_ error: RemoteError, path: String?, connection: ConnectionID) -> TransferError {
        if error == .cancelled || stopping { return .stopped }
        if error == .connectionLost {
            return .message(L10n.tr("sftp.summary.lost", connections.connection(connection)?.name ?? ""))
        }
        return .message(RemoteText.message(error, connections.context(connection, path: path)))
    }

    /// One client, awaited; Stop cancels it. `onLine` sees every stdout line.
    private func runScript(_ session: SFTPSession, _ commands: [SFTPCommand], path: String? = nil,
                           onLine: @escaping (String) -> Void = { _ in }) async -> Result<[String], RemoteError> {
        if stopping { return .failure(.cancelled) }
        return await withCheckedContinuation { continuation in
            current = session.run(commands, path: path, onLine: onLine) { result in
                continuation.resume(returning: result)
            }
        }
    }

    /// Runs `commands` one after another, going on after a failed one. Returns which succeeded.
    private func runEach(_ session: SFTPSession, _ commands: [SFTPCommand]) async throws -> [Bool] {
        var done = Array(repeating: false, count: commands.count)
        var start = 0
        while start < commands.count {
            var lines: [String] = []
            let result = await runScript(session, Array(commands[start...])) { lines.append($0) }
            switch result {
            case .success:
                for index in start..<commands.count { done[index] = true }
                return done
            case .failure(let error):
                if error == .cancelled || stopping { throw TransferError.stopped }
                let echoed = TransferScript.echoedCount(lines)
                guard echoed > 0 else { throw failure(error, path: nil, connection: session.connection.id) }
                for index in start..<(start + echoed - 1) { done[index] = true }
                start += echoed
            }
        }
        return done
    }

    // MARK: Walk

    private func walk(_ request: Request, session: SFTPSession) async throws -> (items: [WalkedItem], skipped: Int) {
        switch request.direction {
        case .upload:
            let sources = request.localSources
            return await Task.detached { TransferWalk.local(sources) }.value
        case .download:
            var children: [String: [Entry]] = [:]
            var level = request.remoteSources.filter { $0.kind == .folder }.compactMap { RemoteURL.ref(of: $0.url) }
            while !level.isEmpty {
                var next: [RemoteRef] = []
                for chunk in stride(from: 0, to: level.count, by: 100).map({ Array(level[$0..<min($0 + 100, level.count)]) }) {
                    let result = await runScript(session, chunk.map { .ls($0.path) }, path: chunk.first?.path)
                    switch result {
                    case .failure(let error): throw failure(error, path: chunk.first?.path, connection: session.connection.id)
                    case .success(let lines):
                        let listed = TransferWalk.level(lines, folders: chunk, now: Date(), calendar: .current)
                        for (folder, entries) in zip(chunk, listed) {
                            children[folder.path] = entries
                            next += entries.filter { $0.kind == .folder }.compactMap { RemoteURL.ref(of: $0.url) }
                        }
                    }
                }
                level = next
            }
            return (TransferWalk.remoteItems(tops: request.remoteSources, children: children), 0)
        }
    }

    // MARK: Destination

    /// What is at each destination path: the disk for a download; listings of the destination folder and of every
    /// folder a merge goes into for an upload.
    private func destinationFacts(_ request: Request, items: [WalkedItem], destination: String,
                                  session: SFTPSession) async throws -> @Sendable (String) -> ExistingFacts? {
        switch request.direction {
        case .download:
            return { path in
                var st = stat()
                guard lstat(path, &st) == 0 else { return nil }
                let modified = Date(timeIntervalSince1970: Double(st.st_mtimespec.tv_sec))
                return ExistingFacts(isFolder: st.st_mode & S_IFMT == S_IFDIR, size: Int64(st.st_size), modified: modified)
            }
        case .upload:
            var known: [String: ExistingFacts] = [:]
            var listed = Set<String>()
            func add(_ folder: String, _ lines: [String]) {
                listed.insert(folder)
                let ref = RemoteRef(connection: session.connection.id, path: folder)
                for entry in TransferWalk.level(lines, folders: [ref], now: Date(), calendar: .current).first ?? [] {
                    known[TransferPath.join(folder, entry.name)] = ExistingFacts(
                        isFolder: entry.kind == .folder, size: entry.size, modified: entry.modified,
                        precision: entry.modifiedPrecision)
                }
            }
            let first = await runScript(session, [.ls(destination)], path: destination)
            switch first {
            case .failure(let error): throw failure(error, path: destination, connection: session.connection.id)
            case .success(let lines): add(destination, lines)
            }
            for level in TransferPlanner.mergeFolders(items: items, destination: destination) {
                let folders = level.filter { known[$0]?.isFolder == true && !listed.contains($0) }
                guard !folders.isEmpty else { continue }
                for folder in folders {
                    let result = await runScript(session, [.ls(folder)], path: folder)
                    switch result {
                    case .failure(let error): throw failure(error, path: folder, connection: session.connection.id)
                    case .success(let lines): add(folder, lines)
                    }
                }
            }
            let facts = known
            return { facts[$0] }
        }
    }

    // MARK: Questions (FR-083)

    /// Every question before anything is written. Nil: Stop.
    private func ask(_ clashes: [TransferClash], request: Request, window: NSWindow) async -> [Int: ClashChoice]? {
        var answers: [Int: ClashChoice] = [:]
        var forAll: ClashChoice?
        for (position, clash) in clashes.enumerated() {
            if let forAll {
                answers[clash.index] = forAll == .replace && !clash.canReplace ? .skip : forAll
                continue
            }
            let remaining = clashes.count - position - 1
            let host = (background ? nil : sheet?.panel) ?? window
            if let activity { activities?.setWaiting(activity, true) }
            defer { if let activity { activities?.setWaiting(activity, false) } }
            let answer: (ClashChoice?, Bool) = await withCheckedContinuation { continuation in
                let prompt = TransferClashPrompt(clash, direction: request.direction, connection: request.connection.name,
                                                 localFolder: request.localFolder.path(percentEncoded: false),
                                                 others: remaining)
                prompt.present(on: host) { continuation.resume(returning: ($0, $1)) }
            }
            guard let choice = answer.0, !stopping else { return nil }
            answers[clash.index] = choice
            if answer.1 { forAll = choice }
        }
        return answers
    }

    // MARK: Executing

    private func execute(_ plan: TransferPlan, request: Request, session: SFTPSession,
                         summary: inout CopySummary) async throws -> Int {
        let id = session.connection.id
        let capabilities = session.capabilities ?? ServerCapabilities()
        var kept = 0
        // Folders first (parents before contents).
        let newFolders = plan.folders.filter { !$0.merged }
        switch plan.direction {
        case .upload:
            if !newFolders.isEmpty {
                let result = await runScript(session, TransferScript.makeFolders(plan.folders))
                if case .failure(let error) = result { throw failure(error, path: newFolders.first?.target, connection: id) }
            }
        case .download:
            for folder in newFolders {
                do {
                    try FileManager.default.createDirectory(atPath: folder.target, withIntermediateDirectories: false)
                } catch {
                    var isFolder: ObjCBool = false
                    guard FileManager.default.fileExists(atPath: folder.target, isDirectory: &isFolder), isFolder.boolValue
                    else { throw TransferError.message(RemoteText.message(.failed(folder.target), connections.context(id))) }
                }
            }
        }
        summary.foldersCopied = plan.folders.count

        for batch in TransferScript.batches(plan.files) {
            if stopping { throw TransferError.stopped }
            switch plan.direction {
            case .upload: kept += try await uploadBatch(batch, plan: plan, session: session, capabilities: capabilities, summary: &summary)
            case .download: kept += try await downloadBatch(batch, plan: plan, session: session, summary: &summary)
            }
        }

        // Folder permissions after their contents.
        if plan.options.keepPermissions {
            let modes = newFolders.compactMap { folder in folder.item.mode.map { (folder.target, $0 & 0o7777) } }
            switch plan.direction {
            case .upload:
                if !modes.isEmpty { _ = try await runEach(session, modes.map { .chmod($0.1, $0.0) }) }
            case .download:
                for (path, mode) in modes { chmod(path, mode_t(mode)) }
            }
        }

        // FR-085: a move removes the source folders that are empty now, deepest first.
        if plan.options.move {
            progress.phase = .removing
            draw()
            let folders = plan.folders.map(\.item).sorted { $0.relative.count > $1.relative.count }
            switch plan.direction {
            case .upload:
                // A folder that still holds something (a kept or skipped item) stays: rmdir refuses it.
                for folder in folders { rmdir(folder.source) }
            case .download:
                if !folders.isEmpty { _ = try await runEach(session, folders.map { .rmdir($0.source) }) }
            }
        }
        return kept
    }

    private func tag() -> String { ConnectionManager.randomTag(6) }

    /// Upload: to temporary names with a size check, then the real names (FR-035), then a move's local removals.
    private func uploadBatch(_ batch: [PlannedFile], plan: TransferPlan, session: SFTPSession,
                             capabilities: ServerCapabilities, summary: inout CopySummary) async throws -> Int {
        let id = session.connection.id
        let temps = batch.map { RemoteTempName.make(for: $0.target, tag: tag()) }
        var startedCount = 0
        let doneBefore = progress.bytesDone
        let result = await runScript(session, TransferScript.uploadPut(batch, temps: temps, keepDates: plan.options.keepDates),
                                     path: batch.first?.target) { [weak self] line in
            guard let self, TransferScript.startedFiles(line) else { return }
            if startedCount > 0 { self.progress.bytesDone += max(batch[startedCount - 1].item.size ?? 0, 0) }
            if startedCount < batch.count { self.progress.currentName = batch[startedCount].item.name }
            startedCount += 1
            self.draw()
        }
        let lines: [String]
        switch result {
        case .success(let output): lines = output
        case .failure(let error):
            await cleanUpRemote(temps, session: session)
            throw failure(error, path: batch.first?.target, connection: id)
        }
        let sizes = TransferScript.listedSizes(lines, now: Date(), calendar: .current)
        for (index, file) in batch.enumerated() {
            let listed = index < sizes.count ? sizes[index]?.size : nil
            if let expected = file.item.size, listed != expected {
                await cleanUpRemote(temps, session: session)
                throw TransferError.message(RemoteText.sizeMismatch(file.item.name))
            }
        }
        // The real names: the commands of each file, in one client; a failed rename means the name was taken
        // after planning (`rename -l` never replaces).
        let perFile = TransferScript.uploadLand(batch, temps: temps, capabilities: capabilities,
                                                keepPermissions: plan.options.keepPermissions)
        var echoed: [String] = []
        let landing = await runScript(session, perFile.flatMap { $0 }, path: batch.first?.target) { echoed.append($0) }
        var landed = batch.count
        if case .failure(let error) = landing {
            let count = TransferScript.echoedCount(echoed)
            var commands = 0
            landed = 0
            for (index, commandsOfFile) in perFile.enumerated() {
                commands += commandsOfFile.count
                if commands >= count { landed = index; break }
            }
            await cleanUpRemote(Array(temps[landed...]), session: session)
            if error == .cancelled || stopping || count == 0 { throw failure(error, path: nil, connection: id) }
            summary.filesCopied += landed
            progress.filesDone += landed
            throw TransferError.message(RemoteText.appeared(batch[landed].item.name))
        }
        summary.filesCopied += landed
        progress.filesDone += landed
        progress.bytesDone = doneBefore + batch.reduce(0) { $0 + max($1.item.size ?? 0, 0) }
        summary.bytesWritten = progress.bytesDone
        draw()
        var kept = 0
        if plan.options.move {
            for file in batch {
                if LocalLanding.isUnchanged(file.item), unlink(file.item.source) == 0 { continue }
                kept += 1
            }
        }
        return kept
    }

    /// Download: to local temporary names, then each takes its real name after its size check (FR-034), then a
    /// move's server removals after their listing still matches (FR-085).
    private func downloadBatch(_ batch: [PlannedFile], plan: TransferPlan, session: SFTPSession,
                               summary: inout CopySummary) async throws -> Int {
        let id = session.connection.id
        let temps = batch.map { RemoteTempName.make(for: $0.target, tag: tag()) }
        var startedCount = 0
        let doneBefore = progress.bytesDone
        var completedBytes = doneBefore
        var lines: [String] = []
        let result = await runScript(session, TransferScript.download(batch, temps: temps, keepDates: plan.options.keepDates),
                                     path: batch.first?.item.source) { [weak self] line in
            lines.append(line)
            guard let self, TransferScript.startedFiles(line) else { return }
            if startedCount > 0 { completedBytes += max(batch[startedCount - 1].item.size ?? 0, 0) }
            if startedCount < batch.count {
                self.progress.currentName = batch[startedCount].item.name
                let base = completedBytes
                self.growth = FileGrowthWatch(path: temps[startedCount]) { [weak self] size in
                    guard let self else { return }
                    self.progress.bytesDone = base + size
                    self.draw(coalesced: true)
                }
            }
            startedCount += 1
            self.progress.bytesDone = completedBytes
            self.draw()
        }
        growth = nil
        // Files echoed before the failing one are complete.
        var complete = batch.count
        var thrown: TransferError?
        if case .failure(let error) = result {
            complete = max(TransferScript.echoedCount(lines) - 1, 0)
            thrown = failure(error, path: batch[min(complete, batch.count - 1)].item.source, connection: id)
        }
        var landedFiles: [PlannedFile] = []
        let mode = LocalLanding.defaultFileMode
        for (index, file) in batch.enumerated() {
            guard index < complete else {
                unlink(temps[index])
                continue
            }
            switch LocalLanding.land(temp: temps[index], final: file.target, expectedSize: file.item.size, replace: file.replace) {
            case .landed:
                landedFiles.append(file)
                if plan.options.keepPermissions, let bits = file.item.mode { chmod(file.target, mode_t(bits & 0o7777)) }
                else if !plan.options.keepPermissions { chmod(file.target, mode) }
            case .sizeMismatch:
                thrown = thrown ?? .message(RemoteText.sizeMismatch(file.item.name))
                complete = index
            case .appeared:
                thrown = thrown ?? .message(RemoteText.appeared(file.item.name))
                complete = index
            case .failed:
                thrown = thrown ?? .message(RemoteText.message(.failed(file.target), connections.context(id)))
                complete = index
            }
        }
        summary.filesCopied += landedFiles.count
        progress.filesDone += landedFiles.count
        progress.bytesDone = doneBefore + landedFiles.reduce(0) { $0 + max($1.item.size ?? 0, 0) }
        summary.bytesWritten = progress.bytesDone
        draw()
        var kept = 0
        if plan.options.move, !landedFiles.isEmpty, !stopping {
            // The originals still as listed at the start: `ls -lna` each, then `rm` those that match.
            var stampLines: [String] = []
            let check = await runScript(session, landedFiles.map { .ignoringErrors(.lsItem($0.item.source)) }) { stampLines.append($0) }
            if case .failure(let error) = check, error == .cancelled || stopping { throw TransferError.stopped }
            let stamps = TransferScript.listedSizes(stampLines, now: Date(), calendar: .current)
            var removable: [PlannedFile] = []
            for (index, file) in landedFiles.enumerated() {
                guard index < stamps.count, let stamp = stamps[index], let modified = file.item.modified,
                      stamp.matches(RemoteFileStamp(size: file.item.size ?? stamp.size, modified: modified,
                                                    precision: file.item.precision))
                else { kept += 1; continue }
                removable.append(file)
            }
            if !removable.isEmpty {
                let removed = try await runEach(session, removable.map { .rm($0.item.source) })
                kept += removed.filter { !$0 }.count
            }
        }
        if let thrown { throw thrown }
        return kept
    }

    /// Removes temporary files left on the server by a stopped or failed upload (when the connection still works).
    private func cleanUpRemote(_ temps: [String], session: SFTPSession) async {
        guard !temps.isEmpty, session.state.isConnected else { return }
        let wasStopping = stopping
        stopping = false
        _ = await runScript(session, temps.map { .ignoringErrors(.rm($0)) })
        stopping = wasStopping
    }

    // MARK: Progress (FR-081)

    private func draw(coalesced: Bool = false) {
        let now = ContinuousClock.now
        if coalesced, let lastDraw, now - lastDraw < .milliseconds(100) { return }
        lastDraw = now
        var rate: String?
        if let started, let figures = progress.rate(elapsed: Double((now - started).components.seconds)
                                                      + Double((now - started).components.attoseconds) / 1e18) {
            rate = RemoteText.rateLine(perSecond: figures.perSecond, secondsLeft: figures.secondsLeft)
        }
        // 049 FR-022: the activity line replaces the old background notice.
        if !background { sheet?.update(progress, rate: rate) }
        if let activity, progress.phase != .preparing {
            var text = "\(sheetTitle) · \(RemoteText.progressCounts(progress))"
            if let rate { text += " · \(rate)" }
            let fraction = progress.bytesTotal > 0 ? Double(progress.bytesDone) / Double(progress.bytesTotal)
                : (progress.filesTotal > 0 ? Double(progress.filesDone) / Double(progress.filesTotal) : nil)
            activities?.update(activity, text: text, fraction: .some(fraction))
        }
    }

    private var sheetDirection: TransferDirection = .upload

    private func goToBackground() {
        background = true
        sheet?.close()
        if let activity {
            activities?.setOpen(activity) { [weak self] in self?.bringBack() }
        }
        draw()
    }

    /// 049 FR-002: a click on the line puts the sheet back.
    private func bringBack() {
        guard background, let sheet, let window = sheetWindow, window.attachedSheet == nil else { return }
        background = false
        if let activity { activities?.setOpen(activity, nil) }
        sheet.present(on: window)
        draw()
    }

    /// Tests: In Background on the sheet.
    func pressBackground() { goToBackground() }

    private func closeSheet() {
        growth = nil
        sheet?.close()
        sheet = nil
    }

    // MARK: Ending

    private func report(_ ending: Ending, summary: CopySummary, kept: Int, move: Bool, window: NSWindow, pane: PaneModel) {
        var text = CopyText.summary(summary, moving: move)
        if kept > 0 { text += "\n" + RemoteText.keptOriginals(kept) }
        switch ending {
        case .done:
            pane.showNotice(text)
            if kept > 0 { alert(MoveText.keptTitle, text, window: window) }
        case .stopped:
            pane.showNotice(text)
            alert(move ? MoveText.cancelledTitle : CopyText.cancelledTitle, text, window: window)
        case .failed(let reason):
            pane.showNotice(reason)
            alert(reason, text, window: window)
        }
    }

    private func alert(_ title: String, _ text: String, window: NSWindow) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.addButton(withTitle: L10n.tr("common.ok"))
        alert.setTips()
        alert.beginSheetModal(for: window)
    }

    // MARK: - F6 within one connection (FR-037)

    /// Renames `entries` into `folder` on the same server (`rename -l`; Replace for a file uses the replacing
    /// rename; a folder onto a folder is refused).
    func moveOnServer(_ entries: [Entry], to folder: RemoteRef, connection: Connection, window: NSWindow,
                      sourcePane: PaneModel, finished: @escaping (Outcome) -> Void) {
        guard !isBusy else { return sourcePane.showNotice(RemoteText.transferBusy) }
        guard let session = connections.connectedSession(connection.id) else {
            return sourcePane.showNotice(RemoteText.message(.connectionLost, connections.context(connection.id)))
        }
        let folders = entries.filter { $0.kind == .folder }.count
        let alert = NSAlert()
        alert.messageText = CopyText.dialogTitle(files: entries.count - folders, folders: folders, verb: .move)
        alert.informativeText = L10n.tr("sftp.copy.toRemote", connections.headerText(folder) ?? folder.path)
        alert.addButton(withTitle: L10n.tr("keys.move"))
        let cancel = alert.addButton(withTitle: L10n.tr("common.cancel"))
        cancel.keyEquivalent = "\u{1b}"
        alert.setTips(L10n.tr("tip.server.move"))
        isBusy = true
        alert.beginSheetModal(for: window) { [weak self] response in
            MainActor.assumeIsolated {
                guard let self else { return }
                guard response == .alertFirstButtonReturn else {
                    self.isBusy = false
                    return
                }
                Task { @MainActor in
                    self.activeConnection = connection.id
                    defer { self.activeConnection = nil }
                    let outcome = await self.renameOnServer(entries, to: folder, session: session, connection: connection,
                                                            window: window, pane: sourcePane)
                    self.isBusy = false
                    finished(outcome)
                }
            }
        }
    }

    private func renameOnServer(_ entries: [Entry], to folder: RemoteRef, session: SFTPSession, connection: Connection,
                                window: NSWindow, pane: PaneModel) async -> Outcome {
        stopping = false
        var outcome = Outcome()
        let hold = UserToken()
        session.retain(hold)
        defer { session.release(hold) }
        var existing: [String: Entry] = [:]
        if case .success(let lines) = await runScript(session, [.ls(folder.path)], path: folder.path) {
            for entry in TransferWalk.level(lines, folders: [folder], now: Date(), calendar: .current).first ?? [] {
                existing[entry.name] = entry
            }
        }
        let posix = session.capabilities?.posixRename ?? false
        var moved = 0
        var forAll: ClashChoice?
        for (position, entry) in entries.enumerated() {
            guard let source = RemoteURL.ref(of: entry.url) else { continue }
            var name = entry.name
            var replace = false
            if let there = existing[name] {
                if entry.kind == .folder && there.kind == .folder {
                    pane.showNotice(L10n.tr("sftp.move.noMerge"))
                    continue
                }
                let item = TransferWalk.remote(entry, relative: [entry.name])!
                let facts = ExistingFacts(isFolder: there.kind == .folder, size: there.size, modified: there.modified,
                                          precision: there.modifiedPrecision)
                let target = RemotePath.appending(name, to: folder.path)
                let taken = Set(existing.keys.map { RemotePath.appending($0, to: folder.path) })
                var n = 1
                while taken.contains(RemotePath.appending(KeepBothName.make(name, number: n, isFolder: entry.kind == .folder), to: folder.path)) { n += 1 }
                let clash = TransferClash(index: position, target: target, existing: facts, incoming: item,
                                          keepBothName: KeepBothName.make(name, number: n, isFolder: entry.kind == .folder))
                var choice = forAll
                if choice == nil {
                    let answer: (ClashChoice?, Bool) = await withCheckedContinuation { continuation in
                        TransferClashPrompt(clash, direction: .upload, connection: connection.name, localFolder: "",
                                            others: entries.count - position - 1)
                            .present(on: window) { continuation.resume(returning: ($0, $1)) }
                    }
                    guard let picked = answer.0 else { break }
                    choice = picked
                    if answer.1 { forAll = picked }
                }
                switch choice {
                case .skip?: continue
                case .replace? where clash.canReplace: replace = true
                default: name = clash.keepBothName
                }
            }
            let target = RemotePath.appending(name, to: folder.path)
            let commands: [SFTPCommand] = replace && !posix ? [.rm(target), .rename(source.path, target, replace: false)]
                : [.rename(source.path, target, replace: replace)]
            let result = await runScript(session, commands, path: source.path)
            if case .failure(let error) = result {
                pane.showNotice(error == .exists(target) ? RemoteText.appeared(name)
                    : RemoteText.message(error, connections.context(connection.id, path: source.path)))
                break
            }
            existing[name] = entry
            moved += 1
            outcome.finishedNames.append(entry.name)
            if outcome.landedName == nil { outcome.landedName = name }
        }
        var summary = CopySummary()
        summary.filesCopied = moved
        if moved > 0 { pane.showNotice(CopyText.summary(summary, moving: true)) }
        return outcome
    }
}

/// Follows a file that grows (a download's temporary file): a vnode source on its folder until it exists, then
/// on the file; each event reads its size. Events only, no timer.
@MainActor
final class FileGrowthWatch {
    private var folderSource: DispatchSourceFileSystemObject?
    private var fileSource: DispatchSourceFileSystemObject?
    private let path: String
    private let onSize: (Int64) -> Void

    init(path: String, onSize: @escaping (Int64) -> Void) {
        self.path = path
        self.onSize = onSize
        if !watchFile() { watchFolder() }
    }

    isolated deinit {
        folderSource?.cancel()
        fileSource?.cancel()
    }

    private func watchFolder() {
        let fd = open((path as NSString).deletingLastPathComponent, O_EVTONLY | O_CLOEXEC)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.watchFile() else { return }
                self.folderSource?.cancel()
                self.folderSource = nil
            }
        }
        source.setCancelHandler { close(fd) }
        folderSource = source
        source.resume()
    }

    @discardableResult
    private func watchFile() -> Bool {
        guard fileSource == nil else { return true }
        let fd = open(path, O_EVTONLY | O_CLOEXEC)
        guard fd >= 0 else { return false }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.extend, .write], queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                var st = stat()
                if lstat(self.path, &st) == 0 { self.onSize(Int64(st.st_size)) }
            }
        }
        source.setCancelHandler { close(fd) }
        fileSource = source
        source.resume()
        return true
    }
}
