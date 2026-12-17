import Foundation

/// What each menu item acts on, and the small text rules around it (data-model.md "Rules").
public enum MenuTargets {
    /// Whether a row-menu item applies to an entry of `kind` (spec FR-006).
    public static func applies(_ item: MenuItem, to kind: EntryKind) -> Bool {
        switch item {
        case .open:
            kind == .file || kind == .linkToFile
        case .openWith, .share, .quickLook:
            kind != .brokenLink
        case .copy, .move, .rename, .moveToTrash, .deletePermanently, .showInFinder, .openTerminalHere, .copyName, .copyPath, .getInfo,
             .newFolder, .newFile:
            true
        case .openInOtherPane:
            kind.isFolderLike
        case .archive, .quickArchive, .archiveEach:
            kind != .brokenLink
        case .extractArchive:
            kind == .file || kind == .linkToFile
        case .addToFavorites, .removeFromFavorites:
            // 017: real folders only; a package (`.app`) is not a favourite folder.
            kind == .folder || kind == .linkToFolder
        case .copyFolderName, .openFolderInOtherPane, .swapPanes, .newTabHere, .infoPanel, .quickViewPanel,
             .showHiddenFiles, .showThumbnails, .showTree:
            false
        // 035: a tree's folder rows (folders and links to folders).
        case .treeExpand, .treeCollapse, .treeExpandAll, .treeMakeRoot, .treeCopyHere, .treeMoveHere:
            TreeRules.canOpen(kind)
        case .toggleSelection, .selectAll, .deselectAll, .selectSameKind, .invertSelection, .selectFiles,
             .deselectFiles:
            true
        }
    }

    /// The item a cursor-row command acts on: the entry, or the pane's folder on `..` or with no
    /// row (FileManager's Copy path on `..` copies the folder).
    public static func pathTarget(cursor: Row?, folder: URL) -> URL {
        cursor?.entry?.url ?? folder
    }

    /// The name Copy filename / Copy “‹name›” copies for the cursor row.
    public static func nameTarget(cursor: Row?, folder: URL) -> String {
        if let entry = cursor?.entry { return entry.name }
        return folderName(of: folder)
    }

    /// Copy path / Copy filename for several items (006, FileManager `copySelectionOr`): one line
    /// per item, in list order, no trailing newline.
    public static func lines(_ items: [URL], names: Bool) -> String {
        items.map { names ? $0.lastPathComponent : $0.path }.joined(separator: "\n")
    }

    /// Open terminal here: a folder-like cursor row, else the pane's folder (FileManager's
    /// `resolveTerminalFolder`).
    public static func terminalFolder(cursor: Row?, folder: URL) -> URL {
        if let entry = cursor?.entry, entry.kind.isFolderLike { return entry.url }
        return folder
    }

    /// A folder's own name; the root has none and copies as itself (`/`).
    public static func folderName(of folder: URL) -> String {
        let path = folder.standardizedFileURL.path
        if path == "/" || path.isEmpty { return "/" }
        return folder.standardizedFileURL.lastPathComponent
    }

    /// Open with's order: the default app first (marked), then the others in the system's order,
    /// without duplicates.
    public static func openWithOrder(apps: [URL], defaultApp: URL?) -> [(url: URL, isDefault: Bool)] {
        var seen = Set<String>()
        var out: [(url: URL, isDefault: Bool)] = []
        let key = { (url: URL) in url.standardizedFileURL.path }
        if let defaultApp {
            seen.insert(key(defaultApp))
            out.append((defaultApp, true))
        }
        for app in apps where seen.insert(key(app)).inserted {
            out.append((app, false))
        }
        return out
    }

    /// `name` cut to `max` characters with a middle ellipsis, keeping the extension when it fits
    /// (FileManager's `truncate_for_menu_label`).
    public static func middleTruncate(_ name: String, max: Int = 50) -> String {
        let chars = Array(name)
        guard chars.count > max, max >= 3 else { return name }
        let ellipsis: Character = "…"
        var tail: [Character] = []
        if let dot = chars.lastIndex(of: "."), dot > 0 {
            let ext = Array(chars[dot...])
            if ext.count <= max / 2 { tail = ext }
        }
        let room = max - 1 - tail.count
        let stem = tail.isEmpty ? chars : Array(chars[..<(chars.count - tail.count)])
        let front = (room + 1) / 2
        let back = room - front
        return String(stem.prefix(front)) + String(ellipsis) + String(stem.suffix(back)) + String(tail)
    }
}
