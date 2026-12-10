import Foundation

/// 045: which cached pictures are still of use (FR-005). A tab that shows thumbnails or the ribbon keeps the
/// pictures of its folder and everything under it (a tree shows subfolders' files); a Found list with thumbnails
/// keeps everything (its items come from anywhere).
public enum PictureCacheRules {
    /// The folders whose pictures are kept: nil means "keep everything".
    public static func keptFolders(_ tabs: [TabState]) -> Set<String>? {
        var folders = Set<String>()
        for tab in tabs where ThumbnailRules.isShown(tab) || RibbonRules.isShown(tab) {
            if tab.isFound { return nil }
            folders.insert(normalized(tab.folder.path(percentEncoded: false)))
        }
        return folders
    }

    /// Whether a cached picture of `path` is still of use.
    public static func keeps(_ path: String, folders: Set<String>?) -> Bool {
        guard let folders else { return true }
        let path = normalized(path)
        return folders.contains { $0 == "/" || path.hasPrefix($0 + "/") }
    }

    private static func normalized(_ path: String) -> String {
        path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
    }
}
