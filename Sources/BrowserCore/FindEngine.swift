import Foundation
import Synchronization

/// A cancel flag shared with the background search (like `SizeCancel`).
public final class FindCancel: Sendable {
    private let flag = Atomic<Bool>(false)

    public init() {}

    public func cancel() { flag.store(true, ordering: .relaxed) }
    public var isCancelled: Bool { flag.load(ordering: .relaxed) }
}

/// One batch from the walk (data-model.md `FindProgress`): the items found since the last batch and the
/// running counts.
public struct FindProgress: Sendable, Equatable {
    public var newItems: [FoundItem]
    public var checked: Int
    public var foldersFound: Int
    public var filesFound: Int
    /// The folder being read (a path), nil at the end.
    public var currentFolder: String?

    public init(newItems: [FoundItem] = [], checked: Int = 0, foldersFound: Int = 0, filesFound: Int = 0,
                currentFolder: String? = nil) {
        self.newItems = newItems
        self.checked = checked
        self.foldersFound = foldersFound
        self.filesFound = filesFound
        self.currentFolder = currentFolder
    }
}

/// How a search ended, or that it still runs.
public enum FindState: Sendable, Equatable {
    case running
    case complete
    case stopped
    /// Stopped on its own at `FindEngine.maxResults` (FR-014).
    case capped
    /// The root is missing or unreadable (FR-015); the message says so.
    case failed(String)
}

/// The totals of one search (data-model.md `FindSummary`).
public struct FindSummary: Sendable, Equatable {
    public var state: FindState
    public var checked: Int
    public var foldersFound: Int
    public var filesFound: Int
    public var unreadableFolders: Int
    /// Files whose contents were not searched: binary, too large or unreadable.
    public var notSearched: Int
    /// Online-only files left out (never downloaded).
    public var onlineOnlySkipped: Int

    public init(state: FindState = .running, checked: Int = 0, foldersFound: Int = 0, filesFound: Int = 0,
                unreadableFolders: Int = 0, notSearched: Int = 0, onlineOnlySkipped: Int = 0) {
        self.state = state
        self.checked = checked
        self.foldersFound = foldersFound
        self.filesFound = filesFound
        self.unreadableFolders = unreadableFolders
        self.notSearched = notSearched
        self.onlineOnlySkipped = onlineOnlySkipped
    }

    public var found: Int { foldersFound + filesFound }
}

/// What the engine reads from the disk, so tests can fake devices, flags and volumes (plan Complexity
/// Tracking). Errors are `errno` values.
public protocol FindFileSystem: Sendable {
    /// A search root, links followed (the user chose it).
    func node(at path: String) -> Result<FindNode, FindFileError>
    /// A folder's items, one `lstat` each (and one `stat` for a link), in no particular order.
    func contents(of path: String, depth: Int) -> Result<[FindNode], FindFileError>
    /// Whether the volume holding `path` (on `device`) is local; asked once per device.
    func volumeIsLocal(device: UInt64, path: String) -> Bool
    /// Searches one file's contents.
    func scan(path: String, followLinks: Bool, matcher: TextMatcher, cancel: FindCancel, limits: ScanLimits)
        -> ContentResult
}

/// An `errno` from the file system.
public struct FindFileError: Error, Sendable, Equatable {
    public let code: Int32
    public init(_ code: Int32) { self.code = code }
}

/// The limits of one search (lowered in tests).
public struct FindLimits: Sendable {
    public var maxResults: Int
    public var batchInterval: Duration
    public var batchSize: Int
    public var scan: ScanLimits

    public init(maxResults: Int = FindEngine.maxResults, batchInterval: Duration = FindEngine.batchInterval,
                batchSize: Int = FindEngine.batchSize, scan: ScanLimits = .default) {
        self.maxResults = maxResults
        self.batchInterval = batchInterval
        self.batchSize = batchSize
        self.scan = scan
    }

    public static let `default` = FindLimits()
}

/// The search itself (029 FR-010–FR-015, research R2, R6): a depth-first walk of the roots on the calling
/// (background) thread, with the prune rules deciding before any folder is read, the filter and the text
/// scanner on each item, and time-gated batches handed to `deliver` on the same thread. No timer, no index,
/// nothing saved.
public enum FindEngine {
    public static let maxResults = 10_000
    public static let batchInterval: Duration = .milliseconds(100)
    public static let batchSize = 200

    private struct Folder {
        let path: String
        let depth: Int
        let isRoot: Bool
        let context: FindPruneContext
    }

    private struct DeviceInode: Hashable {
        let device: UInt64
        let inode: UInt64
    }

    /// Caches "is this device local" for one search; used on the walking thread only.
    private final class VolumeCache: @unchecked Sendable {
        private var known: [UInt64: Bool] = [:]
        private let lock = Mutex<Void>(())

        func note(_ device: UInt64, path: String, fs: any FindFileSystem) {
            let missing = lock.withLock { _ in known[device] == nil }
            guard missing else { return }
            let local = fs.volumeIsLocal(device: device, path: path)
            lock.withLock { _ in known[device] = local }
        }

        func isLocal(_ device: UInt64) -> Bool {
            lock.withLock { _ in known[device] ?? true }
        }
    }

    public static func run(query: FindQuery, roots: FindRoots, fs: any FindFileSystem = LiveFindFileSystem(),
                           home: URL, cancel: FindCancel, limits: FindLimits = .default,
                           deliver: (FindProgress) -> Void) -> FindSummary {
        // Belt and braces for 019: on this thread, touching an online-only file fails instead of downloading it.
        let previousPolicy = getiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD)
        setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD,
                       IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
        defer {
            if previousPolicy >= 0 {
                setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, previousPolicy)
            }
        }

        var summary = FindSummary()
        var matcher: TextMatcher?
        if query.hasText {
            switch TextMatcher.make(text: query.text, caseSensitive: query.caseSensitive,
                                    wholeWords: query.wholeWords, regex: query.regex) {
            case .success(let made): matcher = made
            case .failure(let issue):
                summary.state = .failed(FindText.issue(issue))
                deliver(FindProgress())
                return summary
            }
        }
        let filter = FindFilter(query: query)
        let homePath = home.standardizedFileURL.path
        let volumes = VolumeCache()
        let clock = ContinuousClock()
        var lastDelivery = clock.now
        var pending: [FoundItem] = []
        var listed = 0
        var currentFolder: String?
        var visited = Set<DeviceInode>()
        var rootErrors: [String] = []

        func flush() {
            deliver(FindProgress(newItems: pending, checked: summary.checked, foldersFound: summary.foldersFound,
                                 filesFound: summary.filesFound, currentFolder: currentFolder))
            pending.removeAll(keepingCapacity: true)
            lastDelivery = clock.now
        }

        func maybeDeliver() {
            if pending.count >= limits.batchSize || clock.now - lastDelivery >= limits.batchInterval { flush() }
        }

        func finish(_ state: FindState) -> FindSummary {
            currentFolder = nil
            summary.state = state
            flush()
            return summary
        }

        for root in roots.roots {
            if cancel.isCancelled { return finish(.stopped) }
            let rootPath = root.standardizedFileURL.path
            let rootNode: FindNode
            switch fs.node(at: rootPath) {
            case .failure(let error):
                rootErrors.append(rootMessage(error.code, path: rootPath))
                continue
            case .success(let node):
                guard node.kind.isFolderLike else {
                    rootErrors.append(rootMessage(ENOTDIR, path: rootPath))
                    continue
                }
                rootNode = node
            }
            volumes.note(rootNode.device, path: rootPath, fs: fs)
            let context = FindPruneContext.make(root: rootPath, rootDevice: rootNode.device, query: query,
                                                crossDevices: roots.crossDevices, home: homePath,
                                                isLocalVolume: { volumes.isLocal($0) })
            visited.insert(DeviceInode(device: rootNode.device, inode: rootNode.inode))
            var stack = [Folder(path: rootPath, depth: 0, isRoot: true, context: context)]

            while let folder = stack.popLast() {
                if cancel.isCancelled { return finish(.stopped) }
                currentFolder = folder.path
                let nodes: [FindNode]
                switch fs.contents(of: folder.path, depth: folder.depth + 1) {
                case .failure(let error):
                    if folder.isRoot {
                        rootErrors.append(rootMessage(error.code, path: folder.path))
                    } else {
                        summary.unreadableFolders += 1
                    }
                    maybeDeliver()
                    continue
                case .success(let read):
                    nodes = read.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
                }
                var subfolders: [Folder] = []
                for node in nodes {
                    if cancel.isCancelled { return finish(.stopped) }
                    summary.checked += 1
                    if node.kind.isFolderLike { volumes.note(node.device, path: node.path, fs: fs) }
                    let decision = FindPrune.decision(for: node, context: folder.context)
                    if decision == .skip { continue }
                    if filter.accepts(node) {
                        var list = true
                        if let matcher {
                            list = false
                            if node.kind == .file || (node.kind == .linkToFile && query.followLinks) {
                                if node.isDataless {
                                    summary.onlineOnlySkipped += 1
                                } else {
                                    switch fs.scan(path: node.path, followLinks: query.followLinks, matcher: matcher,
                                                   cancel: cancel, limits: limits.scan) {
                                    case .match: list = true
                                    case .noMatch: break
                                    case .skipped(.onlineOnly): summary.onlineOnlySkipped += 1
                                    case .skipped: summary.notSearched += 1
                                    case .cancelled: return finish(.stopped)
                                    }
                                }
                            }
                        }
                        if list {
                            pending.append(FoundItem(node: node, displayRoot: roots.displayRoot, home: home))
                            listed += 1
                            if node.kind.isFolderLike { summary.foldersFound += 1 } else { summary.filesFound += 1 }
                            if listed >= limits.maxResults { return finish(.capped) }
                            maybeDeliver()
                        }
                    } else if node.isDataless, !node.kind.isFolderLike, filter.acceptsIgnoringCloud(node) {
                        summary.onlineOnlySkipped += 1
                    }
                    if decision == .enter, roots.recursive, node.kind.isFolderLike {
                        let key = DeviceInode(device: node.device, inode: node.inode)
                        if visited.insert(key).inserted {
                            subfolders.append(Folder(path: node.path, depth: folder.depth + 1, isRoot: false,
                                                     context: folder.context))
                        }
                    }
                    if summary.checked % 256 == 0 { maybeDeliver() }
                }
                stack.append(contentsOf: subfolders.reversed())
                maybeDeliver()
            }
        }
        if !rootErrors.isEmpty, rootErrors.count == roots.roots.count {
            return finish(.failed(rootErrors[0]))
        }
        summary.unreadableFolders += rootErrors.count
        return finish(.complete)
    }

    /// A root that can't be searched, in the pane's words (002's reader messages).
    static func rootMessage(_ code: Int32, path: String) -> String {
        let name = PathRules.displayName(of: URL(filePath: path, directoryHint: .isDirectory))
        switch code {
        case ENOENT: return ListingError.notFound.message(folderName: name)
        case EACCES, EPERM: return ListingError.noPermission.message(folderName: name)
        case ENOTDIR: return ListingError.notAFolder.message(folderName: name)
        default: return ListingError.unreadable(String(cString: strerror(code))).message(folderName: name)
        }
    }
}

/// The real file system: `opendir` / `readdir` and one `lstat` per item (research R2, see Deviations).
public struct LiveFindFileSystem: FindFileSystem {
    public init() {}

    public func node(at path: String) -> Result<FindNode, FindFileError> {
        var info = stat()
        guard stat(path, &info) == 0 else { return .failure(FindFileError(errno)) }
        let name = (path as NSString).lastPathComponent
        var node = Self.makeNode(path: path, name: name, info: info, depth: 0)
        node.isRoot = true
        // The root is chosen by the user: shown as a folder even when it is a package.
        if node.kind == .package { node.kind = .folder }
        return .success(node)
    }

    public func contents(of path: String, depth: Int) -> Result<[FindNode], FindFileError> {
        guard let dir = opendir(path) else { return .failure(FindFileError(errno)) }
        defer { closedir(dir) }
        var nodes: [FindNode] = []
        while let entry = readdir(dir) {
            let name = withUnsafePointer(to: entry.pointee.d_name) { pointer in
                pointer.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
            }
            if name == "." || name == ".." { continue }
            let child = FindPaths.join(path, name)
            var info = stat()
            guard lstat(child, &info) == 0 else { continue }
            nodes.append(Self.makeNode(path: child, name: name, info: info, depth: depth))
        }
        return .success(nodes)
    }

    public func volumeIsLocal(device: UInt64, path: String) -> Bool {
        var fs = statfs()
        guard statfs(path, &fs) == 0 else { return true }
        return fs.f_flags & UInt32(MNT_LOCAL) != 0
    }

    public func scan(path: String, followLinks: Bool, matcher: TextMatcher, cancel: FindCancel,
                     limits: ScanLimits) -> ContentResult {
        FileContentScanner.scan(path: path, followLinks: followLinks, matcher: matcher, cancel: cancel, limits: limits)
    }

    static func makeNode(path: String, name: String, info: stat, depth: Int) -> FindNode {
        let hidden = name.hasPrefix(".") || info.st_flags & UInt32(UF_HIDDEN) != 0
        let dataless = info.st_flags & UInt32(SF_DATALESS) != 0
        var node = FindNode(path: path, name: name, kind: .file, size: nil, modified: date(info.st_mtimespec),
                            isHidden: hidden, isDataless: dataless, device: UInt64(UInt32(bitPattern: info.st_dev)),
                            inode: UInt64(info.st_ino), isRoot: false, depth: depth,
                            permissions: UInt16(info.st_mode & 0o7777))
        switch info.st_mode & S_IFMT {
        case S_IFLNK:
            var target = stat()
            if stat(path, &target) == 0 {
                node.device = UInt64(UInt32(bitPattern: target.st_dev))
                node.inode = UInt64(target.st_ino)
                node.permissions = UInt16(target.st_mode & 0o7777)
                if target.st_mode & S_IFMT == S_IFDIR {
                    node.kind = .linkToFolder
                } else {
                    node.kind = .linkToFile
                    node.size = Int64(target.st_size)
                    node.modified = date(target.st_mtimespec)
                }
            } else {
                node.kind = .brokenLink
            }
        case S_IFDIR:
            node.kind = mayBePackage(name) && isPackage(path) ? .package : .folder
        default:
            node.kind = .file
            node.size = Int64(info.st_size)
        }
        return node
    }

    private static func date(_ time: timespec) -> Date {
        Date(timeIntervalSince1970: TimeInterval(time.tv_sec) + TimeInterval(time.tv_nsec) / 1_000_000_000)
    }

    /// Only a directory whose name has an extension can be a package (as `DirectoryReader` does).
    private static func mayBePackage(_ name: String) -> Bool {
        guard let dot = name.lastIndex(of: ".") else { return false }
        return dot != name.startIndex && name.index(after: dot) != name.endIndex
    }

    private static func isPackage(_ path: String) -> Bool {
        let url = URL(filePath: path, directoryHint: .isDirectory)
        return (try? url.resourceValues(forKeys: [.isPackageKey]))?.isPackage ?? false
    }
}
