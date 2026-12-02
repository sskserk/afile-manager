import Foundation

// 022: Delete (F8 Move to Trash, ⇧F8 Delete Permanently). The rules that decide what a delete acts on
// and how, following cmdr (crates/cmdr-operations/src/delete): pure, except `OnlineOnlyScan`, which only
// reads metadata.

/// What the user asked for.
public enum DeleteMode: Sendable, Equatable {
    /// F8: the system Trash.
    case trash
    /// ⇧F8: removed for good.
    case permanent
}

/// What the confirmation offers and the operation runs, after the cloud rule.
public enum DeleteRoute: Sendable, Equatable {
    case trash
    case permanent
    /// F8 over online-only content in a recoverable provider's drive (019's `CloudTrashRoute`): a
    /// permanent delete in the drive, whose service keeps its own trash. `everything`: every selected
    /// item was read as online-only (cmdr's "all" wording); otherwise "mixed".
    case deleteInDrive(CloudProvider, everything: Bool)

    /// The mode the operation runs in.
    public var mode: DeleteMode {
        if case .trash = self { return .trash }
        return .permanent
    }
}

/// One top-level item a delete acts on.
public struct DeleteItem: Sendable, Equatable {
    public let url: URL
    public let kind: ItemKind
    /// A file's size, when known (shown in the sheet's list).
    public let size: Int64?

    public init(url: URL, kind: ItemKind, size: Int64? = nil) {
        self.url = url
        self.kind = kind
        self.size = size
    }

    /// From a listing entry: a link of any kind is a link (only the link goes), a package is a folder.
    public init(entry: Entry) {
        let kind: ItemKind = switch entry.kind {
        case .folder, .package: .folder
        case .linkToFolder, .linkToFile, .brokenLink: .link
        case .file: .file
        }
        self.init(url: entry.url, kind: kind, size: kind == .file ? entry.size : nil)
    }

    public var name: String { url.lastPathComponent }
}

/// F8's cloud routing (cmdr `cloud_trash::routing_for_selection`), all-or-nothing across the selection.
public struct DeleteRouting: Sendable, Equatable {
    public private(set) var route: DeleteRoute
    /// Selected folders inside a recoverable provider's drive, whose contents must be walked for
    /// online-only files before Move to Trash can run (cmdr: a folder is answered by a walk).
    public private(set) var foldersToCheck: [URL]
    private var folderProvider: CloudProvider?

    /// ⇧F8: always the permanent delete; nothing to check.
    public static let permanent = DeleteRouting(route: .permanent, foldersToCheck: [], folderProvider: nil)

    /// F8. `isOnlineOnly` reads a file's own flag without following a link (`lstat`); an item it can't
    /// read answers false, so an unanswerable question means the Trash, never a delete.
    public static func forTrash(_ items: [DeleteItem], home: URL = CloudDrives.userHome,
                                isOnlineOnly: (URL) -> Bool = { CloudFileState.isOnlineOnly($0, followLinks: false) })
        -> DeleteRouting
    {
        var hits = 0
        var provider: CloudProvider?
        var folders: [URL] = []
        var folderProvider: CloudProvider?
        for item in items {
            // Would this path be deleted in its drive if it held online-only content?
            guard CloudTrashRoute.decide(item.url, onlineOnly: true, home: home) == .deleteInDrive,
                  let drive = CloudDrives.locate(item.url, home: home) else { continue }
            if item.kind == .folder {
                folders.append(item.url)
                folderProvider = folderProvider ?? drive.provider
            } else if isOnlineOnly(item.url) {
                hits += 1
                provider = provider ?? drive.provider
            }
        }
        if let provider {
            return DeleteRouting(route: .deleteInDrive(provider, everything: hits == items.count),
                                 foldersToCheck: [], folderProvider: nil)
        }
        return DeleteRouting(route: .trash, foldersToCheck: folders, folderProvider: folderProvider)
    }

    /// The walk's answer: a hit turns the gesture into the permanent delete, always in the "mixed"
    /// wording (one boolean for a whole subtree says nothing about its other files).
    public func afterFolderCheck(found: Bool) -> DeleteRouting {
        guard route == .trash, !foldersToCheck.isEmpty else { return self }
        guard found, let provider = folderProvider else {
            return DeleteRouting(route: .trash, foldersToCheck: [], folderProvider: nil)
        }
        return DeleteRouting(route: .deleteInDrive(provider, everything: false), foldersToCheck: [], folderProvider: nil)
    }

    /// Whether Move to Trash must wait for the folder walk.
    public var isChecking: Bool { route == .trash && !foldersToCheck.isEmpty }
}

/// Why a delete is refused before its sheet opens.
public enum DeleteRefusal: Sendable, Equatable {
    /// The home folder, or a folder holding it (cmdr `home_folder.rs`).
    case homeFolder(URL)
}

public enum DeleteRules {
    /// The sheet's list shows this many items, then "… and N more items" (cmdr `MAX_VISIBLE_ITEMS`).
    public static let maxListed = 10

    /// A refusal for the whole selection, or nil.
    public static func refusal(for urls: [URL], home: URL = CloudDrives.userHome) -> DeleteRefusal? {
        let homePath = CloudDrives.trimmed(home.standardizedFileURL.path(percentEncoded: false))
        for url in urls {
            let path = CloudDrives.trimmed(url.standardizedFileURL.path(percentEncoded: false))
            if path == homePath || path == "/" || homePath.hasPrefix(path + "/") { return .homeFolder(url) }
        }
        return nil
    }

    /// The name of the row the cursor goes to once `removing` are gone (spec FR-012): the cursor's own
    /// row if it stays, else the next row below that stays, else the nearest above; nil when only `..`
    /// (or nothing) is left.
    public static func cursorName(rows: [Row], cursor: Int, removing: Set<String>) -> String? {
        guard rows.indices.contains(cursor) else { return nil }
        let stays = { (row: Row) -> String? in
            guard let name = row.entry?.name, !removing.contains(name) else { return nil }
            return name
        }
        if let name = stays(rows[cursor]) { return name }
        for row in rows[(cursor + 1)...] { if let name = stays(row) { return name } }
        for row in rows[..<cursor].reversed() { if let name = stays(row) { return name } }
        return nil
    }
}

/// Walks a folder for online-only content (cmdr's `OnlineOnlyWatch`): metadata only (one `lstat` per
/// entry), never following links, stopping at the first hit. Runs only for a folder in a recoverable
/// provider's drive, while the F8 sheet is open.
public enum OnlineOnlyScan {
    public static func contains(in folder: URL,
                                isOnlineOnly: (String) -> Bool = { CloudFileState.of(path: $0, followLinks: false) == .onlineOnly },
                                isCancelled: () -> Bool = { false }) -> Bool {
        guard let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [],
                                                          options: [], errorHandler: { _, _ in true }) else { return false }
        for case let url as URL in walker {
            if isCancelled() { return false }
            if isOnlineOnly(url.path(percentEncoded: false)) { return true }
        }
        return false
    }
}
