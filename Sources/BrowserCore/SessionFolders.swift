import Foundation

/// Where a saved folder that is gone lands (015 FR-011, research R5), shared by tabs (004's fallback)
/// and the terminal's start folder (the active pane's, 016): the nearest existing parent, but home when that walk would end at
/// `/` or `/Volumes` (a folder on a volume that is no longer mounted goes home, as 001 does on eject).
public enum SessionFolders {
    private static let volumes = "/Volumes"

    /// `folder` if it is an existing folder now, else `fallback(for:)`.
    public static func resolve(_ folder: URL, home: URL,
                               isFolder: (URL) -> Bool = PathRules.isExistingFolder) -> URL {
        let standard = folder.standardizedFileURL
        if isFolder(standard) { return standard }
        return fallback(for: standard, home: home, isFolder: isFolder)
    }

    /// The nearest existing ancestor of `target`, not `target` itself; home instead of `/` or
    /// `/Volumes` (unless `target` is that folder).
    public static func fallback(for target: URL, home: URL,
                                isFolder: (URL) -> Bool = PathRules.isExistingFolder) -> URL {
        let standard = target.standardizedFileURL
        let start = PathRules.parent(of: standard) ?? URL(filePath: "/", directoryHint: .isDirectory)
        let ancestor = PathRules.nearestExistingAncestor(of: start, exists: isFolder)
        let path = ancestor.path(percentEncoded: false).trimmingTrailingSlash
        let targetPath = standard.path(percentEncoded: false).trimmingTrailingSlash
        if path == "/" || path == volumes, targetPath != path {
            return home.standardizedFileURL
        }
        return ancestor
    }

    /// The terminal's start folder: the active pane's folder (016 FR-006, Far), resolved now; home
    /// when there is none.
    public static func shellStart(folder: String?, home: URL,
                                  isFolder: (URL) -> Bool = PathRules.isExistingFolder) -> URL {
        guard let folder, folder.hasPrefix("/") else { return home.standardizedFileURL }
        return resolve(URL(filePath: folder, directoryHint: .isDirectory), home: home, isFolder: isFolder)
    }
}
