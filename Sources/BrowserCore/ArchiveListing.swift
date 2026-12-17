import CoreFoundation
import Foundation

// 050 FR-001–FR-006: an archive's entries as the pane shows them: one record per entry, folders made from the paths
// (archives often have no folder entries), Mac extras hidden, names in legacy encodings decoded.

/// One entry as the archive lists it.
public struct ArchiveItem: Sendable, Equatable {
    /// The inner path, `/`-separated, without a leading or trailing `/` (made safe for display; the raw name, when
    /// it isn't UTF-8, is in `rawName`).
    public var path: String
    /// The stored bytes of a name that isn't valid UTF-8 (FR-005); nil otherwise.
    public var rawName: [UInt8]?
    public var isFolder: Bool
    public var isLink: Bool
    public var linkTarget: String?
    public var size: Int64
    /// Compressed size; nil when the format doesn't record it (FR-002).
    public var packed: Int64?
    public var modified: Date?
    /// POSIX mode bits (`& 0o7777`); nil when not recorded.
    public var permissions: UInt16?
    /// FR-081: the entry is protected.
    public var encrypted: Bool
    /// A device, FIFO or socket: never extracted (FR-110).
    public var isSpecial: Bool
    /// The engine's own index (7z item index, or the entry's position in a libarchive stream).
    public var index: Int
    /// A tar hard link: `linkTarget` names the earlier entry it shares data with.
    public var isHardlink = false
    /// FR-110: the stored path was absolute or had `..` (now put inside).
    public var wasUnsafe = false

    public init(path: String, rawName: [UInt8]? = nil, isFolder: Bool, isLink: Bool = false, linkTarget: String? = nil,
                size: Int64, packed: Int64? = nil, modified: Date? = nil, permissions: UInt16? = nil,
                encrypted: Bool = false, isSpecial: Bool = false, index: Int) {
        self.path = path
        self.rawName = rawName
        self.isFolder = isFolder
        self.isLink = isLink
        self.linkTarget = linkTarget
        self.size = size
        self.packed = packed
        self.modified = modified
        self.permissions = permissions
        self.encrypted = encrypted
        self.isSpecial = isSpecial
        self.index = index
    }

    public var name: String { ArchivePath.lastComponent(path) }
}

/// Inner-path rules: `/`-separated, no leading `/`, `.` dropped, `..` and absolute paths kept *inside* (FR-110).
public enum ArchivePath {
    /// The clean path for display and lookups, and whether anything was dropped to make it safe.
    public static func clean(_ raw: String) -> (path: String, wasUnsafe: Bool) {
        var unsafe = raw.hasPrefix("/") || raw.hasPrefix("\\")
        var parts: [Substring] = []
        for part in raw.split(whereSeparator: { $0 == "/" }) {
            switch part {
            case ".", "": continue
            case "..": unsafe = true
            default: parts.append(part)
            }
        }
        return (parts.joined(separator: "/"), unsafe)
    }

    public static func lastComponent(_ path: String) -> String {
        path.split(separator: "/").last.map(String.init) ?? path
    }

    /// The folder holding `path` ("" for a top-level entry).
    public static func parent(_ path: String) -> String {
        guard let slash = path.lastIndex(of: "/") else { return "" }
        return String(path[..<slash])
    }

    public static func join(_ folder: String, _ name: String) -> String {
        folder.isEmpty ? name : folder + "/" + name
    }

    /// `path` is `folder` itself or inside it.
    public static func isInside(_ path: String, folder: String) -> Bool {
        folder.isEmpty || path == folder || path.hasPrefix(folder + "/")
    }

    /// FR-006: Finder's `__MACOSX/` folders and `._` AppleDouble files.
    public static func isMacExtra(_ path: String) -> Bool {
        let parts = path.split(separator: "/")
        if parts.contains("__MACOSX") { return true }
        return parts.last.map { $0.hasPrefix("._") || $0 == ".DS_Store" } ?? false
    }
}

// MARK: - Name encodings (FR-005)

/// The encodings View › Name Encoding offers.
public enum NameEncoding: String, CaseIterable, Sendable {
    case utf8, cp437, cp850, cp866, cp1251, cp1252, shiftJIS, gbk, big5, eucKR

    public var label: String {
        switch self {
        case .utf8: "UTF-8"
        case .cp437: "DOS (CP437)"
        case .cp850: "DOS Latin 1 (CP850)"
        case .cp866: "DOS Cyrillic (CP866)"
        case .cp1251: "Windows Cyrillic (CP1251)"
        case .cp1252: "Windows Latin 1 (CP1252)"
        case .shiftJIS: "Japanese (Shift-JIS)"
        case .gbk: "Chinese Simplified (GBK)"
        case .big5: "Chinese Traditional (Big5)"
        case .eucKR: "Korean (EUC-KR)"
        }
    }

    var stringEncoding: String.Encoding {
        func cf(_ value: CFStringEncodings) -> String.Encoding {
            String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(value.rawValue)))
        }
        return switch self {
        case .utf8: .utf8
        case .cp437: cf(.dosLatinUS)
        case .cp850: cf(.dosLatin1)
        case .cp866: cf(.dosRussian)
        case .cp1251: .windowsCP1251
        case .cp1252: .windowsCP1252
        case .shiftJIS: cf(.dosJapanese)
        case .gbk: cf(.GB_18030_2000)
        case .big5: cf(.big5_HKSCS_1999)
        case .eucKR: cf(.EUC_KR)
        }
    }

    public func decode(_ bytes: [UInt8]) -> String? {
        String(bytes: bytes, encoding: stringEncoding)
    }

    /// The legacy encodings tried when names aren't UTF-8, in tie-break order.
    static let guesses: [NameEncoding] = [.cp437, .cp866, .cp1251, .shiftJIS, .cp850, .cp1252, .gbk, .big5, .eucKR]

    /// FR-005: the encoding that reads `names` best. UTF-8 when every name is valid UTF-8; otherwise the candidate
    /// whose words are each in one script (Latin, Cyrillic, Greek, CJK) the most, CJK letters weighing three.
    public static func guess(_ names: [[UInt8]]) -> NameEncoding {
        if names.allSatisfy({ String(validating: $0, as: UTF8.self) != nil }) { return .utf8 }
        let sample = names.filter { String(validating: $0, as: UTF8.self) == nil }.prefix(500)
        var best = NameEncoding.cp437
        var bestScore = Int.min
        for candidate in guesses {
            var score = 0
            var ok = true
            for bytes in sample {
                guard let text = candidate.decode(bytes) else { ok = false; break }
                score += Self.score(text)
            }
            if ok, score > bestScore {
                best = candidate
                bestScore = score
            }
        }
        return best
    }

    enum Script { case latin, cyrillic, greek, cjk, other }

    static func script(_ scalar: Unicode.Scalar) -> Script {
        switch scalar.value {
        case 0x41...0x5A, 0x61...0x7A, 0xC0...0x24F: .latin
        case 0x400...0x4FF: .cyrillic
        case 0x370...0x3FF: .greek
        case 0x3040...0x30FF, 0x4E00...0x9FFF, 0xAC00...0xD7AF: .cjk
        default: .other
        }
    }

    /// + letters of words written in one script (CJK ×3), − letters of words mixing scripts.
    static func score(_ text: String) -> Int {
        var total = 0
        var scripts: Set<Script> = []
        var letters = 0
        var weight = 0
        func endWord() {
            if letters > 0 { total += scripts.count == 1 ? weight : -letters * 2 }
            scripts = []
            letters = 0
            weight = 0
        }
        for scalar in text.unicodeScalars {
            if scalar.properties.isAlphabetic {
                let s = script(scalar)
                if s == .other { endWord(); total -= 1; continue }
                scripts.insert(s)
                letters += 1
                weight += s == .cjk ? 3 : 1
                // Russian letters proper (not the Serbian / Ukrainian extras) count a little more.
                if s == .cyrillic, (0x410...0x44F).contains(scalar.value) || scalar.value == 0x401 || scalar.value == 0x451 {
                    weight += 1
                }
            } else {
                endWord()
                // Box drawing and symbols inside names are a sign of the wrong encoding.
                if (0x2500...0x25FF).contains(scalar.value) || (0x2200...0x22FF).contains(scalar.value) { total -= 2 }
            }
        }
        endWord()
        return total
    }
}

// MARK: - The listing

/// One row inside an archive folder: an entry, or a folder made from the paths.
public struct ArchiveChild: Sendable, Equatable {
    public let name: String
    public let path: String
    public let isFolder: Bool
    /// The entry it stands for; nil for a made-up folder.
    public let item: Int?
}

/// An archive's whole entry list, read once (Cost: one record per entry, released with its tab).
public final class ArchiveListing: Sendable {
    public let archive: URL
    /// The format the reader found (a `.gz` holding a tar becomes `tarGz`).
    public let format: ArchiveFormat
    public let items: [ArchiveItem]
    public let encoding: NameEncoding
    /// FR-004: the names were hidden (an encrypted 7z): opening needed the password.
    public let namesHidden: Bool
    /// Any entry is protected (FR-081).
    public let isProtected: Bool
    /// Entries whose stored path pointed outside (absolute or `..`): kept inside, named in results (FR-110).
    public let unsafeCount: Int
    /// folder path → its children, sorted by name.
    private let children: [String: [ArchiveChild]]
    public let totalSize: Int64
    public let totalPacked: Int64?

    public init(archive: URL, format: ArchiveFormat, items: [ArchiveItem], encoding: NameEncoding = .utf8,
                namesHidden: Bool = false, unsafeCount: Int = 0) {
        self.archive = archive
        self.format = format
        self.items = items
        self.encoding = encoding
        self.namesHidden = namesHidden
        self.unsafeCount = unsafeCount
        isProtected = namesHidden || items.contains { $0.encrypted }
        // One flat list of (folder, child) keyed by the child's whole path, grouped at the end: a single-level
        // dictionary, and the folders above an entry are made only when its folder differs from the one before.
        var slot: [String: Int] = [:]
        slot.reserveCapacity(items.count)
        var flat: [(parent: String, child: ArchiveChild)] = []
        flat.reserveCapacity(items.count)
        var folders: Set<String> = [""]
        var lastFolder: String?
        var size: Int64 = 0
        var packed: Int64 = 0
        var anyPacked = false
        for (offset, item) in items.enumerated() where !item.path.isEmpty {
            size += item.isFolder ? 0 : item.size
            if let p = item.packed { packed += p; anyPacked = true }
            let folder = ArchivePath.parent(item.path)
            if folder != lastFolder {
                // Make the folders above it.
                var above = ""
                for part in folder.split(separator: "/") {
                    let path = ArchivePath.join(above, String(part))
                    if slot[path] == nil {
                        slot[path] = flat.count
                        flat.append((above, ArchiveChild(name: String(part), path: path, isFolder: true, item: nil)))
                    }
                    folders.insert(path)
                    above = path
                }
                lastFolder = folder
            }
            let child = ArchiveChild(name: ArchivePath.lastComponent(item.path), path: item.path, isFolder: item.isFolder,
                                     item: offset)
            if let index = slot[item.path] {
                // A real entry replaces a made-up folder; a later entry of the same name wins (as extracting would),
                // except that a file doesn't replace a real folder.
                let existing = flat[index].child
                if existing.item == nil || !(existing.isFolder && !item.isFolder) { flat[index].child = child }
            } else {
                slot[item.path] = flat.count
                flat.append((folder, child))
            }
            if item.isFolder { folders.insert(item.path) }
        }
        slot = [:]
        var map = Dictionary(grouping: flat, by: \.parent).mapValues { $0.map(\.child).sorted { $0.name < $1.name } }
        flat = []
        for folder in folders where map[folder] == nil { map[folder] = [] }
        children = map
        totalSize = size
        totalPacked = anyPacked ? packed : nil
    }

    /// Entries in the archive (made-up folders not counted).
    public var count: Int { items.count }

    public func isFolder(_ path: String) -> Bool { path.isEmpty || children[path] != nil }

    /// The rows of one folder ("" is the top level); nil when there is no such folder.
    public func children(of folder: String) -> [ArchiveChild]? { children[folder] }

    /// A folder's whole contents (for extracting a folder): the indices of every entry at or below `path`.
    public func items(under path: String) -> [Int] {
        items.indices.filter { ArchivePath.isInside(items[$0].path, folder: path) }
    }

    /// FR-021: the single top folder every entry is in, if there is one.
    public var singleTopFolder: String? {
        let tops = Set(items.compactMap { $0.path.split(separator: "/").first.map(String.init) })
        guard tops.count == 1, let top = tops.first, isFolder(top) else { return nil }
        return top
    }

    /// The entry at `path`, if the archive lists one.
    public func item(at path: String) -> ArchiveItem? {
        let folder = ArchivePath.parent(path)
        guard let child = children[folder]?.first(where: { $0.path == path }), let index = child.item else { return nil }
        return items[index]
    }

    public var state: ArchiveState {
        ArchiveState(isProtected: isProtected, namesHidden: namesHidden, isSplit: format == .sevenZipSplit)
    }
}
