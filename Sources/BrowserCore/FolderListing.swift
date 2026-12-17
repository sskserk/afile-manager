import Foundation

/// One table row: the `..` row or an entry (data-model.md `Row`).
public enum Row: Sendable, Equatable {
    case parent(URL)
    case entry(Entry)

    public var entry: Entry? {
        if case .entry(let entry) = self { return entry }
        return nil
    }

    /// Identity used to keep the cursor across re-reads and re-sorts (029: `Entry.identity`, the name in a
    /// folder, the relative path in a Found list).
    var key: String {
        switch self {
        case .parent: ".."
        case .entry(let entry): "/" + entry.identity
        }
    }
}

/// The result of reading one folder (data-model.md `FolderListing`).
public struct FolderListing: Sendable {
    /// The folder as navigated (may go through a symlink).
    public let folder: URL
    /// `nil` only at the file-system root.
    public let parent: URL?
    /// All entries, hidden ones included, in read order.
    public let entries: [Entry]
    /// 050: inside an archive, the archive's whole entry list (the same object `ArchiveSessions` keeps, no copy). The
    /// pane holds it while it shows the folder, so the sessions' limit can't drop a listing a pane shows (045 "views
    /// keep what they show"; F5, drags and the status line read it).
    public internal(set) var archive: ArchiveListing?

    public init(folder: URL, entries: [Entry]) {
        self.folder = folder
        self.parent = Self.parent(of: folder)
        self.entries = entries
    }

    /// The `..` target: the parent folder; 030: on a server its parent path, and at the server's `/` the
    /// pane's Connections list (Far NetBox: going above the root returns to the sessions).
    static func parent(of folder: URL) -> URL? {
        if let archive = ArchiveURL.ref(of: folder) { return archive.parent }
        guard let ref = RemoteURL.ref(of: folder) else { return PathRules.parent(of: folder) }
        guard let up = RemotePath.parent(of: ref.path) else { return RemoteURL.connectionsList }
        return RemoteURL.make(ref.with(path: up))
    }

    /// Filters hidden entries, sorts, and prepends `..` when there is a parent.
    public func rows(showHidden: Bool, sort: SortOrder) -> [Row] {
        let visible = showHidden ? entries : entries.filter { !$0.isHidden }
        var rows: [Row] = []
        rows.reserveCapacity(visible.count + 1)
        if let parent { rows.append(.parent(parent)) }
        rows.append(contentsOf: Sorting.sorted(visible, by: sort).map(Row.entry))
        return rows
    }
}
