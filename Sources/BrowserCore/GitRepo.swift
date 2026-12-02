import Darwin
import Foundation

// 028: the git branch of a tab's folder, without git. One check stats `.git` in the folder and its parents
// until the first hit, reads the `.git` file when it is one (worktree, submodule), then one HEAD file.
// Nothing else is read, no folder is listed, no process runs (spec FR-005).

/// What HEAD points at (data-model.md `GitHead`).
public enum GitHead: Sendable, Equatable {
    /// A branch (also a branch with no commit yet).
    case branch(String)
    /// A detached HEAD: the commit's first 7 characters.
    case detached(String)

    public static let shortHashLength = 7

    /// Parses a HEAD file's text; nil when it names nothing usable.
    public static func parse(_ text: String) -> GitHead? {
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init)?
            .trimmingCharacters(in: .whitespaces) ?? ""
        if line.hasPrefix("ref:") {
            var ref = line.dropFirst(4).trimmingCharacters(in: .whitespaces)
            for prefix in ["refs/heads/", "refs/remotes/", "refs/tags/", "refs/"] where ref.hasPrefix(prefix) {
                ref = String(ref.dropFirst(prefix.count))
                break
            }
            return ref.isEmpty ? nil : .branch(ref)
        }
        let hex = line.lowercased()
        guard hex.count == 40 || hex.count == 64, hex.allSatisfy(\.isHexDigit) else { return nil }
        return .detached(String(hex.prefix(shortHashLength)))
    }

    /// The badge text: the branch name or the short commit. Never translated.
    public var name: String {
        switch self {
        case .branch(let name), .detached(let name): name
        }
    }
}

/// A folder's working copy: its top folder and HEAD (data-model.md `GitLocation`).
public struct GitLocation: Sendable, Equatable {
    public let root: URL
    public let head: GitHead

    public init(root: URL, head: GitHead) {
        self.root = root
        self.head = head
    }
}

/// The few file-system questions a check asks (data-model.md `GitFileSystem`), injectable for tests.
public struct GitFileSystem: Sendable {
    public enum Kind: Sendable, Equatable { case directory, file }

    /// The entry's kind at a path (following links); nil when missing or another kind.
    public var kind: @Sendable (String) -> Kind?
    /// A small regular file's text (at most `GitFileSystem.readLimit` bytes); nil when unreadable.
    public var read: @Sendable (String) -> String?
    /// The volume holding a path: its mount point and whether it is local; nil when unknown.
    public var volume: @Sendable (String) -> (root: String, isLocal: Bool)?

    public init(kind: @escaping @Sendable (String) -> Kind?, read: @escaping @Sendable (String) -> String?,
                volume: @escaping @Sendable (String) -> (root: String, isLocal: Bool)?) {
        self.kind = kind
        self.read = read
        self.volume = volume
    }

    public static let readLimit = 4096

    /// The real disk: `stat`, one bounded `read`, and the URL volume keys.
    public static let live = GitFileSystem(
        kind: { path in
            var info = stat()
            guard stat(path, &info) == 0 else { return nil }
            switch info.st_mode & S_IFMT {
            case S_IFDIR: return .directory
            case S_IFREG: return .file
            default: return nil
            }
        },
        read: { path in
            let fd = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else { return nil }
            defer { close(fd) }
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
            var buffer = [UInt8](repeating: 0, count: readLimit)
            let count = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, readLimit) }
            guard count >= 0 else { return nil }
            return String(decoding: buffer.prefix(count), as: UTF8.self)
        },
        volume: { path in
            let url = URL(filePath: path, directoryHint: .isDirectory)
            guard let values = try? url.resourceValues(forKeys: [.volumeURLKey, .volumeIsLocalKey]),
                  let root = values.volume else { return nil }
            return (GitRepo.trimmed(root.path(percentEncoded: false)), values.volumeIsLocal ?? false)
        })
}

/// Finding a folder's working copy (spec FR-002 – FR-006).
public enum GitRepo {
    /// The working copy holding `folder`, or nil (none, unreadable, a cloud drive, a non-local volume).
    public static func locate(_ folder: URL, home: URL = CloudDrives.userHome, fs: GitFileSystem = .live) -> GitLocation? {
        let path = trimmed(folder.standardizedFileURL.path(percentEncoded: false))
        guard path.hasPrefix("/"), CloudDrives.locate(folder, home: home) == nil,
              let volume = fs.volume(path), volume.isLocal else { return nil }
        let last = lastFolder(for: path, home: trimmed(home.standardizedFileURL.path(percentEncoded: false)),
                              volumeRoot: volume.root)
        var dir = path
        while true {
            let dotGit = join(dir, ".git")
            if let kind = fs.kind(dotGit) {
                let gitDir: String?
                switch kind {
                case .directory: gitDir = dotGit
                case .file: gitDir = fs.read(dotGit).flatMap { gitDirectory(fromFile: $0, base: dir) }
                }
                guard let gitDir, let text = fs.read(join(gitDir, "HEAD")), let head = GitHead.parse(text) else { return nil }
                return GitLocation(root: URL(filePath: dir, directoryHint: .isDirectory), head: head)
            }
            if dir == last || dir == "/" { return nil }
            dir = parent(of: dir)
        }
    }

    /// The last folder the walk checks: the volume root, or home when the folder is in home and home is
    /// deeper (never above home's parent; never across a mount point).
    static func lastFolder(for path: String, home: String, volumeRoot: String) -> String {
        let inHome = home != "/" && (path == home || path.hasPrefix(home + "/"))
        let volumeRoot = isAncestor(volumeRoot, of: path) ? volumeRoot : "/"
        guard inHome else { return volumeRoot }
        return home.count > volumeRoot.count ? home : volumeRoot
    }

    /// The git folder a `.git` file names (`gitdir: <path>`), relative paths against `base`.
    public static func gitDirectory(fromFile text: String, base: String) -> String? {
        guard let line = text.split(whereSeparator: \.isNewline).first.map(String.init),
              line.hasPrefix("gitdir:") else { return nil }
        let target = line.dropFirst(7).trimmingCharacters(in: .whitespaces)
        guard !target.isEmpty else { return nil }
        let full = target.hasPrefix("/") ? target : join(base, target)
        return trimmed(URL(filePath: full).standardizedFileURL.path(percentEncoded: false))
    }

    static func isAncestor(_ ancestor: String, of path: String) -> Bool {
        ancestor == "/" || path == ancestor || path.hasPrefix(ancestor + "/")
    }

    static func join(_ dir: String, _ name: String) -> String {
        dir == "/" ? "/" + name : dir + "/" + name
    }

    static func parent(of path: String) -> String {
        guard let slash = path.lastIndex(of: "/"), slash != path.startIndex else { return "/" }
        return String(path[..<slash])
    }

    static func trimmed(_ path: String) -> String {
        var path = path
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return path
    }
}

/// The tab's git words (spec FR-009, FR-010, FR-011; contracts/tab-git-badge.md).
public enum GitText {
    /// `~/dev/x` for a folder in home, else the full path.
    public static func shortPath(_ url: URL, home: URL = CloudDrives.userHome) -> String {
        let path = GitRepo.trimmed(url.standardizedFileURL.path(percentEncoded: false))
        let homePath = GitRepo.trimmed(home.standardizedFileURL.path(percentEncoded: false))
        guard homePath != "/" else { return path }
        if path == homePath { return "~" }
        if path.hasPrefix(homePath + "/") { return "~" + path.dropFirst(homePath.count) }
        return path
    }

    /// `~/dev/wheel/school/web — git: develop (repository: ~/dev/wheel/school)`.
    public static func tooltip(folder: URL, location: GitLocation, home: URL = CloudDrives.userHome) -> String {
        L10n.tr("tab.git.tooltip", shortPath(folder, home: home), location.head.name, shortPath(location.root, home: home))
    }

    /// `<label>, git branch develop` / `<label>, git commit 1a2b3c4`.
    public static func accessibilityLabel(_ label: String, head: GitHead) -> String {
        switch head {
        case .branch(let name): L10n.tr("tab.git.branchLabel", label, name)
        case .detached(let hash): L10n.tr("tab.git.commitLabel", label, hash)
        }
    }

    /// The overflow menu item: `web — develop`.
    public static func menuTitle(_ name: String, head: GitHead) -> String {
        "\(name) — \(head.name)"
    }
}

/// How wide the badge may be next to the name (spec FR-008): the name first, then the badge.
public enum GitBadgeLayout {
    public static let height: Double = 15
    public static let gap: Double = 4
    public static let sidePadding: Double = 4
    public static let glyphWidth: Double = 9
    public static let glyphGap: Double = 2
    /// Below this a shortened badge says nothing useful (glyph + 2–3 characters) and is hidden.
    public static let minimumWidth: Double = 36

    /// The badge's natural width for a text of `textWidth`.
    public static func naturalWidth(textWidth: Double) -> Double {
        (sidePadding * 2 + glyphWidth + glyphGap + textWidth).rounded(.up)
    }

    /// The badge's width in `room` (the tab's content width) after a name of `nameWidth`; nil: hidden.
    public static func width(room: Double, nameWidth: Double, badgeWidth: Double) -> Double? {
        let space = room - nameWidth - gap
        guard badgeWidth > 0, space >= min(minimumWidth, badgeWidth) else { return nil }
        return min(badgeWidth, space)
    }
}
