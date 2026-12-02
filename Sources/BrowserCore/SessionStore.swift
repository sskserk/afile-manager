import Foundation

/// Where the session's bytes live: a file in the app, memory in tests (Constitution VII).
public protocol SessionStore: AnyObject {
    /// The saved bytes, or nil when there are none (or too many to be a session).
    func read() -> Data?
    func write(_ data: Data) throws
    /// Deletes what is saved (Clear Saved Session, restoring turned off).
    func remove()
}

/// `session.json` in the app's own Application Support folder (015 research R1, R3): the folder is
/// private (0700), the file owner-only (0600), and every write is atomic (temporary file, rename).
public final class FileSessionStore: SessionStore {
    public static let fileName = "session.json"
    /// The folder name when the app runs without a bundle (`swift run`).
    public static let fallbackBundleID = "local.filemanager.FileManager"

    public let folder: URL
    /// `session.json`, or `favorites.json` for 017's favourites (the same rules, its own file).
    public let name: String
    public var file: URL { folder.appending(path: name, directoryHint: .notDirectory) }

    public init(folder: URL, fileName: String = FileSessionStore.fileName) {
        self.folder = folder
        self.name = fileName
    }

    /// `~/Library/Application Support/<bundle id>/`.
    public static func defaultFolder(applicationSupport: URL, bundleID: String?) -> URL {
        let name = bundleID.flatMap { $0.isEmpty ? nil : $0 } ?? fallbackBundleID
        return applicationSupport.appending(path: name, directoryHint: .isDirectory)
    }

    public func read() -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        // One byte more than allowed tells an oversized file apart without reading all of it.
        guard let data = try? handle.read(upToCount: SessionCodec.maxBytes + 1),
              data.count <= SessionCodec.maxBytes else { return nil }
        return data
    }

    public func write(_ data: Data) throws {
        let files = FileManager.default
        try files.createDirectory(at: folder, withIntermediateDirectories: true,
                                  attributes: [.posixPermissions: 0o700])
        try data.write(to: file, options: [.atomic])
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path(percentEncoded: false))
    }

    public func remove() {
        try? FileManager.default.removeItem(at: file)
    }
}
