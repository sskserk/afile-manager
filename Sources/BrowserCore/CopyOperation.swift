import Foundation
import Synchronization

/// One item of a copy run (006 data-model.md `CopyItem`).
public struct CopyItem: Sendable, Equatable {
    /// The item to copy (a file, folder, or link; a link is copied as a link).
    public let source: URL
    /// The full path of the copy: the destination folder plus its final name.
    public let target: URL
    /// A finished count from the dialog, reused so the source is not walked twice.
    public let plan: CopyPlan?

    public init(source: URL, target: URL, plan: CopyPlan? = nil) {
        self.source = source
        self.target = target
        self.plan = plan
    }
}

/// Copy (003) or move (007).
public enum TransferKind: Sendable, Equatable {
    case copy
    case move
}

/// What to copy and how (data-model.md `CopyRequest`). Several items share one run: one progress,
/// one clash policy with its "… all" answers, one summary (006 research R6). A move (007) runs the
/// same engine: a rename per item on one volume, else the copy followed by removing the originals.
public struct CopyRequest: Sendable {
    public let items: [CopyItem]
    public let policy: ConflictPolicy
    /// Same-volume copy-on-write cloning (tests turn it off to exercise byte progress).
    public let allowClone: Bool
    public let kind: TransferKind
    /// Tests only: a move copies then removes even on one volume (no second volume in a temp folder).
    var forceCopyThenRemove = false

    public init(items: [CopyItem], policy: ConflictPolicy = .ask, allowClone: Bool = true, kind: TransferKind = .copy) {
        precondition(!items.isEmpty, "a copy needs at least one item")
        self.items = items
        self.policy = policy
        self.allowClone = allowClone
        self.kind = kind
    }

    /// One item (003).
    public init(source: URL, target: URL, policy: ConflictPolicy = .ask, plan: CopyPlan? = nil,
                allowClone: Bool = true) {
        self.init(items: [CopyItem(source: source, target: target, plan: plan)], policy: policy,
                  allowClone: allowClone)
    }

    /// The first item's source and target (the single-item view).
    public var source: URL { items[0].source }
    public var target: URL { items[0].target }
}

/// One clash put to the user (spec FR-023).
public struct Clash: Sendable, Equatable {
    public let name: String
    public let destination: URL
    public let shape: ClashShape
    public let existing: ItemFacts
    public let incoming: ItemFacts

    /// 050: an extraction's clash goes through the same prompt.
    public init(name: String, destination: URL, shape: ClashShape, existing: ItemFacts, incoming: ItemFacts) {
        self.name = name
        self.destination = destination
        self.shape = shape
        self.existing = existing
        self.incoming = incoming
    }
}

/// Where a copy is, for the progress sheet (data-model.md `CopyProgress`).
public struct CopyProgress: Sendable, Equatable {
    public enum Phase: Sendable, Equatable {
        case scanning, copying, cancelling
        /// A move across volumes, after an item is copied and flushed (007).
        case removingOriginals
    }

    public var phase: Phase
    public var bytesDone: Int64 = 0
    public var bytesTotal: Int64 = 0
    /// Bytes actually written (skips excluded), for the speed.
    public var bytesWritten: Int64 = 0
    public var filesDone = 0
    public var filesTotal = 0
    public var currentName = ""
    /// Time spent working, without time spent waiting for an answer.
    public var elapsed: Duration = .zero

    public init(phase: Phase) {
        self.phase = phase
    }
}

/// What a copy did (data-model.md `CopySummary`).
public struct CopySummary: Sendable, Equatable {
    public var filesCopied = 0
    /// Folders created or merged into.
    public var foldersCopied = 0
    /// Files and links left as they were (clashes skipped, or inside a skipped folder).
    public var skipped = 0
    public var bytesWritten: Int64 = 0
    /// The final name of the first copied item (after a rename), if it reached the destination.
    public var landedName: String?
    /// The items fully done (copied or skipped), in order (006 FR-014: they are deselected).
    public var finishedSources: [URL] = []
    /// A move: what happened to each item, in order (007 research R5).
    public var moveOutcomes: [MoveItemOutcome] = []
    /// A move: originals that were copied but stayed (checks failed, or the system refused).
    public var keptOriginals: [KeptOriginal] = []
    /// A move across volumes: originals removed after their checked copy.
    public var originalsRemoved = 0

    public init() {}
}

/// What a move did to one item (007 data-model.md `MoveItemOutcome`).
public enum MoveItemOutcome: Sendable, Equatable {
    /// At the destination; nothing of it left in the source (skipped contents aside).
    case moved(URL)
    /// The user skipped it; untouched.
    case skipped(URL)
    /// One volume, interrupted: some contents moved, the rest still in the source.
    case partlyMoved(URL)
    /// Across volumes, interrupted while copying: part of it at the destination, every original kept.
    case partlyCopied(URL)
    /// Complete at the destination; this many originals are still in the source.
    case originalsLeft(URL, Int)
    /// Untouched after a cancel or failure.
    case notStarted(URL)
}

/// An original a move copied but did not remove (007 data-model.md `KeptOriginal`).
public struct KeptOriginal: Sendable, Equatable {
    public enum Reason: Sendable, Equatable {
        /// It changed after it was copied.
        case changed
        /// Its copy isn't there or doesn't match it any more.
        case copyMissing
        /// The system refused to remove it (locked, permissions), with its reason.
        case notRemovable(String)
    }

    public let url: URL
    public let reason: Reason
}

/// Test-only faults for a move (007 research R7); the app never sets them.
struct MoveFaults: Sendable {
    /// Pretend the flush failed.
    var failFlush = false
    /// Runs right before each original's checks and removal: `(original, copy)`.
    var beforeRemoving: (@Sendable (URL, URL) -> Void)?
}

/// How a copy ended (data-model.md `CopyOutcome`).
public enum CopyOutcome: Sendable, Equatable {
    case completed(CopySummary)
    case cancelled(CopySummary)
    /// The user chose not to start after the free-space warning; nothing was written.
    case declined
    case failed(CopyFailure, CopySummary)
}

/// The copy's ways of talking to the user. `resolve` and `confirmLowSpace` block the copying
/// thread until answered (research R6).
public struct CopyCallbacks: Sendable {
    public var progress: @Sendable (CopyProgress) -> Void
    public var resolve: @Sendable (Clash) -> ConflictAnswer
    public var confirmLowSpace: @Sendable (_ needed: Int64, _ available: Int64) -> Bool
    public var availableSpace: @Sendable (URL) -> Int64?

    public init(progress: @escaping @Sendable (CopyProgress) -> Void = { _ in },
                resolve: @escaping @Sendable (Clash) -> ConflictAnswer = { _ in .cancel },
                confirmLowSpace: @escaping @Sendable (Int64, Int64) -> Bool = { _, _ in false },
                availableSpace: @escaping @Sendable (URL) -> Int64? = { FileCopier.availableSpace(at: $0) }) {
        self.progress = progress
        self.resolve = resolve
        self.confirmLowSpace = confirmLowSpace
        self.availableSpace = availableSpace
    }
}

/// One copy (spec FR-031–FR-041). `run` blocks; call it off the main thread. `cancel` may be
/// called from any thread and stops the copy at the next file or data block.
public final class CopyOperation: Sendable {
    public let request: CopyRequest
    let faults: MoveFaults
    private let cancelFlag = Atomic<Bool>(false)

    public init(_ request: CopyRequest) {
        self.request = request
        faults = MoveFaults()
    }

    init(_ request: CopyRequest, faults: MoveFaults) {
        self.request = request
        self.faults = faults
    }

    public func cancel() {
        cancelFlag.store(true, ordering: .relaxed)
    }

    public var isCancelled: Bool {
        cancelFlag.load(ordering: .relaxed)
    }

    public func run(_ callbacks: CopyCallbacks) -> CopyOutcome {
        CopyRun(operation: self, callbacks: callbacks).execute()
    }
}

/// The state of one run; lives on the copying thread.
private final class CopyRun {
    let operation: CopyOperation
    let request: CopyRequest
    let callbacks: CopyCallbacks
    var rules: ConflictRules
    /// The item being copied now.
    var current: CopyItem
    var isFirstItem = true
    var summary = CopySummary()
    var progress = CopyProgress(phase: .scanning)
    let clock = ContinuousClock()
    let start: ContinuousClock.Instant
    var waited: Duration = .zero
    var lastReport: ContinuousClock.Instant
    /// Source folder (relative path) → where its contents go.
    var folderMap: [String: URL] = [:]
    /// Folders this copy created, in creation order, for their metadata at the end.
    var created: [(source: URL, destination: URL)] = []

    // A move (007).
    /// Where the item being moved is, for the report after a cancel or failure.
    enum ItemStage {
        case idle
        case renaming(movedAny: Bool)
        case copying(wroteAny: Bool)
        case removing(removed: Int, total: Int)
    }
    var stage = ItemStage.idle
    /// Across volumes: the originals this item copied, and what the flush covers.
    var ledger: [LedgerEntry] = []
    var landedFolders: [URL] = []
    var written: [URL] = []
    var touchedFolders: [URL] = []
    var isMoving: Bool { request.kind == .move }

    struct Stop: Error {}

    init(operation: CopyOperation, callbacks: CopyCallbacks) {
        self.operation = operation
        request = operation.request
        self.callbacks = callbacks
        current = operation.request.items[0]
        rules = ConflictRules(policy: operation.request.policy)
        start = clock.now
        lastReport = start
    }

    func execute() -> CopyOutcome {
        do {
            let plans = try makePlans()
            try preflight(plans)
            if !confirmSpace(plans) { return .declined }
            for (index, (item, plan)) in zip(request.items, plans).enumerated() {
                current = item
                isFirstItem = index == 0
                folderMap = [:]
                if isMoving {
                    summary.moveOutcomes.append(try move(item, plan))
                } else {
                    try copy(plan)
                }
                summary.finishedSources.append(item.source)
            }
            for folder in created.reversed() {
                FileCopier.applyFolderMetadata(from: folder.source, to: folder.destination)
            }
            report(force: true)
            return .completed(summary)
        } catch is Stop {
            return cancelled()
        } catch is CopyScanner.Cancelled {
            return cancelled()
        } catch is FileCopier.Cancelled {
            return cancelled()
        } catch let failure as CopyFailure {
            closeMoveOutcomes()
            return .failed(failure, summary)
        } catch {
            closeMoveOutcomes()
            return .failed(CopyFailure(.other, path: current.source.path, reason: "\(error)"), summary)
        }
    }

    private func cancelled() -> CopyOutcome {
        closeMoveOutcomes()
        progress.phase = .cancelling
        report(force: true)
        return .cancelled(summary)
    }

    /// A move that stopped: the item in progress gets its partial outcome, the rest `notStarted`.
    private func closeMoveOutcomes() {
        guard isMoving else { return }
        let done = summary.moveOutcomes.count
        guard done < request.items.count else { return }
        let source = request.items[done].source
        switch stage {
        case .idle, .renaming(movedAny: false), .copying(wroteAny: false):
            summary.moveOutcomes.append(.notStarted(source))
        case .renaming(movedAny: true):
            summary.moveOutcomes.append(.partlyMoved(source))
        case .copying(wroteAny: true):
            summary.moveOutcomes.append(.partlyCopied(source))
        case .removing(let removed, let total):
            summary.moveOutcomes.append(.originalsLeft(source, total - removed))
        }
        for item in request.items.dropFirst(done + 1) {
            summary.moveOutcomes.append(.notStarted(item.source))
        }
    }

    // MARK: - Steps

    /// One plan per item, counted one after another (the dialog's plans are reused).
    private func makePlans() throws -> [CopyPlan] {
        report(force: true)
        var plans: [CopyPlan] = []
        var done = ScanTotals()
        for item in request.items {
            current = item
            let base = done
            let plan = try item.plan ?? CopyScanner.scan(
                item.source, isCancelled: { [operation] in operation.isCancelled },
                progress: { [weak self] totals in
                    self?.scanned(ScanTotals(bytes: base.bytes + totals.bytes, files: base.files + totals.files,
                                             folders: base.folders + totals.folders))
                })
            plans.append(plan)
            done.bytes += plan.totalBytes
            done.files += plan.fileCount
            done.folders += plan.folderCount
        }
        progress.bytesTotal = done.bytes
        progress.filesTotal = done.files
        return plans
    }

    private func scanned(_ totals: ScanTotals) {
        progress.bytesTotal = totals.bytes
        progress.filesTotal = totals.files
        report(force: false)
    }

    private func preflight(_ plans: [CopyPlan]) throws {
        try checkCancel()
        for (item, plan) in zip(request.items, plans)
            where plan.root?.kind == .folder && FileCopier.lands(inside: item.source, target: item.target) {
            throw CopyFailure(.intoItself, path: item.target.path)
        }
    }

    private func confirmSpace(_ plans: [CopyPlan]) -> Bool {
        let folder = request.target.deletingLastPathComponent()
        // A move on one volume writes no data; only the items that will be copied count.
        let total = zip(request.items, plans).reduce(Int64(0)) { sum, pair in
            if isMoving, !request.forceCopyThenRemove, FileMover.sameDevice(pair.0.source, folder) { return sum }
            return sum + pair.1.totalBytes
        }
        guard total > 0, let free = callbacks.availableSpace(folder), total > free else { return true }
        return waiting { callbacks.confirmLowSpace(total, free) }
    }

    private func copy(_ plan: CopyPlan) throws {
        try checkCancel()
        let targetFolder = current.target.deletingLastPathComponent()
        try FileCopier.makeParents(targetFolder)
        progress.phase = .copying
        report(force: true)
        for item in plan.items {
            try checkCancel()
            let folder: URL
            let name: String
            if let parent = item.parentPath {
                guard let mapped = folderMap[parent] else {
                    // Inside a folder that was skipped.
                    if !item.kind.isFolder { skip(item) }
                    continue
                }
                folder = mapped
                name = item.name
            } else {
                folder = targetFolder
                name = current.target.lastPathComponent
            }
            let source = item.relativePath.isEmpty
                ? current.source : current.source.appending(path: item.relativePath, directoryHint: .notDirectory)
            progress.currentName = item.name
            if item.kind.isFolder {
                try copyFolder(item, from: source, into: folder, named: name)
            } else {
                try copyLeaf(item, from: source, into: folder, named: name)
            }
        }
    }

    private func copyFolder(_ item: PlanItem, from source: URL, into folder: URL, named name: String) throws {
        var destination = folder.appending(path: name, directoryHint: .isDirectory)
        while true {
            guard let existing = FileCopier.facts(at: destination) else {
                guard try FileCopier.makeFolder(at: destination, like: source) else { continue } // appeared: decide again
                created.append((source, destination))
                if isMoving {
                    touchedFolders.append(folder)
                    stage = .copying(wroteAny: true)
                }
                landed(item, destination)
                return
            }
            if existing.kind == .folder {
                // Folder meets folder: merge; the existing folder keeps its own metadata.
                landed(item, destination)
                return
            }
            switch try decide(.crossKind, name: name, destination: destination, existing: existing, incoming: item.facts) {
            case .skip:
                if item.relativePath.isEmpty, isFirstItem { summary.landedName = destination.lastPathComponent }
                return // its contents are skipped as they come
            case .rename:
                destination = UniqueName.firstFree(for: name, isFolder: true, in: folder)
            case .overwrite:
                preconditionFailure("a folder never replaces a non-folder")
            }
        }
    }

    private func landed(_ item: PlanItem, _ destination: URL) {
        folderMap[item.relativePath] = destination
        if isMoving {
            // Only folders that reached the destination are emptied and removed afterwards.
            let source = item.relativePath.isEmpty
                ? current.source : current.source.appending(path: item.relativePath, directoryHint: .isDirectory)
            landedFolders.append(source)
        }
        summary.foldersCopied += 1
        if item.relativePath.isEmpty, isFirstItem { summary.landedName = destination.lastPathComponent }
    }

    private func copyLeaf(_ item: PlanItem, from source: URL, into folder: URL, named name: String) throws {
        // A move stamps the original before reading it, so a change during the copy keeps it (007 R3).
        let stamp = isMoving ? FileMover.stamp(source) : nil
        var destination = folder.appending(path: name, directoryHint: .notDirectory)
        let base = progress.bytesDone
        var staged: FileCopier.Staged?
        defer { if let staged { FileCopier.removeTemp(staged.temp) } }
        var replacing = false
        while true {
            if !replacing, let existing = FileCopier.facts(at: destination) {
                if FileCopier.identity(destination) == FileCopier.identity(source) {
                    // The same item reached by another path: never written onto itself (FR-027).
                    skip(item, at: destination, base: base)
                    return
                }
                let shape = ClashShape.of(incoming: item.kind, existing: existing.kind) ?? .crossKind
                switch try decide(shape, name: destination.lastPathComponent, destination: destination,
                                  existing: existing, incoming: item.facts) {
                case .skip:
                    skip(item, at: destination, base: base)
                    return
                case .rename:
                    destination = UniqueName.firstFree(for: name, isFolder: false, in: folder)
                    continue
                case .overwrite:
                    replacing = true
                }
            }
            if staged == nil { staged = try stage(item, from: source, into: folder, named: name, base: base) }
            guard let ready = staged else { return }
            if try FileCopier.land(ready, at: destination, replacing: replacing) {
                staged = nil
                if isMoving {
                    if let stamp { ledger.append(LedgerEntry(original: source, copy: destination, stamp: stamp)) }
                    written.append(destination)
                    touchedFolders.append(folder)
                    stage = .copying(wroteAny: true)
                }
                summary.filesCopied += 1
                summary.bytesWritten += item.size
                progress.bytesWritten += item.size
                advance(past: item, base: base)
                if item.relativePath.isEmpty, isFirstItem { summary.landedName = destination.lastPathComponent }
                return
            }
            // Something appeared at the name since the decision: decide again (FR-028).
        }
    }

    private func stage(_ item: PlanItem, from source: URL, into folder: URL, named name: String,
                       base: Int64) throws -> FileCopier.Staged {
        try FileCopier.stage(source, in: folder, finalName: name, allowClone: request.allowClone) { [self] copied in
            if operation.isCancelled { return false }
            progress.bytesDone = base + min(copied, item.size)
            report(force: false)
            return true
        }
    }

    /// One file or link done (copied or skipped): its bytes count fully, from where it started.
    private func advance(past item: PlanItem, base: Int64) {
        progress.filesDone += 1
        progress.bytesDone = min(progress.bytesTotal, base + item.size)
        report(force: false)
    }

    private func skip(_ item: PlanItem, at destination: URL? = nil, base: Int64? = nil) {
        summary.skipped += 1
        if item.relativePath.isEmpty, isFirstItem, let destination { summary.landedName = destination.lastPathComponent }
        advance(past: item, base: base ?? progress.bytesDone)
    }

    // MARK: - Move (007)

    /// Moves one item: a rename on one volume (research R1, R4), else the copy above followed by
    /// the flush, the checks and the removal of exactly the originals it copied (R2, R3).
    private func move(_ item: CopyItem, _ plan: CopyPlan) throws -> MoveItemOutcome {
        try checkCancel()
        let folder = item.target.deletingLastPathComponent()
        try FileCopier.makeParents(folder)
        progress.phase = .copying
        report(force: true)
        if !request.forceCopyThenRemove, FileMover.sameDevice(item.source, folder) {
            stage = .renaming(movedAny: false)
            let counts = Self.counts(plan)
            let result = try renameEntry(item.source, into: folder, named: item.target.lastPathComponent,
                                         relative: "", counts: counts, isRoot: true)
            switch result {
            case .moved: stage = .idle; return .moved(item.source)
            case .skipped: stage = .idle; return .skipped(item.source)
            case .partly: stage = .idle; return .partlyMoved(item.source)
            case .crossDevice: break // another volume after all: copy, then remove
            }
        }
        return try moveByCopy(item, plan)
    }

    enum RenameOutcome { case moved, skipped, partly, crossDevice }

    /// Files and bytes under each relative path of a plan (an item and its contents), for progress.
    static func counts(_ plan: CopyPlan) -> [String: (files: Int, bytes: Int64)] {
        var counts: [String: (files: Int, bytes: Int64)] = [:]
        for item in plan.items where !item.kind.isFolder {
            var path: String? = item.relativePath
            while let current = path {
                counts[current, default: (0, 0)].files += 1
                counts[current, default: (0, 0)].bytes += item.size
                if current.isEmpty { break }
                path = current.lastIndex(of: "/").map { String(current[..<$0]) } ?? ""
            }
        }
        return counts
    }

    /// Renames one entry into `folder` with 003's clash rules; a folder meeting a folder merges.
    private func renameEntry(_ source: URL, into folder: URL, named name: String, relative: String,
                             counts: [String: (files: Int, bytes: Int64)], isRoot: Bool) throws -> RenameOutcome {
        guard let incoming = FileCopier.facts(at: source) else {
            throw CopyFailure(.sourceGone, path: source.path, reason: String(cString: strerror(ENOENT)))
        }
        let isFolder = incoming.kind == .folder
        var destination = folder.appending(path: name, directoryHint: isFolder ? .isDirectory : .notDirectory)
        progress.currentName = name
        while true {
            try checkCancel()
            if let existing = FileCopier.facts(at: destination) {
                if FileCopier.identity(destination) == FileCopier.identity(source) {
                    // The same item: only a letter-case change is a move (FR rename in place).
                    guard destination.lastPathComponent != source.lastPathComponent else {
                        skipped(relative, counts, destination: destination, isRoot: isRoot)
                        return .skipped
                    }
                    guard try FileMover.renameReplacing(source, destination) == .done else { return .crossDevice }
                    renamed(relative, counts, destination: destination, isFolder: isFolder, isRoot: isRoot)
                    return .moved
                }
                if isFolder, existing.kind == .folder {
                    return try merge(source, into: destination, relative: relative, counts: counts, isRoot: isRoot)
                }
                let shape = ClashShape.of(incoming: incoming.kind, existing: existing.kind) ?? .crossKind
                switch try decide(shape, name: destination.lastPathComponent, destination: destination,
                                  existing: existing, incoming: incoming) {
                case .skip:
                    skipped(relative, counts, destination: destination, isRoot: isRoot)
                    return .skipped
                case .rename:
                    destination = UniqueName.firstFree(for: name, isFolder: isFolder, in: folder)
                    continue
                case .overwrite:
                    // A file or link over a file or link, replaced in one step (the user's choice).
                    guard try FileMover.renameReplacing(source, destination) == .done else { return .crossDevice }
                    renamed(relative, counts, destination: destination, isFolder: false, isRoot: isRoot)
                    return .moved
                }
            }
            switch try FileMover.renameNoReplace(source, destination) {
            case .done:
                renamed(relative, counts, destination: destination, isFolder: isFolder, isRoot: isRoot)
                return .moved
            case .occupied:
                continue // appeared since the check: decide again (FR-028)
            case .crossDevice:
                return .crossDevice
            }
        }
    }

    /// Folder into an existing folder on one volume: each child moved in, then the emptied source
    /// folder removed (only if empty: skipped or newly appeared contents keep it).
    private func merge(_ source: URL, into destination: URL, relative: String,
                       counts: [String: (files: Int, bytes: Int64)], isRoot: Bool) throws -> RenameOutcome {
        summary.foldersCopied += 1
        if isRoot, isFirstItem { summary.landedName = destination.lastPathComponent }
        var complete = true
        for child in try FileCopier.childNames(of: source) {
            try checkCancel()
            let childRelative = relative.isEmpty ? child : relative + "/" + child
            let childSource = source.appending(path: child, directoryHint: .notDirectory)
            switch try renameEntry(childSource, into: destination, named: child, relative: childRelative,
                                   counts: counts, isRoot: false) {
            case .moved: break
            case .skipped, .partly: complete = false
            case .crossDevice:
                // A mount point inside the folder: leave it where it is, say why.
                throw CopyFailure(.other, path: childSource.path, reason: String(cString: strerror(EXDEV)))
            }
        }
        if complete { complete = FileMover.removeEmptyFolder(source) }
        return complete ? .moved : .partly
    }

    private func renamed(_ relative: String, _ counts: [String: (files: Int, bytes: Int64)], destination: URL,
                         isFolder: Bool, isRoot: Bool) {
        let count = counts[relative] ?? (isFolder ? (0, 0) : (1, 0))
        summary.filesCopied += count.files
        if isFolder { summary.foldersCopied += 1 }
        progress.filesDone += count.files
        progress.bytesDone = min(progress.bytesTotal, progress.bytesDone + count.bytes)
        if isRoot, isFirstItem { summary.landedName = destination.lastPathComponent }
        stage = .renaming(movedAny: true)
        report(force: false)
    }

    private func skipped(_ relative: String, _ counts: [String: (files: Int, bytes: Int64)], destination: URL,
                         isRoot: Bool) {
        let count = counts[relative] ?? (1, 0)
        summary.skipped += max(count.files, 1)
        progress.filesDone += count.files
        progress.bytesDone = min(progress.bytesTotal, progress.bytesDone + count.bytes)
        if isRoot, isFirstItem { summary.landedName = destination.lastPathComponent }
        report(force: false)
    }

    /// Across volumes: 003's copy, then flush, then each copied original checked and removed.
    private func moveByCopy(_ item: CopyItem, _ plan: CopyPlan) throws -> MoveItemOutcome {
        ledger = []
        landedFolders = []
        written = []
        touchedFolders = []
        stage = .copying(wroteAny: false)
        let createdBefore = created.count
        try copy(plan)
        // Created folders get their metadata now, while their originals still exist.
        for folder in created[createdBefore...].reversed() {
            FileCopier.applyFolderMetadata(from: folder.source, to: folder.destination)
        }
        created.removeSubrange(createdBefore...)
        if ledger.isEmpty, landedFolders.isEmpty {
            stage = .idle
            return .skipped(item.source) // nothing reached the destination: the user skipped it
        }
        // Flushed to the drive before anything is removed (research R3 (2)).
        // The drive flush goes through the folder holding the item (an item may be a link).
        let barrier = item.target.deletingLastPathComponent()
        stage = .removing(removed: 0, total: ledger.count)
        guard !operation.faults.failFlush,
              FileMover.flush(files: written, folders: touchedFolders, barrier: barrier) else {
            throw CopyFailure(.notDurable, path: item.target.deletingLastPathComponent().path)
        }
        progress.phase = .removingOriginals
        report(force: true)
        var removed = 0
        for entry in ledger {
            try checkCancel()
            operation.faults.beforeRemoving?(entry.original, entry.copy)
            try checkCancel()
            progress.currentName = entry.original.lastPathComponent
            if !FileMover.copyMatches(entry.copy, entry.stamp) {
                summary.keptOriginals.append(KeptOriginal(url: entry.original, reason: .copyMissing))
            } else if !FileMover.originalUnchanged(entry.original, entry.stamp) {
                summary.keptOriginals.append(KeptOriginal(url: entry.original, reason: .changed))
            } else if let reason = FileMover.removeOriginal(entry.original) {
                summary.keptOriginals.append(KeptOriginal(url: entry.original, reason: .notRemovable(reason)))
            } else {
                removed += 1
                summary.originalsRemoved += 1
            }
            stage = .removing(removed: removed, total: ledger.count)
            report(force: false)
        }
        // Folders only when empty, deepest first: anything left or new in them keeps them.
        for folder in landedFolders.sorted(by: { $0.pathComponents.count > $1.pathComponents.count }) {
            FileMover.removeEmptyFolder(folder)
        }
        stage = .idle
        let left = ledger.count - removed
        return left > 0 ? .originalsLeft(item.source, left) : .moved(item.source)
    }

    // MARK: - Decisions

    private func decide(_ shape: ClashShape, name: String, destination: URL,
                        existing: ItemFacts, incoming: ItemFacts) throws -> Resolution {
        switch rules.decide(shape: shape, existing: existing, incoming: incoming) {
        case .resolved(let resolution):
            return resolution
        case .ask:
            report(force: true)
            let clash = Clash(name: name, destination: destination, shape: shape, existing: existing, incoming: incoming)
            let answer = waiting { callbacks.resolve(clash) }
            guard let resolution = rules.apply(answer, shape: shape, existing: existing, incoming: incoming) else {
                operation.cancel()
                throw Stop()
            }
            try checkCancel()
            return resolution
        }
    }

    /// Runs a blocking question and keeps its time out of the speed.
    private func waiting<T>(_ body: () -> T) -> T {
        let began = clock.now
        let result = body()
        waited += clock.now - began
        return result
    }

    private func checkCancel() throws {
        if operation.isCancelled { throw Stop() }
    }

    // MARK: - Progress

    /// At phase changes and the end (`force`), otherwise at most every 100 ms (research R7).
    private func report(force: Bool) {
        let now = clock.now
        guard force || now - lastReport >= .milliseconds(100) else { return }
        lastReport = now
        progress.elapsed = now - start - waited
        callbacks.progress(progress)
    }
}
