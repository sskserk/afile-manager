import CArchive
import Foundation

// 050 T014: 7z through the LZMA SDK 25.01's own 7z handler (public domain) behind `sz_*` (scripts/archivekit/sz.h):
// LZMA2 / PPMd, AES-256 with or without hidden names, split parts. The password reaches the SDK in memory only,
// through the callback below (FR-114).

/// The state one `sz_*` call's callbacks share.
final class SZContext {
    let password: ArchiveSecret?
    let stop: ArchiveStop
    let throttle: ProgressThrottle?
    var state: ArchiveProgress
    var asked = false
    var sink: ArchiveEntrySink?
    var items: [Int: ArchiveItem] = [:]
    var offsets: [Int: Int64] = [:]
    var sinkStopped = false

    init(password: ArchiveSecret?, stop: ArchiveStop, progress: ((ArchiveProgress) -> Void)?, state: ArchiveProgress = ArchiveProgress()) {
        self.password = password
        self.stop = stop
        throttle = progress.map { ProgressThrottle($0) }
        self.state = state
    }
}

enum SevenZipEngine: ArchiveEngine {
    static let passwordCallback: @convention(c) (UnsafeMutableRawPointer?, UnsafeMutablePointer<CChar>?, Int) -> Int32 = { ctx, buffer, capacity in
        guard let ctx, let buffer else { return 0 }
        let context = Unmanaged<SZContext>.fromOpaque(ctx).takeUnretainedValue()
        context.asked = true
        guard let password = context.password else { return 0 }
        return password.copy(into: buffer, capacity: capacity) ? 1 : 0
    }

    static let progressCallback: @convention(c) (UnsafeMutableRawPointer?, UInt64, UInt64) -> Int32 = { ctx, done, total in
        guard let ctx else { return 0 }
        let context = Unmanaged<SZContext>.fromOpaque(ctx).takeUnretainedValue()
        if context.stop.isStopped { return 1 }
        context.state.bytesDone = Int64(done)
        if total > 0 { context.state.bytesTotal = Int64(total) }
        context.throttle?.send(context.state)
        return 0
    }

    static func callbacks(_ ctx: UnsafeMutableRawPointer) -> sz_callbacks {
        sz_callbacks(ctx: ctx, password: passwordCallback, progress: progressCallback)
    }

    static func error(_ code: Int32, context: SZContext) -> ArchiveError {
        switch Int(code) {
        case SZ_ERR_PASSWORD: return context.password == nil ? .needsPassword : .wrongPassword
        case SZ_ERR_STOPPED: return context.asked && context.password == nil ? .needsPassword : .stopped
        case SZ_ERR_NOT_ARCHIVE: return .notArchive
        case SZ_ERR_OPEN, SZ_ERR_IO: return .io(String(cString: sz_result_name(code)))
        case SZ_ERR_UNSUPPORTED: return .unsupported(String(cString: sz_result_name(code)))
        default: return .damaged(String(cString: sz_result_name(code)))
        }
    }

    /// The parts to open: every `.7z.NNN` for a split archive, else the file.
    static func volumes(_ archive: URL, format: ArchiveFormat) -> [URL] {
        format == .sevenZipSplit || SplitParts.isFirstPart(archive.lastPathComponent.lowercased())
            ? SplitParts.parts(first: archive) : [archive]
    }

    /// Opens with `sz_open`; the caller closes.
    static func open(_ archive: URL, format: ArchiveFormat, context: SZContext) throws(ArchiveError) -> OpaquePointer {
        let parts = volumes(archive, format: format)
        let owned = parts.map { strdup($0.path) }
        defer { for p in owned { free(p) } }
        var paths: [UnsafePointer<CChar>?] = owned.map { UnsafePointer($0) }
        var handle: OpaquePointer?
        let ctx = Unmanaged.passUnretained(context).toOpaque()
        var cb = callbacks(ctx)
        let r = paths.withUnsafeMutableBufferPointer { buffer in
            sz_open(buffer.baseAddress, UInt32(parts.count), &cb, &handle)
        }
        guard r == SZ_SUCCESS, let handle else { throw error(r, context: context) }
        return handle
    }

    static func list(_ archive: URL, format: ArchiveFormat, password: ArchiveSecret?, encoding: NameEncoding?,
                     stop: ArchiveStop) throws(ArchiveError) -> ArchiveListing {
        let context = SZContext(password: password, stop: stop, progress: nil)
        let handle = try open(archive, format: format, context: context)
        defer { sz_close(handle) }
        let count = Int(sz_count(handle))
        let solid = sz_is_solid(handle) != 0
        var items: [ArchiveItem] = []
        items.reserveCapacity(count)
        var unsafe = 0
        var info = sz_item()
        for index in 0..<count {
            if stop.isStopped { throw .stopped }
            guard sz_item_info(handle, UInt32(index), &info) == SZ_SUCCESS, info.is_anti == 0 else { continue }
            let rawPath = info.path.map { String(cString: $0) } ?? ""
            let (path, wasUnsafe) = ArchivePath.clean(rawPath)
            if wasUnsafe { unsafe += 1 }
            guard !path.isEmpty else { continue }
            let type = info.posix_mode & 0o170000
            let isLink = type == 0o120000
            let special = type != 0 && type != 0o100000 && type != 0o040000 && !isLink
            let perm = UInt16(truncatingIfNeeded: info.posix_mode & 0o7777)
            let date = info.has_mtime != 0
                ? Date(timeIntervalSince1970: TimeInterval(info.mtime_sec) + TimeInterval(info.mtime_nsec) / 1e9) : nil
            // Solid blocks report the packed size on their first item only: no per-row value then (FR-002).
            let packed: Int64? = solid ? nil : Int64(info.packed)
            items.append(ArchiveItem(path: path, isFolder: info.is_dir != 0, isLink: isLink, linkTarget: nil,
                                     size: Int64(info.size), packed: info.is_dir != 0 ? nil : packed, modified: date,
                                     permissions: perm == 0 ? nil : perm, encrypted: info.encrypted != 0,
                                     isSpecial: special, index: index))
            items[items.count - 1].wasUnsafe = wasUnsafe
        }
        // A 7z link's target is its data; read the small ones now so the listing can show and extract them.
        let links = items.indices.filter { items[$0].isLink && items[$0].size <= 4096 }
        if !links.isEmpty {
            let sink = CollectSink()
            let partial = ArchiveListing(archive: archive, format: format, items: items)
            try? extract(partial, indices: links, password: password, stop: stop, progress: nil, sink: sink)
            for i in links { items[i].linkTarget = sink.data[items[i].index].map { String(decoding: $0, as: UTF8.self) } }
        }
        return ArchiveListing(archive: archive, format: format, items: items, encoding: .utf8,
                              namesHidden: sz_names_hidden(handle) != 0, unsafeCount: unsafe)
    }

    static let beginCallback: @convention(c) (UnsafeMutableRawPointer?, UInt32) -> Int32 = { ctx, index in
        guard let ctx else { return 0 }
        let context = Unmanaged<SZContext>.fromOpaque(ctx).takeUnretainedValue()
        guard let item = context.items[Int(index)], let sink = context.sink else { return 0 }
        context.state.current = item.path
        context.offsets[Int(index)] = 0
        return sink.begin(item, extras: []) ? 1 : 0
    }

    static let dataCallback: @convention(c) (UnsafeMutableRawPointer?, UInt32, UnsafeRawPointer?, Int) -> Int32 = { ctx, index, bytes, length in
        guard let ctx else { return 1 }
        let context = Unmanaged<SZContext>.fromOpaque(ctx).takeUnretainedValue()
        guard let sink = context.sink, let bytes else { return 0 }
        let offset = context.offsets[Int(index)] ?? 0
        guard sink.write(UnsafeRawBufferPointer(start: bytes, count: length), at: offset) else {
            context.sinkStopped = true
            return 1
        }
        context.offsets[Int(index)] = offset + Int64(length)
        return context.stop.isStopped ? 1 : 0
    }

    static let endCallback: @convention(c) (UnsafeMutableRawPointer?, UInt32, Int32) -> Void = { ctx, index, result in
        guard let ctx else { return }
        let context = Unmanaged<SZContext>.fromOpaque(ctx).takeUnretainedValue()
        guard let item = context.items[Int(index)], let sink = context.sink else { return }
        context.state.itemsDone += 1
        context.throttle?.send(context.state)
        if result == SZ_SUCCESS {
            sink.end(item, error: nil)
        } else if context.sinkStopped || context.stop.isStopped {
            sink.end(item, error: .stopped)
        } else {
            sink.end(item, error: error(result, context: context))
        }
    }

    static func extract(_ listing: ArchiveListing, indices: [Int]?, password: ArchiveSecret?, stop: ArchiveStop,
                        progress: ((ArchiveProgress) -> Void)?, sink: ArchiveEntrySink) throws(ArchiveError) {
        let chosen = indices.map { $0.map { listing.items[$0] } } ?? listing.items
        let context = SZContext(password: password, stop: stop, progress: progress,
                                state: ArchiveProgress(bytesTotal: chosen.reduce(0) { $0 + $1.size }, itemsTotal: chosen.count))
        context.sink = sink
        context.items = Dictionary(chosen.map { ($0.index, $0) }, uniquingKeysWith: { a, _ in a })
        let handle = try open(listing.archive, format: listing.format, context: context)
        defer { sz_close(handle) }
        let ctx = Unmanaged.passUnretained(context).toOpaque()
        var cb = callbacks(ctx)
        var szSink = sz_sink(ctx: ctx, begin: beginCallback, data: dataCallback, end: endCallback)
        let wanted = chosen.map { UInt32($0.index) }
        let r = wanted.withUnsafeBufferPointer { buffer in
            sz_extract(handle, buffer.baseAddress, UInt32(buffer.count), 0, &cb, &szSink)
        }
        if r != SZ_SUCCESS {
            if context.sinkStopped || stop.isStopped { throw .stopped }
            throw error(r, context: context)
        }
        context.throttle?.send(context.state, force: true)
    }

    static func create(_ output: URL, sources: [ArchiveSource], options: ArchiveWriteOptions, password: ArchiveSecret?,
                       stop: ArchiveStop, progress: ((ArchiveProgress) -> Void)?) throws(ArchiveError) {
        try write(old: nil, oldListing: nil, to: output, items: sources.map(RewriteItem.add), options: options,
                  password: password, oldPassword: nil, stop: stop, progress: progress)
    }

    static func rewrite(_ listing: ArchiveListing, to output: URL, items: [RewriteItem], options: ArchiveWriteOptions,
                        oldPassword: ArchiveSecret?, newPassword: ArchiveSecret?, stop: ArchiveStop,
                        progress: ((ArchiveProgress) -> Void)?) throws(ArchiveError) {
        if ArchiveSecret.same(oldPassword, newPassword) {
            let context = SZContext(password: oldPassword, stop: stop, progress: nil)
            let old = try open(listing.archive, format: listing.format, context: context)
            defer { sz_close(old) }
            var options = options
            options.hideNames = options.hideNames || listing.namesHidden
            try write(old: old, oldListing: listing, to: output, items: items, options: options, password: newPassword,
                      oldPassword: oldPassword, stop: stop, progress: progress)
            return
        }
        // A password added, changed or removed: every entry is encoded again. The SDK can't re-encrypt kept data,
        // so the kept entries go through a private temporary folder (0700) that is removed at once (plan Risks).
        let folder = try ArchiveTemp.makeFolder()
        defer { ArchiveTemp.remove(folder) }
        let keptIndices = items.compactMap { if case .keep(let i, _) = $0 { i } else { nil } }
        let sink = TempFilesSink(folder: folder)
        try extract(listing, indices: keptIndices, password: oldPassword, stop: stop, progress: nil, sink: sink)
        if let failure = sink.failure { throw failure }
        let sources: [RewriteItem] = items.map { item in
            guard case .keep(let index, let path) = item else { return item }
            let old = listing.items[index]
            let kind: ArchiveSource.Kind = old.isFolder ? .folder
                : old.isLink ? .link(sink.linkTarget(for: old.index) ?? old.linkTarget ?? "") : .file(sink.file(for: old.index))
            return .add(ArchiveSource(path: path, kind: kind, size: old.size, modified: old.modified,
                                      permissions: old.permissions ?? (old.isFolder ? 0o755 : 0o644)))
        }
        try write(old: nil, oldListing: nil, to: output, items: sources, options: options, password: newPassword,
                  oldPassword: nil, stop: stop, progress: progress)
    }

    private static func write(old: OpaquePointer?, oldListing: ArchiveListing?, to output: URL, items: [RewriteItem],
                              options: ArchiveWriteOptions, password: ArchiveSecret?, oldPassword: ArchiveSecret?,
                              stop: ArchiveStop, progress: ((ArchiveProgress) -> Void)?) throws(ArchiveError) {
        var owned: [UnsafeMutablePointer<CChar>?] = []
        defer { for p in owned { free(p) } }
        func c(_ s: String) -> UnsafePointer<CChar>? {
            let p = strdup(s)
            owned.append(p)
            return UnsafePointer(p)
        }
        var list: [sz_new_item] = []
        var total: Int64 = 0
        for item in items {
            var n = sz_new_item()
            switch item {
            case .keep(let index, let path):
                guard let oldListing else { continue }
                n.kind = Int32(SZ_KEEP)
                n.path = c(path)
                n.old_index = UInt32(oldListing.items[index].index)
            case .add(let source):
                n.path = c(source.path)
                n.posix_mode = UInt32(source.permissions)
                if let date = source.modified {
                    let t = date.timeIntervalSince1970
                    n.mtime_sec = Int64(t.rounded(.down))
                    n.mtime_nsec = Int32(((t - t.rounded(.down)) * 1e9).rounded())
                }
                switch source.kind {
                case .file(let url):
                    n.kind = Int32(SZ_NEW_FILE)
                    n.source = c(url.path)
                    n.size = UInt64(max(0, source.size))
                    n.posix_mode |= 0o100000
                    total += source.size
                case .folder:
                    n.kind = Int32(SZ_NEW_DIR)
                    n.posix_mode |= 0o040000
                case .link(let target):
                    n.kind = Int32(SZ_NEW_LINK)
                    n.link_target = c(target)
                    n.posix_mode |= 0o120000
                }
            }
            list.append(n)
        }
        var opts = sz_options()
        opts.level = Int32(options.level.value(for: .sevenZip))
        opts.method = Int32(SZ_METHOD_LZMA2)
        if options.level == .best, Self.mostlyText(items) { opts.method = Int32(SZ_METHOD_PPMD) }
        opts.solid = options.solid ? 1 : 0
        opts.hide_names = options.hideNames && password != nil ? 1 : 0
        opts.has_password = password != nil ? 1 : 0
        // Cost: a few threads while the job runs (none after); Best keeps one so memory stays bounded.
        opts.threads = options.level == .best ? 1 : 2
        opts.volume_size = UInt64(max(0, options.splitBytes ?? 0))
        let context = SZContext(password: password, stop: stop, progress: progress,
                                state: ArchiveProgress(bytesTotal: total, itemsTotal: items.count))
        let ctx = Unmanaged.passUnretained(context).toOpaque()
        var cb = callbacks(ctx)
        // The old archive's password (for kept items in repacked blocks) is the one it was opened with.
        _ = oldPassword
        let r = list.withUnsafeBufferPointer { buffer in
            sz_write(old, output.path, buffer.baseAddress, UInt32(buffer.count), &opts, &cb)
        }
        guard r == SZ_SUCCESS else { throw stop.isStopped ? .stopped : error(r, context: context) }
        context.throttle?.send(context.state, force: true)
    }

    /// FR-091: PPMd for Best when most of the input (by size) is text.
    static func mostlyText(_ items: [RewriteItem]) -> Bool {
        let textExtensions: Set<String> = ["txt", "md", "csv", "json", "xml", "html", "htm", "css", "js", "ts", "swift",
                                           "c", "h", "cpp", "m", "py", "rb", "go", "rs", "java", "kt", "log", "yml",
                                           "yaml", "toml", "ini", "sql", "sh", "tex", "rtf", "svg", "strings", "plist"]
        var text: Int64 = 0
        var all: Int64 = 0
        for item in items {
            guard case .add(let source) = item, case .file(let url) = source.kind else { continue }
            all += source.size
            if textExtensions.contains(url.pathExtension.lowercased()) { text += source.size }
        }
        return all > 0 && text * 2 > all
    }
}

/// Collects small entries' bytes in memory (7z link targets).
final class CollectSink: ArchiveEntrySink {
    var data: [Int: [UInt8]] = [:]
    private var current = -1
    func begin(_ item: ArchiveItem, extras: [(name: String, value: [UInt8])]) -> Bool {
        current = item.index
        data[current] = []
        return true
    }
    func write(_ bytes: UnsafeRawBufferPointer, at offset: Int64) -> Bool {
        guard (data[current]?.count ?? 0) + bytes.count <= 65_536 else { return false }
        data[current, default: []].append(contentsOf: bytes)
        return true
    }
    func end(_ item: ArchiveItem, error: ArchiveError?) {}
}

/// Writes entries as numbered files in a private folder (the 7z password rewrite).
final class TempFilesSink: ArchiveEntrySink {
    let folder: URL
    var failure: ArchiveError?
    private var fd: Int32 = -1

    init(folder: URL) { self.folder = folder }

    func file(for index: Int) -> URL { folder.appending(path: "e\(index)") }

    /// A link's target, as its data was written.
    func linkTarget(for index: Int) -> String? {
        FileManager.default.contents(atPath: file(for: index).path).map { String(decoding: $0, as: UTF8.self) }
    }

    func begin(_ item: ArchiveItem, extras: [(name: String, value: [UInt8])]) -> Bool {
        guard !item.isFolder else { return false }
        fd = open(file(for: item.index).path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        if fd < 0 { failure = .io(String(cString: strerror(errno))) }
        return fd >= 0
    }

    func write(_ bytes: UnsafeRawBufferPointer, at offset: Int64) -> Bool {
        guard fd >= 0 else { return false }
        var done = 0
        while done < bytes.count {
            let n = pwrite(fd, bytes.baseAddress! + done, bytes.count - done, off_t(offset) + off_t(done))
            if n < 0 { if errno == EINTR { continue }; failure = .io(String(cString: strerror(errno))); return false }
            done += n
        }
        return true
    }

    func end(_ item: ArchiveItem, error: ArchiveError?) {
        if fd >= 0 { close(fd); fd = -1 }
        if let error, failure == nil { failure = error }
    }
}

extension ArchiveSecret {
    /// Both nil, or the same bytes.
    static func same(_ a: ArchiveSecret?, _ b: ArchiveSecret?) -> Bool {
        switch (a, b) {
        case (nil, nil): return true
        case (let a?, let b?):
            if a === b { return true }
            return a.withCString { pa in b.withCString { pb in strcmp(pa, pb) == 0 } }
        default: return false
        }
    }
}

/// 050 FR-112: the private temporary folder for archive work (0700), inside the app's run folder when the app set
/// one (`base`), removed with it at quit and at the next launch (042).
public enum ArchiveTemp {
    private static let baseURL = Mutex<URL?>(nil)

    /// The app's run folder (`AppTempRun`); tests leave it nil (the system temporary folder).
    public static var base: URL? {
        get { baseURL.withLock { $0 } }
        set { baseURL.withLock { $0 = newValue } }
    }

    /// A new private folder (0700) in `root`, else in `base`, else in the system temporary folder.
    public static func makeFolder(in root: URL? = nil) throws(ArchiveError) -> URL {
        let root = root ?? base ?? URL(filePath: NSTemporaryDirectory())
        let folder = root.appending(path: "arc-\(UUID().uuidString.prefix(12))", directoryHint: .isDirectory)
        guard mkdir(folder.path, 0o700) == 0 else { throw .io(String(cString: strerror(errno))) }
        return folder
    }

    public static func remove(_ folder: URL) {
        try? FileManager.default.removeItem(at: folder)
    }
}

import Synchronization
