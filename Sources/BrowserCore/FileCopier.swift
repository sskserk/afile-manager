import Darwin
import Foundation

/// The low-level file steps of a copy (research R2–R5). Every function here works on paths the
/// engine hands it; nothing decides what to copy.
public enum FileCopier {
    /// Hidden temporary names in the target folder (spec Assumptions).
    public static let tempPrefix = ".filemanager-tmp-"

    /// Thrown when a copy step sees the cancel flag.
    struct Cancelled: Error {}

    // MARK: - Facts

    /// Whether anything is at `url` (a dangling link counts).
    public static func exists(_ url: URL) -> Bool {
        var st = stat()
        return lstat(url.path, &st) == 0
    }

    static func lstatInfo(_ url: URL) -> stat? {
        var st = stat()
        return lstat(url.path, &st) == 0 ? st : nil
    }

    /// File, folder or link; `nil` for sockets, FIFOs and devices.
    static func kind(of st: stat) -> ItemKind? {
        switch st.st_mode & S_IFMT {
        case S_IFDIR: .folder
        case S_IFLNK: .link
        case S_IFREG: .file
        default: nil
        }
    }

    static func modified(of st: stat) -> Date {
        date(st.st_mtimespec)
    }

    static func date(_ ts: timespec) -> Date {
        Date(timeIntervalSince1970: TimeInterval(ts.tv_sec) + TimeInterval(ts.tv_nsec) / 1_000_000_000)
    }

    /// The facts of whatever is at `url`, not following a link. Non-regular, non-folder items
    /// count as files.
    static func facts(at url: URL) -> ItemFacts? {
        guard let st = lstatInfo(url) else { return nil }
        let kind = kind(of: st) ?? .file
        return ItemFacts(kind: kind, size: kind == .folder ? nil : Int64(st.st_size), modified: modified(of: st))
    }

    struct Identity: Equatable {
        let device: Int32
        let inode: UInt64
    }

    /// The item's own identity (a link's, not its target's).
    static func identity(_ url: URL) -> Identity? {
        lstatInfo(url).map { Identity(device: $0.st_dev, inode: $0.st_ino) }
    }

    /// Whether `target`, or any folder it would sit in, is the folder `source` itself, reached by
    /// any route (links, letter case). Compared by identity (research R5).
    public static func lands(inside source: URL, target: URL) -> Bool {
        var st = stat()
        guard lstat(source.path, &st) == 0, kind(of: st) == .folder else { return false }
        let sourceID = Identity(device: st.st_dev, inode: st.st_ino)
        // Walk the path as written and, since a link's parent is not its target's parent, the
        // same path with its existing part resolved (005: a link that points inside `source`).
        for start in [target.standardizedFileURL, resolvedPath(of: target)] {
            var url = start
            while true {
                var at = stat()
                if stat(url.path, &at) == 0, Identity(device: at.st_dev, inode: at.st_ino) == sourceID { return true }
                guard let parent = PathRules.parent(of: url) else { break }
                url = parent
            }
        }
        return false
    }

    /// `url` with links resolved in its longest existing part; the rest is appended unchanged.
    static func resolvedPath(of url: URL) -> URL {
        var existing = url.standardizedFileURL
        var rest: [String] = []
        while !exists(existing), let parent = PathRules.parent(of: existing) {
            rest.insert(existing.lastPathComponent, at: 0)
            existing = parent
        }
        guard let real = realpath(existing.path, nil) else { return url.standardizedFileURL }
        defer { free(real) }
        var resolved = URL(filePath: String(cString: real), directoryHint: .isDirectory)
        for part in rest { resolved = resolved.appending(path: part, directoryHint: .notDirectory) }
        return resolved
    }

    /// The names in a folder, sorted, `.` and `..` left out.
    static func childNames(of folder: URL) throws -> [String] {
        guard let dir = opendir(folder.path) else {
            let code = errno
            let reason = String(cString: strerror(code))
            if code == ENOENT { throw CopyFailure(.sourceGone, path: folder.path, reason: reason) }
            throw CopyFailure(.sourceUnreadable, path: folder.path, reason: reason)
        }
        defer { closedir(dir) }
        var names: [String] = []
        while let entry = readdir(dir) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                String(cString: UnsafeRawPointer($0).assumingMemoryBound(to: CChar.self))
            }
            if name != ".", name != ".." { names.append(name) }
        }
        return names.sorted()
    }

    // MARK: - Files

    /// A complete copy waiting under a temporary name.
    struct Staged {
        let temp: URL
        /// Locked / append-only flags cleared on the temp, restored after landing.
        let deferredFlags: UInt32
    }

    /// Copies a file or link (as a link) to a new temporary sibling inside `folder`, with its
    /// metadata. `onBytes` gets the bytes copied so far of this file and returns false to stop.
    static func stage(_ source: URL, in folder: URL, finalName: String, allowClone: Bool,
                      onBytes: @escaping (Int64) -> Bool) throws -> Staged {
        let temp = folder.appending(path: tempPrefix + UUID().uuidString, directoryHint: .notDirectory)
        let context = DataProgress(onBytes)
        let flags: copyfile_flags_t = allowClone
            ? copyfile_flags_t(COPYFILE_CLONE)
            : copyfile_flags_t(COPYFILE_ALL | COPYFILE_EXCL | COPYFILE_NOFOLLOW_SRC)
        let state = copyfile_state_alloc()
        defer { copyfile_state_free(state) }
        let rc: Int32 = withExtendedLifetime(context) {
            copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CB), unsafeBitCast(copyStatusCallback, to: UnsafeRawPointer.self))
            copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CTX), Unmanaged.passUnretained(context).toOpaque())
            return copyfile(source.path, temp.path, state, flags)
        }
        if rc != 0 {
            let code = errno
            removeTemp(temp)
            if context.stopped || code == ECANCELED { throw Cancelled() }
            throw CopyFailure.classify(errno: code, source: source, destination: folder.appending(path: finalName))
        }
        // Rename-blocking flags go on after landing (cmdr: "Rename-blocking metadata goes on
        // AFTER the landing").
        var deferred: UInt32 = 0
        if let st = lstatInfo(temp) {
            let blockers = st.st_flags & UInt32(UF_IMMUTABLE | UF_APPEND)
            if blockers != 0 {
                deferred = st.st_flags
                lchflags(temp.path, st.st_flags & ~blockers)
            }
            // The creation date (copyfile keeps modification and access dates, not birth).
            if kind(of: st) == .file, let source = lstatInfo(source) {
                setCreationDate(date(source.st_birthtimespec), on: temp)
            }
        }
        return Staged(temp: temp, deferredFlags: deferred)
    }

    /// Gives a staged copy its real name. Without `replacing`, an occupied name is refused and
    /// `false` returned (the temp is kept for another decision). With it, the old item is
    /// replaced in one step.
    static func land(_ staged: Staged, at final: URL, replacing: Bool) throws -> Bool {
        let rc = replacing
            ? rename(staged.temp.path, final.path)
            : renamex_np(staged.temp.path, final.path, UInt32(RENAME_EXCL))
        if rc != 0 {
            let code = errno
            if code == EEXIST, !replacing { return false }
            removeTemp(staged.temp)
            throw CopyFailure.classify(errno: code, source: staged.temp, destination: final)
        }
        if staged.deferredFlags != 0 { lchflags(final.path, staged.deferredFlags) }
        return true
    }

    static func removeTemp(_ temp: URL) {
        lchflags(temp.path, 0)
        unlink(temp.path)
    }

    // MARK: - Folders

    /// Creates a folder no wider than its source's mode, plus owner rwx so it can be filled.
    /// Returns `false` when something is already there.
    static func makeFolder(at url: URL, like source: URL) throws -> Bool {
        let mode = lstatInfo(source).map { ($0.st_mode & 0o7777) | 0o700 } ?? 0o755
        if mkdir(url.path, mode) == 0 { return true }
        let code = errno
        if code == EEXIST { return false }
        throw CopyFailure.classify(errno: code, source: source, destination: url)
    }

    /// Creates the missing folders above `folder` (and `folder` itself) with default modes.
    static func makeParents(_ folder: URL) throws {
        var missing: [URL] = []
        var url = folder.standardizedFileURL
        while true {
            if let st = lstatInfo(url) {
                // A link to a folder is fine as a parent; anything else that is not a folder is in the way.
                var followed = stat()
                if kind(of: st) == .folder || (stat(url.path, &followed) == 0 && kind(of: followed) == .folder) { break }
                throw CopyFailure(.fileInTheWay, path: url.path)
            }
            missing.append(url)
            guard let parent = PathRules.parent(of: url) else { break }
            url = parent
        }
        for url in missing.reversed() where mkdir(url.path, 0o777) != 0 && errno != EEXIST {
            let code = errno
            throw CopyFailure.classify(errno: code, source: url, destination: url.appending(path: "x"))
        }
    }

    /// Gives a created folder its source's metadata once it is filled (research R4): creation
    /// date, then mode, ACL, extended attributes, flags, and dates. Best effort: a destination
    /// that can't store a detail keeps going.
    static func applyFolderMetadata(from source: URL, to folder: URL) {
        if let st = lstatInfo(source) { setCreationDate(date(st.st_birthtimespec), on: folder) }
        _ = copyfile(source.path, folder.path, nil, copyfile_flags_t(COPYFILE_METADATA))
    }

    static func setCreationDate(_ date: Date, on url: URL) {
        var values = URLResourceValues()
        values.creationDate = date
        var target = url
        try? target.setResourceValues(values)
    }

    // MARK: - Space

    /// Free bytes for the volume holding `url` (or its nearest existing ancestor).
    public static func availableSpace(at url: URL) -> Int64? {
        var probe = url.standardizedFileURL
        while !exists(probe), let parent = PathRules.parent(of: probe) { probe = parent }
        let values = try? probe.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey,
                                                         .volumeAvailableCapacityKey])
        if let important = values?.volumeAvailableCapacityForImportantUsage, important > 0 { return important }
        return values?.volumeAvailableCapacity.map(Int64.init)
    }

    /// Total bytes of the volume holding `url` (or its nearest existing ancestor).
    public static func totalSpace(at url: URL) -> Int64? {
        var probe = url.standardizedFileURL
        while !exists(probe), let parent = PathRules.parent(of: probe) { probe = parent }
        return (try? probe.resourceValues(forKeys: [.volumeTotalCapacityKey]))?.volumeTotalCapacity.map(Int64.init)
    }
}

/// The context `copyfile`'s status callback reads. Lives on the copying thread only.
private final class DataProgress {
    let onBytes: (Int64) -> Bool
    var stopped = false

    init(_ onBytes: @escaping (Int64) -> Bool) {
        self.onBytes = onBytes
    }
}

/// `copyfile`'s status callback: reports copied bytes and quits when asked (research R2).
private let copyStatusCallback: copyfile_callback_t = { what, stage, state, _, _, context in
    guard let context, what == COPYFILE_COPY_DATA, stage == COPYFILE_PROGRESS else { return COPYFILE_CONTINUE }
    let progress = Unmanaged<DataProgress>.fromOpaque(context).takeUnretainedValue()
    var copied: off_t = 0
    copyfile_state_get(state, UInt32(COPYFILE_STATE_COPIED), &copied)
    if progress.onBytes(Int64(copied)) { return COPYFILE_CONTINUE }
    progress.stopped = true
    return COPYFILE_QUIT
}
