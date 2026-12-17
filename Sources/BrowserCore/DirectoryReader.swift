import Foundation

/// Why a folder could not be opened (data-model.md `ListingError`).
public enum ListingError: Error, Sendable, Equatable {
    case noPermission
    case notFound
    case notAFolder
    case unreadable(String)
    /// 019: in a cloud drive, a problem with the drive itself (signed out, offline, not allowed).
    case cloud(drive: String, app: String?, problem: CloudProblem)
    /// 030: a server folder could not be listed; the message names the app's own path (R13).
    case remote(RemoteError, RemoteErrorContext)
    /// 050: an archive could not be listed (FR-004, FR-086, FR-115).
    case archive(ArchiveError)

    /// The short text a pane shows (FR-021).
    public func message(folderName: String) -> String {
        switch self {
        case .cloud(let drive, let app, let problem):
            CloudText.listingFailed(folderName: folderName, drive: drive, app: app, problem: problem)
        case .noPermission: L10n.tr("reader.noPermission", folderName)
        case .notFound: L10n.tr("reader.notFound", folderName)
        case .notAFolder: L10n.tr("reader.notAFolder", folderName)
        case .unreadable(let reason): L10n.tr("reader.unreadable", folderName, reason)
        case .remote(let error, let context): RemoteText.message(error, context)
        case .archive(let error): error.message(archive: folderName)
        }
    }
}

/// Reads one folder's entries and their attributes. Never writes anything (FR-033).
public enum DirectoryReader {
    /// Prefetched for every entry. `isPackageKey` is deliberately absent: it costs a Launch
    /// Services lookup per entry (measured ~10x the rest), so it is asked only for directories
    /// whose name has an extension, since only those can be packages (research.md R5).
    static let keys: [URLResourceKey] = [
        .nameKey, .isDirectoryKey, .isSymbolicLinkKey, .isHiddenKey,
        .fileSizeKey, .contentModificationDateKey,
    ]

    /// Runs on the concurrent executor, never on the main actor (research.md R10).
    @concurrent
    public static func read(_ folder: URL) async throws(ListingError) -> FolderListing {
        try readSync(folder)
    }

    /// The synchronous body of `read`, for callers already off the main thread.
    public static func readSync(_ folder: URL) throws(ListingError) -> FolderListing {
        let urls: [URL]
        do {
            // Read through any symlinks in the path; entries keep the navigated path.
            urls = try FileManager.default.contentsOfDirectory(
                at: folder.resolvingSymlinksInPath(), includingPropertiesForKeys: keys, options: [])
        } catch {
            throw map(error, folder: folder)
        }
        let keySet = Set(keys)
        // 019: only inside a cloud drive is a file's online-only flag worth one `lstat`.
        let inCloudDrive = CloudDrives.locate(folder) != nil
            || CloudDrives.locate(folder.resolvingSymlinksInPath()) != nil
        var entries: [Entry] = []
        entries.reserveCapacity(urls.count)
        for url in urls {
            // Keep the navigated path: the URL is the folder (as navigated) + the name.
            let name = url.lastPathComponent
            let entryURL = folder.appending(path: name, directoryHint: .notDirectory)
            var entry = makeEntry(url: url, entryURL: entryURL, name: name, keys: keySet)
            entry.permissions = permissions(url, follow: entry.kind == .linkToFile || entry.kind == .linkToFolder)
            if inCloudDrive, entry.kind == .file, CloudFileState.isOnlineOnly(url, followLinks: false) {
                entry.isOnlineOnly = true
            }
            entries.append(entry)
        }
        return FolderListing(folder: folder, entries: entries)
    }

    private static func makeEntry(url: URL, entryURL: URL, name: String, keys: Set<URLResourceKey>) -> Entry {
        let hiddenByName = name.hasPrefix(".")
        guard let values = try? url.resourceValues(forKeys: keys) else {
            return Entry(url: entryURL, name: name, kind: .file, size: nil, modified: nil, isHidden: hiddenByName)
        }
        let isHidden = (values.isHidden ?? false) || hiddenByName
        if values.isSymbolicLink == true {
            let target = url.resolvingSymlinksInPath()
            let targetKeys: Set<URLResourceKey> = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey]
            guard target != url,
                  (try? target.checkResourceIsReachable()) == true,
                  let t = try? target.resourceValues(forKeys: targetKeys)
            else {
                return Entry(url: entryURL, name: name, kind: .brokenLink, size: nil,
                             modified: values.contentModificationDate, isHidden: isHidden)
            }
            let isDir = t.isDirectory ?? false
            return Entry(url: entryURL, name: name, kind: isDir ? .linkToFolder : .linkToFile,
                         size: t.fileSize.map(Int64.init), modified: t.contentModificationDate,
                         isHidden: isHidden)
        }
        let kind: EntryKind
        if values.isDirectory == true {
            kind = mayBePackage(name) && isPackage(url) ? .package : .folder
        } else {
            kind = .file
        }
        return Entry(url: entryURL, name: name, kind: kind, size: values.fileSize.map(Int64.init),
                     modified: values.contentModificationDate, isHidden: isHidden)
    }

    /// 023: one `lstat` (a reachable link: `stat`, so the target's mode) for the status bar's permissions.
    static func permissions(_ url: URL, follow: Bool) -> UInt16? {
        var info = stat()
        let result = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return -1 }
            return follow ? stat(path, &info) : lstat(path, &info)
        }
        guard result == 0 else { return nil }
        return UInt16(info.st_mode & 0o7777)
    }

    private static func mayBePackage(_ name: String) -> Bool {
        guard let dot = name.lastIndex(of: ".") else { return false }
        return dot != name.startIndex && name.index(after: dot) != name.endIndex
    }

    private static func isPackage(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isPackageKey]))?.isPackage ?? false
    }

    static func map(_ error: any Error, folder: URL) -> ListingError {
        let base = plainMap(error, folder: folder)
        // 019: inside a cloud drive, name the drive's own problem when there is one (cmdr friendly_error).
        guard let drive = CloudDrives.locate(folder) ?? CloudDrives.locate(folder.resolvingSymlinksInPath()) else {
            return base
        }
        return cloudMap(base, error: error, drive: drive, rootIsShut: CloudProblem.rootIsShut)
    }

    /// The cloud refinement of a listing error; `rootIsShut` is injected for tests.
    static func cloudMap(_ base: ListingError, error: any Error, drive: CloudDrive,
                         rootIsShut: (CloudDrive) -> Bool) -> ListingError {
        let named: (CloudProblem) -> ListingError = {
            .cloud(drive: drive.name, app: drive.provider.appName, problem: $0)
        }
        if let problem = CloudProblem.classify(error) { return named(problem) }
        switch base {
        case .noPermission:
            // A refused drive root is macOS privacy, not file permissions (cmdr tcc_paths).
            return rootIsShut(drive) ? named(.accessNotGranted) : base
        case .unreadable:
            return named(.providerUnavailable)
        case .notFound, .notAFolder, .cloud, .remote, .archive:
            return base
        }
    }

    private static func plainMap(_ error: any Error, folder: URL) -> ListingError {
        let ns = error as NSError
        let posix = (ns.userInfo[NSUnderlyingErrorKey] as? NSError).flatMap {
            $0.domain == NSPOSIXErrorDomain ? Int32($0.code) : nil
        }
        if ns.domain == NSCocoaErrorDomain {
            switch ns.code {
            case NSFileReadNoPermissionError: return .noPermission
            case NSFileReadNoSuchFileError, NSFileNoSuchFileError: return .notFound
            default: break
            }
        }
        switch posix {
        case EACCES, EPERM: return .noPermission
        case ENOENT: return .notFound
        case ENOTDIR: return .notAFolder
        default: break
        }
        if !PathRules.isExistingFolder(folder) {
            return FileManager.default.fileExists(atPath: folder.path) ? .notAFolder : .notFound
        }
        let reason = ns.localizedFailureReason ?? ns.localizedDescription
        return .unreadable(reason.trimmingCharacters(in: CharacterSet(charactersIn: ". ")))
    }
}
