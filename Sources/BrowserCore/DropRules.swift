import Darwin
import Foundation

/// The modifier keys held during a drag (005 data-model.md `DragModifiers`).
public struct DragModifiers: Sendable, Equatable {
    public var option: Bool
    public var command: Bool
    public var shift: Bool

    public init(option: Bool = false, command: Bool = false, shift: Bool = false) {
        self.option = option
        self.command = command
        self.shift = shift
    }

    /// FileManager's keys (007): ⌥ forces Copy and wins; ⌘ or ⇧ force Move; nil leaves it to the
    /// volumes.
    public var forced: DropOperation? {
        if option { return .copy }
        if command || shift { return .move }
        return nil
    }
}

/// What a drop does to its items (007).
public enum DropOperation: Sendable, Equatable {
    case copy
    case move

    var other: DropOperation { self == .copy ? .move : .copy }
}

/// What the dragging app allows (its operation mask, after macOS filtered it by the held keys).
public struct DragOffer: Sendable, Equatable {
    public var copy: Bool
    public var move: Bool

    public init(copy: Bool, move: Bool) {
        self.copy = copy
        self.move = move
    }

    func allows(_ operation: DropOperation) -> Bool { operation == .copy ? copy : move }
}

/// The folder a drop would copy into, and what to highlight for it (data-model.md `DropTarget`).
public struct DropTarget: Sendable, Equatable {
    public enum Place: Sendable, Equatable {
        /// The folder the pane shows: the whole list is highlighted.
        case pane
        /// A folder row or `..`: that row is highlighted.
        case row(Int)
        /// A tab: that tab is outlined.
        case tab(TabID)
    }

    public let folder: URL
    public let place: Place

    public init(folder: URL, place: Place) {
        self.folder = folder
        self.place = place
    }
}

/// Why a drop is refused (spec FR-008, 007), in the order the checks run. Every refusal is silent
/// (FileManager's "can't drop" has no reason either); 005's ⌘ / ⇧ explanation went away with 007.
public enum DropRefusal: Sendable, Equatable {
    case busy
    case noFile
    case sourceGone
    case targetMissing
    case intoItself
    case sameFolder
    /// The dragging app doesn't allow the operation (a forced one, or both).
    case operationNotOffered
}

/// What a drop does (data-model.md `DropVerdict`). Several items since 006; Move since 007.
public enum DropVerdict: Sendable, Equatable {
    case transfer(DropOperation, sources: [URL], into: URL)
    case refused(DropRefusal)

    public var operation: DropOperation? {
        if case .transfer(let operation, _, _) = self { return operation }
        return nil
    }

    public var isAccepted: Bool { operation != nil }
}

/// Every drag-and-drop decision (spec FR-005–FR-010, research R5–R7). Reads the disk with
/// `lstat` / `stat` only; never writes.
public enum DropRules {
    /// Where a drop over list row `row` lands (FR-005): a folder row, a link to a folder, or `..`
    /// mean that folder; anything else (a file, link to a file, broken link, package, the empty
    /// area) means the folder the pane shows. `nil` while the pane has no folder yet.
    public static func listTarget(rows: [Row], row: Int, paneFolder: URL?) -> DropTarget? {
        guard let paneFolder else { return nil }
        if rows.indices.contains(row) {
            switch rows[row] {
            case .parent(let parent):
                return DropTarget(folder: parent, place: .row(row))
            case .entry(let entry) where entry.kind == .folder || entry.kind == .linkToFolder:
                return DropTarget(folder: entry.url, place: .row(row))
            case .entry(let entry) where entry.kind == .file && entry.url.isFileURL
                && ArchiveFolder.opensOnReturnByName(entry.name):
                // 050 FR-060: an archive file row takes the drop into its top (the capability table decides).
                return DropTarget(folder: ArchiveURL.top(of: entry.url), place: .row(row))
            case .entry:
                break
            }
        }
        return DropTarget(folder: paneFolder, place: .pane)
    }

    /// Where a drop over a tab lands (FR-006): that tab's folder; `tab == nil` (the bar's empty
    /// strip or `+`) means the shown tab. The shown tab's folder is the one the pane shows now
    /// (`shownFolder`), since a stored tab value is only updated when the tab is left.
    public static func tabTarget(list: TabList, tab: TabID?, shownFolder: URL?) -> DropTarget? {
        let id = tab ?? list.activeID
        guard let state = list.tab(id) else { return nil }
        // 029: a Found tab is not a folder; drops on it are refused.
        if state.isFound { return nil }
        let folder = id == list.activeID ? (shownFolder ?? state.folder) : state.folder
        return DropTarget(folder: folder, place: .tab(id))
    }

    /// The verdict for dropping `items` into `target` (FR-008, FR-009; 007 FR-009). The same
    /// function runs on every hover update and again on release, so the two never disagree.
    /// FileManager's operation: ⌥ Copy; ⌘ or ⇧ Move; otherwise Move on the same volume and Copy
    /// across volumes. A forced operation the dragging app doesn't allow refuses; a default one
    /// falls back to the other when that is allowed.
    public static func verdict(items: [URL], target: URL, modifiers: DragModifiers, offer: DragOffer,
                               canStart: Bool) -> DropVerdict {
        guard canStart else { return .refused(.busy) }
        guard !items.isEmpty else { return .refused(.noFile) }
        let sources = items.map(normalized)
        // Every item must pass every check (006: any failing item refuses the whole drop).
        guard sources.allSatisfy(FileCopier.exists) else { return .refused(.sourceGone) }
        let folder = normalized(target)
        guard let targetID = folderIdentity(folder) else { return .refused(.targetMissing) }
        if sources.contains(where: { FileCopier.lands(inside: $0, target: folder) }) { return .refused(.intoItself) }
        if sources.contains(where: { PathRules.parent(of: $0).map { folderIdentity($0) == targetID } ?? false }) {
            return .refused(.sameFolder)
        }
        var operation = modifiers.forced ?? (sameVolume(sources[0], folder) ? .move : .copy)
        if !offer.allows(operation) {
            guard modifiers.forced == nil, offer.allows(operation.other) else { return .refused(.operationNotOffered) }
            operation = operation.other
        }
        return .transfer(operation, sources: sources, into: folder)
    }

    /// Whether `item` (not following a link) and `folder` (links followed) are on one volume.
    public static func sameVolume(_ item: URL, _ folder: URL) -> Bool {
        var a = stat()
        var b = stat()
        guard lstat(item.path, &a) == 0, stat(folder.path, &b) == 0 else { return false }
        return a.st_dev == b.st_dev
    }

    /// `url` as a plain path without a trailing slash, so `lstat` looks at a link itself.
    static func normalized(_ url: URL) -> URL {
        var path = url.standardizedFileURL.path(percentEncoded: false)
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return URL(filePath: path, directoryHint: .notDirectory)
    }

    /// The identity of the folder at `url`, links followed; `nil` when it is not a folder.
    private static func folderIdentity(_ url: URL) -> FileCopier.Identity? {
        var st = stat()
        guard stat(url.path, &st) == 0, st.st_mode & S_IFMT == S_IFDIR else { return nil }
        return FileCopier.Identity(device: st.st_dev, inode: st.st_ino)
    }
}
