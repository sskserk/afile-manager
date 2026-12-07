import Foundation

// 017: the user's favourite folders (spec "Saved favourites", data-model.md). An explicit list the
// user builds by hand; nothing is ever added from activity (Constitution III v2.2.0).

/// One favourite: a folder and the user's optional label (data-model.md Favorite).
public struct Favorite: Sendable, Equatable, Hashable {
    /// Standardized absolute path, the favourite's identity (`FavoriteList.key`).
    public let path: String
    /// The user's label; nil shows the folder's own name.
    public var label: String?

    public init(path: String, label: String? = nil) {
        self.path = path
        self.label = label
    }

    public var url: URL { URL(filePath: path, directoryHint: .isDirectory) }

    /// What a chip and a menu show.
    public var name: String { label ?? Self.folderName(path) }

    /// The folder's own name: its last component, `/` for the root.
    /// 019: a cloud drive's root is named after the drive ("Google Drive").
    public static func folderName(_ path: String) -> String {
        if path == "/" { return "/" }
        return CloudDrives.rootName(URL(filePath: path, directoryHint: .isDirectory)) ?? (path as NSString).lastPathComponent
    }
}

/// What `FavoriteList.add` did.
public enum FavoriteAddResult: Sendable, Equatable {
    case added
    /// Already a favourite: nothing changed.
    case duplicate
    /// `FavoriteList.maxCount` favourites already: nothing changed.
    case full
    /// Not an absolute path, or too long.
    case invalid
}

/// The ordered favourites (data-model.md FavoriteList): at most 30, no duplicates.
public struct FavoriteList: Sendable, Equatable {
    public static let maxCount = 30
    public static let maxLabelLength = 64
    public static let maxPathBytes = 1024

    public private(set) var items: [Favorite]

    /// Keeps the first of duplicate paths, drops invalid paths and anything past `maxCount`.
    public init(_ items: [Favorite] = []) {
        var seen = Set<String>()
        var kept: [Favorite] = []
        for item in items {
            guard let key = Self.key(path: item.path), seen.insert(key).inserted else { continue }
            kept.append(Favorite(path: key, label: item.label.flatMap(Self.cleanLabel)))
            if kept.count == Self.maxCount { break }
        }
        self.items = kept
    }

    public var count: Int { items.count }
    public var isEmpty: Bool { items.isEmpty }
    public var isFull: Bool { items.count >= Self.maxCount }

    // MARK: Identity

    /// The standardized path a favourite is known by: absolute, no `.` / `..`, no trailing `/`
    /// (except the root), no NUL, at most 1024 bytes. Nil when the path can't be a favourite.
    public static func key(path: String) -> String? {
        guard path.hasPrefix("/"), !path.contains("\0") else { return nil }
        // Purely lexical (never asks the file system), so the key is the same whatever exists.
        var parts: [Substring] = []
        for part in path.split(separator: "/", omittingEmptySubsequences: true) {
            switch part {
            case ".": continue
            case "..": if !parts.isEmpty { parts.removeLast() }
            default: parts.append(part)
            }
        }
        let standard = "/" + parts.joined(separator: "/")
        guard standard.utf8.count <= maxPathBytes else { return nil }
        return standard
    }

    public static func key(_ url: URL) -> String? {
        key(path: url.standardizedFileURL.path(percentEncoded: false))
    }

    public func index(of url: URL) -> Int? {
        guard let key = Self.key(url) else { return nil }
        return index(ofPath: key)
    }

    public func index(ofPath path: String) -> Int? {
        items.firstIndex { $0.path == path }
    }

    public func contains(_ url: URL) -> Bool { index(of: url) != nil }

    public func favorite(path: String) -> Favorite? {
        index(ofPath: path).map { items[$0] }
    }

    // MARK: Changes

    /// Appends `url` at the end, labelled with the folder's name.
    @discardableResult
    public mutating func add(_ url: URL) -> FavoriteAddResult {
        guard let key = Self.key(url) else { return .invalid }
        if index(ofPath: key) != nil { return .duplicate }
        if isFull { return .full }
        items.append(Favorite(path: key))
        return .added
    }

    @discardableResult
    public mutating func remove(path: String) -> Bool {
        guard let index = index(ofPath: path) else { return false }
        items.remove(at: index)
        return true
    }

    /// Sets the label (cleaned); an empty label, or the folder's own name, clears it.
    @discardableResult
    public mutating func rename(path: String, to raw: String?) -> Bool {
        guard let index = index(ofPath: path) else { return false }
        var label = raw.flatMap(Self.cleanLabel)
        if label == Favorite.folderName(path) { label = nil }
        guard items[index].label != label else { return false }
        items[index].label = label
        return true
    }

    public func canMove(path: String, by step: Int) -> Bool {
        guard let index = index(ofPath: path), step != 0 else { return false }
        return items.indices.contains(index + step)
    }

    /// Swaps with the neighbour on the left (`-1`) or right (`+1`); refused at the ends.
    @discardableResult
    public mutating func move(path: String, by step: Int) -> Bool {
        guard canMove(path: path, by: step), let index = index(ofPath: path) else { return false }
        let target = index + (step < 0 ? -1 : 1)
        items.swapAt(index, target)
        return true
    }

    /// 034: whether `move(path:to:)` would change something: a favourite, `index` in the list, not its place.
    public func canMove(path: String, to index: Int) -> Bool {
        guard let from = self.index(ofPath: path) else { return false }
        return items.indices.contains(index) && index != from
    }

    /// 034 (chip drag): takes the favourite out and puts it back at `index` (its index after the move).
    @discardableResult
    public mutating func move(path: String, to index: Int) -> Bool {
        guard canMove(path: path, to: index), let from = self.index(ofPath: path) else { return false }
        let favorite = items.remove(at: from)
        items.insert(favorite, at: index)
        return true
    }

    @discardableResult
    public mutating func removeAll() -> Bool {
        guard !items.isEmpty else { return false }
        items.removeAll()
        return true
    }

    // MARK: Rules

    /// Control characters and line breaks become spaces; trimmed; at most 64 characters; empty is nil.
    public static func cleanLabel(_ raw: String) -> String? {
        let scalars = raw.unicodeScalars.map { scalar -> Unicode.Scalar in
            CharacterSet.controlCharacters.contains(scalar) || CharacterSet.newlines.contains(scalar) ? " " : scalar
        }
        let cleaned = String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespaces)
        guard !cleaned.isEmpty else { return nil }
        return String(cleaned.prefix(maxLabelLength)).trimmingCharacters(in: .whitespaces)
    }

    /// cmdr's macOS seed (Finder's sidebar four), only the folders that exist.
    public static func seed(home: URL, isFolder: (URL) -> Bool = PathRules.isExistingFolder) -> FavoriteList {
        let folders = [
            URL(filePath: "/Applications", directoryHint: .isDirectory),
            home.appending(path: "Desktop", directoryHint: .isDirectory),
            home.appending(path: "Documents", directoryHint: .isDirectory),
            home.appending(path: "Downloads", directoryHint: .isDirectory),
        ]
        return FavoriteList(folders.filter(isFolder).compactMap { Self.key($0).map { Favorite(path: $0) } })
    }
}

/// Whether a favourite's folder can be opened now (data-model.md FavoriteStatus). Never saved.
public enum FavoriteStatus: Sendable, Equatable {
    case available
    /// Not an existing folder.
    case missing
    /// Under `/Volumes/<name>`, and that volume isn't mounted.
    case volumeNotConnected(String)

    public var isAvailable: Bool { self == .available }

    public static func of(path: String, isFolder: (URL) -> Bool = PathRules.isExistingFolder) -> FavoriteStatus {
        if isFolder(URL(filePath: path, directoryHint: .isDirectory)) { return .available }
        let parts = path.split(separator: "/", omittingEmptySubsequences: true)
        if parts.count >= 2, parts[0] == "Volumes" {
            let root = URL(filePath: "/Volumes/" + parts[1], directoryHint: .isDirectory)
            if !isFolder(root) { return .volumeNotConnected(String(parts[1])) }
        }
        return .missing
    }
}
