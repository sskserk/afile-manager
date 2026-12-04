import Foundation

/// Far Manager's command-line insertion keys (012): what each one types into the shell's line.
public enum CommandInsertion: Sendable, Equatable, CaseIterable {
    /// ⌃Return / ⌃J (Far Ctrl+Enter, Ctrl+J).
    case activeName
    /// ⌃⇧Return (Far Ctrl+Shift+Enter).
    case otherName
    /// ⌃F (Far Ctrl+F).
    case activeFullPath
    /// ⌃; (Far Ctrl+;).
    case otherFullPath
    /// ⌃[ / ⌃] (Far Ctrl+[ / Ctrl+]).
    case leftFolder, rightFolder
    /// ⌃⇧[ / ⌃⇧] (Far Ctrl+Shift+[ / Ctrl+Shift+]).
    case activeFolder, otherFolder

    /// The menu title.
    public var title: String {
        switch self {
        case .activeName: L10n.tr("ins.activeName")
        case .otherName: L10n.tr("ins.otherName")
        case .activeFullPath: L10n.tr("ins.activeFullPath")
        case .otherFullPath: L10n.tr("ins.otherFullPath")
        case .leftFolder: L10n.tr("ins.leftFolder")
        case .rightFolder: L10n.tr("ins.rightFolder")
        case .activeFolder: L10n.tr("ins.activeFolder")
        case .otherFolder: L10n.tr("ins.otherFolder")
        }
    }
}

/// What an insertion reads from a pane.
public struct PaneSnapshot: Sendable, Equatable {
    public var folder: URL?
    public var cursor: Row?
    /// 031 (030 contract "Insertion keys"): a server pane's `user@host:` and folder; paths are inserted in that
    /// scp/rsync form.
    public var remote: RemotePlace?

    public init(folder: URL?, cursor: Row?, remote: RemotePlace? = nil) {
        self.folder = folder
        self.cursor = cursor
        self.remote = remote
    }
}

/// A server pane as the insertion keys see it.
public struct RemotePlace: Sendable, Equatable {
    /// `user@host:` (`user@` only when known).
    public var prefix: String
    /// The folder shown.
    public var folder: String

    public init(prefix: String, folder: String) {
        self.prefix = prefix
        self.folder = folder
    }

    /// The prefix of a connection: its User (else the resolved one) and its Host as written.
    public static func prefix(_ connection: Connection, resolvedUser: String?) -> String {
        let user = connection.user ?? resolvedUser
        return (user.map { "\($0)@" } ?? "") + SFTPAddress.hostText(connection.host) + ":"
    }
}

extension CommandInsertion {
    /// The quoted word plus a space (Far), or nil when there is nothing to insert.
    public func text(active: PaneSnapshot, other: PaneSnapshot, activeSide: Side) -> String? {
        let left = activeSide == .left ? active : other
        let right = activeSide == .left ? other : active
        let word: String? = switch self {
        case .activeName: Self.name(active)
        case .otherName: Self.name(other)
        case .activeFullPath: Self.fullPath(active)
        case .otherFullPath: Self.fullPath(other)
        case .leftFolder: Self.folder(left)
        case .rightFolder: Self.folder(right)
        case .activeFolder: Self.folder(active)
        case .otherFolder: Self.folder(other)
        }
        return word.map { ShellQuote.word($0) + " " }
    }

    /// The cursor's name; `..` on the parent row.
    static func name(_ pane: PaneSnapshot) -> String? {
        switch pane.cursor {
        case .entry(let entry): entry.name
        case .parent: ".."
        case nil: nil
        }
    }

    /// The cursor item's path; the folder's own path on `..` (Far).
    static func fullPath(_ pane: PaneSnapshot) -> String? {
        if let remote = pane.remote {
            switch pane.cursor {
            case .entry(let entry): return RemoteURL.ref(of: entry.url).map { remote.prefix + $0.path }
            case .parent: return remote.prefix + remoteFolder(remote.folder)
            case nil: return nil
            }
        }
        switch pane.cursor {
        case .entry(let entry): return entry.url.path(percentEncoded: false).trimmingTrailingSlash
        case .parent: return pane.folder.flatMap(Self.folderPath)
        case nil: return nil
        }
    }

    static func folder(_ pane: PaneSnapshot) -> String? {
        if let remote = pane.remote { return remote.prefix + remoteFolder(remote.folder) }
        return pane.folder.flatMap(Self.folderPath)
    }

    static func remoteFolder(_ path: String) -> String {
        let clean = RemotePath.normalize(path)
        return clean == "/" ? "/" : clean + "/"
    }

    /// A folder path ending with `/`.
    static func folderPath(_ url: URL) -> String? {
        let path = url.path(percentEncoded: false).trimmingTrailingSlash
        return path == "/" ? "/" : path + "/"
    }
}

extension String {
    var trimmingTrailingSlash: String {
        var path = self
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return path
    }
}
