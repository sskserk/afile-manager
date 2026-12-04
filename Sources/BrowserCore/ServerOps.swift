import Foundation

// 031: the server operations behind the menu and its keys (contracts/server-operations.md). Everything runs over a
// connected `SFTPSession`: `sftp -b -` scripts, or `ssh` execs for what needs the server's shell. The app and the
// real-server tests call these same functions.

/// An entry found by a recursive walk and how deep it is (0: one of the items the user chose).
public struct RemoteTreeItem: Sendable, Equatable {
    public let entry: Entry
    public let depth: Int

    public init(entry: Entry, depth: Int) {
        self.entry = entry
        self.depth = depth
    }

    public var path: String { RemoteURL.ref(of: entry.url)?.path ?? "" }
}

/// What Calculate Size found.
public struct RemoteSize: Sendable, Equatable {
    public var bytes: Int64 = 0
    /// Files and links.
    public var files = 0
    public var folders = 0

    public init(bytes: Int64 = 0, files: Int = 0, folders: Int = 0) {
        self.bytes = bytes
        self.files = files
        self.folders = folders
    }
}

/// Plans over a walked tree (data-model.md `RemoteTreeItem`).
public enum RemoteTree {
    /// The tops and everything under their folders, parents first; links are never entered.
    public static func items(tops: [Entry], children: [String: [Entry]]) -> [RemoteTreeItem] {
        var out: [RemoteTreeItem] = []
        func visit(_ entry: Entry, depth: Int) {
            out.append(RemoteTreeItem(entry: entry, depth: depth))
            guard entry.kind == .folder, let path = RemoteURL.ref(of: entry.url)?.path else { return }
            let kids = (children[path] ?? []).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            for kid in kids { visit(kid, depth: depth + 1) }
        }
        for top in tops { visit(top, depth: 0) }
        return out
    }

    /// Delete (F8): `rm` every file and link, then `rmdir` the folders, deepest first.
    public static func deleteCommands(_ items: [RemoteTreeItem]) -> [SFTPCommand] {
        let files = items.filter { $0.entry.kind != .folder }.map { SFTPCommand.rm($0.path) }
        let folders = items.enumerated().filter { $0.element.entry.kind == .folder }
            .sorted { $0.element.depth != $1.element.depth ? $0.element.depth > $1.element.depth : $0.offset > $1.offset }
            .map { SFTPCommand.rmdir($0.element.path) }
        return files + folders
    }

    /// Permissions (⌘I): `chmod` for every item that isn't a link and whose mode changes (research R5).
    public static func chmodCommands(_ items: [RemoteTreeItem], edit: PermissionEdit, onlyFoldersX: Bool) -> [SFTPCommand] {
        items.compactMap { item in
            guard !item.entry.kind.isLink, let mode = item.entry.permissions else { return nil }
            let old = mode & 0o7777
            let new = edit.applied(to: old, isFolder: item.entry.kind == .folder, onlyFoldersX: onlyFoldersX)
            return new == old ? nil : .chmod(new, item.path)
        }
    }

    /// Calculate Size (⌥F3): files' bytes, files and links counted as files, folders counted.
    public static func size(_ items: [RemoteTreeItem]) -> RemoteSize {
        var size = RemoteSize()
        for item in items {
            if item.entry.kind == .folder {
                size.folders += 1
            } else {
                size.files += 1
                if item.entry.kind == .file { size.bytes += max(item.entry.size ?? 0, 0) }
            }
        }
        return size
    }
}

/// New Link (⌥F6): the script that makes a symbolic link, and what to remove if it fails (research R4).
public struct LinkPlan: Sendable, Equatable {
    public let commands: [SFTPCommand]
    public let cleanup: [SFTPCommand]

    /// `replace`: an existing link of that name is swapped (the caller checked it is a link).
    public static func make(target: String, link: String, replace: Bool, posixRename: Bool, tag: String) -> LinkPlan {
        guard replace else { return LinkPlan(commands: [.symlink(target: target, link: link)], cleanup: []) }
        let temp = RemoteTempName.make(for: link, tag: tag)
        let land: [SFTPCommand] = posixRename ? [.rename(temp, link, replace: true)]
            : [.rm(link), .rename(temp, link, replace: false)]
        return LinkPlan(commands: [.symlink(target: target, link: temp)] + land, cleanup: [.ignoringErrors(.rm(temp))])
    }
}

/// Stop for a running server operation: cancels the client or exec in flight and every later step.
@MainActor
public final class ServerTask {
    public private(set) var isCancelled = false
    var current: Cancellable?

    public init() {}

    public func cancel() {
        isCancelled = true
        current?.cancel()
    }
}

/// How a run of many commands ended (chmod, delete).
public struct BatchOutcome: Sendable, Equatable {
    public var done = 0
    public var failed = 0
    /// The first failure's error.
    public var firstError: RemoteError?
    public var stopped = false

    public init() {}
}

/// The result of uploading an edited copy (F4 save).
public enum EditUploadResult: Sendable, Equatable {
    /// Uploaded; the server file's stamp now.
    case uploaded(RemoteFileStamp?)
    /// The server file changed (or went away) since it was opened; nothing was uploaded.
    case changed
    case failed(RemoteError)
}

@MainActor
public enum ServerOps {
    public static let batchSize = 100

    // MARK: Plumbing

    /// One script, awaited; `task` can stop it.
    public static func script(_ session: SFTPSession, _ commands: [SFTPCommand], path: String? = nil,
                              task: ServerTask? = nil, onLine: @escaping (String) -> Void = { _ in })
        async -> Result<[String], RemoteError> {
        if task?.isCancelled == true { return .failure(.cancelled) }
        return await withCheckedContinuation { continuation in
            let operation = session.run(commands, path: path, onLine: onLine) { continuation.resume(returning: $0) }
            task?.current = operation
        }
    }

    /// One `ssh` exec, awaited; `task` can stop it.
    public static func exec(_ session: SFTPSession, _ command: String, task: ServerTask? = nil)
        async -> Result<ExecResult, RemoteError> {
        if task?.isCancelled == true { return .failure(.cancelled) }
        return await withCheckedContinuation { continuation in
            let handle = session.exec(command) { continuation.resume(returning: $0) }
            task?.current = handle
        }
    }

    /// Runs `commands` `batchSize` at a time, going on after a failed one (each failure counted, the first kept).
    /// `progress` gets the number of commands finished so far.
    public static func each(_ session: SFTPSession, _ commands: [SFTPCommand], task: ServerTask? = nil,
                            progress: @escaping (Int) -> Void = { _ in }) async -> BatchOutcome {
        var outcome = BatchOutcome()
        var start = 0
        while start < commands.count {
            if task?.isCancelled == true {
                outcome.stopped = true
                return outcome
            }
            let chunk = Array(commands[start..<min(start + batchSize, commands.count)])
            var echoed = 0
            let base = outcome.done + outcome.failed
            let result = await script(session, chunk, path: nil, task: task) { line in
                guard line.hasPrefix(SFTPBatch.echoPrefix) else { return }
                echoed += 1
                // An echo line starts a command: the one before it is done.
                progress(base + echoed - 1)
            }
            switch result {
            case .success:
                outcome.done += chunk.count
                start += chunk.count
                progress(outcome.done + outcome.failed)
            case .failure(let error):
                if error == .cancelled || task?.isCancelled == true {
                    outcome.stopped = true
                    return outcome
                }
                if error == .connectionLost || echoed == 0 {
                    // Nothing ran (or the connection went): the rest fails with it.
                    outcome.failed += commands.count - start
                    outcome.firstError = outcome.firstError ?? error
                    return outcome
                }
                outcome.done += echoed - 1
                outcome.failed += 1
                outcome.firstError = outcome.firstError ?? error
                start += echoed
                progress(outcome.done + outcome.failed)
            }
        }
        return outcome
    }

    // MARK: Walk

    /// Every item under `tops` (folders entered level by level, 100 per client; links never), parents first.
    public static func walk(_ session: SFTPSession, tops: [Entry], task: ServerTask? = nil,
                            found: @escaping (Int) -> Void = { _ in }) async -> Result<[RemoteTreeItem], RemoteError> {
        var children: [String: [Entry]] = [:]
        var count = tops.count
        var level = tops.filter { $0.kind == .folder }.compactMap { RemoteURL.ref(of: $0.url) }
        while !level.isEmpty {
            var next: [RemoteRef] = []
            for start in stride(from: 0, to: level.count, by: batchSize) {
                let chunk = Array(level[start..<min(start + batchSize, level.count)])
                let result = await script(session, chunk.map { .ls($0.path) }, path: chunk.first?.path, task: task)
                switch result {
                case .failure(let error): return .failure(error)
                case .success(let lines):
                    let listed = TransferWalk.level(lines, folders: chunk, now: Date(), calendar: .current)
                    for (folder, entries) in zip(chunk, listed) {
                        children[folder.path] = entries
                        count += entries.count
                        next += entries.filter { $0.kind == .folder }.compactMap { RemoteURL.ref(of: $0.url) }
                    }
                    found(count)
                }
            }
            level = next
        }
        return .success(RemoteTree.items(tops: tops, children: children))
    }

    // MARK: Single steps

    /// F7: `mkdir folder/name` (fails when it exists).
    public static func makeFolder(_ session: SFTPSession, in folder: String, name: String) async -> Result<Void, RemoteError> {
        let path = RemotePath.appending(name, to: folder)
        return await script(session, [.mkdir(path, ignoreExisting: false)], path: path).map { _ in () }
    }

    /// ⇧F4: an empty file, uploaded under a temporary name and landed with a rename that never replaces (R7).
    /// `emptyFile` is an empty local file the caller made (and removes).
    public static func makeFile(_ session: SFTPSession, in folder: String, name: String, emptyFile: URL,
                                tag: String) async -> Result<Void, RemoteError> {
        let path = RemotePath.appending(name, to: folder)
        let temp = RemoteTempName.make(for: path, tag: tag)
        let result = await script(session, [.put(emptyFile.path(percentEncoded: false), temp, preserve: false),
                                            .rename(temp, path, replace: false)], path: path)
        if case .failure(let error) = result {
            if error != .connectionLost { _ = await script(session, [.ignoringErrors(.rm(temp))]) }
            return .failure(error)
        }
        return .success(())
    }

    /// ⇧F6: `rename -l` (never replaces).
    public static func rename(_ session: SFTPSession, from: String, to: String) async -> Result<Void, RemoteError> {
        await script(session, [.rename(from, to, replace: false)], path: from).map { _ in () }
    }

    /// ⌥F6: a symbolic link (research R4). `replace` swaps only an existing *link* of that name: something else
    /// there is refused (`.exists`) before anything runs.
    public static func makeLink(_ session: SFTPSession, target: String, link: String, replace: Bool,
                                tag: String) async -> Result<Void, RemoteError> {
        var replace = replace
        if replace {
            let folder = RemotePath.parent(of: link) ?? "/"
            switch await session.list(folder) {
            case .failure(let error): return .failure(error)
            case .success(let listing):
                let name = RemotePath.lastComponent(link)
                guard let there = listing.entries.first(where: { $0.name == name }) else {
                    replace = false
                    break
                }
                guard there.kind.isLink else { return .failure(.exists(link)) }
            }
        }
        let plan = LinkPlan.make(target: target, link: link, replace: replace,
                                 posixRename: session.capabilities?.posixRename ?? false, tag: tag)
        let result = await script(session, plan.commands, path: link)
        if case .failure(let error) = result {
            if !plan.cleanup.isEmpty, error != .connectionLost { _ = await script(session, plan.cleanup) }
            return .failure(error)
        }
        return .success(())
    }

    /// ⇧F5 and same-server F5: `cp -R -p` on the server, never onto something that exists (R3).
    public static func copyOnServer(_ session: SFTPSession, source: String, target: String,
                                    task: ServerTask? = nil) async -> Result<RemoteShell.CopyOutcome, RemoteError> {
        await exec(session, RemoteShell.copyCommand(source: source, target: target), task: task)
            .map(RemoteShell.copyOutcome)
    }

    /// ⌘I: the owners of a folder's items by name (`.` is the folder itself), from two listings (R6).
    public static func owners(_ session: SFTPSession, folder: String) async -> Result<[String: OwnerFacts], RemoteError> {
        let result = await script(session, [.ls(folder), .lsNames(folder)], path: folder)
        return result.map { lines in
            let sections = SFTPBatch.sections(lines).filter { $0.command.hasPrefix("ls ") }
            guard sections.count == 2 else { return [:] }
            return OwnerFacts.pair(numeric: sections[0].lines, named: sections[1].lines)
        }
    }

    /// The size and date of one server file now (`ls -lna`); nil when it isn't there.
    public static func stamp(_ session: SFTPSession, path: String) async -> Result<RemoteFileStamp?, RemoteError> {
        let result = await script(session, [.lsItem(path)], path: path)
        switch result {
        case .success(let lines):
            let body = SFTPBatch.sections(lines).last?.lines ?? []
            return .success(body.lazy.compactMap { SFTPListingParser.parseItem($0, now: Date(), calendar: .current) }.first)
        case .failure(.notFound):
            return .success(nil)
        case .failure(let error):
            return .failure(error)
        }
    }

    /// F4's save (R8): unless `force`, the server file must still have `expected`'s size and date; then the copy goes
    /// up under a temporary name and takes the file's place.
    public static func uploadEdited(_ session: SFTPSession, copy: URL, to path: String, expected: RemoteFileStamp?,
                                    force: Bool, tag: String) async -> EditUploadResult {
        if !force, let expected {
            switch await stamp(session, path: path) {
            case .failure(let error): return .failed(error)
            case .success(let now):
                guard let now, now.matches(expected) else { return .changed }
            }
        }
        let temp = RemoteTempName.make(for: path, tag: tag)
        let land: [SFTPCommand] = session.capabilities?.posixRename == true ? [.rename(temp, path, replace: true)]
            : [.ignoringErrors(.rm(path)), .rename(temp, path, replace: false)]
        let result = await script(session, [.put(copy.path(percentEncoded: false), temp, preserve: true)] + land, path: path)
        if case .failure(let error) = result {
            if error != .connectionLost { _ = await script(session, [.ignoringErrors(.rm(temp))]) }
            return .failed(error)
        }
        switch await stamp(session, path: path) {
        case .success(let now): return .uploaded(now)
        case .failure: return .uploaded(nil)
        }
    }

    // MARK: Over a tree

    /// F8: the walk, then `rm` / `rmdir` deepest first. `progress(done, total)`.
    public static func delete(_ session: SFTPSession, tops: [Entry], task: ServerTask? = nil,
                              progress: @escaping (Int, Int) -> Void = { _, _ in }) async -> BatchOutcome {
        switch await walk(session, tops: tops, task: task) {
        case .failure(let error):
            var outcome = BatchOutcome()
            if error == .cancelled { outcome.stopped = true } else {
                outcome.failed = tops.count
                outcome.firstError = error
            }
            return outcome
        case .success(let items):
            let commands = RemoteTree.deleteCommands(items)
            progress(0, commands.count)
            return await each(session, commands, task: task) { progress($0, commands.count) }
        }
    }

    /// ⌘I Apply: `chmod` on the tops, and (`recursive`) on everything inside their folders. Links are left alone.
    public static func changeMode(_ session: SFTPSession, tops: [Entry], edit: PermissionEdit, recursive: Bool,
                                  onlyFoldersX: Bool, task: ServerTask? = nil,
                                  progress: @escaping (Int, Int) -> Void = { _, _ in }) async -> BatchOutcome {
        var items = tops.map { RemoteTreeItem(entry: $0, depth: 0) }
        if recursive {
            switch await walk(session, tops: tops, task: task) {
            case .failure(let error):
                var outcome = BatchOutcome()
                if error == .cancelled { outcome.stopped = true } else {
                    outcome.failed = tops.count
                    outcome.firstError = error
                }
                return outcome
            case .success(let walked):
                items = walked
            }
        }
        let commands = RemoteTree.chmodCommands(items, edit: edit, onlyFoldersX: onlyFoldersX)
        progress(0, commands.count)
        return await each(session, commands, task: task) { progress($0, commands.count) }
    }

    /// ⌥F3: the walk, summed.
    public static func size(_ session: SFTPSession, tops: [Entry], task: ServerTask? = nil,
                            found: @escaping (Int) -> Void = { _ in }) async -> Result<RemoteSize, RemoteError> {
        await walk(session, tops: tops, task: task, found: found).map(RemoteTree.size)
    }
}
