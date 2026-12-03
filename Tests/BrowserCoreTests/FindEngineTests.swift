import Foundation
import Synchronization
import Testing
@testable import BrowserCore

/// A made-up file system: folders by path, devices and flags as given; records what is read.
final class FakeFindFileSystem: FindFileSystem, @unchecked Sendable {
    var folders: [String: [FindNode]] = [:]
    var roots: [String: FindNode] = [:]
    var networkDevices: Set<UInt64> = []
    var contents: [String: String] = [:]
    private let log = Mutex<(read: [String], scanned: [String])>(([], []))
    private var nextInode: UInt64 = 100

    var readFolders: [String] { log.withLock { $0.read } }
    var scannedFiles: [String] { log.withLock { $0.scanned } }

    func addRoot(_ path: String, device: UInt64 = 1) {
        nextInode += 1
        roots[path] = FindNode(path: path, name: (path as NSString).lastPathComponent, kind: .folder, device: device,
                               inode: nextInode, isRoot: true, depth: 0)
        folders[path] = folders[path] ?? []
    }

    /// Adds an item; a folder gets an empty listing unless `enterable` is false.
    @discardableResult
    func add(_ path: String, _ kind: EntryKind = .file, device: UInt64 = 1, dataless: Bool = false,
             text: String? = nil) -> FindNode {
        let parent = FindPaths.parent(of: path)
        nextInode += 1
        let node = FindNode(path: path, name: (path as NSString).lastPathComponent, kind: kind, size: 10,
                            modified: Date(), isHidden: false, isDataless: dataless, device: device,
                            inode: nextInode, depth: 1)
        folders[parent, default: []].append(node)
        if kind.isFolderLike { folders[path] = folders[path] ?? [] }
        if let text { contents[path] = text }
        return node
    }

    func node(at path: String) -> Result<FindNode, FindFileError> {
        roots[path].map { .success($0) } ?? .failure(FindFileError(ENOENT))
    }

    func contents(of path: String, depth: Int) -> Result<[FindNode], FindFileError> {
        log.withLock { $0.read.append(path) }
        return folders[path].map { .success($0) } ?? .failure(FindFileError(EACCES))
    }

    func volumeIsLocal(device: UInt64, path: String) -> Bool { !networkDevices.contains(device) }

    func scan(path: String, followLinks: Bool, matcher: TextMatcher, cancel: FindCancel, limits: ScanLimits)
        -> ContentResult {
        log.withLock { $0.scanned.append(path) }
        guard let text = contents[path] else { return .skipped(.unreadable) }
        return matcher.matchesLines(text) ? .match : .noMatch
    }
}

@Suite struct FindEngineTests {
    struct Outcome {
        var items: [FoundItem]
        var summary: FindSummary
        var batches: [FindProgress]
        var names: [String] { items.map(\.entry.name) }
        var nameSet: Set<String> { Set(names) }
    }

    func search(_ query: FindQuery, in folder: URL, fs: any FindFileSystem = LiveFindFileSystem(),
                scope: FindScope = .currentAndSubfolders, limits: FindLimits = .default,
                cancel: FindCancel = FindCancel(), onBatch: (FindProgress) -> Void = { _ in }) throws -> Outcome {
        let context = FindScopeContext(currentFolder: folder, home: URL(filePath: "/nonexistent-home"))
        let roots = try #require(FindRoots.make(scope: scope, context: context))
        var batches: [FindProgress] = []
        let summary = FindEngine.run(query: query, roots: roots, fs: fs, home: URL(filePath: "/nonexistent-home"),
                                     cancel: cancel, limits: limits) { progress in
            batches.append(progress)
            onBatch(progress)
        }
        return Outcome(items: batches.flatMap(\.newItems), summary: summary, batches: batches)
    }

    /// root/backend/{deploy/secrets.example.json, config.yaml, x.txt}, root/infra/{deploy-scripts/, x.txt},
    /// root/node_modules/x/a.json, root/.vscode/settings.json, root/.env
    func tree() throws -> TempTree {
        let tree = try TempTree()
        try tree.folder("backend/deploy")
        try tree.folder("infra/deploy-scripts")
        try tree.folder("node_modules/x")
        try tree.folder(".vscode")
        try Data("{\"api_key\":2}".utf8).write(to: tree.root.appending(path: "backend/deploy/secrets.example.json"))
        try Data("api_key: 1\n".utf8).write(to: tree.root.appending(path: "backend/config.yaml"))
        try Data("dup".utf8).write(to: tree.root.appending(path: "backend/x.txt"))
        try Data("dup".utf8).write(to: tree.root.appending(path: "infra/x.txt"))
        try Data("x".utf8).write(to: tree.root.appending(path: "node_modules/x/a.json"))
        try Data("{}".utf8).write(to: tree.root.appending(path: ".vscode/settings.json"))
        try Data("A=1".utf8).write(to: tree.root.appending(path: ".env"))
        return tree
    }

    @Test func findsFilesAndFoldersWithRelativeFolders() throws {
        let tree = try tree()
        let result = try search(FindQuery(masks: "*.json; *.yaml; deploy*"), in: tree.root)
        #expect(result.summary.state == .complete)
        #expect(result.nameSet == ["deploy", "deploy-scripts", "config.yaml", "secrets.example.json"])
        let folders = Dictionary(uniqueKeysWithValues: result.items.map { ($0.entry.name, $0.relativeFolder) })
        #expect(folders["deploy"] == "backend/")
        #expect(folders["secrets.example.json"] == "backend/deploy/")
        #expect(result.summary.foldersFound == 2)
        #expect(result.summary.filesFound == 2)
        let secrets = try #require(result.items.first { $0.entry.name == "secrets.example.json" })
        #expect(secrets.entry.url.path == tree.root.appending(path: "backend/deploy/secrets.example.json").path)
        #expect(secrets.entry.identity == "backend/deploy/secrets.example.json")
    }

    @Test func kindsDecideWhatIsListed() throws {
        let tree = try tree()
        let folders = try search(FindQuery(masks: "deploy*", kinds: .folders), in: tree.root)
        #expect(folders.nameSet == ["deploy", "deploy-scripts"])
        let files = try search(FindQuery(masks: "*", kinds: .files), in: tree.root)
        #expect(files.items.allSatisfy { !$0.entry.kind.isFolderLike })
        #expect(files.nameSet == ["secrets.example.json", "config.yaml", "x.txt"])
    }

    @Test func rootItselfIsNotListedAndSameNamesKeepApart() throws {
        let tree = try tree()
        let result = try search(FindQuery(masks: "x.txt"), in: tree.root)
        #expect(result.names == ["x.txt", "x.txt"])
        #expect(Set(result.items.map(\.entry.identity)) == ["backend/x.txt", "infra/x.txt"])
        let rootItem = try search(FindQuery(masks: "*", kinds: .folders), in: tree.root.appending(path: "backend"))
        #expect(rootItem.items.first { $0.entry.name == "deploy" }?.relativeFolder == "./")
    }

    @Test func hiddenItemsOnlyWhenIncluded() throws {
        let tree = try tree()
        let off = try search(FindQuery(masks: "*.json; .env"), in: tree.root)
        #expect(!off.nameSet.contains("settings.json"))
        #expect(!off.nameSet.contains(".env"))
        let on = try search(FindQuery(masks: "*.json; .env", includeHidden: true), in: tree.root)
        #expect(on.nameSet.isSuperset(of: ["settings.json", ".env"]))
    }

    @Test func prunedFoldersAreListedButNotEntered() throws {
        let tree = try tree()
        let json = try search(FindQuery(masks: "*.json"), in: tree.root)
        #expect(!json.nameSet.contains("a.json"))
        let named = try search(FindQuery(masks: "node_modules"), in: tree.root)
        #expect(named.nameSet == ["node_modules"])
        // Starting inside one searches it.
        let inside = try search(FindQuery(masks: "*.json"), in: tree.root.appending(path: "node_modules"))
        #expect(inside.nameSet == ["a.json"])
    }

    @Test func packagesAreNotEntered() throws {
        let tree = try TempTree()
        try tree.folder("Tool.app/Contents")
        try tree.file("inside.txt", in: "Tool.app/Contents")
        let result = try search(FindQuery(masks: "*"), in: tree.root)
        #expect(result.nameSet == ["Tool.app"])
        #expect(result.items.first?.entry.kind == .package)
        let fromInside = try search(FindQuery(masks: "inside"), in: tree.root.appending(path: "Tool.app"))
        #expect(fromInside.nameSet == ["inside.txt"])
    }

    @Test func linksAreEnteredOnlyWhenFollowedAndLoopsOnce() throws {
        let outside = try TempTree()
        try outside.file("target-file.txt")
        let tree = try TempTree()
        try tree.folder("a")
        try tree.file("in-a.txt", in: "a")
        try tree.link("out", to: outside.root.path)
        try FileManager.default.createSymbolicLink(atPath: tree.root.appending(path: "a/loop").path,
                                                   withDestinationPath: tree.root.appending(path: "a").path)
        let off = try search(FindQuery(masks: "*"), in: tree.root)
        #expect(off.nameSet == ["a", "in-a.txt", "out", "loop"])
        #expect(off.items.first { $0.entry.name == "out" }?.entry.kind == .linkToFolder)
        let on = try search(FindQuery(masks: "*", followLinks: true), in: tree.root)
        #expect(on.names.filter { $0 == "in-a.txt" }.count == 1)
        #expect(on.nameSet.contains("target-file.txt"))
    }

    @Test func unreadableSubfolderIsCountedAndTheWalkGoesOn() throws {
        let tree = try TempTree()
        let locked = try tree.folder("locked")
        try tree.file("hidden-inside.txt", in: "locked")
        try tree.folder("open")
        try tree.file("visible.txt", in: "open")
        chmod(locked.path, 0o000)
        defer { chmod(locked.path, 0o755) }
        let result = try search(FindQuery(masks: "*.txt"), in: tree.root)
        #expect(result.nameSet == ["visible.txt"])
        #expect(result.summary.unreadableFolders == 1)
        #expect(result.summary.state == .complete)
    }

    @Test func missingRootFails() throws {
        let tree = try TempTree()
        let result = try search(FindQuery(), in: tree.root.appending(path: "gone"))
        guard case .failed(let message) = result.summary.state else {
            Issue.record("expected a failure, got \(result.summary.state)")
            return
        }
        #expect(message.contains("gone"))
        #expect(result.items.isEmpty)
    }

    @Test func capsAtTheLimit() throws {
        let tree = try TempTree()
        for index in 0..<30 { try tree.file("f\(index).txt") }
        let result = try search(FindQuery(masks: "*.txt"), in: tree.root, limits: FindLimits(maxResults: 12))
        #expect(result.summary.state == .capped)
        #expect(result.items.count == 12)
        #expect(result.summary.found == 12)
    }

    @Test func cancelFromDeliverStopsBeforeTheNextFolder() throws {
        let fs = FakeFindFileSystem()
        fs.addRoot("/r")
        for folder in ["a", "b", "c"] {
            fs.add("/r/\(folder)", .folder)
            fs.add("/r/\(folder)/item.txt")
        }
        let cancel = FindCancel()
        let result = try search(FindQuery(masks: "item"), in: URL(filePath: "/r"), fs: fs,
                                limits: FindLimits(batchSize: 1), cancel: cancel) { progress in
            if !progress.newItems.isEmpty { cancel.cancel() }
        }
        #expect(result.summary.state == .stopped)
        #expect(result.items.count == 1)
        #expect(fs.readFolders == ["/r", "/r/a"])
    }

    @Test func batchesSumToTheFinalListAndCountsGrow() throws {
        let tree = try TempTree()
        for index in 0..<25 { try tree.folder("d\(index)") ; try tree.file("f.txt", in: "d\(index)") }
        let result = try search(FindQuery(masks: "f.txt"), in: tree.root, limits: FindLimits(batchSize: 4))
        #expect(result.items.count == 25)
        #expect(result.batches.count > 2)
        let checked = result.batches.map(\.checked)
        #expect(checked == checked.sorted())
        #expect(result.batches.last?.filesFound == 25)
        #expect(result.batches.last?.currentFolder == nil)
    }

    @Test func currentFolderOnlyDoesNotDescend() throws {
        let tree = try tree()
        let result = try search(FindQuery(masks: "*"), in: tree.root, scope: .currentOnly)
        #expect(result.nameSet == ["backend", "infra", "node_modules"])
    }

    @Test func otherDevicesNetworkAndOnlineOnlyWithAFakeFileSystem() throws {
        let fs = FakeFindFileSystem()
        fs.addRoot("/r")
        fs.add("/r/mount", .folder, device: 2)
        fs.add("/r/mount/deep.txt", device: 2)
        fs.add("/r/share", .folder, device: 3)
        fs.networkDevices = [3]
        fs.add("/r/cloud", .folder, dataless: true)
        fs.add("/r/cloud/never.txt")
        fs.add("/r/online.txt", dataless: true)
        fs.add("/r/local.txt", text: "hello api_key")
        let names = try search(FindQuery(masks: "*"), in: URL(filePath: "/r"), fs: fs)
        #expect(!fs.readFolders.contains("/r/mount"))
        #expect(!fs.readFolders.contains("/r/share"))
        #expect(!fs.readFolders.contains("/r/cloud"))
        // Skip cloud-only (default): online-only items are not listed.
        #expect(names.nameSet == ["mount", "share", "local.txt"])
        #expect(names.summary.onlineOnlySkipped == 1)
        let listed = try search(FindQuery(masks: "*", skipCloudOnly: false), in: URL(filePath: "/r"), fs: fs)
        #expect(listed.nameSet == ["mount", "share", "cloud", "online.txt", "local.txt"])
        #expect(listed.items.first { $0.entry.name == "online.txt" }?.entry.isOnlineOnly == true)
        // Text never opens an online-only file, even with Skip cloud-only off.
        let text = try search(FindQuery(masks: "*", text: "api_key", skipCloudOnly: false), in: URL(filePath: "/r"), fs: fs)
        #expect(text.nameSet == ["local.txt"])
        #expect(!fs.scannedFiles.contains("/r/online.txt"))
        #expect(text.summary.onlineOnlySkipped == 1)
    }

    @Test func textSearchListsOnlyMatchingFilesAndCountsSkips() throws {
        let tree = try tree()
        try Data("api_key\0bin".utf8).write(to: tree.root.appending(path: "backend/blob.json"))
        let result = try search(FindQuery(masks: "*.json; *.yaml", text: "api_key"), in: tree.root)
        #expect(result.nameSet == ["config.yaml", "secrets.example.json"])
        #expect(result.summary.notSearched == 1)
        #expect(result.summary.foldersFound == 0)
        let none = try search(FindQuery(masks: "*.json; *.yaml", text: "API_KEY", caseSensitive: true), in: tree.root)
        #expect(none.items.isEmpty)
        let regex = try search(FindQuery(masks: "*.json; *.yaml", text: #"api_?key"?\s*[:=]"#, regex: true), in: tree.root)
        #expect(regex.nameSet == ["config.yaml", "secrets.example.json"])
        // Folders ignore text.
        let folders = try search(FindQuery(masks: "deploy*", kinds: .folders, text: "zzz"), in: tree.root)
        #expect(folders.nameSet == ["deploy", "deploy-scripts"])
    }

    @Test func largeFileSkippedWithLoweredLimit() throws {
        let tree = try TempTree()
        try Data((String(repeating: "a", count: 2_000) + "needle").utf8).write(to: tree.root.appending(path: "big.txt"))
        try Data("needle".utf8).write(to: tree.root.appending(path: "small.txt"))
        let limits = FindLimits(scan: ScanLimits(maxBytes: 1_000))
        let result = try search(FindQuery(masks: "*.txt", text: "needle"), in: tree.root, limits: limits)
        #expect(result.nameSet == ["small.txt"])
        #expect(result.summary.notSearched == 1)
    }
}
