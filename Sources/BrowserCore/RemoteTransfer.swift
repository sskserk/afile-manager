import Foundation

// 030 US2: copy and move between this Mac and a server (research R11; spec FR-080–FR-085). Pure rules: the
// walk results, the plan with its clash questions, temporary names, the `sftp` scripts and the local landing.
// The app runs the scripts over a connection and asks the questions; nothing here touches the network.

/// Which way the files go.
public enum TransferDirection: Sendable, Equatable {
    /// This Mac → server.
    case upload
    /// Server → this Mac.
    case download
}

/// The dialog's "If exists" choice (FR-080).
public enum ExistsPolicy: Sendable, Equatable, CaseIterable {
    case ask, replace, replaceIfNewer, skip
}

/// The dialog's choices.
public struct TransferOptions: Sendable, Equatable {
    public var exists: ExistsPolicy
    public var keepDates: Bool
    public var keepPermissions: Bool
    /// F6: each source is removed after its copy arrived (FR-085).
    public var move: Bool
    /// FR-109 (file promises): every clash at the destination takes a Keep both name (FR-084), folders included
    /// (no merge), whatever `exists` says; nothing is asked and nothing is replaced.
    public var keepBothAlways: Bool

    public init(exists: ExistsPolicy = .ask, keepDates: Bool = true, keepPermissions: Bool = true, move: Bool = false,
                keepBothAlways: Bool = false) {
        self.exists = exists
        self.keepDates = keepDates
        self.keepPermissions = keepPermissions
        self.move = move
        self.keepBothAlways = keepBothAlways
    }
}

/// Joins a name to a folder path (local and server paths alike: absolute, `/`-separated).
public enum TransferPath {
    public static func join(_ folder: String, _ name: String) -> String {
        folder == "/" ? "/" + name : (folder.hasSuffix("/") ? folder + name : folder + "/" + name)
    }

    public static func parent(_ path: String) -> String {
        guard let slash = path.lastIndex(of: "/") else { return "/" }
        return slash == path.startIndex ? "/" : String(path[..<slash])
    }

    public static func name(_ path: String) -> String {
        guard let slash = path.lastIndex(of: "/") else { return path }
        return String(path[path.index(after: slash)...])
    }
}

/// One item found by walking the sources (a file, or a folder whose contents follow it).
public struct WalkedItem: Sendable, Equatable {
    /// Its full path on its own side.
    public let source: String
    /// The names from the selected item down to this one (`["site", "css", "a.css"]`).
    public let relative: [String]
    public let isFolder: Bool
    /// A file's size; nil when not known (a server link: what it points to is learned only by `get`).
    public let size: Int64?
    public let modified: Date?
    public let precision: DatePrecision
    /// `rwx` bits (the low 12 bits), when known.
    public let mode: UInt16?

    public init(source: String, relative: [String], isFolder: Bool, size: Int64?, modified: Date?,
                precision: DatePrecision = .exact, mode: UInt16? = nil) {
        self.source = source
        self.relative = relative
        self.isFolder = isFolder
        self.size = size
        self.modified = modified
        self.precision = precision
        self.mode = mode
    }

    public var name: String { relative.last ?? "" }
}

/// What is at a destination path already.
public struct ExistingFacts: Sendable, Equatable {
    public let isFolder: Bool
    public let size: Int64?
    public let modified: Date?
    public let precision: DatePrecision

    public init(isFolder: Bool, size: Int64?, modified: Date?, precision: DatePrecision = .exact) {
        self.isFolder = isFolder
        self.size = size
        self.modified = modified
        self.precision = precision
    }
}

/// One "already exists" question (FR-083).
public struct TransferClash: Sendable, Equatable {
    /// The item's index in the walk.
    public let index: Int
    public let target: String
    public let existing: ExistingFacts
    public let incoming: WalkedItem
    /// The name Keep both gives it (FR-084).
    public let keepBothName: String

    public init(index: Int, target: String, existing: ExistingFacts, incoming: WalkedItem, keepBothName: String) {
        self.index = index
        self.target = target
        self.existing = existing
        self.incoming = incoming
        self.keepBothName = keepBothName
    }

    /// A file and a folder never replace each other.
    public var canReplace: Bool { !existing.isFolder && !incoming.isFolder }
    public var name: String { TransferPath.name(target) }
}

/// An answer to a clash.
public enum ClashChoice: Sendable, Equatable {
    case replace, keepBoth, skip
}

/// A folder to create (or merged into) at the destination.
public struct PlannedFolder: Sendable, Equatable {
    public let item: WalkedItem
    public let target: String
    /// It exists already (folder meets folder): nothing to create.
    public let merged: Bool
}

/// A file to copy.
public struct PlannedFile: Sendable, Equatable {
    public let item: WalkedItem
    public let target: String
    /// Replace was chosen for it: the existing file is replaced, only then.
    public let replace: Bool
}

/// What a transfer will do (data-model.md `RemoteTransferPlan`).
public struct TransferPlan: Sendable, Equatable {
    public let direction: TransferDirection
    public let options: TransferOptions
    /// Parents before their contents.
    public var folders: [PlannedFolder] = []
    public var files: [PlannedFile] = []
    /// Files and folders not copied (skipped clashes and everything inside a skipped folder).
    public var skippedFiles = 0
    public var skippedFolders = 0
    /// The sources of the selected items whose whole tree is planned (a move may remove them).
    public var completeTops: Set<String> = []

    public var totalBytes: Int64 { files.reduce(0) { $0 + max($1.item.size ?? 0, 0) } }

    /// The name the first selected item (of `items`, in walk order) has at the destination: the destination
    /// pane's cursor goes there (FR-041). A file inside a selected folder never counts: it isn't in that list.
    public func landedName(_ items: [WalkedItem]) -> String? {
        for top in items where top.relative.count == 1 {
            if let file = files.first(where: { $0.item.source == top.source }) { return TransferPath.name(file.target) }
            if let folder = folders.first(where: { $0.item.source == top.source }) { return TransferPath.name(folder.target) }
        }
        return nil
    }
}

/// Builds the plan: targets, merges, clashes and their answers, Keep both names (FR-083, FR-084).
public struct TransferPlanner: Sendable {
    public let direction: TransferDirection
    public let items: [WalkedItem]
    public let destination: String
    public let options: TransferOptions
    private let existing: @Sendable (String) -> ExistingFacts?
    private let calendar: Calendar

    /// `existing(path)`: what is at a destination path now (nil: nothing). For a server destination the app
    /// answers from listings of the destination folder and of every folder a merge goes into
    /// (`mergeFolders`).
    public init(direction: TransferDirection, items: [WalkedItem], destination: String, options: TransferOptions,
                calendar: Calendar = .current, existing: @escaping @Sendable (String) -> ExistingFacts?) {
        self.direction = direction
        self.items = items
        self.destination = destination
        self.options = options
        self.existing = existing
        self.calendar = calendar
    }

    /// The default target of an item (no Keep both renames).
    public func defaultTarget(_ item: WalkedItem) -> String {
        item.relative.reduce(destination) { TransferPath.join($0, $1) }
    }

    /// Every destination folder a source folder lands on, by depth (1 = directly in the destination); the app
    /// lists those that exist, level by level, before asking `clashes`.
    public static func mergeFolders(items: [WalkedItem], destination: String) -> [[String]] {
        var levels: [[String]] = []
        for item in items where item.isFolder {
            let depth = item.relative.count
            while levels.count < depth { levels.append([]) }
            levels[depth - 1].append(item.relative.reduce(destination) { TransferPath.join($0, $1) })
        }
        return levels
    }

    /// Whether `incoming` is later than `existing`, at the coarser of their precisions (day for old server dates).
    public static func isNewer(_ incoming: (Date?, DatePrecision), than existing: (Date?, DatePrecision),
                               calendar: Calendar = .current) -> Bool {
        guard let new = incoming.0, let old = existing.0 else { return false }
        let component: Calendar.Component = (incoming.1 == .day || existing.1 == .day) ? .day
            : (incoming.1 == .minute || existing.1 == .minute) ? .minute : .second
        return calendar.compare(new, to: old, toGranularity: component) == .orderedDescending
    }

    /// The questions to ask, in walk order: every clash the policy doesn't settle, but none inside a folder that
    /// clashes with a file (that folder is skipped or kept apart as a whole).
    public func clashes() -> [TransferClash] {
        var result: [TransferClash] = []
        var blocked: [[String]] = []
        var taken = Set<String>()
        for (index, item) in items.enumerated() {
            if blocked.contains(where: { item.relative.starts(with: $0) && item.relative.count > $0.count }) { continue }
            let target = defaultTarget(item)
            guard let facts = existing(target) else { continue }
            if item.isFolder && facts.isFolder && !options.keepBothAlways { continue }
            if item.isFolder { blocked.append(item.relative) }
            if policyAnswer(item: item, facts: facts) != nil { continue }
            let keep = keepBothName(for: target, isFolder: item.isFolder, taken: taken)
            taken.insert(TransferPath.join(TransferPath.parent(target), keep))
            result.append(TransferClash(index: index, target: target, existing: facts, incoming: item, keepBothName: keep))
        }
        return result
    }

    /// The answer the dialog's policy gives without asking; nil for Ask.
    func policyAnswer(item: WalkedItem, facts: ExistingFacts) -> ClashChoice? {
        let sameKind = !item.isFolder && !facts.isFolder
        if options.keepBothAlways { return .keepBoth }
        switch options.exists {
        case .ask: return nil
        case .skip: return .skip
        case .replace: return sameKind ? .replace : .skip
        case .replaceIfNewer:
            guard sameKind else { return .skip }
            return Self.isNewer((item.modified, item.precision), than: (facts.modified, facts.precision),
                                calendar: calendar) ? .replace : .skip
        }
    }

    /// `name (1).ext` (folders `name (1)`) with the smallest number free at the destination and among `taken`.
    public func keepBothName(for target: String, isFolder: Bool, taken: Set<String>) -> String {
        let folder = TransferPath.parent(target)
        let name = TransferPath.name(target)
        var n = 1
        while true {
            let candidate = KeepBothName.make(name, number: n, isFolder: isFolder)
            let path = TransferPath.join(folder, candidate)
            if existing(path) == nil, !taken.contains(path) { return candidate }
            n += 1
        }
    }

    /// The plan with the answers to `clashes()` by item index (a clash without an answer is skipped).
    public func plan(answers: [Int: ClashChoice]) -> TransferPlan {
        var plan = TransferPlan(direction: direction, options: options)
        // The names the questions announced ("Keep both saves it as …").
        let announced = Dictionary(uniqueKeysWithValues: clashes().map { ($0.index, $0.keepBothName) })
        var taken = Set(announced.map { index, name in TransferPath.join(TransferPath.parent(defaultTarget(items[index])), name) })
        // Source relative path → its target folder path, for children of renamed folders.
        var folderTargets: [[String]: String] = [:]
        var skippedFolders: [[String]] = []
        var incompleteTops = Set<String>()
        for (index, item) in items.enumerated() {
            let top = item.relative.first ?? ""
            if skippedFolders.contains(where: { item.relative.starts(with: $0) && item.relative.count > $0.count }) {
                if item.isFolder { plan.skippedFolders += 1 } else { plan.skippedFiles += 1 }
                incompleteTops.insert(top)
                continue
            }
            let parentRelative = Array(item.relative.dropLast())
            let parent = parentRelative.isEmpty ? destination : (folderTargets[parentRelative] ?? defaultTarget(
                WalkedItem(source: "", relative: parentRelative, isFolder: true, size: nil, modified: nil)))
            var target = TransferPath.join(parent, item.name)
            // A folder created by this plan has nothing in it yet.
            let parentIsNew = !parentRelative.isEmpty && plan.folders.contains { $0.target == parent && !$0.merged }
            let facts = parentIsNew ? nil : existing(target)
            var replace = false
            var merged = false
            if let facts {
                if item.isFolder && facts.isFolder && !options.keepBothAlways {
                    merged = true
                } else {
                    let choice = policyAnswer(item: item, facts: facts) ?? answers[index] ?? .skip
                    switch choice {
                    case .skip:
                        if item.isFolder {
                            plan.skippedFolders += 1
                            skippedFolders.append(item.relative)
                        } else {
                            plan.skippedFiles += 1
                        }
                        incompleteTops.insert(top)
                        continue
                    case .replace where !item.isFolder && !facts.isFolder:
                        replace = true
                    case .replace, .keepBoth:
                        let name = announced[index] ?? keepBothName(for: target, isFolder: item.isFolder, taken: taken)
                        target = TransferPath.join(parent, name)
                    }
                }
            }
            taken.insert(target)
            if item.isFolder {
                folderTargets[item.relative] = target
                plan.folders.append(PlannedFolder(item: item, target: target, merged: merged))
            } else {
                plan.files.append(PlannedFile(item: item, target: target, replace: replace))
            }
        }
        for item in items where item.relative.count == 1 && !incompleteTops.contains(item.name) {
            plan.completeTops.insert(item.source)
        }
        return plan
    }
}

/// Keep both names (FR-084).
public enum KeepBothName {
    /// `config.yaml` → `config (1).yaml`; folders and dot names without an extension: `name (1)`.
    public static func make(_ name: String, number: Int, isFolder: Bool) -> String {
        let (base, ext) = split(name, isFolder: isFolder)
        return "\(base) (\(number))\(ext)"
    }

    /// `name (mine).ext` (FR-089).
    public static func mine(_ name: String, label: String) -> String {
        let (base, ext) = split(name, isFolder: false)
        return "\(base) (\(label))\(ext)"
    }

    static func split(_ name: String, isFolder: Bool) -> (String, String) {
        guard !isFolder, let dot = name.lastIndex(of: "."), dot > name.startIndex else { return (name, "") }
        return (String(name[..<dot]), String(name[dot...]))
    }
}

/// Hidden temporary names next to the target: `.<name>.afm-<tag>` within 255 UTF-8 bytes (FR-035).
public enum RemoteTempName {
    public static let marker = ".afm-"

    public static func make(for target: String, tag: String) -> String {
        let folder = TransferPath.parent(target)
        var name = TransferPath.name(target)
        let suffix = marker + tag
        while ("." + name + suffix).utf8.count > 255, !name.isEmpty { name.removeLast() }
        return TransferPath.join(folder, "." + name + suffix)
    }

    public static func isTemporary(_ name: String) -> Bool { name.hasPrefix(".") && name.contains(marker) }
}

/// The `sftp` scripts of a transfer (research R11).
public enum TransferScript {
    /// Folders to create, parents first (`-mkdir`: one that appeared meanwhile is not an error).
    public static func makeFolders(_ folders: [PlannedFolder]) -> [SFTPCommand] {
        folders.filter { !$0.merged }.map { .mkdir($0.target, ignoreExisting: true) }
    }

    /// Upload, step 1: each file to its temporary name, then `ls -lna` of it for the size check.
    public static func uploadPut(_ files: [PlannedFile], temps: [String], keepDates: Bool) -> [SFTPCommand] {
        zip(files, temps).flatMap { file, temp -> [SFTPCommand] in
            [.put(file.item.source, temp, preserve: keepDates), .lsItem(temp)]
        }
    }

    /// Upload, step 2: the checked temporary files take their real names. A new name uses `rename -l`, which
    /// never replaces; Replace uses the replacing rename when the server has posix-rename, else `rm` then
    /// `rename -l`. Permissions off: `chmod 644`.
    public static func uploadLand(_ files: [PlannedFile], temps: [String], capabilities: ServerCapabilities,
                                  keepPermissions: Bool) -> [[SFTPCommand]] {
        zip(files, temps).map { file, temp in
            var commands: [SFTPCommand]
            if file.replace {
                commands = capabilities.posixRename ? [.rename(temp, file.target, replace: true)]
                    : [.rm(file.target), .rename(temp, file.target, replace: false)]
            } else {
                commands = [.rename(temp, file.target, replace: false)]
            }
            if !keepPermissions { commands.append(.chmod(0o644, file.target)) }
            return commands
        }
    }

    /// Download: each file to its local temporary name (`get -p` keeps the dates).
    public static func download(_ files: [PlannedFile], temps: [String], keepDates: Bool) -> [SFTPCommand] {
        zip(files, temps).map { file, temp in .get(file.item.source, temp, preserve: keepDates) }
    }

    /// The sizes of `ls -lna` item sections, in order (nil where a line can't be read).
    public static func listedSizes(_ lines: [String], now: Date, calendar: Calendar) -> [RemoteFileStamp?] {
        SFTPBatch.sections(lines).filter { $0.command.hasPrefix("ls -lna ") }.map { section in
            section.lines.lazy.compactMap { SFTPListingParser.parseItem($0, now: now, calendar: calendar) }.first
        }
    }

    /// How many file commands (`get`/`put`) were echoed: the files started so far.
    public static func startedFiles(_ line: String) -> Bool {
        guard line.hasPrefix(SFTPBatch.echoPrefix) else { return false }
        var command = line.dropFirst(SFTPBatch.echoPrefix.count)
        if command.hasPrefix("-") { command = command.dropFirst() }
        return command.hasPrefix("get ") || command.hasPrefix("put ")
    }

    /// How many commands of a script were echoed (the last one echoed is the one that failed, if it failed).
    public static func echoedCount(_ lines: [String]) -> Int {
        lines.filter { $0.hasPrefix(SFTPBatch.echoPrefix) }.count
    }

    /// Splits files into batches of at most `count` files and `bytes` bytes (a larger file is a batch alone).
    public static func batches(_ files: [PlannedFile], count: Int = 50, bytes: Int64 = 64 << 20) -> [[PlannedFile]] {
        var result: [[PlannedFile]] = []
        var current: [PlannedFile] = []
        var size: Int64 = 0
        for file in files {
            let s = max(file.item.size ?? 0, 0)
            if !current.isEmpty, current.count >= count || size + s > bytes {
                result.append(current)
                current = []
                size = 0
            }
            current.append(file)
            size += s
        }
        if !current.isEmpty { result.append(current) }
        return result
    }
}

/// Walking the sources.
public enum TransferWalk {
    /// The items under the selected local sources: each selected item, then (for a folder) its contents, parents
    /// first. A link to a file is taken as the file it points to; a link to a folder, or a broken link, is left
    /// out and counted.
    public static func local(_ sources: [URL], fileManager: FileManager = .default) -> (items: [WalkedItem], skipped: Int) {
        var items: [WalkedItem] = []
        var skipped = 0
        func visit(_ path: String, relative: [String]) {
            var st = stat()
            guard lstat(path, &st) == 0 else { skipped += 1; return }
            var kind = st.st_mode & S_IFMT
            if kind == S_IFLNK {
                guard stat(path, &st) == 0, st.st_mode & S_IFMT == S_IFREG else { skipped += 1; return }
                kind = S_IFREG
            }
            let modified = Date(timeIntervalSince1970: Double(st.st_mtimespec.tv_sec)
                                + Double(st.st_mtimespec.tv_nsec) / 1e9)
            let mode = UInt16(st.st_mode & 0o7777)
            switch kind {
            case S_IFDIR:
                items.append(WalkedItem(source: path, relative: relative, isFolder: true, size: nil, modified: modified,
                                        mode: mode))
                let names = ((try? fileManager.contentsOfDirectory(atPath: path)) ?? [])
                    .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
                for name in names { visit(TransferPath.join(path, name), relative: relative + [name]) }
            case S_IFREG:
                items.append(WalkedItem(source: path, relative: relative, isFolder: false, size: Int64(st.st_size),
                                        modified: modified, mode: mode))
            default:
                skipped += 1
            }
        }
        for url in sources {
            let path = url.path(percentEncoded: false)
            let clean = path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
            visit(clean, relative: [TransferPath.name(clean)])
        }
        return (items, skipped)
    }

    /// A server item as a walked item.
    public static func remote(_ entry: Entry, relative: [String]) -> WalkedItem? {
        guard let ref = RemoteURL.ref(of: entry.url) else { return nil }
        let isFolder = entry.kind == .folder
        return WalkedItem(source: ref.path, relative: relative, isFolder: isFolder,
                          size: entry.kind == .file ? entry.size : nil, modified: entry.modified,
                          precision: entry.modifiedPrecision, mode: entry.permissions.map { $0 & 0o7777 })
    }

    /// The `ls -lnaf` scripts' output of one level: the entries of each listed folder, in the order listed.
    public static func level(_ lines: [String], folders: [RemoteRef], now: Date, calendar: Calendar) -> [[Entry]] {
        let listings = SFTPBatch.sections(lines).filter { $0.command.hasPrefix("ls ") }
        return folders.enumerated().map { index, folder in
            guard index < listings.count else { return [] }
            return SFTPListingParser.parse(lines: listings[index].lines, folder: folder, now: now, calendar: calendar).entries
        }
    }

    /// The items of a server walk, parents first, from each folder's entries.
    public static func remoteItems(tops: [Entry], children: [String: [Entry]]) -> [WalkedItem] {
        var items: [WalkedItem] = []
        func visit(_ entry: Entry, relative: [String]) {
            guard let item = remote(entry, relative: relative) else { return }
            items.append(item)
            guard item.isFolder else { return }
            let kids = (children[item.source] ?? []).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            for kid in kids { visit(kid, relative: relative + [kid.name]) }
        }
        for top in tops { visit(top, relative: [top.name]) }
        return items
    }
}

/// Giving a downloaded temporary file its real name on this Mac (003's rules: never replace without Replace).
public enum LocalLanding {
    public enum Outcome: Sendable, Equatable {
        case landed
        /// Its size isn't the planned one; the temporary file was removed.
        case sizeMismatch
        /// A file of that name appeared after planning; nothing was replaced, the temporary file was removed.
        case appeared
        case failed(String)
    }

    /// `expectedSize` nil: not checked (a server link).
    public static func land(temp: String, final: String, expectedSize: Int64?, replace: Bool) -> Outcome {
        var st = stat()
        guard lstat(temp, &st) == 0 else { return .failed(String(cString: strerror(errno))) }
        if let expectedSize, Int64(st.st_size) != expectedSize {
            unlink(temp)
            return .sizeMismatch
        }
        let result = replace ? rename(temp, final) : renamex_np(temp, final, UInt32(RENAME_EXCL))
        guard result == 0 else {
            let error = errno
            unlink(temp)
            return error == EEXIST ? .appeared : .failed(String(cString: strerror(error)))
        }
        return .landed
    }

    /// The Mac's mode for a new file (0666 less the umask).
    public static var defaultFileMode: mode_t {
        let mask = umask(0)
        umask(mask)
        return 0o666 & ~mask
    }

    /// Whether a local original is unchanged since the walk (size and modification date), before a move removes it.
    public static func isUnchanged(_ item: WalkedItem) -> Bool {
        var st = stat()
        guard lstat(item.source, &st) == 0 else { return false }
        if item.isFolder { return st.st_mode & S_IFMT == S_IFDIR }
        if let size = item.size, Int64(st.st_size) != size { return false }
        guard let modified = item.modified else { return true }
        let now = Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1e9
        return abs(now - modified.timeIntervalSince1970) < 0.001
    }
}

/// Where a transfer is, for the progress sheet (FR-081).
public struct TransferProgress: Sendable, Equatable {
    public enum Phase: Sendable, Equatable { case preparing, transferring, removing, stopping }
    public var phase: Phase = .preparing
    public var filesDone = 0
    public var filesTotal = 0
    public var bytesDone: Int64 = 0
    public var bytesTotal: Int64 = 0
    public var currentName = ""

    public init() {}

    /// Bytes per second and seconds left from the time spent so far; nil until something moved.
    public func rate(elapsed seconds: Double) -> (perSecond: Double, secondsLeft: Double)? {
        guard seconds >= 0.5, bytesDone > 0 else { return nil }
        let perSecond = Double(bytesDone) / seconds
        let left = Double(max(bytesTotal - bytesDone, 0)) / perSecond
        return (perSecond, left)
    }
}
