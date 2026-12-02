import CoreServices
import Darwin
import Foundation
import UniformTypeIdentifiers

/// `-rw-r--r--` and `644` (013): the POSIX mode as `ls -l` and `chmod` show it.
public enum PermissionText {
    /// `typeChar`: `d` folder, `l` link, `-` file.
    public static func symbolic(mode: UInt16, typeChar: Character) -> String {
        let bits: [(UInt16, Character)] = [
            (0o400, "r"), (0o200, "w"), (0o100, "x"),
            (0o040, "r"), (0o020, "w"), (0o010, "x"),
            (0o004, "r"), (0o002, "w"), (0o001, "x"),
        ]
        var chars = bits.map { mode & $0.0 != 0 ? $0.1 : "-" }
        // setuid / setgid / sticky replace the matching x: s/t when x is set, S/T when not.
        let specials: [(UInt16, Int, Character)] = [(0o4000, 2, "s"), (0o2000, 5, "s"), (0o1000, 8, "t")]
        for (bit, index, letter) in specials where mode & bit != 0 {
            chars[index] = chars[index] == "x" ? letter : Character(letter.uppercased())
        }
        return String(typeChar) + String(chars)
    }

    /// `755`, or `4755` when a special bit is set.
    public static func octal(mode: UInt16) -> String {
        let value = mode & 0o7777
        let text = String(value, radix: 8)
        let width = value > 0o777 ? 4 : 3
        return String(repeating: "0", count: max(0, width - text.count)) + text
    }
}

/// `com.apple.quarantine`: `flags;hex-seconds;agent;uuid` (013 research R3).
public struct QuarantineInfo: Sendable, Equatable {
    public var flags: String
    public var date: Date?
    /// The app that downloaded the file ("Safari").
    public var agent: String?

    public init(flags: String, date: Date?, agent: String?) {
        self.flags = flags
        self.date = date
        self.agent = agent
    }

    public static func parse(_ text: String) -> QuarantineInfo? {
        let parts = text.split(separator: ";", omittingEmptySubsequences: false).map(String.init)
        guard let flags = parts.first, !flags.isEmpty else { return nil }
        let date = parts.count > 1 ? UInt64(parts[1], radix: 16).map { Date(timeIntervalSince1970: TimeInterval($0)) } : nil
        let agent = parts.count > 2 && !parts[2].isEmpty ? parts[2] : nil
        return QuarantineInfo(flags: flags, date: date, agent: agent)
    }
}

/// An extended attribute's name and size.
public struct ExtendedAttribute: Sendable, Equatable {
    public var name: String
    public var size: Int

    public init(name: String, size: Int) {
        self.name = name
        self.size = size
    }
}

/// A folder's direct children (never recursive, 013 Constitution II).
public struct FolderCounts: Sendable, Equatable {
    public var files = 0
    public var folders = 0
    /// Of those, how many are hidden.
    public var hidden = 0

    public init(files: Int = 0, folders: Int = 0, hidden: Int = 0) {
        self.files = files
        self.folders = folders
        self.hidden = hidden
    }

    public var items: Int { files + folders }

    /// One read of `folder` (links are counted as files, not followed). Nil if it can't be read.
    public static func read(_ folder: URL) -> FolderCounts? {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isHiddenKey]
        guard let children = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys,
                                                                          options: []) else { return nil }
        var counts = FolderCounts()
        for child in children {
            let values = try? child.resourceValues(forKeys: Set(keys))
            if values?.isDirectory == true { counts.folders += 1 } else { counts.files += 1 }
            if values?.isHidden == true || child.lastPathComponent.hasPrefix(".") { counts.hidden += 1 }
        }
        return counts
    }
}

/// The cheap facts about one item for the Info and Quick View panels (013 data-model.md).
/// Nothing recursive; aliases are never resolved (nothing is mounted); nothing is written.
public struct ItemDetails: Sendable, Equatable {
    public var name: String
    public var path: String
    public var exists = true
    /// Why the item could not be read, in plain words.
    public var error: String?

    public var isFolderLike = false
    public var isPackage = false
    public var isSymlink = false
    public var isAlias = false
    /// Spotlight's localized kind ("PNG image").
    public var kindDescription: String?
    /// The content type identifier (`public.png`).
    public var contentType: String?

    /// Files: the logical size and the size on disk.
    public var size: Int64?
    public var allocatedSize: Int64?
    /// Folders, packages and links to folders: the direct children.
    public var counts: FolderCounts?
    public var countsUnreadable = false

    public var created: Date?
    public var modified: Date?
    /// Spotlight's "last used" date, when it has one.
    public var lastOpened: Date?

    public var mode: UInt16?
    public var typeChar: Character = "-"
    public var owner: String?
    public var group: String?
    public var locked = false

    public var tags: [String] = []
    public var linkTarget: String?
    public var linkTargetExists: Bool?
    /// The path stored in a Finder alias (not resolved).
    public var aliasPath: String?

    public var quarantine: QuarantineInfo?
    /// `kMDItemWhereFroms`: where a download came from, as stored text.
    public var whereFrom: [String] = []
    public var attributes: [ExtendedAttribute] = []
    /// An app bundle's `CFBundleShortVersionString`.
    public var bundleVersion: String?
    /// 019: the cloud drive holding the item, and (files only) whether its contents are here.
    public var cloudDrive: CloudDrive?
    public var cloudState: CloudFileState?

    public init(name: String, path: String) {
        self.name = name
        self.path = path
    }

    public var permissions: String? {
        mode.map { PermissionText.symbolic(mode: $0, typeChar: typeChar) }
    }

    /// Reads `url` without following a final link (the link itself is described, with its target).
    /// `lastOpened`: ask Spotlight's local store for the last-used date.
    public static func read(_ url: URL, lastOpened wantLastOpened: Bool = true) -> ItemDetails {
        let path = url.path(percentEncoded: false)
        var facts = ItemDetails(name: url.lastPathComponent, path: path)
        let fm = FileManager.default

        guard let attributes = try? fm.attributesOfItem(atPath: path) else {
            facts.exists = false
            facts.error = fm.fileExists(atPath: path) || isLink(path) ? L10n.tr("panel.cantRead") : L10n.tr("item.noLongerThere")
            return facts
        }
        let type = attributes[.type] as? FileAttributeType
        facts.isSymlink = type == .typeSymbolicLink
        facts.typeChar = type == .typeDirectory ? "d" : (facts.isSymlink ? "l" : "-")
        facts.mode = (attributes[.posixPermissions] as? NSNumber).map { UInt16(truncatingIfNeeded: $0.intValue) }
        facts.owner = attributes[.ownerAccountName] as? String
        facts.group = attributes[.groupOwnerAccountName] as? String
        facts.locked = (attributes[.immutable] as? NSNumber)?.boolValue ?? false

        if facts.isSymlink, let target = try? fm.destinationOfSymbolicLink(atPath: path) {
            facts.linkTarget = target
            facts.linkTargetExists = fm.fileExists(atPath: path) // follows the link
        }

        let keys: Set<URLResourceKey> = [.localizedTypeDescriptionKey, .contentTypeKey, .fileSizeKey,
                                         .totalFileAllocatedSizeKey, .creationDateKey, .contentModificationDateKey,
                                         .tagNamesKey, .isAliasFileKey, .isPackageKey, .isDirectoryKey]
        // Resource values follow a final symlink for most keys; describe the target when it exists.
        let values = try? url.resourceValues(forKeys: keys)
        facts.kindDescription = values?.localizedTypeDescription
        facts.contentType = values?.contentType?.identifier
        let isDirectory = values?.isDirectory ?? (type == .typeDirectory)
        facts.isFolderLike = isDirectory
        facts.isPackage = values?.isPackage ?? false
        facts.isAlias = (values?.isAliasFile ?? false) && !facts.isSymlink
        facts.created = values?.creationDate ?? attributes[.creationDate] as? Date
        facts.modified = values?.contentModificationDate ?? attributes[.modificationDate] as? Date
        facts.tags = values?.tagNames ?? []
        if !isDirectory {
            facts.size = values?.fileSize.map(Int64.init) ?? (attributes[.size] as? NSNumber)?.int64Value
            facts.allocatedSize = values?.totalFileAllocatedSize.map(Int64.init)
        } else {
            if let counts = FolderCounts.read(url) { facts.counts = counts } else { facts.countsUnreadable = true }
        }

        if facts.isAlias { facts.aliasPath = aliasStoredPath(url) }
        facts.cloudDrive = CloudDrives.locate(url) ?? CloudDrives.locate(url.resolvingSymlinksInPath())
        if facts.cloudDrive != nil, !isDirectory { facts.cloudState = CloudFileState.of(path: path) }
        // 019: an Info.plist that is online-only is not read (reading it would download it).
        if facts.isPackage, facts.cloudDrive == nil || !CloudFileState.isOnlineOnly(url.appending(path: "Contents/Info.plist")) {
            facts.bundleVersion = bundleVersion(url)
        }

        facts.attributes = extendedAttributes(path)
        if let text = attributeString(path, "com.apple.quarantine") { facts.quarantine = QuarantineInfo.parse(text) }
        if let data = attributeData(path, "com.apple.metadata:kMDItemWhereFroms"),
           let list = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String] {
            facts.whereFrom = list.filter { !$0.isEmpty }
        }
        if wantLastOpened, facts.linkTargetExists != false, let item = MDItemCreateWithURL(nil, url as CFURL) {
            facts.lastOpened = MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date
        }
        return facts
    }

    private static func isLink(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0
    }

    /// The path a Finder alias stores, read from its bookmark data without resolving it.
    static func aliasStoredPath(_ url: URL) -> String? {
        guard let data = try? URL.bookmarkData(withContentsOf: url),
              let values = URL.resourceValues(forKeys: [.pathKey], fromBookmarkData: data) else { return nil }
        return values.path
    }

    /// An app's version from its own `Contents/Info.plist` (read directly; nothing is registered).
    static func bundleVersion(_ url: URL) -> String? {
        let plist = url.appending(path: "Contents/Info.plist")
        guard let data = try? Data(contentsOf: plist),
              let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return nil }
        return info["CFBundleShortVersionString"] as? String ?? info["CFBundleVersion"] as? String
    }

    /// Names and sizes of the item's own extended attributes (a link's, not its target's).
    static func extendedAttributes(_ path: String) -> [ExtendedAttribute] {
        let length = listxattr(path, nil, 0, XATTR_NOFOLLOW)
        guard length > 0 else { return [] }
        var buffer = [CChar](repeating: 0, count: length)
        let read = listxattr(path, &buffer, length, XATTR_NOFOLLOW)
        guard read > 0 else { return [] }
        var names: [String] = []
        var start = 0
        for index in 0..<read where buffer[index] == 0 {
            let bytes = buffer[start..<index].map { UInt8(bitPattern: $0) }
            names.append(String(decoding: bytes, as: UTF8.self))
            start = index + 1
        }
        return names.map { name in
            ExtendedAttribute(name: name, size: max(0, getxattr(path, name, nil, 0, 0, XATTR_NOFOLLOW)))
        }
    }

    static func attributeData(_ path: String, _ name: String) -> Data? {
        let size = getxattr(path, name, nil, 0, 0, XATTR_NOFOLLOW)
        guard size > 0, size < 1_000_000 else { return nil }
        var data = Data(count: size)
        let read = data.withUnsafeMutableBytes { getxattr(path, name, $0.baseAddress, size, 0, XATTR_NOFOLLOW) }
        return read > 0 ? data.prefix(read) : nil
    }

    static func attributeString(_ path: String, _ name: String) -> String? {
        attributeData(path, name).map { String(decoding: $0, as: UTF8.self) }
    }
}
