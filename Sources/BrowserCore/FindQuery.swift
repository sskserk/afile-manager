import Foundation

/// What Find File lists (029 FR-006).
public enum FindKinds: Sendable, Equatable, CaseIterable {
    case filesAndFolders
    case files
    case folders

    /// With text to find only files can match: Files and folders becomes Files. Folders ignores the text
    /// (its field is disabled).
    public func effective(hasText: Bool) -> FindKinds {
        hasText && self == .filesAndFolders ? .files : self
    }

    /// Whether an item of `kind` is listed.
    public func admits(_ kind: EntryKind) -> Bool {
        switch self {
        case .filesAndFolders: true
        case .files: !kind.isFolderLike
        case .folders: kind.isFolderLike
        }
    }
}

/// Where Find File looks (029 FR-002, FR-013).
public enum FindScope: Sendable, Equatable, CaseIterable {
    case currentAndSubfolders
    case currentOnly
    case selectedFolders
    case home
    case allLocalDisks
}

/// What the active pane offers when the sheet opens (data-model.md `FindScopeContext`).
public struct FindScopeContext: Sendable, Equatable {
    /// The pane's folder, or a Found tab's search root.
    public var currentFolder: URL
    /// Folder-like selected entries, else the cursor entry when folder-like.
    public var selectedFolders: [URL]
    public var home: URL

    public init(currentFolder: URL, selectedFolders: [URL] = [], home: URL) {
        self.currentFolder = currentFolder
        self.selectedFolders = selectedFolders
        self.home = home
    }

    /// Whether `scope` can be chosen now (Selected folders needs at least one).
    public func offers(_ scope: FindScope) -> Bool {
        scope != .selectedFolders || !selectedFolders.isEmpty
    }
}

/// One mounted volume under `/Volumes`, as the caller read it when Find was pressed (FR-013).
public struct FindVolume: Sendable, Equatable {
    public var url: URL
    public var isLocal: Bool
    public var isBrowsable: Bool
    public var device: UInt64

    public init(url: URL, isLocal: Bool, isBrowsable: Bool, device: UInt64) {
        self.url = url
        self.isLocal = isLocal
        self.isBrowsable = isBrowsable
        self.device = device
    }
}

/// Why Find is disabled (FR-004).
public enum FindQueryIssue: Error, Sendable, Equatable {
    case invalidRegex(String)
    case invalidSize
}

/// One search, as typed in the sheet (data-model.md `FindQuery`). Kept only in memory (FR-003).
public struct FindQuery: Sendable, Equatable {
    public var masks: String
    public var kinds: FindKinds
    public var text: String
    public var caseSensitive: Bool
    public var wholeWords: Bool
    public var regex: Bool
    public var scope: FindScope
    public var includeHidden: Bool
    public var followLinks: Bool
    public var skipCloudOnly: Bool
    /// Items modified on or after the start of this day (local time); nil: off.
    public var modifiedAfter: Date?
    /// Files strictly larger than this many bytes; nil: off.
    public var largerThan: Int64?

    public init(masks: String = "", kinds: FindKinds = .filesAndFolders, text: String = "",
                caseSensitive: Bool = false, wholeWords: Bool = false, regex: Bool = false,
                scope: FindScope = .currentAndSubfolders, includeHidden: Bool = false, followLinks: Bool = false,
                skipCloudOnly: Bool = true, modifiedAfter: Date? = nil, largerThan: Int64? = nil) {
        self.masks = masks
        self.kinds = kinds
        self.text = text
        self.caseSensitive = caseSensitive
        self.wholeWords = wholeWords
        self.regex = regex
        self.scope = scope
        self.includeHidden = includeHidden
        self.followLinks = followLinks
        self.skipCloudOnly = skipCloudOnly
        self.modifiedAfter = modifiedAfter
        self.largerThan = largerThan
    }

    public static let `default` = FindQuery()

    /// Whether contents are searched: some text, and not Folders.
    public var hasText: Bool { !text.isEmpty && kinds != .folders }

    /// The kinds actually listed.
    public var effectiveKinds: FindKinds { kinds.effective(hasText: hasText) }

    /// Nil when Find can run; otherwise the first problem (FR-004).
    public func validate() -> FindQueryIssue? {
        if hasText, case .failure(let issue) = TextMatcher.make(text: text, caseSensitive: caseSensitive,
                                                                 wholeWords: wholeWords, regex: regex) {
            return issue
        }
        if let largerThan, largerThan <= 0 { return .invalidSize }
        return nil
    }

    /// The same query, its scope moved to the default when `context` does not offer it (FR-003).
    public func fitting(_ context: FindScopeContext) -> FindQuery {
        var query = self
        if !context.offers(scope) { query.scope = .currentAndSubfolders }
        return query
    }

    /// Text pasted into the single-line field: line breaks become spaces.
    public static func singleLine(_ text: String) -> String {
        String(text.map { $0.isNewline ? " " : $0 })
    }
}

/// The folders one search walks (data-model.md `FindRoots`).
public struct FindRoots: Sendable, Equatable {
    /// De-duplicated, none inside another.
    public let roots: [URL]
    /// Relative folders are shown from here; nil for All local disks (absolute, `~` abbreviated).
    public let displayRoot: URL?
    /// False only for Current folder only.
    public let recursive: Bool
    /// True only for All local disks.
    public let crossDevices: Bool

    public init(roots: [URL], displayRoot: URL?, recursive: Bool, crossDevices: Bool) {
        self.roots = roots
        self.displayRoot = displayRoot
        self.recursive = recursive
        self.crossDevices = crossDevices
    }

    /// The folder a Found tab keeps as its own (fallbacks, F5 prefill): the display root, else the first root.
    public var searchRoot: URL { displayRoot ?? roots.first ?? URL(filePath: "/", directoryHint: .isDirectory) }

    /// The roots of `scope`; nil when the scope has nothing to search (Selected folders with none).
    /// `startupDevice` is `/`'s device: a volume on it (the `/Volumes/Macintosh HD` alias) is not a root.
    public static func make(scope: FindScope, context: FindScopeContext, volumes: [FindVolume] = [],
                            startupDevice: UInt64? = nil) -> FindRoots? {
        let current = context.currentFolder.standardizedFileURL
        switch scope {
        case .currentAndSubfolders:
            return FindRoots(roots: [current], displayRoot: current, recursive: true, crossDevices: false)
        case .currentOnly:
            return FindRoots(roots: [current], displayRoot: current, recursive: false, crossDevices: false)
        case .selectedFolders:
            let roots = outermost(context.selectedFolders)
            guard !roots.isEmpty else { return nil }
            return FindRoots(roots: roots, displayRoot: current, recursive: true, crossDevices: false)
        case .home:
            let home = context.home.standardizedFileURL
            return FindRoots(roots: [home], displayRoot: home, recursive: true, crossDevices: false)
        case .allLocalDisks:
            let root = URL(filePath: "/", directoryHint: .isDirectory)
            let mounts = volumes.filter { volume in
                volume.isLocal && volume.isBrowsable && volume.device != startupDevice
                    && volume.url.standardizedFileURL.path != "/"
            }.map { $0.url.standardizedFileURL }
            // `/` is walked without `/Volumes` (FindPrune.allDisksSkips), so each mount is a root of its own.
            var roots = [root]
            for mount in mounts where !roots.contains(where: { $0.path == mount.path }) { roots.append(mount) }
            return FindRoots(roots: roots, displayRoot: nil, recursive: true, crossDevices: true)
        }
    }

    /// Keeps the first of equal paths and drops any path inside another, in the given order.
    public static func outermost(_ urls: [URL]) -> [URL] {
        let standardized = urls.map(\.standardizedFileURL)
        var kept: [URL] = []
        for (index, url) in standardized.enumerated() {
            let path = url.path
            if kept.contains(where: { $0.path == path }) { continue }
            let inside = standardized.enumerated().contains { other, candidate in
                other != index && candidate.path != path && FindPaths.isInside(path, candidate.path)
            }
            if !inside { kept.append(url) }
        }
        return kept
    }
}

/// Path tests on plain strings (no disk access).
public enum FindPaths {
    /// `path` equals `ancestor` or is below it, by whole components.
    public static func isInside(_ path: String, _ ancestor: String) -> Bool {
        if ancestor == "/" { return path.hasPrefix("/") }
        let base = ancestor.hasSuffix("/") ? String(ancestor.dropLast()) : ancestor
        return path == base || path.hasPrefix(base + "/")
    }

    /// The folder holding `path` (`/` for a top-level item).
    public static func parent(of path: String) -> String {
        guard let slash = path.lastIndex(of: "/") else { return path }
        if slash == path.startIndex { return "/" }
        return String(path[..<slash])
    }

    /// `path` + `/` + `name`, without a doubled slash at `/`.
    public static func join(_ path: String, _ name: String) -> String {
        path.hasSuffix("/") ? path + name : path + "/" + name
    }
}
