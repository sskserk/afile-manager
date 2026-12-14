import Foundation

// 031: names the server prompts take (New Folder, New File, Rename, Duplicate, New Link), relative link targets,
// the Download to… folders and the clipboard's files. Pure rules.

/// Why a typed name can't be used.
public enum NameProblem: Sendable, Equatable {
    case empty
    /// `.` or `..`.
    case dots
    case slash
    /// 049: ":" (Finder shows it as "/"; local names only).
    case colon
    /// A line break, a NUL or bytes that aren't UTF-8 (030's unusable names).
    case unusable
    /// Longer than 255 bytes.
    case tooLong
    /// Something of that name is already in the folder.
    case exists(String)

    /// The line under the field (contract "Name sheets").
    public var message: String {
        switch self {
        case .empty: L10n.tr("srv.name.empty")
        case .dots: L10n.tr("srv.name.dots")
        case .slash: L10n.tr("srv.name.slash")
        case .colon: L10n.tr("new.name.colon")
        case .unusable: L10n.tr("srv.name.unusable")
        case .tooLong: L10n.tr("srv.name.tooLong")
        case .exists(let name): L10n.tr("srv.name.exists", name)
        }
    }
}

public enum ServerNames {
    /// The first problem of `name` in a folder holding `existing` (nil: usable). `allowed` is a name that may stay
    /// (the item's own name while renaming, an existing link being replaced).
    public static func problem(_ name: String, existing: Set<String>, allowed: String? = nil) -> NameProblem? {
        if name.trimmingCharacters(in: .whitespaces).isEmpty { return .empty }
        if name == "." || name == ".." { return .dots }
        if name.contains("/") { return .slash }
        if !SFTPQuote.isUsable(name) { return .unusable }
        if name.utf8.count > 255 { return .tooLong }
        if name != allowed, existing.contains(name) { return .exists(name) }
        return nil
    }

    /// Finder's duplicate name: `name copy.ext`, then `name copy 2.ext`… (a folder or a dotfile keeps its whole
    /// name before " copy").
    public static func copyName(_ name: String, isFolder: Bool, taken: Set<String>) -> String {
        let (stem, ext) = split(name, isFolder: isFolder)
        var number = 1
        while true {
            let base = number == 1 ? L10n.tr("srv.copyName.first", stem) : L10n.tr("srv.copyName.numbered", stem, L10n.number(number))
            let candidate = ext.isEmpty ? base : base + "." + ext
            if !taken.contains(candidate) { return candidate }
            number += 1
        }
    }

    /// The New Link sheet's first name: the target's name in another folder, "‹name› link" in its own.
    public static func linkName(targetName: String, sameFolder: Bool) -> String {
        sameFolder ? L10n.tr("srv.linkName", targetName) : targetName
    }

    /// `name` without its last extension, and the extension (empty for folders, dotfiles and names without one).
    static func split(_ name: String, isFolder: Bool) -> (String, String) {
        guard !isFolder, let dot = name.lastIndex(of: "."), dot > name.startIndex,
              name.index(after: dot) < name.endIndex else { return (name, "") }
        return (String(name[..<dot]), String(name[name.index(after: dot)...]))
    }
}

extension RemotePath {
    /// `target` as seen from `folder` (both absolute): `releases/2.4`, `../shared/x`, `.` for the folder itself.
    public static func relative(_ target: String, from folder: String) -> String {
        let to = normalize(target).split(separator: "/").map(String.init)
        let from = normalize(folder).split(separator: "/").map(String.init)
        var common = 0
        while common < to.count, common < from.count, to[common] == from[common] { common += 1 }
        let parts = Array(repeating: "..", count: from.count - common) + to[common...]
        return parts.isEmpty ? "." : parts.joined(separator: "/")
    }
}

/// The Download to… sheet's "Folders" (031 spec, Defaulted): current places only, never a history (Constitution
/// III).
public enum DownloadPlaces {
    public static let limit = 8

    /// The panes' local folders now, the favourites, then Downloads, Desktop and Home; duplicates removed, at most
    /// `limit`. Existence is checked by the caller.
    public static func list(paneFolders: [String], favorites: [String], home: String) -> [String] {
        let standard = [home + "/Downloads", home + "/Desktop", home]
        var seen = Set<String>()
        var out: [String] = []
        for path in paneFolders + favorites + standard {
            let clean = normalize(path)
            guard !clean.isEmpty, seen.insert(clean).inserted else { continue }
            out.append(clean)
            if out.count == limit { break }
        }
        return out
    }

    /// A folder path the user typed: `~` and `~/x` expanded, absolute only, without a trailing `/`. Nil when it
    /// isn't an absolute path.
    public static func resolve(_ typed: String, home: String) -> String? {
        let text = typed.trimmingCharacters(in: .whitespaces)
        if text == "~" { return normalize(home) }
        if text.hasPrefix("~/") { return normalize(home + "/" + text.dropFirst(2)) }
        guard text.hasPrefix("/") else { return nil }
        return normalize(text)
    }

    static func normalize(_ path: String) -> String {
        guard !path.isEmpty else { return "" }
        let standardized = (path as NSString).standardizingPath
        return standardized.count > 1 && standardized.hasSuffix("/") ? String(standardized.dropLast()) : standardized
    }
}

/// Upload from Clipboard (⌘V, 031 FR-024): the clipboard's local files.
public enum ClipboardFiles {
    /// File URLs that exist, in order, each once.
    public static func uploadable(_ urls: [URL], exists: (URL) -> Bool) -> [URL] {
        var seen = Set<String>()
        return urls.filter { url in
            guard url.isFileURL, exists(url) else { return false }
            return seen.insert(url.standardizedFileURL.path(percentEncoded: false)).inserted
        }
    }
}

/// 049 FR-040–FR-042: New Folder and New File on local tabs. Pure rules.
public enum LocalNames {
    /// The first problem of `name` for a new item in a folder holding `existing`; nil: usable. `caseSensitive` is the
    /// volume's (APFS and HFS+ usually compare without case, so "Notes" clashes with "notes").
    public static func problem(_ name: String, existing: Set<String>, caseSensitive: Bool = false) -> NameProblem? {
        if name.trimmingCharacters(in: .whitespaces).isEmpty { return .empty }
        if name == "." || name == ".." { return .dots }
        if name.contains("/") { return .slash }
        if name.contains(":") { return .colon }
        if name.contains("\n") || name.contains("\r") || name.contains("\0") { return .unusable }
        if name.utf8.count > 255 { return .tooLong }
        if caseSensitive {
            if existing.contains(name) { return .exists(name) }
        } else {
            let folded = name.precomposedStringWithCanonicalMapping.lowercased()
            if let found = existing.first(where: { $0.precomposedStringWithCanonicalMapping.lowercased() == folded }) {
                return .exists(found)
            }
        }
        return nil
    }

    /// The prompt's title: "New folder in Downloads".
    public static func title(folder: Bool, in place: String) -> String {
        L10n.tr(folder ? "new.folder.title" : "new.file.title", place)
    }
}
