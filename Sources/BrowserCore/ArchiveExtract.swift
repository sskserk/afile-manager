import Foundation

// 050 FR-020–FR-026, FR-110–FR-113 (plan `ExtractPlan`, `SafeExtract`): what to extract where, and the writer that
// never leaves the chosen folder: `..` and absolute paths are put inside it, links are made as links and never
// followed, device files are skipped, a likely bomb pauses and asks, the quarantine mark is carried over.

/// FR-021 "Names that exist".
public enum ExistingRule: String, CaseIterable, Sendable, Codable {
    case ask, skip, keepBoth, replaceOlder

    public var label: String {
        switch self {
        case .ask: ArchiveText.existingAsk
        case .skip: ArchiveText.existingSkip
        case .keepBoth: ArchiveText.existingKeepBoth
        case .replaceOlder: ArchiveText.existingReplaceOlder
        }
    }

    var policy: ConflictPolicy {
        switch self {
        case .ask: .ask
        case .skip: .skip
        case .keepBoth: .rename
        case .replaceOlder: .overwriteOlder
        }
    }
}

/// One entry to write, and where (relative to the plan's root).
public struct ExtractPick: Sendable, Equatable {
    /// Index into the listing's `items`; nil for a made-up folder.
    public let item: Int?
    public let relative: String
    public let isFolder: Bool

    public init(item: Int?, relative: String, isFolder: Bool) {
        self.item = item
        self.relative = relative
        self.isFolder = isFolder
    }
}

/// FR-021 "Into".
public enum ExtractInto: String, CaseIterable, Sendable, Codable {
    /// A folder named after the archive (skipped when the archive has a single top folder).
    case namedFolder
    case straight
}

/// What one extraction writes (FR-020, FR-021).
public struct ExtractPlan: Sendable {
    public let listing: ArchiveListing
    public let picks: [ExtractPick]
    /// The folder the relative paths go into (the To folder, plus the archive's folder for `namedFolder`).
    public let root: URL
    public var existing: ExistingRule

    public init(listing: ArchiveListing, picks: [ExtractPick], root: URL, existing: ExistingRule) {
        self.listing = listing
        self.picks = picks
        self.root = root.standardizedFileURL
        self.existing = existing
    }

    /// FR-022: "about 5.8 GB, 18,240 items".
    public var expectedSize: Int64 { picks.reduce(0) { $0 + ($1.item.map { listing.items[$0].size } ?? 0) } }
    public var itemCount: Int { picks.count }

    /// The names at the root this plan makes (where the other pane's cursor lands, FR-044).
    public var topNames: [String] {
        var seen = Set<String>()
        return picks.compactMap { pick in
            guard let first = pick.relative.split(separator: "/").first.map(String.init), seen.insert(first).inserted else { return nil }
            return first
        }
    }

    /// F5 in an open archive (FR-020): the chosen rows of `folder` ("" = top) and everything under the folders.
    public static func selection(_ listing: ArchiveListing, folder: String, paths: [String], destination: URL,
                                 keepPaths: Bool = true, existing: ExistingRule = .ask) -> ExtractPlan {
        var picks: [ExtractPick] = []
        var seen = Set<String>()
        func relative(_ path: String) -> String {
            guard keepPaths else { return ArchivePath.lastComponent(path) }
            return folder.isEmpty ? path : String(path.dropFirst(folder.count + 1))
        }
        for path in paths {
            if listing.isFolder(path) {
                if seen.insert(path).inserted, keepPaths {
                    picks.append(ExtractPick(item: listing.items.firstIndex { $0.path == path && $0.isFolder }, relative: relative(path), isFolder: true))
                }
                for index in listing.items(under: path) where seen.insert(listing.items[index].path).inserted {
                    let item = listing.items[index]
                    if !keepPaths, item.isFolder { continue }
                    picks.append(ExtractPick(item: index, relative: relative(item.path), isFolder: item.isFolder))
                }
            } else if let index = listing.items.lastIndex(where: { $0.path == path }), seen.insert(path).inserted {
                picks.append(ExtractPick(item: index, relative: relative(path), isFolder: false))
            }
        }
        return ExtractPlan(listing: listing, picks: picks, root: destination, existing: existing)
    }

    /// ⌥F9's whole archive (FR-021).
    public static func whole(_ listing: ArchiveListing, destination: URL, into: ExtractInto = .namedFolder,
                             keepPaths: Bool = true, existing: ExistingRule = .ask) -> ExtractPlan {
        var root = destination
        if into == .namedFolder, keepPaths, listing.singleTopFolder == nil {
            root = destination.appending(path: folderName(for: listing.archive), directoryHint: .isDirectory)
        }
        var picks: [ExtractPick] = []
        var seen = Set<String>()
        for (index, item) in listing.items.enumerated() where seen.insert(item.path).inserted || !item.isFolder {
            if !keepPaths, item.isFolder { continue }
            picks.append(ExtractPick(item: index, relative: keepPaths ? item.path : item.name, isFolder: item.isFolder))
        }
        return ExtractPlan(listing: listing, picks: picks, root: root, existing: existing)
    }

    /// The folder named after an archive: its name without the archive extensions (`photos.tar.gz` → `photos`).
    public static func folderName(for archive: URL) -> String {
        var name = archive.lastPathComponent
        let lower = name.lowercased()
        for suffix in [".tar.gz", ".tar.xz", ".tar.zst", ".tar.bz2", ".tar.lz4", ".tar.lzma", ".tar.z", ".7z.001"]
            where lower.hasSuffix(suffix) {
            return String(name.dropLast(suffix.count))
        }
        if let dot = name.lastIndex(of: "."), dot != name.startIndex { name = String(name[..<dot]) }
        return name
    }

    /// FR-022: refuses when the target volume has less free space, with the amount missing.
    public func spaceProblem(available: (URL) -> Int64?) -> ArchiveError? {
        let target = PathRules.nearestExistingAncestor(of: root) { PathRules.isExistingFolder($0) }
        guard let free = available(target) else { return nil }
        let needed = expectedSize
        return free < needed ? .noSpace(missing: needed - free) : nil
    }
}

/// The volume's free space for important use (FR-022, FR-062).
public enum FreeSpace {
    public static func available(_ url: URL) -> Int64? {
        let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        if let important = values?.volumeAvailableCapacityForImportantUsage, important > 0 { return important }
        return values?.volumeAvailableCapacity.map(Int64.init)
    }
}

/// What an extraction did (FR-023, FR-025, FR-110).
public struct ExtractReport: Sendable, Equatable {
    public var files = 0
    public var folders = 0
    public var links = 0
    public var skipped = 0
    /// FR-025: damaged entries, each named.
    public var damaged: [ArchiveEntryFailure] = []
    /// FR-110: entries put inside or left out for safety, each named.
    public var unsafe: [ArchiveEntryFailure] = []
    public var bytes: Int64 = 0
    public var stopped = false
    /// The files and folders written at the root (FR-044's landing).
    public var landed: [String] = []
    public var total = 0

    /// Every entry extracted without error (FR-021's "Delete the archive afterwards").
    public var complete: Bool { !stopped && damaged.isEmpty && unsafe.isEmpty }
    public var written: Int { files + links }

    /// The result notice (FR-023, FR-025, FR-115).
    public func text(archive: String, folder: String) -> String {
        if stopped { return ArchiveText.stoppedExtract(done: written, total: total) }
        var parts = [ArchiveText.extracted(files: written, into: folder)]
        if let first = damaged.first {
            parts.append(ArchiveText.entryError(entry: ArchivePath.lastComponent(first.path), archive: archive,
                                                reason: first.error.reason))
            if damaged.count > 1 { parts.append(ArchiveText.testDamaged(damaged: damaged.count, good: written)) }
        }
        if !unsafe.isEmpty {
            parts.append(ArchiveText.skippedUnsafe(unsafe.count) + ": "
                         + unsafe.prefix(3).map { ArchivePath.lastComponent($0.path) }.joined(separator: ", "))
        }
        return parts.joined(separator: " · ")
    }
}

/// The questions an extraction may put to the user, answered on its own (background) thread.
public struct ExtractCallbacks: Sendable {
    public var resolve: @Sendable (Clash) -> ConflictAnswer
    /// FR-113: go on past `written` bytes?
    public var confirmBomb: @Sendable (_ written: Int64) -> Bool
    public var progress: @Sendable (ArchiveProgress) -> Void

    public init(resolve: @escaping @Sendable (Clash) -> ConflictAnswer = { _ in .skip },
                confirmBomb: @escaping @Sendable (Int64) -> Bool = { _ in false },
                progress: @escaping @Sendable (ArchiveProgress) -> Void = { _ in }) {
        self.resolve = resolve
        self.confirmBomb = confirmBomb
        self.progress = progress
    }
}

/// FR-113's threshold: more than `ratio` times the archive's size and more than `minimum` bytes.
public struct BombRule: Sendable, Equatable {
    public var ratio: Int64 = 100
    public var minimum: Int64 = 10 << 30
    public init(ratio: Int64 = 100, minimum: Int64 = 10 << 30) {
        self.ratio = ratio
        self.minimum = minimum
    }
}

/// The writer (plan `SafeExtract`). One per job, used on the job's thread.
final class SafeExtractSink: ArchiveEntrySink {
    let plan: ExtractPlan
    let callbacks: ExtractCallbacks
    let stop: ArchiveStop
    let bomb: BombRule
    var report = ExtractReport()
    var rules: ConflictRules
    private var picksByItem: [Int: ExtractPick] = [:]
    private var quarantine: [UInt8]?
    private let archiveSize: Int64
    private var bombAsked = false
    private var fd: Int32 = -1
    private var tempPath: String?
    private var finalURL: URL?
    private var current: ArchiveItem?
    private var extras: [(name: String, value: [UInt8])] = []
    /// Folders made, deepest first at the end, for their dates.
    private var folderDates: [(String, Date)] = []
    /// Inner path → where it was written (hard links).
    private var writtenPaths: [String: String] = [:]
    var cancelled = false

    init(plan: ExtractPlan, callbacks: ExtractCallbacks, stop: ArchiveStop, bomb: BombRule) {
        self.plan = plan
        self.callbacks = callbacks
        self.stop = stop
        self.bomb = bomb
        rules = ConflictRules(policy: plan.existing.policy)
        for pick in plan.picks { if let item = pick.item { picksByItem[plan.listing.items[item].index] = pick } }
        quarantine = Quarantine.read(plan.listing.archive)
        archiveSize = (try? FileManager.default.attributesOfItem(atPath: plan.listing.archive.path)[.size] as? Int64) ?? 0
        report.total = plan.picks.filter { !$0.isFolder }.count
    }

    /// Makes the root and the made-up folders the plan names.
    func prepare() throws(ArchiveError) {
        guard Self.makeFolders(plan.root.path) else { throw .io(ArchiveText.writeFailed) }
        for pick in plan.picks where pick.isFolder && pick.item == nil {
            if case .failure = ensureFolder(pick.relative) {}
        }
    }

    /// `mkdir -p` that refuses to go through a link (FR-110).
    static func makeFolders(_ path: String) -> Bool {
        var info = stat()
        if lstat(path, &info) == 0 { return info.st_mode & S_IFMT == S_IFDIR }
        let parent = (path as NSString).deletingLastPathComponent
        guard parent != path, makeFolders(parent) else { return false }
        return mkdir(path, 0o755) == 0 || errno == EEXIST
    }

    enum FolderResult { case ok(String), failure(ArchiveError) }

    /// Makes `relative` (a folder) under the root, never following a link on the way.
    func ensureFolder(_ relative: String) -> FolderResult {
        var path = plan.root.path
        for part in relative.split(separator: "/") {
            path += "/" + part
            var info = stat()
            if lstat(path, &info) == 0 {
                if info.st_mode & S_IFMT == S_IFLNK { return .failure(.refused(ArchiveText.linkOutside)) }
                if info.st_mode & S_IFMT != S_IFDIR { return .failure(.refused(ArchiveText.unsafePath)) }
                continue
            }
            if mkdir(path, 0o755) != 0, errno != EEXIST { return .failure(.io(String(cString: strerror(errno)))) }
            if relative.split(separator: "/").count == 1 || !relative.contains("/") { noteLanded(String(part)) }
        }
        return .ok(path)
    }

    private func noteLanded(_ name: String) {
        if !report.landed.contains(name) { report.landed.append(name) }
    }

    private func facts(atPath path: String) -> ItemFacts? {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        let kind: ItemKind = info.st_mode & S_IFMT == S_IFDIR ? .folder : info.st_mode & S_IFMT == S_IFLNK ? .link : .file
        return ItemFacts(kind: kind, size: Int64(info.st_size),
                         modified: Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec)))
    }

    /// Where the entry goes after the names-that-exist rule; nil to skip it.
    private func destination(for item: ArchiveItem, relative: String) -> String? {
        let folder = ArchivePath.parent(relative)
        let parentPath: String
        switch ensureFolder(folder) {
        case .ok(let p): parentPath = folder.isEmpty ? plan.root.path : p
        case .failure(let e):
            report.unsafe.append(ArchiveEntryFailure(path: item.path, error: e))
            return nil
        }
        let name = ArchivePath.lastComponent(relative)
        let path = parentPath + "/" + name
        let incomingKind: ItemKind = item.isLink ? .link : .file
        let incoming = ItemFacts(kind: incomingKind, size: item.size, modified: item.modified)
        guard let existing = facts(atPath: path) else { return path }
        let shape = ClashShape.of(incoming: incomingKind, existing: existing.kind) ?? .crossKind
        var resolution: Resolution
        switch rules.decide(shape: shape, existing: existing, incoming: incoming) {
        case .resolved(let r): resolution = r
        case .ask:
            let clash = Clash(name: name, destination: URL(filePath: path), shape: shape, existing: existing, incoming: incoming)
            let answer = callbacks.resolve(clash)
            guard let r = rules.apply(answer, shape: shape, existing: existing, incoming: incoming) else {
                cancelled = true
                stop.stop()
                return nil
            }
            resolution = r
        }
        if existing.kind == .folder, resolution == .overwrite { resolution = .skip }
        switch resolution {
        case .skip:
            report.skipped += 1
            return nil
        case .overwrite:
            return path
        case .rename:
            return UniqueName.firstFree(for: name, isFolder: false, in: URL(filePath: parentPath, directoryHint: .isDirectory)).path
        }
    }

    func begin(_ item: ArchiveItem, extras: [(name: String, value: [UInt8])]) -> Bool {
        guard let pick = picksByItem[item.index], !stop.isStopped else { return false }
        if item.isSpecial {
            report.unsafe.append(ArchiveEntryFailure(path: item.path, error: .refused(ArchiveText.deviceSkipped)))
            return false
        }
        if item.wasUnsafe { report.unsafe.append(ArchiveEntryFailure(path: item.path, error: .refused(ArchiveText.unsafePath))) }
        if item.isFolder {
            switch ensureFolder(pick.relative) {
            case .ok(let path):
                report.folders += 1
                if let date = item.modified { folderDates.append((path, date)) }
                if let perm = item.permissions { chmod(path, mode_t(perm & 0o777 | 0o700)) }
                if !pick.relative.contains("/") { noteLanded(pick.relative) }
            case .failure(let e):
                report.unsafe.append(ArchiveEntryFailure(path: item.path, error: e))
            }
            return false
        }
        guard let path = destination(for: item, relative: pick.relative) else { return false }
        if !pick.relative.contains("/") { noteLanded(ArchivePath.lastComponent(path)) }
        if item.isLink || item.isHardlink {
            return makeLink(item, at: path)
        }
        // Into a hidden temporary file beside it, moved into place when complete (a stop leaves no half file).
        let folder = (path as NSString).deletingLastPathComponent
        let temp = folder + "/.afm-extract-" + UUID().uuidString.prefix(8)
        fd = open(temp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else {
            report.damaged.append(ArchiveEntryFailure(path: item.path, error: .io(String(cString: strerror(errno)))))
            return false
        }
        tempPath = temp
        finalURL = URL(filePath: path)
        current = item
        self.extras = extras
        return true
    }

    /// FR-110: links are made as links, never followed; a hard link points at a file this job wrote.
    private func makeLink(_ item: ArchiveItem, at path: String) -> Bool {
        unlink(path)
        if item.isHardlink {
            guard let target = item.linkTarget, let source = writtenPaths[target], link(source, path) == 0 else {
                report.skipped += 1
                return false
            }
        } else {
            guard let target = item.linkTarget, symlink(target, path) == 0 else {
                report.damaged.append(ArchiveEntryFailure(path: item.path, error: .io(String(cString: strerror(errno)))))
                return false
            }
            if let date = item.modified {
                var times = [timespec(tv_sec: Int(date.timeIntervalSince1970), tv_nsec: 0),
                             timespec(tv_sec: Int(date.timeIntervalSince1970), tv_nsec: 0)]
                utimensat(AT_FDCWD, path, &times, AT_SYMLINK_NOFOLLOW)
            }
        }
        report.links += 1
        writtenPaths[item.path] = path
        return false
    }

    func write(_ bytes: UnsafeRawBufferPointer, at offset: Int64) -> Bool {
        guard fd >= 0 else { return true }
        var done = 0
        while done < bytes.count {
            let n = pwrite(fd, bytes.baseAddress! + done, bytes.count - done, off_t(offset) + off_t(done))
            if n < 0 {
                if errno == EINTR { continue }
                writeError = .io(String(cString: strerror(errno)))
                return false
            }
            done += n
        }
        report.bytes += Int64(bytes.count)
        // FR-113: far beyond the archive's size: pause and ask once.
        if !bombAsked, report.bytes > bomb.minimum, report.bytes > archiveSize * bomb.ratio {
            bombAsked = true
            if !callbacks.confirmBomb(report.bytes) {
                cancelled = true
                stop.stop()
                return false
            }
        }
        return !stop.isStopped
    }

    private var writeError: ArchiveError?

    func end(_ item: ArchiveItem, error: ArchiveError?) {
        guard let temp = tempPath, let final = finalURL, current?.index == item.index else {
            if let error, error != .stopped, !item.isFolder, picksByItem[item.index] != nil, !item.isLink {
                report.damaged.append(ArchiveEntryFailure(path: item.path, error: error))
            }
            return
        }
        let failure = writeError ?? error
        writeError = nil
        defer {
            if fd >= 0 { close(fd) }
            fd = -1
            tempPath = nil
            finalURL = nil
            current = nil
        }
        if let failure {
            unlink(temp)
            if failure == .stopped { report.stopped = true } else { report.damaged.append(ArchiveEntryFailure(path: item.path, error: failure)) }
            return
        }
        // Permissions (no set-id bits), date, extended attributes, then the quarantine mark (FR-045, FR-111).
        if let perm = item.permissions { fchmod(fd, mode_t(perm & 0o777)) } else { fchmod(fd, 0o644) }
        for (name, value) in extras where name != Quarantine.name {
            _ = value.withUnsafeBytes { fsetxattr(fd, name, $0.baseAddress, $0.count, 0, 0) }
        }
        if let quarantine { _ = quarantine.withUnsafeBytes { fsetxattr(fd, Quarantine.name, $0.baseAddress, $0.count, 0, 0) } }
        if let date = item.modified {
            let t = date.timeIntervalSince1970
            var times = [timespec(tv_sec: Int(t), tv_nsec: Int((t - t.rounded(.down)) * 1e9)),
                         timespec(tv_sec: Int(t), tv_nsec: Int((t - t.rounded(.down)) * 1e9))]
            futimens(fd, &times)
        }
        close(fd)
        fd = -1
        if rename(temp, final.path) != 0 {
            unlink(temp)
            report.damaged.append(ArchiveEntryFailure(path: item.path, error: .io(String(cString: strerror(errno)))))
            return
        }
        report.files += 1
        writtenPaths[item.path] = final.path
        callbacks.progress(ArchiveProgress())
    }

    /// After the job: folder dates (deepest first) and the quarantine mark on folders; a half file is removed.
    func finish() {
        if let temp = tempPath { unlink(temp); tempPath = nil }
        if fd >= 0 { close(fd); fd = -1 }
        for (path, date) in folderDates.sorted(by: { $0.0.count > $1.0.count }) {
            var times = [timespec(tv_sec: Int(date.timeIntervalSince1970), tv_nsec: 0),
                         timespec(tv_sec: Int(date.timeIntervalSince1970), tv_nsec: 0)]
            utimensat(AT_FDCWD, path, &times, AT_SYMLINK_NOFOLLOW)
        }
    }
}

/// FR-111: macOS's quarantine mark, copied from a downloaded archive to what comes out of it.
public enum Quarantine {
    public static let name = "com.apple.quarantine"

    public static func read(_ url: URL) -> [UInt8]? {
        let size = getxattr(url.path, name, nil, 0, 0, 0)
        guard size > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        let got = buffer.withUnsafeMutableBytes { getxattr(url.path, name, $0.baseAddress, size, 0, 0) }
        return got > 0 ? Array(buffer.prefix(got)) : nil
    }
}

/// The extraction job (FR-020–FR-026).
public enum ArchiveExtractor {
    /// Writes `plan` and reports what happened. Throws only for what stops the whole job before anything is written
    /// (a wrong password, an unreadable archive, no room); damaged entries and unsafe paths are in the report.
    public static func run(_ plan: ExtractPlan, password: ArchiveSecret?, stop: ArchiveStop = ArchiveStop(),
                           callbacks: ExtractCallbacks = ExtractCallbacks(), bomb: BombRule = BombRule(),
                           available: (URL) -> Int64? = FreeSpace.available) throws(ArchiveError) -> ExtractReport {
        if let problem = plan.spaceProblem(available: available) { throw problem }
        if plan.listing.isProtected, let password, !ArchiveReader.passwordWorks(plan.listing, password: password) {
            throw .wrongPassword
        }
        if plan.listing.isProtected, password == nil, plan.picks.contains(where: { $0.item.map { plan.listing.items[$0].encrypted } ?? false }) {
            throw .needsPassword
        }
        let sink = SafeExtractSink(plan: plan, callbacks: callbacks, stop: stop, bomb: bomb)
        try sink.prepare()
        let indices = plan.picks.compactMap(\.item)
        do {
            try ArchiveReader.extract(plan.listing, indices: indices, password: password, stop: stop,
                                      progress: callbacks.progress, sink: sink)
        } catch {
            sink.finish()
            if error == .stopped || sink.cancelled {
                sink.report.stopped = true
                return sink.report
            }
            if error == .wrongPassword || error == .needsPassword, sink.report.files == 0 { throw error }
            sink.report.damaged.append(ArchiveEntryFailure(path: plan.listing.archive.lastPathComponent, error: error))
            return sink.report
        }
        sink.finish()
        if sink.cancelled { sink.report.stopped = true }
        return sink.report
    }
}
