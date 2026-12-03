import Foundation

/// One item as the walk sees it (data-model.md `FindNode`): from one `lstat` (and one `stat` for a link).
public struct FindNode: Sendable, Equatable {
    public var path: String
    public var name: String
    public var kind: EntryKind
    public var size: Int64?
    public var modified: Date?
    /// Dot-name or the hidden flag (`UF_HIDDEN`).
    public var isHidden: Bool
    /// Online-only in a cloud drive (`SF_DATALESS`): never opened, never entered.
    public var isDataless: Bool
    /// The item's device and inode (a link to a folder: its target's).
    public var device: UInt64
    public var inode: UInt64
    public var isRoot: Bool
    public var depth: Int
    /// `mode & 0o7777`, for the status bar (023).
    public var permissions: UInt16?

    public init(path: String, name: String, kind: EntryKind, size: Int64? = nil, modified: Date? = nil,
                isHidden: Bool = false, isDataless: Bool = false, device: UInt64 = 1, inode: UInt64 = 0,
                isRoot: Bool = false, depth: Int = 1, permissions: UInt16? = nil) {
        self.path = path
        self.name = name
        self.kind = kind
        self.size = size
        self.modified = modified
        self.isHidden = isHidden
        self.isDataless = isDataless
        self.device = device
        self.inode = inode
        self.isRoot = isRoot
        self.depth = depth
        self.permissions = permissions
    }
}

/// What the walk does with a folder-like item.
public enum FindPruneDecision: Sendable, Equatable {
    /// Listed when it matches, and its contents searched.
    case enter
    /// Listed when it matches; its contents are not read.
    case listOnly
    /// Neither listed nor entered (hidden without Include hidden files, All local disks' skips).
    case skip
}

/// What the prune rules know about one search root (data-model.md `FindPruneContext`).
public struct FindPruneContext: Sendable {
    public var includeHidden: Bool
    public var followLinks: Bool
    public var rootDevice: UInt64
    public var crossDevices: Bool
    /// "Unless the search starts inside one": the root's own place turns its rule off (research R3).
    public var rootInsideCloud: Bool
    public var rootInsideNetwork: Bool
    public var rootInsidePruned: Bool
    public var rootInsideProtected: Bool
    public var home: String
    /// Whether a device is a local volume (cached per device by the caller).
    public var isLocalVolume: @Sendable (UInt64) -> Bool
    /// Paths never walked (All local disks: FR-013).
    public var extraSkips: Set<String>

    public init(includeHidden: Bool = false, followLinks: Bool = false, rootDevice: UInt64 = 1,
                crossDevices: Bool = false, rootInsideCloud: Bool = false, rootInsideNetwork: Bool = false,
                rootInsidePruned: Bool = false, rootInsideProtected: Bool = false, home: String,
                isLocalVolume: @escaping @Sendable (UInt64) -> Bool = { _ in true }, extraSkips: Set<String> = []) {
        self.includeHidden = includeHidden
        self.followLinks = followLinks
        self.rootDevice = rootDevice
        self.crossDevices = crossDevices
        self.rootInsideCloud = rootInsideCloud
        self.rootInsideNetwork = rootInsideNetwork
        self.rootInsidePruned = rootInsidePruned
        self.rootInsideProtected = rootInsideProtected
        self.home = home
        self.isLocalVolume = isLocalVolume
        self.extraSkips = extraSkips
    }

    /// The context for one root: its place is classified once.
    public static func make(root: String, rootDevice: UInt64, query: FindQuery, crossDevices: Bool, home: String,
                            isLocalVolume: @escaping @Sendable (UInt64) -> Bool) -> FindPruneContext {
        let components = root.split(separator: "/").map(String.init)
        return FindPruneContext(
            includeHidden: query.includeHidden, followLinks: query.followLinks, rootDevice: rootDevice,
            crossDevices: crossDevices,
            rootInsideCloud: FindPrune.isCloudArea(root, home: home),
            rootInsideNetwork: !isLocalVolume(rootDevice),
            rootInsidePruned: components.contains { FindPrune.prunedNames.contains($0) },
            rootInsideProtected: FindPrune.isProtected(root, home: home, orInside: true),
            home: home, isLocalVolume: isLocalVolume,
            extraSkips: crossDevices ? FindPrune.allDisksSkips : [])
    }
}

/// Which folders the walk enters (029 FR-011, research R3). Pure.
public enum FindPrune {
    /// Version control, dependency and build folders: listed by name, contents not searched.
    public static let prunedNames: Set<String> = [".git", ".hg", ".svn", "node_modules", ".build", "DerivedData",
                                                  "__pycache__", ".Trash"]
    /// Other apps' data macOS guards with privacy prompts, relative to home.
    public static let protectedPaths: [String] = [
        "Library/Containers", "Library/Group Containers", "Library/Mail", "Library/Messages", "Library/Safari",
        "Library/Calendars", "Library/Application Support/AddressBook", "Library/Application Support/CallHistoryDB",
        "Library/Suggestions", "Library/Cookies",
    ]
    /// All local disks walks `/` without these (FR-013).
    public static let allDisksSkips: Set<String> = ["/System/Volumes", "/Volumes", "/dev", "/.vol", "/Network",
                                                    "/private/var/vm"]

    public static func decision(for node: FindNode, context: FindPruneContext) -> FindPruneDecision {
        if node.isRoot { return .enter }
        if node.isHidden, !context.includeHidden { return .skip }
        if context.extraSkips.contains(node.path) { return .skip }
        guard node.kind.isFolderLike else { return .listOnly }
        if node.kind == .package { return .listOnly }
        if node.kind == .linkToFolder, !context.followLinks { return .listOnly }
        if node.isDataless { return .listOnly }
        if !context.rootInsidePruned, prunedNames.contains(node.name) { return .listOnly }
        if !context.rootInsideProtected, isProtected(node.path, home: context.home, orInside: false) { return .listOnly }
        if !context.rootInsideCloud, isCloudArea(node.path, home: context.home) { return .listOnly }
        if node.device != context.rootDevice {
            if !context.crossDevices { return .listOnly }
            if !context.isLocalVolume(node.device) { return .listOnly }
        } else if !context.rootInsideNetwork, !context.isLocalVolume(node.device) {
            return .listOnly
        }
        return .enter
    }

    /// `~/Library/CloudStorage` and iCloud's `~/Library/Mobile Documents`, or anything inside them.
    public static func isCloudArea(_ path: String, home: String) -> Bool {
        FindPaths.isInside(path, FindPaths.join(home, CloudDrives.cloudStorageSubpath))
            || FindPaths.isInside(path, FindPaths.join(home, "Library/Mobile Documents"))
    }

    /// One of the protected folders (`orInside`: or anything inside one).
    static func isProtected(_ path: String, home: String, orInside: Bool) -> Bool {
        protectedPaths.contains { relative in
            let full = FindPaths.join(home, relative)
            return orInside ? FindPaths.isInside(path, full) : path == full
        }
    }
}

/// Which items are listed (029 FR-005, FR-006, FR-009, FR-012). Text is checked after this.
public struct FindFilter: Sendable {
    public let kinds: FindKinds
    public let mask: FileMask
    public let includeHidden: Bool
    public let skipCloudOnly: Bool
    /// The start of the Modified after day.
    public let since: Date?
    public let largerThan: Int64?

    public init(query: FindQuery, mask: FileMask? = nil, calendar: Calendar = .current) {
        kinds = query.effectiveKinds
        self.mask = mask ?? FileMask(parsing: query.masks)
        includeHidden = query.includeHidden
        skipCloudOnly = query.skipCloudOnly
        since = query.modifiedAfter.map { calendar.startOfDay(for: $0) }
        largerThan = query.largerThan
    }

    /// Every rule but the cloud-only one (the engine counts online-only files it leaves out).
    public func acceptsIgnoringCloud(_ node: FindNode) -> Bool {
        guard kinds.admits(node.kind) else { return false }
        if node.isHidden, !includeHidden { return false }
        if let largerThan {
            guard !node.kind.isFolderLike, let size = node.size, size > largerThan else { return false }
        }
        if let since {
            guard let modified = node.modified, modified >= since else { return false }
        }
        return mask.matches(node.name)
    }

    public func accepts(_ node: FindNode) -> Bool {
        if node.isDataless, skipCloudOnly { return false }
        return acceptsIgnoringCloud(node)
    }

    public static func accepts(_ node: FindNode, query: FindQuery, mask: FileMask) -> Bool {
        FindFilter(query: query, mask: mask).accepts(node)
    }
}
