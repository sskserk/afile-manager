import Foundation

/// What an entry is, as far as browsing cares (data-model.md `EntryKind`).
public enum EntryKind: Sendable, Equatable, Hashable {
    /// A plain directory.
    case folder
    /// A directory macOS presents as one item (`Example.app`); browsed like a folder.
    case package
    /// A symbolic link whose target is a directory.
    case linkToFolder
    /// A regular file, or any other non-directory.
    case file
    /// A symbolic link whose target is a non-directory.
    case linkToFile
    /// A symbolic link whose target cannot be reached.
    case brokenLink

    /// Sorts with folders, shows `<dir>`, and opens with Enter.
    public var isFolderLike: Bool {
        switch self {
        case .folder, .package, .linkToFolder: true
        case .file, .linkToFile, .brokenLink: false
        }
    }

    public var isLink: Bool {
        switch self {
        case .linkToFolder, .linkToFile, .brokenLink: true
        case .folder, .package, .file: false
        }
    }
}

/// One item in a folder, as read from disk (data-model.md `Entry`).
public struct Entry: Sendable, Equatable, Hashable {
    /// Folder URL + name; never symlink-resolved, so navigation keeps the link path.
    public let url: URL
    /// The full file name.
    public let name: String
    public let kind: EntryKind
    /// `name` without `.ext` (FR-009).
    public let displayName: String
    /// The extension without its dot, or empty (FR-010).
    public let ext: String
    /// Logical size in bytes for file kinds; `nil` for folder-like entries and broken links.
    public let size: Int64?
    public let modified: Date?
    /// Dot-name or system-hidden (FR-028).
    public let isHidden: Bool
    /// 019: a file in a cloud drive whose contents are not on this Mac (`SF_DATALESS`). Read from the
    /// file's own flag while listing; never from the provider, never by opening the file.
    public var isOnlineOnly: Bool
    /// 023: the POSIX mode bits (`mode & 0o7777`) read once with the listing; a reachable link has its
    /// target's. `nil` when they could not be read.
    public var permissions: UInt16?
    /// 029: what keeps the cursor and the selection on this entry. The name in a folder listing (unique
    /// there); in a Found list, the folder relative to the search root plus the name, since `x.txt` can be
    /// found in two folders.
    public var identity: String
    /// 030: how exact `modified` is (`.minute` / `.day` for server listings, research R4).
    public var modifiedPrecision: DatePrecision = .exact
    /// 030: a server item's rights as listed (`rwxr-xr-x`); nil for local entries.
    public var remoteRights: String?
    /// 030: the server listed this name with escapes (a line break, invalid UTF-8): commands refuse it.
    public var isUnusableName = false
    /// 050 FR-002: inside an archive, the entry's compressed size (nil when the format doesn't record it).
    public var packed: Int64?
    /// 050 FR-081: inside an archive, the entry is protected (a lock in the list).
    public var isProtected = false

    public init(url: URL, name: String, kind: EntryKind, size: Int64?, modified: Date?, isHidden: Bool,
                isOnlineOnly: Bool = false, permissions: UInt16? = nil, identity: String? = nil) {
        self.identity = identity ?? name
        self.isOnlineOnly = isOnlineOnly
        self.permissions = permissions
        self.url = url
        self.name = name
        self.kind = kind
        let split = NameRules.split(name: name, kind: kind)
        self.displayName = split.displayName
        self.ext = split.ext
        self.size = kind.isFolderLike || kind == .brokenLink ? nil : size
        self.modified = modified
        self.isHidden = isHidden
    }
}
