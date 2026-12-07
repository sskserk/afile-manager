import Darwin
import Foundation

/// What is at the target before the copy starts (spec FR-009).
public enum ClashPreview: Sendable, Equatable {
    case none
    case sameKind
    case merge
    case crossKind(existingIsFolder: Bool)
}

/// Why the destination box's text is not a usable path (spec FR-005).
public enum CopyPathIssue: Error, Sendable, Equatable {
    case empty
    case nullCharacter
    case dotName(isFolder: Bool)
    case tooLong(bytes: Int, isFolder: Bool)

    public var message: String {
        switch self {
        case .empty: L10n.tr("target.empty")
        case .nullCharacter: L10n.tr("target.nullCharacter")
        case .dotName(let isFolder): L10n.tr(isFolder ? "target.dotName.folder" : "target.dotName.file")
        case .tooLong(let bytes, let isFolder):
            L10n.tr(isFolder ? "target.tooLong.folder" : "target.tooLong.file", String(bytes), String(CopyTarget.maxNameBytes))
        }
    }
}

/// What several items will meet at the destination (006): how many same-kind clashes, folder
/// merges and cross-kind clashes.
public struct ClashCounts: Sendable, Equatable {
    public var sameKind = 0
    public var merge = 0
    public var crossKind = 0

    public init(sameKind: Int = 0, merge: Int = 0, crossKind: Int = 0) {
        self.sameKind = sameKind
        self.merge = merge
        self.crossKind = crossKind
    }

    public var isEmpty: Bool { sameKind == 0 && merge == 0 && crossKind == 0 }
}

/// The dialog's verdict on a target (spec FR-005, FR-006).
public struct TargetCheck: Sendable, Equatable {
    /// Blocks Copy.
    public var refusal: String?
    /// Shown, does not block.
    public var warning: String?

    public init(refusal: String? = nil, warning: String? = nil) {
        self.refusal = refusal
        self.warning = warning
    }
}

/// The confirmation dialog's destination rules (data-model.md `CopyTarget`).
public enum CopyTarget {
    public static let maxNameBytes = 255

    /// The box's starting text: the other pane's folder plus the item's name.
    public static func prefill(destinationFolder: URL, name: String) -> String {
        let folder = destinationFolder.standardizedFileURL.path
        return folder.hasSuffix("/") ? folder + name : folder + "/" + name
    }

    /// Reads the box (FR-004): absolute; `~` / `~/…` from home; otherwise relative to the
    /// source's folder with leading `..` going up (stopping at `/`). A trailing `/` keeps the
    /// item's name inside that folder; otherwise the last part is the copy's name.
    public static func resolve(_ text: String, sourceFolder: URL, sourceName: String, sourceIsFolder: Bool,
                               home: URL) -> Result<URL, CopyPathIssue> {
        if text.isEmpty { return .failure(.empty) }
        if text.contains("\0") { return .failure(.nullCharacter) }
        var path: String
        if text == "~" || text.hasPrefix("~/") {
            path = home.standardizedFileURL.path + String(text.dropFirst())
        } else if text.hasPrefix("/") {
            path = text
        } else {
            var base = sourceFolder.standardizedFileURL.pathComponents.filter { $0 != "/" }
            var rest = Substring(text)
            while true {
                if rest == ".." || rest.hasPrefix("../") {
                    if !base.isEmpty { base.removeLast() }
                    rest = rest.dropFirst(min(3, rest.count))
                } else if rest == "." || rest.hasPrefix("./") {
                    rest = rest.dropFirst(min(2, rest.count))
                } else {
                    break
                }
            }
            path = "/" + base.joined(separator: "/")
            if !rest.isEmpty { path += (path.hasSuffix("/") ? "" : "/") + rest }
            if rest.isEmpty { path += "/" } // only `..` steps: into that folder
        }
        let into = path.hasSuffix("/")
        let parts = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        let name = into ? sourceName : (parts.last ?? "")
        if name.isEmpty { return .failure(.empty) }
        if name == "." || name == ".." { return .failure(.dotName(isFolder: sourceIsFolder)) }
        let bytes = name.utf8.count
        if bytes > maxNameBytes { return .failure(.tooLong(bytes: bytes, isFolder: sourceIsFolder)) }
        let folderParts = into ? parts : Array(parts.dropLast())
        let folder = URL(filePath: "/" + folderParts.joined(separator: "/"), directoryHint: .isDirectory)
        return .success(folder.appending(path: name, directoryHint: .notDirectory))
    }

    /// The refusals and warning for a resolved target (FR-005, FR-006). Reads the disk (a few
    /// `lstat`s); never writes.
    /// `moving` (007): Move wording, and a letter-case-only rename of the item itself is allowed.
    public static func check(target: URL, source: URL, sourceKind: ItemKind, moving: Bool = false) -> TargetCheck {
        let name = source.lastPathComponent
        if let a = FileCopier.identity(target), a == FileCopier.identity(source),
           !(moving && target.lastPathComponent != name) {
            return TargetCheck(refusal: L10n.tr("target.alreadyHere", name))
        }
        if sourceKind == .folder, FileCopier.lands(inside: source, target: target) {
            return TargetCheck(refusal: L10n.tr(moving ? "target.intoSelf.move" : "target.intoSelf.copy", name))
        }
        let parent = target.deletingLastPathComponent()
        var existing = parent.standardizedFileURL
        while !FileCopier.exists(existing), let up = PathRules.parent(of: existing) { existing = up }
        var st = stat()
        guard stat(existing.path, &st) == 0, FileCopier.kind(of: st) == .folder else {
            return TargetCheck(refusal: L10n.tr("target.fileInTheWay", existing.path))
        }
        if access(existing.path, W_OK) != 0 {
            return TargetCheck(refusal: L10n.tr("target.youCantAdd"))
        }
        if existing.path != parent.standardizedFileURL.path {
            return TargetCheck(warning: willCreate(moving: moving))
        }
        return TargetCheck()
    }

    static func willCreate(moving: Bool) -> String {
        L10n.tr(moving ? "target.willCreate.move" : "target.willCreate.copy")
    }

    /// What the copy will meet at the target (FR-009). A link is never followed.
    public static func preview(target: URL, incoming: ItemKind) -> ClashPreview {
        guard let existing = FileCopier.facts(at: target) else { return .none }
        switch ClashShape.of(incoming: incoming, existing: existing.kind) {
        case nil: return .merge
        case .sameKind: return .sameKind
        case .crossKind: return .crossKind(existingIsFolder: existing.kind == .folder)
        }
    }

    // MARK: - Several items (006)

    /// Reads the box for several items (006 research R7): the whole text is the destination folder,
    /// with 003's grammar (absolute, `~`, relative to the source folder, leading `..`), with or
    /// without a trailing slash. Each item keeps its own name inside it.
    public static func resolveFolder(_ text: String, sourceFolder: URL, home: URL) -> Result<URL, CopyPathIssue> {
        var text = text
        while text.count > 1, text.hasSuffix("/") { text.removeLast() }
        if text.isEmpty { return .failure(.empty) }
        // Resolve as "into this folder" by naming a placeholder inside it, then take its parent.
        let probe = text == "/" ? "/" : text + "/"
        switch resolve(probe, sourceFolder: sourceFolder, sourceName: "x", sourceIsFolder: true, home: home) {
        case .success(let url): return .success(url.deletingLastPathComponent().standardizedFileURL)
        case .failure(let issue): return .failure(issue)
        }
    }

    /// The refusals and warning for copying `sources` into `folder` (FR-005, FR-006 per item):
    /// the first item already there, then the first folder landing in itself, then the folder
    /// checks once. Reads the disk; never writes.
    public static func check(folder: URL, sources: [URL], moving: Bool = false) -> TargetCheck {
        for source in sources {
            let target = folder.appending(path: source.lastPathComponent, directoryHint: .notDirectory)
            if let a = FileCopier.identity(target), a == FileCopier.identity(source) {
                return TargetCheck(refusal: L10n.tr("target.alreadyHere", source.lastPathComponent))
            }
        }
        for source in sources where kind(of: source) == .folder {
            let target = folder.appending(path: source.lastPathComponent, directoryHint: .notDirectory)
            if FileCopier.lands(inside: source, target: target) {
                return TargetCheck(refusal: L10n.tr(moving ? "target.intoSelf.move" : "target.intoSelf.copy", source.lastPathComponent))
            }
        }
        guard !sources.isEmpty else { return TargetCheck() }
        return checkFolder(folder, moving: moving)
    }

    /// The folder checks, as for one item landing in `folder`: something in the way, not writable, or (a warning)
    /// folders to create. 035: "Keep their folders" runs them once for the destination.
    public static func checkFolder(_ folder: URL, moving: Bool = false) -> TargetCheck {
        let probe = folder.appending(path: "x", directoryHint: .notDirectory)
        var existing = folder.standardizedFileURL
        while !FileCopier.exists(existing), let up = PathRules.parent(of: existing) { existing = up }
        var st = stat()
        guard stat(existing.path, &st) == 0, FileCopier.kind(of: st) == .folder else {
            return TargetCheck(refusal: L10n.tr("target.fileInTheWay", existing.path))
        }
        if access(existing.path, W_OK) != 0 {
            return TargetCheck(refusal: L10n.tr("target.youCantAdd"))
        }
        if existing.path != probe.deletingLastPathComponent().standardizedFileURL.path {
            return TargetCheck(warning: willCreate(moving: moving))
        }
        return TargetCheck()
    }

    /// What copying `sources` into `folder` will meet (FR-009, counted).
    public static func preview(folder: URL, sources: [URL]) -> ClashCounts {
        var counts = ClashCounts()
        for source in sources {
            guard let incoming = kind(of: source) else { continue }
            let target = folder.appending(path: source.lastPathComponent, directoryHint: .notDirectory)
            switch preview(target: target, incoming: incoming) {
            case .none: break
            case .sameKind: counts.sameKind += 1
            case .merge: counts.merge += 1
            case .crossKind: counts.crossKind += 1
            }
        }
        return counts
    }

    /// The kind of the item at `url` (not following a link), for the dialog's title and checks.
    public static func kind(of url: URL) -> ItemKind? {
        FileCopier.facts(at: url)?.kind
    }
}
