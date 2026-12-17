import Foundation

// 050 FR-040–FR-045, FR-060–FR-064 (plan `ArchivePlan`, `ArchiveRewrite`): making archives from items on disk, and
// changing archives by one rewrite: the new archive is written next to the old one under a temporary name, read
// back and checked, and only then swapped in. A stop, an error or a crash leaves the old archive as it was.

/// FR-040 / FR-100 "Name it after".
public enum ArchiveNaming: String, CaseIterable, Sendable, Codable {
    case item, folder, folderAndDate

    public var label: String {
        switch self {
        case .item: ArchiveText.nameAfterItem
        case .folder: ArchiveText.nameAfterFolder
        case .folderAndDate: ArchiveText.nameAfterFolderDate
        }
    }

    /// The new archive's name (without extension).
    public func baseName(cursorItem: URL?, folder: URL, date: Date = Date()) -> String {
        let folderName = folder.path == "/" ? "Archive" : folder.lastPathComponent
        switch self {
        case .item:
            guard let cursorItem else { return folderName }
            let name = cursorItem.lastPathComponent
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: cursorItem.path, isDirectory: &isDir), isDir.boolValue { return name }
            return UniqueName.split(name: name, isFolder: false).stem
        case .folder:
            return folderName
        case .folderAndDate:
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy-MM-dd"
            return "\(folderName) \(formatter.string(from: date))"
        }
    }
}

/// FR-040 "Leave out Mac extras", FR-100 "Leave out (patterns)".
public struct LeaveOut: Sendable, Equatable {
    public static let defaultPatterns = ".DS_Store, __MACOSX, ._*"
    public let mask: FileMask?

    public init(patterns: String?) {
        guard let patterns, !patterns.trimmingCharacters(in: .whitespaces).isEmpty else { mask = nil; return }
        mask = FileMask(parsing: patterns.replacingOccurrences(of: ",", with: ";"))
    }

    public func leavesOut(_ name: String) -> Bool { mask?.matches(name) ?? false }
}

/// Walks items on disk into archive sources (FR-040, FR-045: links stored as links, never followed).
public enum ArchiveScanner {
    /// `items` with their names relative to `base` (their folder) when `keepPaths`, else files by name only.
    public static func sources(_ items: [URL], keepPaths: Bool = true, leaveOut: LeaveOut = LeaveOut(patterns: nil),
                               stop: ArchiveStop = ArchiveStop()) throws(ArchiveError) -> [ArchiveSource] {
        var result: [ArchiveSource] = []
        var seen = Set<String>()
        func add(_ url: URL, path: String) throws(ArchiveError) {
            if stop.isStopped { throw .stopped }
            let name = url.lastPathComponent
            if leaveOut.leavesOut(name) { return }
            var info = stat()
            guard lstat(url.path, &info) == 0 else { throw .io(L10n.tr("arc.error.cantRead", name)) }
            let modified = Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec)
                                + TimeInterval(info.st_mtimespec.tv_nsec) / 1e9)
            let perm = UInt16(info.st_mode & 0o7777)
            let entryPath = keepPaths ? path : name
            switch info.st_mode & S_IFMT {
            case S_IFLNK:
                let target = (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) ?? ""
                if seen.insert(entryPath).inserted {
                    result.append(ArchiveSource(path: entryPath, kind: .link(target), modified: modified, permissions: perm, disk: url))
                }
            case S_IFDIR:
                if keepPaths, seen.insert(entryPath).inserted {
                    result.append(ArchiveSource(path: entryPath, kind: .folder, modified: modified, permissions: perm, disk: url))
                }
                let children = (try? FileManager.default.contentsOfDirectory(atPath: url.path))?.sorted() ?? []
                for child in children {
                    try add(url.appending(path: child), path: ArchivePath.join(path, child))
                }
            case S_IFREG:
                if seen.insert(entryPath).inserted {
                    result.append(ArchiveSource(path: entryPath, kind: .file(url), size: Int64(info.st_size),
                                                modified: modified, permissions: perm, disk: url))
                }
            default:
                break // devices, sockets and FIFOs are never archived
            }
        }
        for item in items { try add(item, path: item.lastPathComponent) }
        return result
    }

    /// FR-040's hint: most of the bytes are already compressed (photos, video, archives).
    public static func mostlyCompressed(_ sources: [ArchiveSource]) -> Bool {
        let compressed: Set<String> = ["jpg", "jpeg", "heic", "heif", "png", "gif", "webp", "mp4", "mov", "m4v", "mkv",
                                       "avi", "mp3", "m4a", "aac", "flac", "ogg", "zip", "7z", "rar", "gz", "xz", "zst",
                                       "bz2", "dmg", "pdf", "docx", "xlsx", "pptx", "jar", "apk", "ipa"]
        var all: Int64 = 0
        var packed: Int64 = 0
        for source in sources {
            guard case .file(let url) = source.kind else { continue }
            all += source.size
            if compressed.contains(url.pathExtension.lowercased()) { packed += source.size }
        }
        return all > 0 && packed * 10 >= all * 7
    }
}

/// What a create or a rewrite did.
public struct ArchiveWriteReport: Sendable, Equatable {
    /// The archive (for a split 7z, its first part).
    public let archive: URL
    public let parts: [URL]
    public let items: Int
    public let inputBytes: Int64
    public let outputBytes: Int64
}

/// Writes under a temporary name, reads back, then puts the file(s) in place.
public enum ArchiveWriter {
    /// The parts a split 7z writes for `output` (`x.7z` → `x.7z.001`…), or `[output]`.
    static func parts(of output: URL, split: Bool) -> [URL] {
        split ? SplitParts.parts(first: output.appendingPathExtension("001")) : [output]
    }

    static func temporary(beside target: URL, ext: String) -> URL {
        target.deletingLastPathComponent().appending(path: ".afm-\(UUID().uuidString.prefix(8)).\(ext)")
    }

    static func size(_ urls: [URL]) -> Int64 {
        urls.reduce(0) { $0 + ((try? FileManager.default.attributesOfItem(atPath: $1.path)[.size] as? Int64) ?? 0) }
    }

    /// FR-064: lists and checks every entry; `expected` entries at least.
    static func readBack(_ url: URL, format: ArchiveFormat, password: ArchiveSecret?, expected: Int,
                         stop: ArchiveStop) throws(ArchiveError) {
        let listing: ArchiveListing
        do {
            listing = try ArchiveReader.list(url, format: format, password: password, stop: stop)
        } catch {
            throw error == .stopped ? .stopped : .readBack(error.reason)
        }
        guard listing.count >= expected else { throw .readBack("\(listing.count) / \(expected)") }
        let result: ArchiveTestResult
        do {
            result = try ArchiveReader.test(listing, password: password, stop: stop)
        } catch {
            throw error == .stopped ? .stopped : .readBack(error.reason)
        }
        guard result.damaged.isEmpty else { throw .readBack(result.damaged[0].path) }
    }

    /// FR-040–FR-045: a new archive at `output` (refused when something is there: nothing is written over).
    public static func create(_ output: URL, sources: [ArchiveSource], options: ArchiveWriteOptions,
                              password: ArchiveSecret?, readBack: Bool = true, stop: ArchiveStop = ArchiveStop(),
                              progress: ((ArchiveProgress) -> Void)? = nil) throws(ArchiveError) -> ArchiveWriteReport {
        guard options.format.facts.create else { throw .refused(ArchiveText.cantCreate(options.format)) }
        if password != nil, options.format.facts.encryptions.isEmpty { throw .refused(ArchiveText.tarNoPassword) }
        let split = options.splitBytes != nil && options.format.facts.splits
        let finalParts = split ? [output.appendingPathExtension("001")] : [output]
        if FileCopier.exists(finalParts[0]) { throw .refused(ArchiveText.nameExists) }
        let format = options.level.effectiveFormat(options.format)
        let temp = temporary(beside: output, ext: format.fileExtension)
        var tempParts: [URL] { parts(of: temp, split: split) }
        func cleanUp() { for part in tempParts { unlink(part.path) }; unlink(temp.path) }
        do {
            try Engines.engine(for: format).create(temp, sources: sources, options: options, password: password,
                                                   stop: stop, progress: progress)
            if readBack {
                let first = split ? temp.appendingPathExtension("001") : temp
                try Self.readBack(first, format: split ? .sevenZipSplit : format, password: password,
                                  expected: sources.count, stop: stop)
            }
        } catch {
            cleanUp()
            throw error
        }
        // Into place without replacing anything.
        let made = tempParts
        var placed: [URL] = []
        for (n, part) in made.enumerated() {
            let target = split ? output.appendingPathExtension(String(format: "%03d", n + 1)) : output
            if renamex_np(part.path, target.path, UInt32(RENAME_EXCL)) != 0 {
                for p in placed { unlink(p.path) }
                cleanUp()
                throw errno == EEXIST ? .refused(ArchiveText.nameExists) : .io(String(cString: strerror(errno)))
            }
            placed.append(target)
        }
        let input = sources.reduce(Int64(0)) { $0 + $1.size }
        return ArchiveWriteReport(archive: placed[0], parts: placed, items: sources.count, inputBytes: input,
                                  outputBytes: size(placed))
    }

    /// FR-061–FR-064: one rewrite of `listing`'s archive with `items`.
    public static func rewrite(_ listing: ArchiveListing, items: [RewriteItem], options: ArchiveWriteOptions? = nil,
                               oldPassword: ArchiveSecret?, newPassword: ArchiveSecret?, state: ArchiveState = ArchiveState(),
                               readBack: Bool = true, stop: ArchiveStop = ArchiveStop(),
                               progress: ((ArchiveProgress) -> Void)? = nil,
                               available: (URL) -> Int64? = FreeSpace.available) throws(ArchiveError) -> ArchiveWriteReport {
        var state = state
        state.isProtected = state.isProtected || listing.isProtected
        state.isSplit = state.isSplit || listing.format == .sevenZipSplit
        if case .refused(let reason) = ArchiveCapabilities.verdict(.add, format: listing.format, state: state) {
            throw .refused(reason)
        }
        let archive = listing.archive
        // FR-062: room for a full copy of the archive (plus what is added).
        let added = items.reduce(Int64(0)) { total, item in
            if case .add(let source) = item { return total + source.size }
            return total
        }
        let needed = size([archive]) + added
        if let free = available(archive.deletingLastPathComponent()), free < needed { throw .noSpace(missing: needed - free) }
        var options = options ?? ArchiveWriteOptions(format: listing.format)
        options.format = listing.format
        options.splitBytes = nil
        let temp = temporary(beside: archive, ext: listing.format.fileExtension)
        do {
            try Engines.engine(for: listing.format).rewrite(listing, to: temp, items: items, options: options,
                                                            oldPassword: oldPassword, newPassword: newPassword,
                                                            stop: stop, progress: progress)
            if readBack {
                try Self.readBack(temp, format: listing.format, password: newPassword, expected: items.count, stop: stop)
            }
            if stop.isStopped { throw ArchiveError.stopped }
            // Keep the old file's permissions and quarantine mark.
            var info = stat()
            if stat(archive.path, &info) == 0 { chmod(temp.path, info.st_mode & 0o7777) }
            if let mark = Quarantine.read(archive) {
                _ = mark.withUnsafeBytes { setxattr(temp.path, Quarantine.name, $0.baseAddress, $0.count, 0, 0) }
            }
            // FR-061: one atomic rename on the same volume.
            guard rename(temp.path, archive.path) == 0 else { throw ArchiveError.io(String(cString: strerror(errno))) }
        } catch let error as ArchiveError {
            unlink(temp.path)
            throw error
        } catch {
            unlink(temp.path)
            throw .io("")
        }
        return ArchiveWriteReport(archive: archive, parts: [archive], items: items.count, inputBytes: added,
                                  outputBytes: size([archive]))
    }
}

/// FR-060, FR-085: the rewrite each change makes, from the listing.
public enum ArchiveChanges {
    /// Every entry, as it is.
    public static func keepAll(_ listing: ArchiveListing) -> [RewriteItem] {
        listing.items.indices.map { .keep(item: $0, path: listing.items[$0].path) }
    }

    /// F8: removes `paths` and everything under the folders among them.
    public static func delete(_ listing: ArchiveListing, paths: [String]) -> [RewriteItem] {
        listing.items.indices.compactMap { index in
            let path = listing.items[index].path
            return paths.contains(where: { ArchivePath.isInside(path, folder: $0) }) ? nil : .keep(item: index, path: path)
        }
    }

    /// ⇧F6: `path` (and what is under it, for a folder) gets `newName` in the same folder.
    public static func rename(_ listing: ArchiveListing, path: String, to newName: String) throws(ArchiveError) -> [RewriteItem] {
        let clean = newName.trimmingCharacters(in: .whitespaces)
        guard !clean.isEmpty, !clean.contains("/"), clean != ".", clean != ".." else { throw .refused(L10n.tr("arc.error.badName")) }
        let newPath = ArchivePath.join(ArchivePath.parent(path), clean)
        if newPath != path, listing.item(at: newPath) != nil || listing.isFolder(newPath) { throw .refused(ArchiveText.nameExists) }
        return listing.items.indices.map { index in
            let old = listing.items[index].path
            guard ArchivePath.isInside(old, folder: path) else { return .keep(item: index, path: old) }
            return .keep(item: index, path: newPath + old.dropFirst(path.count))
        }
    }

    /// F7: a new folder `name` inside `folder`.
    public static func makeFolder(_ listing: ArchiveListing, in folder: String, name: String) throws(ArchiveError) -> [RewriteItem] {
        let clean = name.trimmingCharacters(in: .whitespaces)
        guard !clean.isEmpty, !clean.contains("/"), clean != ".", clean != ".." else { throw .refused(L10n.tr("arc.error.badName")) }
        let path = ArchivePath.join(folder, clean)
        if listing.item(at: path) != nil || listing.isFolder(path) { throw .refused(ArchiveText.nameExists) }
        return keepAll(listing) + [.add(ArchiveSource(path: path, kind: .folder, modified: Date(), permissions: 0o755))]
    }

    /// F5 / F6 / a drop into an open archive (FR-060): `sources` go into `folder`; names that exist follow `rule`
    /// (`ask` is answered by `resolve`, nil = cancel).
    public static func add(_ listing: ArchiveListing, sources: [ArchiveSource], into folder: String, rule: ExistingRule,
                           resolve: (Clash) -> ConflictAnswer = { _ in .skip }) throws(ArchiveError) -> [RewriteItem] {
        var rules = ConflictRules(policy: rule.policy)
        var dropped = Set<Int>()
        var adds: [RewriteItem] = []
        let existingByPath = Dictionary(listing.items.indices.map { (listing.items[$0].path, $0) }, uniquingKeysWith: { _, b in b })
        for var source in sources {
            source.path = ArchivePath.join(folder, source.path)
            guard let index = existingByPath[source.path] else { adds.append(.add(source)); continue }
            let old = listing.items[index]
            if old.isFolder, source.isFolder { continue } // folders merge
            let existing = ItemFacts(kind: old.isFolder ? .folder : old.isLink ? .link : .file, size: old.size, modified: old.modified)
            let incoming = ItemFacts(kind: source.isFolder ? .folder : .file, size: source.size, modified: source.modified)
            let shape = ClashShape.of(incoming: incoming.kind, existing: existing.kind) ?? .crossKind
            var resolution: Resolution
            switch rules.decide(shape: shape, existing: existing, incoming: incoming) {
            case .resolved(let r): resolution = r
            case .ask:
                let clash = Clash(name: old.name, destination: URL(filePath: "/" + old.path), shape: shape,
                                  existing: existing, incoming: incoming)
                guard let r = rules.apply(resolve(clash), shape: shape, existing: existing, incoming: incoming) else { throw .stopped }
                resolution = r
            }
            switch resolution {
            case .skip: continue
            case .overwrite:
                dropped.insert(index)
                adds.append(.add(source))
            case .rename:
                var n = 1
                let (stem, ext) = UniqueName.split(name: ArchivePath.lastComponent(source.path), isFolder: source.isFolder)
                var candidate: String
                repeat {
                    candidate = ArchivePath.join(ArchivePath.parent(source.path), UniqueName.numberedName(base: stem, ext: ext, counter: n))
                    n += 1
                } while existingByPath[candidate] != nil
                source.path = candidate
                adds.append(.add(source))
            }
        }
        let kept: [RewriteItem] = listing.items.indices.compactMap { dropped.contains($0) ? nil : .keep(item: $0, path: listing.items[$0].path) }
        return kept + adds
    }
}
