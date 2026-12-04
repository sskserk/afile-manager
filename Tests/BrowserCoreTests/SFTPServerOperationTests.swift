import Foundation
import Testing
@testable import BrowserCore
@testable import SSHTestSupport

// 030 T123 (FR-100): file operations against a real server: the exact scripts the app sends.

@Suite("SFTP real server: operations") @MainActor
struct SFTPServerOperationTests {
    private func text(_ path: String) -> String? { try? String(contentsOfFile: path, encoding: .utf8) }
    private func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }

    /// A local folder for downloads (not on the server's side of the test).
    private func localFolder(_ rig: SessionRig) throws -> String {
        let path = rig.folder + "/local-" + LocalSSHServer.randomTag(4)
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        return path
    }

    @Test func downloadKeepsBytesAndDate() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        let folder = try server.makeFolder("get")
        try server.seed(folder, ["odd name *?.bin": .bytes(300_001)])
        let stamp = Date(timeIntervalSince1970: 1_650_000_000)
        try FileManager.default.setAttributes([.modificationDate: stamp], ofItemAtPath: folder + "/odd name *?.bin")
        let rig = try SessionRig(server: server)
        defer { rig.close() }
        try await rig.connected()
        let local = try localFolder(rig) + "/copy *?.bin"
        let result = try await rig.run([.get(folder + "/odd name *?.bin", local)], path: folder)
        #expect((try? result.get()) != nil, "\(result)")
        #expect(FileManager.default.contents(atPath: local) == FileManager.default.contents(atPath: folder + "/odd name *?.bin"))
        let modified = try FileManager.default.attributesOfItem(atPath: local)[.modificationDate] as? Date
        #expect(modified == stamp)
        // A missing file fails with its path.
        let missing = try await rig.run([.get(folder + "/nope", local + "2")], path: folder + "/nope")
        #expect(missing == .failure(.notFound(folder + "/nope")))
    }

    @Test func downloadThroughTheConnectionManagerPath() async throws {
        // F3: ConnectionManager.download runs the same `get` on a held session.
        let server = try await LocalSSHServer.sharedOrSkip()
        let folder = try server.makeFolder("f3")
        try server.seed(folder, ["view me.txt": .file("contents")])
        let rig = try SessionRig(server: server)
        defer { rig.close() }
        try await rig.connected()
        let local = try localFolder(rig) + "/view me.txt"
        let result = try await rig.run([.get(folder + "/view me.txt", local)])
        #expect((try? result.get()) != nil)
        #expect(text(local) == "contents")
    }

    @Test func uploadToATemporaryNameThenLand() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        let folder = try server.makeFolder("put")
        let rig = try SessionRig(server: server)
        defer { rig.close() }
        try await rig.connected()
        let source = try localFolder(rig) + "/new file [1].txt"
        try Data("uploaded".utf8).write(to: URL(filePath: source))
        let item = TransferWalk.local([URL(filePath: source)]).items
        #expect(item.count == 1)
        let planner = TransferPlanner(direction: .upload, items: item, destination: folder, options: TransferOptions()) { _ in nil }
        let plan = planner.plan(answers: [:])
        let temps = plan.files.map { RemoteTempName.make(for: $0.target, tag: "Ab12Cd") }
        let put = try await rig.run(TransferScript.uploadPut(plan.files, temps: temps, keepDates: true)).get()
        let sizes = TransferScript.listedSizes(put, now: Date(), calendar: .current)
        #expect(sizes.map { $0?.size } == [8])
        for step in TransferScript.uploadLand(plan.files, temps: temps, capabilities: rig.session.capabilities ?? ServerCapabilities(),
                                              keepPermissions: true) {
            let landed = try await rig.run(step)
            #expect((try? landed.get()) != nil, "\(landed)")
        }
        #expect(text(folder + "/new file [1].txt") == "uploaded")
        #expect(try await rig.names(folder) == ["new file [1].txt"])
    }

    @Test func overwriteReplacesOnlyWhenAsked() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        let folder = try server.makeFolder("overwrite")
        try server.seed(folder, ["a.txt": .file("old"), ".a.txt.afm-1": .file("new"), ".a.txt.afm-2": .file("newer")])
        let rig = try SessionRig(server: server)
        defer { rig.close() }
        try await rig.connected()
        // A non-replacing rename onto an existing file fails and changes nothing.
        let refused = try await rig.run([.rename(folder + "/.a.txt.afm-1", folder + "/a.txt", replace: false)],
                                        path: folder + "/a.txt")
        guard case .failure = refused else {
            Issue.record("rename -l replaced a file: \(refused)")
            return
        }
        #expect(text(folder + "/a.txt") == "old")
        // The replacing rename (posix-rename when the server has it).
        let replaced = try await rig.run([.rename(folder + "/.a.txt.afm-1", folder + "/a.txt", replace: true)])
        #expect((try? replaced.get()) != nil, "\(replaced)")
        #expect(text(folder + "/a.txt") == "new")
        // Without posix-rename the plan is rm, then rename -l.
        let fallback = TransferScript.uploadLand(
            [PlannedFile(item: WalkedItem(source: "/x", relative: ["a.txt"], isFolder: false, size: 5, modified: nil),
                         target: folder + "/a.txt", replace: true)],
            temps: [folder + "/.a.txt.afm-2"], capabilities: ServerCapabilities(), keepPermissions: false)
        let ran = try await rig.run(fallback[0])
        #expect((try? ran.get()) != nil, "\(ran)")
        #expect(text(folder + "/a.txt") == "newer")
        let mode = try FileManager.default.attributesOfItem(atPath: folder + "/a.txt")[.posixPermissions] as? Int
        #expect(mode == 0o644)
    }

    @Test func renameMkdirRemove() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        let folder = try server.makeFolder("ops")
        try server.seed(folder, ["file.txt": .file("f"), "full/inner.txt": .file("i")])
        let rig = try SessionRig(server: server)
        defer { rig.close() }
        try await rig.connected()
        // F7.
        #expect((try? await rig.run([.mkdir(folder + "/New folder", ignoreExisting: false)]).get()) != nil)
        #expect(exists(folder + "/New folder"))
        let again = try await rig.run([.mkdir(folder + "/New folder", ignoreExisting: false)], path: folder + "/New folder")
        guard case .failure = again else {
            Issue.record("mkdir of an existing folder succeeded")
            return
        }
        #expect((try? await rig.run([.mkdir(folder + "/New folder", ignoreExisting: true)]).get()) != nil)
        // ⇧F6 rename (non-replacing).
        #expect((try? await rig.run([.rename(folder + "/file.txt", folder + "/renamed ü.txt", replace: false)]).get()) != nil)
        #expect(text(folder + "/renamed ü.txt") == "f")
        // F8: a file, an empty folder; a full folder can't be removed by rmdir.
        #expect((try? await rig.run([.rm(folder + "/renamed ü.txt")]).get()) != nil)
        #expect(!exists(folder + "/renamed ü.txt"))
        #expect((try? await rig.run([.rmdir(folder + "/New folder")]).get()) != nil)
        let full = try await rig.run([.rmdir(folder + "/full")], path: folder + "/full")
        guard case .failure = full else {
            Issue.record("rmdir removed a full folder")
            return
        }
        let missing = try await rig.run([.rm(folder + "/nope")], path: folder + "/nope")
        #expect(missing == .failure(.notFound(folder + "/nope")))
    }

    @Test func recursiveDeleteFromAWalk() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        let folder = try server.makeFolder("tree")
        try server.seed(folder, ["top/a.txt": .file("a"), "top/sub/b.txt": .file("b"), "top/sub/deep/c.txt": .file("c"),
                                 "top/empty": .folder, "top/link": .link("sub")])
        let rig = try SessionRig(server: server)
        defer { rig.close() }
        try await rig.connected()
        let items = try await remoteWalk(rig, folder: folder, top: "top")
        #expect(items.map { $0.relative.joined(separator: "/") }.sorted() == [
            "top", "top/a.txt", "top/empty", "top/link", "top/sub", "top/sub/b.txt", "top/sub/deep", "top/sub/deep/c.txt",
        ])
        // Files (and links) first, then folders deepest first.
        let files = items.filter { !$0.isFolder }.map { SFTPCommand.rm($0.source) }
        let folders = items.filter(\.isFolder).sorted { $0.relative.count > $1.relative.count }.map { SFTPCommand.rmdir($0.source) }
        let result = try await rig.run(files + folders)
        #expect((try? result.get()) != nil, "\(result)")
        #expect(!exists(folder + "/top"))
    }

    @Test func downloadAFolderTreeWithThePlanner() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        let folder = try server.makeFolder("dl")
        try server.seed(folder, ["site/index.html": .file("<h1>"), "site/css/a b.css": .file("body{}"), "site/empty": .folder])
        let rig = try SessionRig(server: server)
        defer { rig.close() }
        try await rig.connected()
        let items = try await remoteWalk(rig, folder: folder, top: "site")
        let local = try localFolder(rig)
        let planner = TransferPlanner(direction: .download, items: items, destination: local, options: TransferOptions()) { path in
            var info = stat()
            guard lstat(path, &info) == 0 else { return nil }
            return ExistingFacts(isFolder: info.st_mode & S_IFMT == S_IFDIR, size: Int64(info.st_size), modified: nil)
        }
        let plan = planner.plan(answers: [:])
        for planned in plan.folders where !planned.merged {
            try FileManager.default.createDirectory(atPath: planned.target, withIntermediateDirectories: true)
        }
        let temps = plan.files.map { RemoteTempName.make(for: $0.target, tag: "Zz9") }
        let result = try await rig.run(TransferScript.download(plan.files, temps: temps, keepDates: true))
        #expect((try? result.get()) != nil, "\(result)")
        for (file, temp) in zip(plan.files, temps) {
            #expect(LocalLanding.land(temp: temp, final: file.target, expectedSize: file.item.size, replace: false) == .landed)
        }
        #expect(text(local + "/site/index.html") == "<h1>")
        #expect(text(local + "/site/css/a b.css") == "body{}")
        #expect(exists(local + "/site/empty"))
    }

    /// 030 follow-up FR-109 (T135): a file promise downloads into the folder the receiving app names, which may
    /// already hold the same names: Keep both names for the file and the folder, nothing replaced or merged.
    @Test func promisedDownloadIntoAnArbitraryFolderKeepsBoth() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        let folder = try server.makeFolder("promise")
        try server.seed(folder, ["notes.txt": .file("server notes"), "site/index.html": .file("<h1>"),
                                 "site/css/a.css": .file("body{}")])
        let rig = try SessionRig(server: server)
        defer { rig.close() }
        try await rig.connected()
        // The drop folder (Desktop-like), already holding both names.
        let drop = try localFolder(rig) + "/Drop Folder ü"
        try FileManager.default.createDirectory(atPath: drop + "/site", withIntermediateDirectories: true)
        try "mine".write(toFile: drop + "/notes.txt", atomically: true, encoding: .utf8)
        try "old".write(toFile: drop + "/site/index.html", atomically: true, encoding: .utf8)
        let listing = try await rig.list(folder).get()
        let notes = try #require(listing.entries.first { $0.name == "notes.txt" })
        let items = try await remoteWalk(rig, folder: folder, top: "site")
            + [try #require(TransferWalk.remote(notes, relative: ["notes.txt"]))]
        let planner = TransferPlanner(direction: .download, items: items, destination: drop,
                                      options: TransferOptions(keepBothAlways: true)) { path in
            var info = stat()
            guard lstat(path, &info) == 0 else { return nil }
            return ExistingFacts(isFolder: info.st_mode & S_IFMT == S_IFDIR, size: Int64(info.st_size), modified: nil)
        }
        #expect(planner.clashes().isEmpty)
        let plan = planner.plan(answers: [:])
        #expect(plan.folders.allSatisfy { !$0.merged })
        for planned in plan.folders {
            try FileManager.default.createDirectory(atPath: planned.target, withIntermediateDirectories: false)
        }
        let temps = plan.files.map { RemoteTempName.make(for: $0.target, tag: "Pr0") }
        let result = try await rig.run(TransferScript.download(plan.files, temps: temps, keepDates: true))
        #expect((try? result.get()) != nil, "\(result)")
        for (file, temp) in zip(plan.files, temps) {
            #expect(LocalLanding.land(temp: temp, final: file.target, expectedSize: file.item.size, replace: file.replace) == .landed)
        }
        // Theirs arrived under new names; what was there is untouched.
        #expect(text(drop + "/notes (1).txt") == "server notes")
        #expect(text(drop + "/site (1)/index.html") == "<h1>")
        #expect(text(drop + "/site (1)/css/a.css") == "body{}")
        #expect(text(drop + "/notes.txt") == "mine")
        #expect(text(drop + "/site/index.html") == "old")
        #expect(!exists(drop + "/site/css"))
        // No temporary file is left behind.
        let left = try FileManager.default.subpathsOfDirectory(atPath: drop).filter { RemoteTempName.isTemporary(TransferPath.name($0)) }
        #expect(left.isEmpty)
    }

    @Test func moveWithinTheServer() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        let folder = try server.makeFolder("mv")
        try server.seed(folder, ["a.txt": .file("a"), "dest/a.txt": .file("there"), "b": .folder, "dest": .folder])
        let rig = try SessionRig(server: server)
        defer { rig.close() }
        try await rig.connected()
        // A folder moves into another folder.
        #expect((try? await rig.run([.rename(folder + "/b", folder + "/dest/b", replace: false)]).get()) != nil)
        #expect(exists(folder + "/dest/b"))
        // A clash refuses without Replace.
        let clash = try await rig.run([.rename(folder + "/a.txt", folder + "/dest/a.txt", replace: false)])
        guard case .failure = clash else {
            Issue.record("rename -l replaced a file")
            return
        }
        #expect(text(folder + "/dest/a.txt") == "there")
    }

    @Test func serverCapabilitiesAreKnown() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        let rig = try SessionRig(server: server)
        defer { rig.close() }
        try await rig.connected()
        // OpenSSH's sftp-server has posix-rename, hardlink and copy-data; the app learns them from the start script.
        let capabilities = try #require(rig.session.capabilities)
        #expect(capabilities.posixRename)
        #expect(capabilities.hardlink)
    }

    /// The download walk: levels of `ls -lnaf <folder>` scripts, as RemoteTransferCoordinator.walk does.
    private func remoteWalk(_ rig: SessionRig, folder: String, top: String) async throws -> [WalkedItem] {
        let parent = try await rig.list(folder).get()
        let topEntry = try #require(parent.entries.first { $0.name == top })
        var children: [String: [Entry]] = [:]
        var level = [RemoteRef(connection: rig.session.connection.id, path: folder + "/" + top)]
        while !level.isEmpty {
            let lines = try await rig.run(level.map { .ls($0.path) }).get()
            let listed = TransferWalk.level(lines, folders: level, now: Date(), calendar: .current)
            var next: [RemoteRef] = []
            for (ref, entries) in zip(level, listed) {
                children[ref.path] = entries
                next += entries.filter { $0.kind == .folder }.compactMap { RemoteURL.ref(of: $0.url) }
            }
            level = next
        }
        return TransferWalk.remoteItems(tops: [topEntry], children: children)
    }
}
