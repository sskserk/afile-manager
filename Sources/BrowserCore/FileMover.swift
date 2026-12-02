import Darwin
import Foundation

/// What an original looked like right before it was copied (007 data-model.md `SourceStamp`): it is
/// removed only if it still looks exactly like this, and only if its copy still matches it.
public struct SourceStamp: Sendable, Equatable {
    let device: Int32
    let inode: UInt64
    let size: Int64
    let seconds: Int
    let nanoseconds: Int
    let isLink: Bool
    /// A link's text (`readlink`), compared with the copy's.
    let linkText: String?
}

/// One original a cross-volume move copied, and where its copy landed (007 data-model.md
/// `LedgerEntry`). Only ledger entries are ever removed.
struct LedgerEntry: Sendable {
    let original: URL
    let copy: URL
    let stamp: SourceStamp
}

/// The file steps of a move (007 research R1–R4). Nothing here decides what to move.
enum FileMover {
    enum RenameResult: Equatable {
        case done
        /// Something is at the destination (only without replacing).
        case occupied
        /// The destination is on another volume.
        case crossDevice
    }

    // MARK: - Facts

    static func stamp(_ url: URL) -> SourceStamp? {
        var st = stat()
        guard lstat(url.path, &st) == 0 else { return nil }
        let isLink = st.st_mode & S_IFMT == S_IFLNK
        return SourceStamp(device: st.st_dev, inode: st.st_ino, size: Int64(st.st_size),
                           seconds: st.st_mtimespec.tv_sec, nanoseconds: st.st_mtimespec.tv_nsec,
                           isLink: isLink, linkText: isLink ? linkText(url) : nil)
    }

    static func linkText(_ url: URL) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)
        let count = readlink(url.path, &buffer, buffer.count - 1)
        guard count >= 0 else { return nil }
        return String(decoding: buffer[0..<count].map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    /// Whether `item` (not following a link) and `folder` (its nearest existing ancestor, links
    /// followed) are on one device. `false` when either can't be read.
    static func sameDevice(_ item: URL, _ folder: URL) -> Bool {
        var a = stat()
        guard lstat(item.path, &a) == 0 else { return false }
        var probe = folder.standardizedFileURL
        while !FileCopier.exists(probe), let up = PathRules.parent(of: probe) { probe = up }
        var b = stat()
        guard stat(probe.path, &b) == 0 else { return false }
        return a.st_dev == b.st_dev
    }

    // MARK: - Renames (same volume)

    /// Renames `from` to `to` only if nothing is at `to` (atomic).
    static func renameNoReplace(_ from: URL, _ to: URL) throws -> RenameResult {
        if renamex_np(from.path, to.path, UInt32(RENAME_EXCL)) == 0 { return .done }
        let code = errno
        if code == EEXIST { return .occupied }
        if code == EXDEV { return .crossDevice }
        throw CopyFailure.classify(errno: code, source: from, destination: to)
    }

    /// Renames `from` to `to`, replacing a file or link at `to` in one step (an overwrite the user
    /// chose), or changing only the letter case of the same item.
    static func renameReplacing(_ from: URL, _ to: URL) throws -> RenameResult {
        if rename(from.path, to.path) == 0 { return .done }
        let code = errno
        if code == EXDEV { return .crossDevice }
        throw CopyFailure.classify(errno: code, source: from, destination: to)
    }

    // MARK: - Durability (cross volume)

    /// Flushes written files and the folders that gained entries to the drive: `fsync` each, then
    /// a full drive flush (`F_FULLFSYNC`) through `barrier`, falling back to `fsync` where the
    /// volume doesn't support it (FileManager's "sync each item, barrier each device"). Links are
    /// covered by their folder's flush. Returns false on any error.
    static func flush(files: [URL], folders: [URL], barrier: URL) -> Bool {
        for url in files {
            var st = stat()
            guard lstat(url.path, &st) == 0 else { return false }
            if st.st_mode & S_IFMT == S_IFLNK { continue }
            guard sync(url, full: false) else { return false }
        }
        var seen = Set<String>()
        for folder in folders where seen.insert(folder.standardizedFileURL.path).inserted {
            guard sync(folder, full: false) else { return false }
        }
        return sync(barrier, full: true)
    }

    private static func sync(_ url: URL, full: Bool) -> Bool {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        if full {
            if fcntl(fd, F_FULLFSYNC) == 0 { return true }
            let code = errno
            guard code == ENOTSUP || code == EINVAL || code == ENOTTY else { return false }
        }
        return fsync(fd) == 0
    }

    // MARK: - Checks before removing an original

    /// The copy is still there with the original's kind and size (a link: its text).
    static func copyMatches(_ copy: URL, _ stamp: SourceStamp) -> Bool {
        var st = stat()
        guard lstat(copy.path, &st) == 0 else { return false }
        let isLink = st.st_mode & S_IFMT == S_IFLNK
        guard isLink == stamp.isLink else { return false }
        if isLink { return linkText(copy) == stamp.linkText }
        return st.st_mode & S_IFMT == S_IFREG && Int64(st.st_size) == stamp.size
    }

    /// The original is exactly as it was when it was copied.
    static func originalUnchanged(_ url: URL, _ stamp: SourceStamp) -> Bool {
        guard let now = Self.stamp(url) else { return false }
        return now == stamp
    }

    // MARK: - Removing

    /// Removes one original file or link. Returns the system's reason when it refuses.
    static func removeOriginal(_ url: URL) -> String? {
        if unlink(url.path) == 0 { return nil }
        return String(cString: strerror(errno))
    }

    /// Removes a folder only when it is empty (anything still in it keeps it).
    @discardableResult
    static func removeEmptyFolder(_ url: URL) -> Bool {
        rmdir(url.path) == 0
    }
}
