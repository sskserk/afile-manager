import Foundation

/// 042: the app's temporary items for one running copy: `<tmp>/afm/<run>/` (data-model.md). The terminal hooks (012,
/// 016) and the server items (030: sockets, private known_hosts, temporary copies) live in it. Made on first use; the
/// owner holds an exclusive lock on its `.lock` for its whole life, so a later launch tells a dead run (lock free,
/// crash included) from a live one (another copy of the app) without looking at anything else (research R2).
@MainActor
public final class AppTempRun {
    /// The app's own folder inside the temp folder, one per user.
    nonisolated public static let folderName = "afm"
    nonisolated public static let lockName = ".lock"

    private let base: String
    private let uid: uid_t
    private let random: String
    private var path: String?
    private var lock: Int32 = -1

    /// `base`: the temp folder (tests pass their own). `random`: the run's 8-character name.
    public init(base: String = NSTemporaryDirectory(), uid: uid_t = getuid(),
                random: String = ConnectionManager.randomTag(8)) {
        self.base = base.hasSuffix("/") ? String(base.dropLast()) : base
        self.uid = uid
        self.random = random
    }

    isolated deinit {
        remove()
    }

    /// The run folder, made (0700) and locked on first use; the same folder after.
    public func folder() throws -> String {
        if let path { return path }
        let afm = base + "/" + Self.folderName
        let tmp = Self.usable(afm) ? afm : base
        // Unusable `afm` (R6): the folder beside it, as before 042 (never looked for at launch).
        let candidate = tmp == afm ? afm + "/" + random : base + "/afm-" + random
        let chosen = SessionPaths.runFolder(candidate: candidate, random: random, uid: uid)
        if chosen.hasPrefix(afm + "/") {
            try FileManager.default.createDirectory(atPath: afm, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            guard Self.usable(afm) else { throw CocoaError(.fileWriteNoPermission) }
        }
        try FileManager.default.createDirectory(atPath: chosen, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        // Create and lock in one call; never inherited by the shell or ssh (they would keep a dead run "live").
        let fd = open(chosen + "/" + Self.lockName, O_CREAT | O_RDWR | O_EXLOCK | O_NONBLOCK | O_CLOEXEC, 0o600)
        guard fd >= 0 else {
            try? FileManager.default.removeItem(atPath: chosen)
            throw CocoaError(.fileWriteUnknown)
        }
        lock = fd
        path = chosen
        return chosen
    }

    /// At quit (and when released): the run folder goes, with everything in it, and the lock with it.
    public func remove() {
        if let path { try? FileManager.default.removeItem(atPath: path) }
        if lock >= 0 { close(lock) }
        lock = -1
        path = nil
    }

    /// `afm` is missing (made on use), or a real folder of the user's: never a link, a file or someone else's.
    nonisolated static func usable(_ afm: String) -> Bool {
        var info = stat()
        guard lstat(afm, &info) == 0 else { return errno == ENOENT }
        return (info.st_mode & S_IFMT) == S_IFDIR && info.st_uid == getuid()
    }
}

/// 042: the launch cleanup of runs that ended without removing their folder (a crash). Looks only inside `afm` and,
/// for the long-path fallback, at `/private/tmp`'s `afm-<uid>-*`: never at the temp folder itself (FR-001).
public enum AppTempHousekeeping {
    /// A run folder with no `.lock` yet may be one another copy is making this instant (research R3).
    public static let unlockedGrace: TimeInterval = 60

    /// The run folders of runs that no longer run, the oldest name first.
    public static func staleRunFolders(base: String = NSTemporaryDirectory(), privateTmp: String = "/private/tmp",
                                       uid: uid_t = getuid(), now: Date = Date()) -> [URL] {
        let trimmed = base.hasSuffix("/") ? String(base.dropLast()) : base
        let afm = trimmed + "/" + AppTempRun.folderName
        var found: [String] = []
        if AppTempRun.usable(afm) {
            found += names(in: afm).map { afm + "/" + $0 }
        }
        let prefix = "afm-\(uid)-"
        found += names(in: privateTmp).filter { $0.hasPrefix(prefix) }.map { privateTmp + "/" + $0 }
        return found.filter { isStale($0, now: now) }.map { URL(filePath: $0, directoryHint: .isDirectory) }
    }

    private static func names(in folder: String) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).sorted()
    }

    /// A folder of the user's whose lock is free (its owner has ended), or that has no lock and is old enough.
    static func isStale(_ folder: String, now: Date) -> Bool {
        var info = stat()
        guard lstat(folder, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR, info.st_uid == getuid() else { return false }
        let fd = open(folder + "/" + AppTempRun.lockName, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else {
            let modified = Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec))
            return errno == ENOENT && now.timeIntervalSince(modified) > unlockedGrace
        }
        defer { close(fd) }
        // Another open of the same file, in any process including this one, still holds it: live.
        return flock(fd, LOCK_EX | LOCK_NB) == 0
    }
}
