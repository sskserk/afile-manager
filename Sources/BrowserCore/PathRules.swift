import Foundation

public enum PathRules {
    /// The folder `..` leads to; `nil` only for `/`. Purely lexical, so a folder reached
    /// through a symlink goes back to the folder that holds the link.
    public static func parent(of folder: URL) -> URL? {
        let path = folder.standardizedFileURL.path
        if path == "/" || path.isEmpty { return nil }
        return folder.standardizedFileURL.deletingLastPathComponent()
    }

    /// The closest folder at or above `folder` for which `exists` is true; `/` at worst.
    public static func nearestExistingAncestor(of folder: URL, exists: (URL) -> Bool) -> URL {
        var current: URL? = folder.standardizedFileURL
        while let url = current {
            if exists(url) { return url }
            current = parent(of: url)
        }
        return URL(filePath: "/", directoryHint: .isDirectory)
    }

    /// Whether `url` is a readable folder right now.
    public static func isExistingFolder(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    /// The name shown for a folder: its last component, or the startup volume's name for `/`.
    public static func displayName(of folder: URL) -> String {
        let path = folder.standardizedFileURL.path
        if path == "/" {
            let name = (try? folder.resourceValues(forKeys: [.volumeNameKey]))?.volumeName
            return name ?? "/"
        }
        // 019: a cloud drive's root reads "Google Drive", not its account folder's name.
        return CloudDrives.rootName(folder) ?? folder.lastPathComponent
    }
}
