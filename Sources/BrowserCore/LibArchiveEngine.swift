import CArchive
import Foundation

// 050 T013: libarchive 3.8.1 (with zstd, lz4, xz, zlib, bzip2 and CommonCrypto), linked into the binary. Reads ZIP
// (AES and ZipCrypto), tar and its compressions, cpio, ISO, CAB, LZH, RAR 4 / RAR5, single compressed files; writes
// ZIP and tar (plain, gzip, xz, zstd). Everything streams through 256 KB buffers.

/// Runs `body` with a UTF-8 LC_CTYPE for this thread only: libarchive is built without iconv, so names pass through
/// as UTF-8 bytes (legacy encodings are decoded by `NameEncoding`).
func withUTF8Locale<R, E: Error>(_ body: () throws(E) -> R) throws(E) -> R {
    let previous = carchive_use_utf8_locale()
    defer { carchive_restore_locale(previous) }
    return try body()
}

enum LibArchiveEngine: ArchiveEngine {
    static let blockSize = 256 * 1024

    // POSIX file types as libarchive reports them (AE_IF*).
    static let typeMask: UInt32 = 0o170000
    static let typeFile: UInt32 = 0o100000
    static let typeDir: UInt32 = 0o040000
    static let typeLink: UInt32 = 0o120000

    // MARK: Reading

    /// A read handle for `archive` with every filter and format, and the password if there is one.
    static func openReader(_ archive: URL, format: ArchiveFormat, password: ArchiveSecret?) throws(ArchiveError) -> OpaquePointer {
        guard let a = archive_read_new() else { throw .io("") }
        archive_read_support_filter_all(a)
        archive_read_support_format_all(a)
        if format.isSingleFile || format.isCompressedTar { archive_read_support_format_raw(a) }
        if let password { _ = password.withCString { archive_read_add_passphrase(a, $0) } }
        let parts = RARParts.parts(of: archive)
        let result: Int32
        if parts.count > 1 {
            let owned = parts.map { strdup($0.path) }
            var cStrings: [UnsafePointer<CChar>?] = owned.map { UnsafePointer($0) }
            cStrings.append(nil)
            result = cStrings.withUnsafeMutableBufferPointer { buffer in
                archive_read_open_filenames(a, buffer.baseAddress, blockSize)
            }
            for p in owned { free(p) }
        } else {
            result = archive_read_open_filename(a, archive.path, blockSize)
        }
        if result != ARCHIVE_OK {
            let error = mapError(a, format: format, password: password)
            archive_read_free(a)
            throw error
        }
        return a
    }

    static func errorText(_ a: OpaquePointer) -> String {
        archive_error_string(a).map { String(cString: $0) } ?? ""
    }

    /// The library's error as an `ArchiveError` (its text never holds a password).
    static func mapError(_ a: OpaquePointer, format: ArchiveFormat, password: ArchiveSecret?) -> ArchiveError {
        let text = errorText(a)
        let lower = text.lowercased()
        if lower.contains("passphrase") || lower.contains("password") || lower.contains("decryption") {
            return password == nil ? .needsPassword : .wrongPassword
        }
        if format.isRAR, lower.contains("encrypt") { return .protectedRAR }
        if lower.contains("unsupported") || lower.contains("not supported") { return .unsupported(text) }
        if lower.contains("unrecognized archive format") { return .notArchive }
        let errno = archive_errno(a)
        if errno == ENOENT || errno == EACCES || errno == EPERM || errno == EIO { return .io(String(cString: strerror(errno))) }
        return .damaged(text)
    }

    /// The format the reader found, from its format and filter codes.
    static func refined(_ format: ArchiveFormat, reader a: OpaquePointer) -> ArchiveFormat {
        let code = archive_format(a) & ARCHIVE_FORMAT_BASE_MASK
        let filter = archive_filter_code(a, 0)
        let tar = code == ARCHIVE_FORMAT_TAR
        let raw = code == ARCHIVE_FORMAT_RAW
        guard tar || raw else { return format }
        switch filter {
        case ARCHIVE_FILTER_GZIP: return tar ? .tarGz : .gz
        case ARCHIVE_FILTER_XZ: return tar ? .tarXz : .xz
        case ARCHIVE_FILTER_ZSTD: return tar ? .tarZst : .zst
        case ARCHIVE_FILTER_BZIP2: return tar ? .tarBz2 : .bz2
        case ARCHIVE_FILTER_LZ4: return tar ? .tarLz4 : format
        case ARCHIVE_FILTER_LZMA: return tar ? .tarLzma : format
        case ARCHIVE_FILTER_COMPRESS: return tar ? .tarZ : format
        case ARCHIVE_FILTER_NONE: return tar ? .tar : format
        default: return format
        }
    }

    /// One entry's facts. `ordinal` is its position in the stream.
    static func item(_ entry: OpaquePointer, ordinal: Int, rawName: [UInt8], singleName: String?) -> (ArchiveItem, Bool) {
        let type = UInt32(archive_entry_filetype(entry))
        let isDir = type & typeMask == typeDir
        let isLink = type & typeMask == typeLink
        let decoded = String(validating: rawName, as: UTF8.self) ?? String(decoding: rawName, as: UTF8.self)
        var (path, unsafe) = ArchivePath.clean(decoded)
        if let singleName { path = singleName; unsafe = false }
        let size = archive_entry_size_is_set(entry) != 0 ? Int64(archive_entry_size(entry)) : 0
        let mtime: Date? = archive_entry_mtime_is_set(entry) != 0
            ? Date(timeIntervalSince1970: TimeInterval(archive_entry_mtime(entry)) + TimeInterval(archive_entry_mtime_nsec(entry)) / 1e9)
            : nil
        let perm = UInt16(truncatingIfNeeded: archive_entry_perm(entry)) & 0o7777
        let target = isLink ? archive_entry_symlink(entry).map { String(cString: $0) } : nil
        let hardlink = archive_entry_hardlink(entry).map { String(cString: $0) }
        let special = !isDir && !isLink && type & typeMask != typeFile && hardlink == nil && type != 0
        var item = ArchiveItem(path: path, rawName: String(validating: rawName, as: UTF8.self) == nil ? rawName : nil,
                               isFolder: isDir, isLink: isLink, linkTarget: target, size: isDir ? 0 : size,
                               modified: mtime, permissions: perm == 0 ? nil : perm,
                               encrypted: archive_entry_is_encrypted(entry) != 0, isSpecial: special, index: ordinal)
        if let hardlink { item.linkTarget = ArchivePath.clean(hardlink).path; item.isHardlink = true; item.isSpecial = false }
        item.wasUnsafe = unsafe
        return (item, unsafe)
    }

    static func rawName(_ entry: OpaquePointer) -> [UInt8] {
        if let p = archive_entry_pathname(entry) { return Array(UnsafeBufferPointer(start: UnsafeRawPointer(p).assumingMemoryBound(to: UInt8.self), count: strlen(p))) }
        if let p = archive_entry_pathname_utf8(entry) { return Array(String(cString: p).utf8) }
        return []
    }

    static func list(_ archive: URL, format: ArchiveFormat, password: ArchiveSecret?, encoding: NameEncoding?,
                     stop: ArchiveStop) throws(ArchiveError) -> ArchiveListing {
        try withUTF8Locale { () throws(ArchiveError) -> ArchiveListing in
            let a = try openReader(archive, format: format, password: password)
            defer { archive_read_free(a) }
            var items: [ArchiveItem] = []
            var unsafe = 0
            var actual = format
            var entry: OpaquePointer?
            var ordinal = 0
            while true {
                if stop.isStopped { throw .stopped }
                let r = archive_read_next_header(a, &entry)
                if r == ARCHIVE_EOF { break }
                if r < ARCHIVE_WARN || entry == nil {
                    if ordinal == 0 { throw mapError(a, format: format, password: password) }
                    let error = mapError(a, format: format, password: password)
                    if error == .protectedRAR || error == .needsPassword || error == .wrongPassword { throw error }
                    break // a damaged end: keep what was listed (FR-025)
                }
                if ordinal == 0 { actual = refined(format, reader: a) }
                let single = (actual.isSingleFile || archive_format(a) & ARCHIVE_FORMAT_BASE_MASK == ARCHIVE_FORMAT_RAW)
                    ? singleEntryName(archive) : nil
                let (item, wasUnsafe) = Self.item(entry!, ordinal: ordinal, rawName: rawName(entry!), singleName: single)
                if wasUnsafe { unsafe += 1 }
                if !item.path.isEmpty { items.append(item) }
                ordinal += 1
            }
            // FR-086: a protected RAR opens nothing.
            if actual.isRAR, items.contains(where: \.encrypted) { throw .protectedRAR }
            if actual == .zip { ZipCentralDirectory.fillPacked(&items, archive: archive) }
            return finish(archive, format: actual, items: items, encoding: encoding, unsafe: unsafe)
        }
    }

    /// Decodes legacy names (FR-005) and makes the listing.
    static func finish(_ archive: URL, format: ArchiveFormat, items: [ArchiveItem], encoding: NameEncoding?,
                       unsafe: Int, namesHidden: Bool = false) -> ArchiveListing {
        var items = items
        let raw = items.compactMap(\.rawName)
        let chosen = encoding ?? (raw.isEmpty ? .utf8 : NameEncoding.guess(raw))
        if chosen != .utf8 || encoding != nil {
            for i in items.indices {
                guard let bytes = items[i].rawName ?? (encoding != nil && encoding != .utf8 ? Array(items[i].path.utf8) : nil),
                      let text = chosen.decode(bytes) else { continue }
                items[i].path = ArchivePath.clean(text).path
            }
        }
        return ArchiveListing(archive: archive, format: format, items: items, encoding: chosen,
                              namesHidden: namesHidden, unsafeCount: unsafe)
    }

    /// A single compressed file's one entry: the archive's name without its last extension.
    static func singleEntryName(_ archive: URL) -> String {
        let name = archive.deletingPathExtension().lastPathComponent
        return name.isEmpty ? archive.lastPathComponent : name
    }

    static func xattrs(_ entry: OpaquePointer) -> [(name: String, value: [UInt8])] {
        var result: [(String, [UInt8])] = []
        guard archive_entry_xattr_reset(entry) > 0 else { return [] }
        var name: UnsafePointer<CChar>?
        var value: UnsafeRawPointer?
        var size = 0
        while archive_entry_xattr_next(entry, &name, &value, &size) == ARCHIVE_OK {
            guard let name else { continue }
            let bytes = value.map { Array(UnsafeRawBufferPointer(start: $0, count: size)) } ?? []
            result.append((String(cString: name), bytes))
        }
        return result
    }

    static func extract(_ listing: ArchiveListing, indices: [Int]?, password: ArchiveSecret?, stop: ArchiveStop,
                        progress: ((ArchiveProgress) -> Void)?, sink: ArchiveEntrySink) throws(ArchiveError) {
        try withUTF8Locale { () throws(ArchiveError) in
            let wanted: Set<Int>? = indices.map { Set($0.map { listing.items[$0].index }) }
            let byOrdinal = Dictionary(listing.items.map { ($0.index, $0) }, uniquingKeysWith: { a, _ in a })
            let chosen = indices.map { $0.map { listing.items[$0] } } ?? listing.items
            var state = ArchiveProgress(bytesTotal: chosen.reduce(0) { $0 + $1.size }, itemsTotal: chosen.count)
            let throttle = progress.map { ProgressThrottle($0) }
            let a = try openReader(listing.archive, format: listing.format, password: password)
            defer { archive_read_free(a) }
            var entry: OpaquePointer?
            var ordinal = -1
            var remaining = wanted?.count ?? Int.max
            while remaining > 0 {
                if stop.isStopped { throw .stopped }
                let r = archive_read_next_header(a, &entry)
                if r == ARCHIVE_EOF { break }
                ordinal += 1
                if r < ARCHIVE_WARN || entry == nil { throw mapError(a, format: listing.format, password: password) }
                guard let item = byOrdinal[ordinal], wanted?.contains(ordinal) ?? true else {
                    if archive_read_data_skip(a) == ARCHIVE_FATAL { throw mapError(a, format: listing.format, password: password) }
                    continue
                }
                remaining -= 1
                state.current = item.path
                throttle?.send(state)
                guard sink.begin(item, extras: xattrs(entry!)) else {
                    _ = archive_read_data_skip(a)
                    state.itemsDone += 1
                    state.bytesDone += item.size
                    continue
                }
                var failure: ArchiveError?
                if !item.isFolder && !item.isLink && !item.isHardlink {
                    var buffer: UnsafeRawPointer?
                    var size = 0
                    var offset: la_int64_t = 0
                    while true {
                        let d = archive_read_data_block(a, &buffer, &size, &offset)
                        if d == ARCHIVE_EOF { break }
                        if d < ARCHIVE_WARN {
                            failure = mapError(a, format: listing.format, password: password)
                            if failure == .needsPassword { failure = .wrongPassword }
                            break
                        }
                        if let buffer, size > 0 {
                            guard sink.write(UnsafeRawBufferPointer(start: buffer, count: size), at: Int64(offset)) else {
                                sink.end(item, error: .stopped)
                                throw .stopped
                            }
                            state.bytesDone += Int64(size)
                            throttle?.send(state)
                        }
                        if stop.isStopped {
                            sink.end(item, error: .stopped)
                            throw .stopped
                        }
                    }
                }
                sink.end(item, error: failure)
                state.itemsDone += 1
                throttle?.send(state)
                if let failure, archive_errno(a) == -1 || failure == .wrongPassword, listing.format == .tar || listing.format.isCompressedTar {
                    // A stream archive can't go on after a broken entry.
                    throw failure
                }
            }
            throttle?.send(state, force: true)
        }
    }

    // MARK: Writing

    static func openWriter(_ output: URL, options: ArchiveWriteOptions, password: ArchiveSecret?) throws(ArchiveError) -> OpaquePointer {
        guard let w = archive_write_new() else { throw .io("") }
        let format = options.level.effectiveFormat(options.format)
        let level = options.level.value(for: options.format)
        var opts: [String] = []
        switch format {
        case .zip:
            archive_write_set_format_zip(w)
            opts.append(level == 0 ? "zip:compression=store" : "zip:compression=deflate")
            if level > 0 { opts.append("zip:compression-level=\(level)") }
            if password != nil { opts.append(options.encryption == .zipCrypto ? "zip:encryption=zipcrypt" : "zip:encryption=aes256") }
        case .tar:
            archive_write_set_format_pax_restricted(w)
        case .tarGz:
            archive_write_set_format_pax_restricted(w)
            archive_write_add_filter_gzip(w)
            opts.append("gzip:compression-level=\(level)")
        case .tarXz:
            archive_write_set_format_pax_restricted(w)
            archive_write_add_filter_xz(w)
            opts.append("xz:compression-level=\(level)")
        case .tarZst:
            archive_write_set_format_pax_restricted(w)
            archive_write_add_filter_zstd(w)
            opts.append("zstd:compression-level=\(level)")
        default:
            archive_write_free(w)
            throw .refused(ArchiveText.cantCreate(format))
        }
        for option in opts where archive_write_set_options(w, option) < ARCHIVE_WARN {
            let text = errorText(w)
            archive_write_free(w)
            throw .unsupported(text)
        }
        if let password, format == .zip {
            let r = password.withCString { archive_write_set_passphrase(w, $0) }
            if r != ARCHIVE_OK { archive_write_free(w); throw .unsupported(errorText(w)) }
        }
        if archive_write_open_filename(w, output.path) != ARCHIVE_OK {
            let text = errorText(w)
            archive_write_free(w)
            throw .io(text)
        }
        return w
    }

    /// Fills `entry` for `source`: from the disk for tar (permissions, times, extended attributes, FR-045), else
    /// from the source's own facts.
    static func fill(_ entry: OpaquePointer, source: ArchiveSource, disk: OpaquePointer?, tar: Bool) {
        if tar, let disk, let url = source.disk {
            archive_entry_copy_sourcepath(entry, url.path)
            if archive_read_disk_entry_from_file(disk, entry, -1, nil) == ARCHIVE_OK {
                archive_entry_set_pathname_utf8(entry, source.path)
                archive_entry_set_uid(entry, 0)
                archive_entry_set_gid(entry, 0)
                archive_entry_set_uname(entry, nil)
                archive_entry_set_gname(entry, nil)
                return
            }
            archive_entry_clear(entry)
        }
        archive_entry_set_pathname_utf8(entry, source.path)
        switch source.kind {
        case .file:
            archive_entry_set_filetype(entry, typeFile)
            archive_entry_set_size(entry, la_int64_t(source.size))
        case .folder:
            archive_entry_set_filetype(entry, typeDir)
            archive_entry_set_size(entry, 0)
        case .link(let target):
            archive_entry_set_filetype(entry, typeLink)
            archive_entry_set_symlink_utf8(entry, target)
            archive_entry_set_size(entry, 0)
        }
        archive_entry_set_perm(entry, mode_t(source.permissions))
        if let date = source.modified {
            let t = date.timeIntervalSince1970
            archive_entry_set_mtime(entry, time_t(t.rounded(.down)), Int(((t - t.rounded(.down)) * 1e9).rounded()))
        }
    }

    /// Copies one file's bytes into the open entry.
    static func writeFile(_ url: URL, to w: OpaquePointer, stop: ArchiveStop, state: inout ArchiveProgress,
                          throttle: ProgressThrottle?) throws(ArchiveError) {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw .io(L10n.tr("arc.error.cantRead", url.lastPathComponent)) }
        defer { close(fd) }
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: blockSize, alignment: 16)
        defer { buffer.deallocate() }
        while true {
            if stop.isStopped { throw .stopped }
            let got = read(fd, buffer, blockSize)
            if got < 0 { if errno == EINTR { continue }; throw .io(String(cString: strerror(errno))) }
            if got == 0 { break }
            if archive_write_data(w, buffer, got) < 0 { throw .io(errorText(w)) }
            state.bytesDone += Int64(got)
            throttle?.send(state)
        }
    }

    static func create(_ output: URL, sources: [ArchiveSource], options: ArchiveWriteOptions, password: ArchiveSecret?,
                       stop: ArchiveStop, progress: ((ArchiveProgress) -> Void)?) throws(ArchiveError) {
        try rewrite(nil, to: output, items: sources.map(RewriteItem.add), options: options, oldPassword: nil,
                    newPassword: password, stop: stop, progress: progress)
    }

    static func rewrite(_ listing: ArchiveListing, to output: URL, items: [RewriteItem], options: ArchiveWriteOptions,
                        oldPassword: ArchiveSecret?, newPassword: ArchiveSecret?, stop: ArchiveStop,
                        progress: ((ArchiveProgress) -> Void)?) throws(ArchiveError) {
        try rewrite(Optional(listing), to: output, items: items, options: options, oldPassword: oldPassword,
                    newPassword: newPassword, stop: stop, progress: progress)
    }

    static func rewrite(_ listing: ArchiveListing?, to output: URL, items: [RewriteItem], options: ArchiveWriteOptions,
                        oldPassword: ArchiveSecret?, newPassword: ArchiveSecret?, stop: ArchiveStop,
                        progress: ((ArchiveProgress) -> Void)?) throws(ArchiveError) {
        do {
            try withUTF8Locale { () throws(ArchiveError) in
                try write(listing, to: output, items: items, options: options, oldPassword: oldPassword,
                          newPassword: newPassword, stop: stop, progress: progress)
            }
        } catch {
            unlink(output.path)
            throw error
        }
    }

    private static func write(_ listing: ArchiveListing?, to output: URL, items: [RewriteItem], options: ArchiveWriteOptions,
                              oldPassword: ArchiveSecret?, newPassword: ArchiveSecret?, stop: ArchiveStop,
                              progress: ((ArchiveProgress) -> Void)?) throws(ArchiveError) {
        let tar = options.level.effectiveFormat(options.format) != .zip
        var keeps: [Int: [String]] = [:] // stream ordinal → new paths
        var adds: [ArchiveSource] = []
        var total: Int64 = 0
        for item in items {
            switch item {
            case .keep(let index, let path):
                guard let listing else { continue }
                keeps[listing.items[index].index, default: []].append(path)
                total += listing.items[index].size
            case .add(let source):
                adds.append(source)
                total += source.size
            }
        }
        var state = ArchiveProgress(bytesTotal: total, itemsTotal: items.count)
        let throttle = progress.map { ProgressThrottle($0) }
        let w = try openWriter(output, options: options, password: newPassword)
        var closed = false
        defer { if !closed { archive_write_free(w) } }
        let disk = tar ? archive_read_disk_new() : nil
        if let disk { archive_read_disk_set_symlink_physical(disk) }
        defer { if let disk { archive_read_free(disk) } }

        // Kept entries, in the old archive's order.
        if let listing, !keeps.isEmpty {
            let r = try openReader(listing.archive, format: listing.format, password: oldPassword)
            defer { archive_read_free(r) }
            var entry: OpaquePointer?
            var ordinal = -1
            let buffer = UnsafeMutableRawPointer.allocate(byteCount: blockSize, alignment: 16)
            defer { buffer.deallocate() }
            while true {
                if stop.isStopped { throw .stopped }
                let h = archive_read_next_header(r, &entry)
                if h == ARCHIVE_EOF { break }
                ordinal += 1
                if h < ARCHIVE_WARN || entry == nil { throw mapError(r, format: listing.format, password: oldPassword) }
                guard let paths = keeps[ordinal] else { continue }
                // Read the data once (bounded by the entry's size only through streaming per path).
                for (n, path) in paths.enumerated() {
                    guard let clone = archive_entry_clone(entry) else { throw .io("") }
                    defer { archive_entry_free(clone) }
                    archive_entry_set_pathname_utf8(clone, path)
                    archive_entry_set_is_data_encrypted(clone, 0)
                    archive_entry_set_is_metadata_encrypted(clone, 0)
                    state.current = path
                    if archive_write_header(w, clone) < ARCHIVE_WARN { throw .io(errorText(w)) }
                    if n == 0 {
                        while true {
                            let got = archive_read_data(r, buffer, blockSize)
                            if got == 0 { break }
                            if got < 0 {
                                let e = mapError(r, format: listing.format, password: oldPassword)
                                throw e == .needsPassword ? .wrongPassword : e
                            }
                            if archive_write_data(w, buffer, got) < 0 { throw .io(errorText(w)) }
                            state.bytesDone += Int64(got)
                            throttle?.send(state)
                            if stop.isStopped { throw .stopped }
                        }
                    }
                    archive_write_finish_entry(w)
                    state.itemsDone += 1
                    throttle?.send(state)
                }
                if paths.count > 1 { /* a duplicated keep: later copies carry no data; not produced by the rewrite rules */ }
            }
        }

        // New entries.
        for source in adds {
            if stop.isStopped { throw .stopped }
            guard let entry = archive_entry_new() else { throw .io("") }
            defer { archive_entry_free(entry) }
            fill(entry, source: source, disk: disk, tar: tar)
            state.current = source.path
            throttle?.send(state)
            if archive_write_header(w, entry) < ARCHIVE_WARN { throw .io(errorText(w)) }
            if case .file(let url) = source.kind {
                try writeFile(url, to: w, stop: stop, state: &state, throttle: throttle)
            }
            if archive_write_finish_entry(w) < ARCHIVE_WARN { throw .io(errorText(w)) }
            state.itemsDone += 1
        }
        if archive_write_close(w) != ARCHIVE_OK { throw .io(errorText(w)) }
        archive_write_free(w)
        closed = true
        state.written = (try? FileManager.default.attributesOfItem(atPath: output.path)[.size] as? Int64) ?? 0
        throttle?.send(state, force: true)
    }
}

/// Multi-volume RAR: `name.part1.rar`, `name.part2.rar`…
enum RARParts {
    static func parts(of archive: URL) -> [URL] {
        let name = archive.lastPathComponent
        guard let match = name.lowercased().firstMatch(of: /^(.*)\.part0*1\.rar$/) else { return [archive] }
        let stem = String(name.prefix(match.output.1.count))
        let width = name.count - stem.count - ".part".count - ".rar".count
        var result: [URL] = []
        var n = 1
        let folder = archive.deletingLastPathComponent()
        while true {
            let number = String(n)
            let padded = String(repeating: "0", count: max(0, width - number.count)) + number
            let url = folder.appending(path: "\(stem).part\(padded).rar")
            guard FileManager.default.fileExists(atPath: url.path) else { break }
            result.append(url)
            n += 1
        }
        return result.isEmpty ? [archive] : result
    }
}

/// ZIP's central directory, read for the compressed sizes libarchive doesn't report (FR-002).
enum ZipCentralDirectory {
    static func fillPacked(_ items: inout [ArchiveItem], archive: URL) {
        guard let sizes = packedSizes(archive) else { return }
        var byName: [String: [Int64]] = [:]
        for (name, size) in sizes { byName[name, default: []].append(size) }
        for i in items.indices where !items[i].isFolder {
            let key = items[i].rawName.map { String(decoding: $0, as: UTF8.self) } ?? items[i].path
            if var list = byName[key] ?? byName[items[i].path], !list.isEmpty {
                items[i].packed = list.removeFirst()
                byName[key] = list
            }
        }
    }

    /// (stored name, compressed size) of each central directory record; nil when the file isn't a readable ZIP.
    static func packedSizes(_ archive: URL) -> [(String, Int64)]? {
        guard let handle = try? FileHandle(forReadingFrom: archive) else { return nil }
        defer { try? handle.close() }
        guard let end = try? handle.seekToEnd(), end >= 22 else { return nil }
        let tailLength = min(end, 65_557)
        try? handle.seek(toOffset: end - tailLength)
        guard let tail = try? handle.read(upToCount: Int(tailLength)) else { return nil }
        let bytes = [UInt8](tail)
        func u16(_ b: [UInt8], _ o: Int) -> Int { Int(b[o]) | Int(b[o + 1]) << 8 }
        func u32(_ b: [UInt8], _ o: Int) -> Int64 { Int64(u16(b, o)) | Int64(u16(b, o + 2)) << 16 }
        func u64(_ b: [UInt8], _ o: Int) -> Int64 { u32(b, o) | u32(b, o + 4) << 32 }
        guard let eocd = stride(from: bytes.count - 22, through: 0, by: -1).first(where: {
            bytes[$0] == 0x50 && bytes[$0 + 1] == 0x4B && bytes[$0 + 2] == 5 && bytes[$0 + 3] == 6
        }) else { return nil }
        var count = Int64(u16(bytes, eocd + 10))
        var size = u32(bytes, eocd + 12)
        var offset = u32(bytes, eocd + 16)
        // ZIP64 end of central directory locator just before.
        if eocd >= 20, bytes[eocd - 20] == 0x50, bytes[eocd - 19] == 0x4B, bytes[eocd - 18] == 6, bytes[eocd - 17] == 7 {
            let z64 = u64(bytes, eocd - 12)
            try? handle.seek(toOffset: UInt64(z64))
            if let rec = try? handle.read(upToCount: 56), rec.count == 56 {
                let r = [UInt8](rec)
                count = u64(r, 32)
                size = u64(r, 40)
                offset = u64(r, 48)
            }
        }
        guard size > 0, size < 512 << 20, offset >= 0, UInt64(offset + size) <= end else { return nil }
        try? handle.seek(toOffset: UInt64(offset))
        guard let dirData = try? handle.read(upToCount: Int(size)) else { return nil }
        let dir = [UInt8](dirData)
        var result: [(String, Int64)] = []
        result.reserveCapacity(Int(min(count, 1_000_000)))
        var p = 0
        while p + 46 <= dir.count, dir[p] == 0x50, dir[p + 1] == 0x4B, dir[p + 2] == 1, dir[p + 3] == 2 {
            var packed = u32(dir, p + 20)
            let nameLength = u16(dir, p + 28)
            let extraLength = u16(dir, p + 30)
            let commentLength = u16(dir, p + 32)
            guard p + 46 + nameLength + extraLength <= dir.count else { break }
            let name = String(decoding: dir[(p + 46)..<(p + 46 + nameLength)], as: UTF8.self)
            if packed == 0xFFFF_FFFF {
                // ZIP64 extra field: uncompressed then compressed sizes when they overflow.
                var e = p + 46 + nameLength
                let extraEnd = e + extraLength
                while e + 4 <= extraEnd {
                    let id = u16(dir, e), len = u16(dir, e + 2)
                    if id == 1 {
                        let uncompressedOverflow = u32(dir, p + 24) == 0xFFFF_FFFF
                        let at = e + 4 + (uncompressedOverflow ? 8 : 0)
                        if at + 8 <= extraEnd { packed = u64(dir, at) }
                        break
                    }
                    e += 4 + len
                }
            }
            result.append((name, packed))
            p += 46 + nameLength + extraLength + commentLength
        }
        return result
    }
}
