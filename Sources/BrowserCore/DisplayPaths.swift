import Foundation

/// 021: paths as the copy / move dialog shows them, and typed text read back (spec 021 FR-009, FR-010,
/// data-model.md `DisplayPaths`). A path inside a cloud drive reads `Google Drive/My Drive/family`
/// (019's naming, never the account folder name), a path under home reads `~/…`. Pure: compares
/// strings against the home folder and the drives it is given; reads no disk.
public struct DisplayPaths: Sendable {
    public let home: URL
    /// The drives whose friendly name is unique among the drives given. A name shared by two drives
    /// (two Google accounts) is never used, so typed text is never ambiguous.
    public let drives: [CloudDrive]

    public init(home: URL, drives: [CloudDrive]) {
        self.home = home
        var seen = Set<String>()
        let distinct = drives.filter { seen.insert($0.path).inserted }
        var counts: [String: Int] = [:]
        for drive in distinct { counts[drive.name, default: 0] += 1 }
        // Longest root first, so a drive nested in another's folder (not expected) still wins.
        self.drives = distinct.filter { counts[$0.name] == 1 }.sorted { $0.path.count > $1.path.count }
    }

    /// The display form of an absolute path: `<Drive>/<below>`, else `~/…`, else the path. A trailing
    /// `/` is kept (it means "into this folder" in the To field).
    public func display(_ path: String) -> String {
        guard path.hasPrefix("/") else { return path }
        let into = path.count > 1 && path.hasSuffix("/")
        let bare = CloudDrives.trimmed(path)
        let tail = into ? "/" : ""
        for drive in drives {
            if let below = Self.below(bare, root: drive.path) { return drive.name + below + tail }
        }
        let homePath = CloudDrives.trimmed(home.standardizedFileURL.path(percentEncoded: false))
        if homePath != "/", let below = Self.below(bare, root: homePath) { return "~" + below + tail }
        return path
    }

    /// Typed text in a form 003's parser reads: a leading friendly drive name becomes the drive's real
    /// folder (`Google Drive` alone means into the drive); anything else (absolute, `~`, relative) is
    /// returned unchanged for `CopyTarget.resolve`.
    public func expand(_ text: String) -> String {
        for drive in drives.sorted(by: { $0.name.count > $1.name.count }) {
            if text == drive.name || text == drive.name + "/" { return drive.path + "/" }
            if text.hasPrefix(drive.name + "/") { return drive.path + text.dropFirst(drive.name.count) }
        }
        return text
    }

    /// `""` when `path` is `root`, `/<rest>` when it is inside it, nil otherwise.
    static func below(_ path: String, root: String) -> String? {
        if path == root { return "" }
        guard path.hasPrefix(root + "/") else { return nil }
        return String(path.dropFirst(root.count))
    }
}

extension DisplayPaths {
    /// The dialog's paths for this Mac: 019's discovered drives plus the drives holding `urls` (in case
    /// discovery could not read the container). Reads only the `CloudStorage` folder's names.
    public static func current(including urls: [URL], home: URL = CloudDrives.userHome) -> DisplayPaths {
        let drives = CloudDrives.discover(home: home) + urls.compactMap { CloudDrives.locate($0, home: home) }
        return DisplayPaths(home: home, drives: drives)
    }
}
