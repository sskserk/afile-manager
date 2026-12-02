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

    public init(folder: URL?, cursor: Row?) {
        self.folder = folder
        self.cursor = cursor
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
        switch pane.cursor {
        case .entry(let entry): entry.url.path(percentEncoded: false).trimmingTrailingSlash
        case .parent: pane.folder.flatMap(Self.folderPath)
        case nil: nil
        }
    }

    static func folder(_ pane: PaneSnapshot) -> String? {
        pane.folder.flatMap(Self.folderPath)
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
