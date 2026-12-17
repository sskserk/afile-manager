import Foundation
import Synchronization

// 050 FR-001–FR-006, FR-009 (plan "PaneModel inside archives"): the open archives' entry lists, read once and shared
// by the tabs that show them, and the bridge that turns one archive folder into a `FolderListing` so the pane's
// sorting, quick search, selection, history and tabs work unchanged.
//
// Cost: one `ArchiveListing` per open archive (one record per entry). At most `limit` are kept; the oldest goes
// first, and `emptyCaches()` (memory pressure, 045) drops them all: a tab still showing one reads it again on its
// next navigation. No timers, no watching.

public final class ArchiveSessions: Sendable {
    public static let shared = ArchiveSessions()

    struct Key: Hashable {
        let path: String
        let size: Int64
        let modified: TimeInterval
    }

    private struct State {
        var listings: [Key: ArchiveListing] = [:]
        var order: [Key] = []
        /// FR-005: the Name Encoding chosen for an archive, until its tab closes.
        var encodings: [String: NameEncoding] = [:]
    }

    private let state = Mutex(State())
    public let limit: Int
    public let passwords: ArchivePasswords

    public init(limit: Int = 4, passwords: ArchivePasswords = .shared) {
        self.limit = limit
        self.passwords = passwords
    }

    static func key(_ archive: URL) -> Key? {
        var info = stat()
        guard stat(archive.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        return Key(path: archive.standardizedFileURL.path, size: Int64(info.st_size),
                   modified: TimeInterval(info.st_mtimespec.tv_sec) + TimeInterval(info.st_mtimespec.tv_nsec) / 1e9)
    }

    /// The archive's entries, read now unless a listing of the same file (same size and date) is kept.
    public func listing(for archive: URL, stop: ArchiveStop = ArchiveStop()) throws(ArchiveError) -> ArchiveListing {
        guard let key = Self.key(archive) else { throw .io(ArchiveText.readFailed) }
        let encoding = state.withLock { $0.encodings[key.path] }
        if let kept = state.withLock({ s -> ArchiveListing? in
            guard let l = s.listings[key], encoding == nil || l.encoding == encoding else { return nil }
            s.order.removeAll { $0 == key }
            s.order.append(key)
            return l
        }) { return kept }
        let listing = try ArchiveReader.list(archive, password: passwords.password(for: archive), encoding: encoding, stop: stop)
        state.withLock { s in
            s.listings = s.listings.filter { $0.key.path != key.path }
            s.order.removeAll { $0.path == key.path }
            s.listings[key] = listing
            s.order.append(key)
            while s.order.count > limit { s.listings[s.order.removeFirst()] = nil }
        }
        return listing
    }

    /// The kept listing, without reading (nil when none).
    public func kept(_ archive: URL) -> ArchiveListing? {
        guard let key = Self.key(archive) else { return nil }
        return state.withLock { $0.listings[key] }
    }

    /// FR-005: View › Name Encoding; nil goes back to the guess. The next read uses it.
    public func setEncoding(_ encoding: NameEncoding?, for archive: URL) {
        let path = archive.standardizedFileURL.path
        state.withLock { s in
            s.encodings[path] = encoding
            for key in s.listings.keys where key.path == path { s.listings[key] = nil }
            s.order.removeAll { $0.path == path }
        }
    }

    public func encoding(for archive: URL) -> NameEncoding? {
        state.withLock { $0.encodings[archive.standardizedFileURL.path] }
    }

    /// A tab closed or the archive changed: its listing goes (and, when no tab shows it any more, its encoding and
    /// password: `keepOnly`).
    public func forget(_ archive: URL) {
        let path = archive.standardizedFileURL.path
        state.withLock { s in
            for key in s.listings.keys where key.path == path { s.listings[key] = nil }
            s.order.removeAll { $0.path == path }
        }
    }

    /// FR-083 / FR-005: keeps passwords and encodings only for the archives some tab still shows.
    public func keepOnly(_ open: Set<String>) {
        state.withLock { s in
            s.encodings = s.encodings.filter { open.contains($0.key) }
            s.listings = s.listings.filter { open.contains($0.key.path) }
            s.order.removeAll { !open.contains($0.path) }
        }
        passwords.keepOnly(open)
    }

    /// 045: memory pressure.
    public func emptyCaches(keeping shown: Set<String> = []) {
        state.withLock { s in
            // 045 "views keep what they show": an archive a pane shows keeps its listing (F5, drags and the status
            // line read it); the others go.
            s.listings = s.listings.filter { shown.contains($0.key.path) }
            s.order.removeAll { !shown.contains($0.path) }
        }
    }

    public var keptCount: Int { state.withLock { $0.listings.count } }
}

/// One archive folder as a pane listing.
public enum ArchiveFolder {
    /// The entries of `ref`'s folder; `.notAFolder` when the inner path isn't one.
    public static func listing(_ listing: ArchiveListing, ref: ArchiveRef) -> FolderListing? {
        guard let children = listing.children(of: ref.inner) else { return nil }
        var entries: [Entry] = []
        entries.reserveCapacity(children.count)
        for child in children {
            let item = child.item.map { listing.items[$0] }
            let kind: EntryKind = child.isFolder ? .folder : (item?.isLink == true ? .linkToFile : .file)
            let path = child.path
            var entry = Entry(url: ArchiveURL.make(ref.with(inner: path)), name: child.name, kind: kind,
                              size: item?.size, modified: item?.modified,
                              isHidden: child.name.hasPrefix(".") || ArchivePath.isMacExtra(path),
                              permissions: item?.permissions)
            entry.packed = child.isFolder ? nil : item?.packed
            entry.isProtected = item?.encrypted == true
            entries.append(entry)
        }
        var folder = FolderListing(folder: ArchiveURL.make(ref), entries: entries)
        folder.archive = listing
        return folder
    }

    /// Reads (or reuses) the archive and lists the folder; for the pane's background load.
    public static func load(_ url: URL, sessions: ArchiveSessions = .shared) -> Result<FolderListing, ListingError> {
        guard let ref = ArchiveURL.ref(of: url) else { return .failure(.notFound) }
        do {
            let listing = try sessions.listing(for: ref.archive)
            guard let folder = Self.listing(listing, ref: ref) else { return .failure(.notAFolder) }
            return .success(folder)
        } catch {
            return .failure(.archive(error))
        }
    }

    /// FR-001 / FR-008: Return tries the pane for names that look like archives (their contents decide; a ZIP-based
    /// document opens in its app). ⌘↓ tries any file by contents (`PaneModel.openArchive`).
    public static func opensOnReturnByName(_ name: String) -> Bool {
        let lower = name.lowercased()
        let ext = (lower as NSString).pathExtension
        if ArchiveDetection.documentExtensions.contains(ext) { return false }
        if SplitParts.isFirstPart(lower) || ArchiveDetection.tarNamed(lower) { return true }
        return ["zip", "7z", "rar", "tar", "gz", "tgz", "xz", "txz", "zst", "bz2", "tbz2", "lz4", "lzma", "cpio",
                "iso", "cab", "lzh", "lha", "cbz", "cbr", "cb7", "z"].contains(ext)
    }

    /// FR-001: the parts after the archive in the path row, and the archive's status line facts.
    public static func summary(_ listing: ArchiveListing) -> String {
        ArchiveText.whole(items: listing.count, size: listing.totalSize, packed: listing.totalPacked)
    }

    /// FR-003: the badge for an open archive.
    public static func badge(_ listing: ArchiveListing, state extra: ArchiveState = ArchiveState()) -> String {
        var state = listing.state
        state.onReadOnlyVolume = extra.onReadOnlyVolume
        state.insideArchive = extra.insideArchive
        state.onServer = extra.onServer
        return ArchiveCapabilities.badge(format: listing.format, state: state)
    }
}
