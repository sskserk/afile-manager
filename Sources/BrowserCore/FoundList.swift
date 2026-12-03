import Foundation

/// One search result (data-model.md `FoundItem`): the real item and its folder as shown.
public struct FoundItem: Sendable, Equatable {
    /// Its real URL (never resolved); `identity` = `relativeFolder` + name.
    public let entry: Entry
    /// From the display root, ending `/`; `./` for the root itself; absolute (`~` abbreviated) without one.
    public let relativeFolder: String

    public init(entry: Entry, relativeFolder: String) {
        var entry = entry
        entry.identity = relativeFolder + entry.name
        self.entry = entry
        self.relativeFolder = relativeFolder
    }

    public init(node: FindNode, displayRoot: URL?, home: URL) {
        let entry = Entry(url: URL(filePath: node.path, directoryHint: .notDirectory), name: node.name, kind: node.kind,
                          size: node.size, modified: node.modified, isHidden: node.isHidden,
                          isOnlineOnly: node.isDataless && !node.kind.isFolderLike, permissions: node.permissions)
        self.init(entry: entry, relativeFolder: Self.relativeFolder(of: FindPaths.parent(of: node.path),
                                                                    displayRoot: displayRoot, home: home))
    }

    /// The Folder column's text for an item in `folder` (a path).
    public static func relativeFolder(of folder: String, displayRoot: URL?, home: URL) -> String {
        if let displayRoot {
            let root = displayRoot.standardizedFileURL.path
            if folder == root { return "./" }
            if FindPaths.isInside(folder, root) {
                let rest = root == "/" ? String(folder.dropFirst()) : String(folder.dropFirst(root.count + 1))
                return rest + "/"
            }
        }
        let homePath = home.standardizedFileURL.path
        if FindPaths.isInside(folder, homePath) {
            let rest = String(folder.dropFirst(homePath.count))
            return "~" + rest + "/"
        }
        return folder == "/" ? "/" : folder + "/"
    }
}

/// The results a Found tab holds (data-model.md `FoundList`). Compared by `id` and `revision` only, so a
/// tab comparison stays cheap.
public struct FoundList: Sendable, Equatable {
    public let id: UUID
    public private(set) var revision: Int
    public let query: FindQuery
    public let roots: FindRoots
    public private(set) var items: [FoundItem]
    public private(set) var summary: FindSummary

    public init(id: UUID = UUID(), revision: Int = 0, query: FindQuery, roots: FindRoots, items: [FoundItem],
                summary: FindSummary) {
        self.id = id
        self.revision = revision
        self.query = query
        self.roots = roots
        self.items = items
        self.summary = summary
    }

    public static func == (lhs: FoundList, rhs: FoundList) -> Bool {
        lhs.id == rhs.id && lhs.revision == rhs.revision
    }

    public var entries: [Entry] { items.map(\.entry) }

    /// The Found tab's title: "Found: <masks as typed>".
    public var title: String { FindText.tabTitle(FileMask(parsing: query.masks).displayText) }

    /// "2 folders, 5 files in ~/dev/wheel/school", plus "stopped" / "first 10,000 shown".
    public func infoLine(home: URL = CloudDrives.userHome) -> String {
        FindText.infoLine(summary: summary, root: FindText.rootText(roots, home: home))
    }

    /// The relative folder of the item at `url`, if it is one of these results.
    public func relativeFolder(of url: URL) -> String? {
        let path = url.standardizedFileURL.path
        return items.first { $0.entry.url.standardizedFileURL.path == path }?.relativeFolder
    }

    /// FR-028: drops items that are gone and refreshes the rest from `read` (one metadata read each);
    /// the counts follow. The revision changes only when something did.
    public func removingMissing(read: (URL) -> Entry?) -> FoundList {
        var next = self
        var kept: [FoundItem] = []
        kept.reserveCapacity(items.count)
        for item in items {
            guard let fresh = read(item.entry.url) else { continue }
            kept.append(FoundItem(entry: fresh, relativeFolder: item.relativeFolder))
        }
        guard kept != items else { return self }
        next.items = kept
        next.summary.foldersFound = kept.count { $0.entry.kind.isFolderLike }
        next.summary.filesFound = kept.count - next.summary.foldersFound
        next.revision += 1
        return next
    }

    /// Search again's results for this tab (Panel from a rerun): same id, new revision.
    public func replacing(items: [FoundItem], summary: FindSummary) -> FoundList {
        var next = self
        next.items = items
        next.summary = summary
        next.revision += 1
        return next
    }

    /// One `lstat` (a link: one `stat` more) of `url`, as an entry; nil when nothing is there. Never opens
    /// the item, so an online-only file stays online-only.
    public static func liveEntry(_ url: URL) -> Entry? {
        let path = url.standardizedFileURL.path
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        let node = LiveFindFileSystem.makeNode(path: path, name: url.lastPathComponent, info: info, depth: 1)
        return Entry(url: url, name: node.name, kind: node.kind, size: node.size, modified: node.modified,
                     isHidden: node.isHidden, isOnlineOnly: node.isDataless && !node.kind.isFolderLike,
                     permissions: node.permissions)
    }
}

/// Copy, move and delete of found items from many folders (029 FR-026, FR-027, research R9). Pure.
public enum FoundTransfer {
    /// Leaves out every source inside another source folder of the list (that folder brings it).
    public static func pruneNested(_ sources: [URL], isFolder: (URL) -> Bool) -> (kept: [URL], inside: Int) {
        let folders = sources.filter(isFolder).map { $0.standardizedFileURL.path }
        var kept: [URL] = []
        var inside = 0
        for source in sources {
            let path = source.standardizedFileURL.path
            if folders.contains(where: { $0 != path && FindPaths.isInside(path, $0) }) {
                inside += 1
            } else {
                kept.append(source)
            }
        }
        return (kept, inside)
    }

    /// One target in `folder` per source: the first holder of a name keeps it; a later source whose name
    /// is taken (letter case and Unicode normalization ignored, as APFS compares) gets the first free
    /// `name (N).ext` among the batch and `existing` (the destination's names).
    public static func targets(for sources: [(url: URL, isFolder: Bool)], into folder: URL,
                               existing: Set<String>) -> [URL] {
        let existingKeys = Set(existing.map(key))
        var taken = Set<String>()
        var result: [URL] = []
        for source in sources {
            let name = source.url.lastPathComponent
            var chosen = name
            if taken.contains(key(name)) {
                let (stem, ext) = UniqueName.split(name: name, isFolder: source.isFolder)
                let (base, start) = UniqueName.splitSequence(stem)
                var counter = start
                repeat {
                    chosen = UniqueName.numberedName(base: base, ext: ext, counter: counter)
                    counter += 1
                } while taken.contains(key(chosen)) || existingKeys.contains(key(chosen))
            }
            taken.insert(key(chosen))
            result.append(folder.appending(path: chosen, directoryHint: .notDirectory))
        }
        return result
    }

    /// How many targets got a new name.
    public static func renamedCount(sources: [URL], targets: [URL]) -> Int {
        zip(sources, targets).count { $0.lastPathComponent != $1.lastPathComponent }
    }

    /// Whether the sources come from more than one folder (the dialog then numbers same names).
    public static func spansFolders(_ sources: [URL]) -> Bool {
        Set(sources.map { $0.deletingLastPathComponent().standardizedFileURL.path }).count > 1
    }

    /// The cloud drives whose online-only content F8 would delete in place (022's rule, per item).
    public static func cloudDrives(of items: [DeleteItem], home: URL = CloudDrives.userHome,
                                   isOnlineOnly: (URL) -> Bool = { CloudFileState.isOnlineOnly($0, followLinks: false) })
        -> Set<CloudDrive>
    {
        var drives = Set<CloudDrive>()
        for item in items {
            guard CloudTrashRoute.decide(item.url, onlineOnly: true, home: home) == .deleteInDrive,
                  let drive = CloudDrives.locate(item.url, home: home) else { continue }
            if item.kind == .folder || isOnlineOnly(item.url) { drives.insert(drive) }
        }
        return drives
    }

    /// F8 across drives (FR-027): refused when online-only content of more than one drive, or of one drive
    /// plus items outside it, is selected; nil when 022 can go ahead.
    public static func deleteRefusal(_ items: [DeleteItem], home: URL = CloudDrives.userHome,
                                     isOnlineOnly: (URL) -> Bool = { CloudFileState.isOnlineOnly($0, followLinks: false) })
        -> String?
    {
        let drives = cloudDrives(of: items, home: home, isOnlineOnly: isOnlineOnly)
        guard let drive = drives.first else { return nil }
        if drives.count > 1 { return FindText.deleteMultiDrive }
        let outside = items.contains { CloudDrives.locate($0.url, home: home) != drive }
        return outside ? FindText.deleteMultiDrive : nil
    }

    static func key(_ name: String) -> String {
        name.precomposedStringWithCanonicalMapping.lowercased()
    }
}
