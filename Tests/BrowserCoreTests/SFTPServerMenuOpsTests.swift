import Foundation
import Testing
@testable import BrowserCore
@testable import SSHTestSupport

// 031 (T010, SC-002): every new server operation of the right-click menu against a real OpenSSH server
// (`LocalSSHServer`), through the same `ServerOps` functions the app calls.

/// Progress values a callback reports.
@MainActor
final class Recorded {
    var values: [Int] = []
}

@Suite("SFTP real server: menu operations") @MainActor
struct SFTPServerMenuOpsTests {
    private let files = FileManager.default

    private func text(_ path: String) -> String? { try? String(contentsOfFile: path, encoding: .utf8) }
    private func exists(_ path: String) -> Bool { files.fileExists(atPath: path) }
    private func isLink(_ path: String) -> Bool {
        (try? files.attributesOfItem(atPath: path)[.type] as? FileAttributeType) == .typeSymbolicLink
    }
    private func mode(_ path: String) -> UInt16? {
        var st = stat()
        guard lstat(path, &st) == 0 else { return nil }
        return UInt16(st.st_mode & 0o7777)
    }

    /// A connected rig and a fresh server folder.
    private func connected(_ name: String, server: LocalSSHServer? = nil) async throws -> (SessionRig, String) {
        let server = try await LocalSSHServer.sharedOrSkip(server)
        let folder = try server.makeFolder(name)
        let rig = try SessionRig(server: server)
        try await rig.connected()
        return (rig, folder)
    }

    /// The listed entries of `names` in `folder` (what a pane hands the operations).
    private func entries(_ rig: SessionRig, _ folder: String, _ names: [String]) async throws -> [Entry] {
        let listed = try await rig.list(folder).get().entries
        return names.map { name in listed.first { $0.name == name }! }
    }

    /// Runs `body` bounded (a test fails instead of hanging).
    private func bounded<T: Sendable>(_ body: @escaping @MainActor () async -> T) async throws -> T {
        guard let value = await within(60, body) else {
            Issue.record("operation did not finish")
            throw CancellationError()
        }
        return value
    }

    /// Waits for the session's probe to answer.
    private func shellAnswer(_ session: SFTPSession) async -> ShellAvailability {
        if session.shell != .unknown { return session.shell }
        let answered: ShellAvailability? = await within(20) {
            await withCheckedContinuation { (continuation: CheckedContinuation<ShellAvailability, Never>) in
                var done = false
                session.onShellChange = { value in
                    guard !done, value != .unknown else { return }
                    done = true
                    continuation.resume(returning: value)
                }
                session.probeShell()
                if !done, session.shell != .unknown {
                    done = true
                    continuation.resume(returning: session.shell)
                }
            }
        }
        return answered ?? .unknown
    }

    // MARK: Shell probe (R1) and exec

    @Test func probeFindsAShell() async throws {
        let (rig, _) = try await connected("probe")
        defer { rig.close() }
        #expect(rig.session.shell == .unknown)
        #expect(await shellAnswer(rig.session) == .available)
        // Cached until the session leaves the connected state.
        rig.session.disconnect()
        #expect(rig.session.shell == .unknown)
    }

    @Test func probeOnAnSFTPOnlyServerSaysNo() async throws {
        let server = try await LocalSSHServer.startOrSkip(sftpOnly: true)
        defer { server.stop() }
        let (rig, folder) = try await connected("sftponly", server: server)
        defer { rig.close() }
        #expect(await shellAnswer(rig.session) == .sftpOnly)
        // SFTP itself still works there, and so does the walk Calculate Size uses (no shell needed, R2).
        try server.seed(folder, ["a.bin": .bytes(1000), "sub/b.bin": .bytes(24)])
        let tops = try await entries(rig, folder, ["a.bin", "sub"])
        let size = try await bounded { await ServerOps.size(rig.session, tops: tops) }
        #expect(size == .success(RemoteSize(bytes: 1024, files: 2, folders: 1)))
        // A shell command gets no shell: cp never runs.
        try server.seed(folder, ["c.txt": .file("c")])
        let copy = try await bounded {
            await ServerOps.copyOnServer(rig.session, source: folder + "/c.txt", target: folder + "/c2.txt")
        }
        #expect((try? copy.get()) != .done)
        #expect(!exists(folder + "/c2.txt"))
    }

    @Test func connectionManagerProbesAfterConnect() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        let rig = try SFTPServerAppPathTests.AppRig(server: server, connection: server.connection(), trustHost: true)
        defer { rig.close() }
        let id = try #require(rig.book.list.connections.first?.id)
        #expect(rig.manager.shell(id) == .unknown)
        let answered: Bool? = await within(30) {
            await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                var done = false
                rig.manager.onShellChange = { changed, value in
                    guard !done, changed == id, value == .available else { return }
                    done = true
                    continuation.resume(returning: true)
                }
                Task { @MainActor in _ = await rig.open(id) }
            }
        }
        #expect(answered == true)
        #expect(rig.manager.shell(id) == .available)
    }

    @Test func execReportsStatusAndOutput() async throws {
        let (rig, folder) = try await connected("exec")
        defer { rig.close() }
        let ok = try await bounded { await ServerOps.exec(rig.session, "cd \(RemoteShell.quote(folder)) && pwd -P") }
        #expect((try? ok.get())?.stdout == [folder])
        let failed = try await bounded { await ServerOps.exec(rig.session, "exit 3") }
        #expect((try? failed.get())?.status == 3)
    }

    // MARK: New Folder, New File, Rename

    @Test func makeFolderRefusesAnExistingName() async throws {
        let (rig, folder) = try await connected("mkdir")
        defer { rig.close() }
        let made = try await bounded { await ServerOps.makeFolder(rig.session, in: folder, name: "new folder ‘x’") }
        #expect((try? made.get()) != nil)
        #expect(exists(folder + "/new folder ‘x’"))
        let again = try await bounded { await ServerOps.makeFolder(rig.session, in: folder, name: "new folder ‘x’") }
        if case .success = again { Issue.record("mkdir over an existing folder succeeded") }
    }

    @Test func makeFileIsEmptyAndNeverReplaces() async throws {
        let (rig, folder) = try await connected("touch")
        defer { rig.close() }
        let empty = URL(filePath: rig.folder + "/empty")
        #expect(files.createFile(atPath: empty.path(percentEncoded: false), contents: Data()))
        let made = try await bounded {
            await ServerOps.makeFile(rig.session, in: folder, name: "notes [1].txt", emptyFile: empty, tag: "Tt0001")
        }
        #expect((try? made.get()) != nil)
        #expect(files.contents(atPath: folder + "/notes [1].txt") == Data())
        try rig.server.seed(folder, ["keep.txt": .file("precious")])
        let clash = try await bounded {
            await ServerOps.makeFile(rig.session, in: folder, name: "keep.txt", emptyFile: empty, tag: "Tt0002")
        }
        if case .success = clash { Issue.record("a new file replaced an existing one") }
        #expect(text(folder + "/keep.txt") == "precious")
        // No temporary name is left behind.
        #expect(try await rig.names(folder) == ["keep.txt", "notes [1].txt"])
    }

    @Test func renameNeverReplaces() async throws {
        let (rig, folder) = try await connected("rename")
        defer { rig.close() }
        try rig.server.seed(folder, ["a.txt": .file("a"), "b.txt": .file("b")])
        let moved = try await bounded { await ServerOps.rename(rig.session, from: folder + "/a.txt", to: folder + "/c d.txt") }
        #expect((try? moved.get()) != nil)
        #expect(text(folder + "/c d.txt") == "a")
        let clash = try await bounded { await ServerOps.rename(rig.session, from: folder + "/c d.txt", to: folder + "/b.txt") }
        if case .success = clash { Issue.record("rename replaced b.txt") }
        #expect(text(folder + "/b.txt") == "b")
        #expect(text(folder + "/c d.txt") == "a")
    }

    // MARK: New Link (R4)

    @Test func symlinksAbsoluteRelativeAndReplaced() async throws {
        let (rig, folder) = try await connected("links")
        defer { rig.close() }
        try rig.server.seed(folder, ["releases/2.4/app": .file("v2.4"), "releases/2.5/app": .file("v2.5"),
                                     "plain.txt": .file("plain")])
        // Relative: kept as given.
        let relative = try await bounded {
            await ServerOps.makeLink(rig.session, target: "releases/2.4", link: folder + "/current", replace: false, tag: "L00001")
        }
        #expect((try? relative.get()) != nil)
        #expect(try files.destinationOfSymbolicLink(atPath: folder + "/current") == "releases/2.4")
        #expect(text(folder + "/current/app") == "v2.4")
        // Absolute.
        let absolute = try await bounded {
            await ServerOps.makeLink(rig.session, target: folder + "/plain.txt", link: folder + "/abs", replace: false,
                                     tag: "L00002")
        }
        #expect((try? absolute.get()) != nil)
        #expect(try files.destinationOfSymbolicLink(atPath: folder + "/abs") == folder + "/plain.txt")
        // Without Replace an existing name fails and nothing changes.
        let clash = try await bounded {
            await ServerOps.makeLink(rig.session, target: "releases/2.5", link: folder + "/current", replace: false, tag: "L00003")
        }
        if case .success = clash { Issue.record("ln -s replaced a link without Replace") }
        #expect(try files.destinationOfSymbolicLink(atPath: folder + "/current") == "releases/2.4")
        // Replace swaps the link (posix-rename: atomic).
        #expect(rig.session.capabilities?.posixRename == true)
        let swapped = try await bounded {
            await ServerOps.makeLink(rig.session, target: "releases/2.5", link: folder + "/current", replace: true, tag: "L00004")
        }
        #expect((try? swapped.get()) != nil)
        #expect(try files.destinationOfSymbolicLink(atPath: folder + "/current") == "releases/2.5")
        #expect(text(folder + "/current/app") == "v2.5")
        // Replace never takes a regular file's place.
        let refused = try await bounded {
            await ServerOps.makeLink(rig.session, target: "releases/2.5", link: folder + "/plain.txt", replace: true, tag: "L00005")
        }
        if case .failure(let error) = refused { #expect(error == .exists(folder + "/plain.txt")) } else {
            Issue.record("replaced a regular file")
        }
        #expect(text(folder + "/plain.txt") == "plain" && !isLink(folder + "/plain.txt"))
        // The plan without posix-rename (rm, then rename -l) works too.
        let plan = LinkPlan.make(target: "releases/2.4", link: folder + "/current", replace: true, posixRename: false, tag: "L00006")
        #expect((try? await rig.run(plan.commands).get()) != nil)
        #expect(try files.destinationOfSymbolicLink(atPath: folder + "/current") == "releases/2.4")
        #expect(try await rig.names(folder) == ["abs", "current", "plain.txt", "releases"])
    }

    // MARK: Permissions (R5)

    @Test func chmodOneAndSeveral() async throws {
        let (rig, folder) = try await connected("chmod")
        defer { rig.close() }
        try rig.server.seed(folder, ["a.txt": .file("a"), "b.txt": .file("b")])
        chmod(folder + "/a.txt", 0o644)
        chmod(folder + "/b.txt", 0o600)
        let tops = try await entries(rig, folder, ["a.txt", "b.txt"])
        var edit = PermissionEdit(modes: tops.compactMap(\.permissions))
        #expect(edit.octalText == "06??")
        edit.set(0, 2, .on)
        let outcome = try await bounded {
            await ServerOps.changeMode(rig.session, tops: tops, edit: edit, recursive: false, onlyFoldersX: false)
        }
        #expect(outcome.done == 2 && outcome.failed == 0)
        #expect(mode(folder + "/a.txt") == 0o744)
        #expect(mode(folder + "/b.txt") == 0o700)
    }

    @Test func chmodRecursiveWithXLeavesLinksAlone() async throws {
        let (rig, folder) = try await connected("chmodr")
        defer { rig.close() }
        try rig.server.seed(folder, ["site/index.html": .file("x"), "site/bin/run.sh": .file("#!/bin/sh"),
                                     "site/bin": .folder, "outside.txt": .file("o"), "site/out": .link("../outside.txt")])
        chmod(folder + "/site", 0o700)
        chmod(folder + "/site/bin", 0o700)
        chmod(folder + "/site/index.html", 0o600)
        chmod(folder + "/site/bin/run.sh", 0o700)
        chmod(folder + "/outside.txt", 0o600)
        let tops = try await entries(rig, folder, ["site"])
        var edit = PermissionEdit(modes: [0o700])
        edit.set(1, 0, .on); edit.set(1, 2, .on) // g+rx
        edit.set(2, 0, .on); edit.set(2, 2, .on) // o+rx
        let steps = Recorded()
        let outcome = try await bounded {
            await ServerOps.changeMode(rig.session, tops: tops, edit: edit, recursive: true, onlyFoldersX: true) { done, _ in
                steps.values.append(done)
            }
        }
        #expect(outcome.failed == 0 && outcome.done == 4)
        #expect(steps.values.last == 4)
        #expect(mode(folder + "/site") == 0o755)
        #expect(mode(folder + "/site/bin") == 0o755)
        #expect(mode(folder + "/site/bin/run.sh") == 0o755)
        // X: the file without an execute bit gets the reads only.
        #expect(mode(folder + "/site/index.html") == 0o644)
        // The link's target outside is untouched (chmod over SFTP would follow it).
        #expect(mode(folder + "/outside.txt") == 0o600)
    }

    // MARK: Delete (F8)

    @Test func deleteIsRecursiveAndNeverFollowsLinks() async throws {
        let (rig, folder) = try await connected("delete")
        defer { rig.close() }
        try rig.server.seed(folder, ["keep/precious.txt": .file("p"), "gone/a/b/c.txt": .file("c"), "gone/x.txt": .file("x"),
                                     "gone/a/link": .link("../../keep"), "gone file.txt": .file("f"), "stay.txt": .file("s")])
        let tops = try await entries(rig, folder, ["gone", "gone file.txt"])
        let totals = Recorded()
        let outcome = try await bounded {
            await ServerOps.delete(rig.session, tops: tops) { _, total in totals.values.append(total) }
        }
        #expect(outcome.failed == 0 && outcome.firstError == nil && !outcome.stopped)
        #expect(outcome.done == totals.values.last)
        #expect(!exists(folder + "/gone") && !exists(folder + "/gone file.txt"))
        #expect(text(folder + "/keep/precious.txt") == "p")
        #expect(try await rig.names(folder) == ["keep", "stay.txt"])
    }

    @Test func deleteReportsWhatItCouldNotRemove() async throws {
        let (rig, folder) = try await connected("deletefail")
        defer { rig.close() }
        try rig.server.seed(folder, ["locked/inner.txt": .file("i"), "free.txt": .file("f")])
        chmod(folder + "/locked", 0o555)
        defer { chmod(folder + "/locked", 0o755) }
        let tops = try await entries(rig, folder, ["locked", "free.txt"])
        let outcome = try await bounded { await ServerOps.delete(rig.session, tops: tops) }
        #expect(outcome.failed >= 1)
        #expect(outcome.firstError != nil)
        #expect(!exists(folder + "/free.txt"))
        #expect(exists(folder + "/locked/inner.txt"))
    }

    // MARK: Duplicate, same-server copy (R3)

    @Test func duplicateWithCpR() async throws {
        let (rig, folder) = try await connected("dup")
        defer { rig.close() }
        try rig.server.seed(folder, ["it's a dir/f.txt": .file("f"), "it's a dir/l": .link("f.txt"), "app.conf": .file("conf")])
        let stamp = Date(timeIntervalSince1970: 1_600_000_000)
        try files.setAttributes([.modificationDate: stamp], ofItemAtPath: folder + "/app.conf")
        let copied = try await bounded {
            await ServerOps.copyOnServer(rig.session, source: folder + "/it's a dir", target: folder + "/it's a dir copy")
        }
        #expect(copied == .success(.done))
        #expect(text(folder + "/it's a dir copy/f.txt") == "f")
        #expect(isLink(folder + "/it's a dir copy/l"))
        let name = ServerNames.copyName("app.conf", isFolder: false, taken: Set(try await rig.names(folder)))
        #expect(name == "app copy.conf")
        let file = try await bounded {
            await ServerOps.copyOnServer(rig.session, source: folder + "/app.conf", target: folder + "/" + name)
        }
        #expect(file == .success(.done))
        #expect(text(folder + "/app copy.conf") == "conf")
        // -p keeps the date.
        #expect((try files.attributesOfItem(atPath: folder + "/app copy.conf")[.modificationDate] as? Date) == stamp)
        // Never onto something that exists (a folder would swallow the copy).
        let clash = try await bounded {
            await ServerOps.copyOnServer(rig.session, source: folder + "/app.conf", target: folder + "/it's a dir")
        }
        #expect(clash == .success(.exists))
        #expect(!exists(folder + "/it's a dir/app.conf"))
        try rig.server.seed(folder, ["dangling": .link("nowhere")])
        let dangling = try await bounded {
            await ServerOps.copyOnServer(rig.session, source: folder + "/app.conf", target: folder + "/dangling")
        }
        #expect(dangling == .success(.exists))
        // A missing source says why.
        let missing = try await bounded {
            await ServerOps.copyOnServer(rig.session, source: folder + "/nope", target: folder + "/nope2")
        }
        if case .success(.failed(let reason)) = missing { #expect(!reason.isEmpty) } else { Issue.record("\(missing)") }
    }

    @Test func copyIntoAnotherFolderOfTheSameServer() async throws {
        let (rig, folder) = try await connected("samecopy")
        defer { rig.close() }
        try rig.server.seed(folder, ["src/release.tar": .bytes(5000), "dst": .folder])
        let result = try await bounded {
            await ServerOps.copyOnServer(rig.session, source: folder + "/src/release.tar", target: folder + "/dst/release.tar")
        }
        #expect(result == .success(.done))
        #expect(files.contents(atPath: folder + "/dst/release.tar") == files.contents(atPath: folder + "/src/release.tar"))
    }

    // MARK: Size (R2)

    @Test func sizeWalksOverSFTP() async throws {
        let (rig, folder) = try await connected("size")
        defer { rig.close() }
        try rig.server.seed(folder, ["d/a.bin": .bytes(1000), "d/e/b.bin": .bytes(2000), "d/l": .link("a.bin"),
                                     "f.bin": .bytes(500)])
        let tops = try await entries(rig, folder, ["d", "f.bin"])
        let found = Recorded()
        let size = try await bounded { await ServerOps.size(rig.session, tops: tops) { found.values.append($0) } }
        #expect(size == .success(RemoteSize(bytes: 3500, files: 4, folders: 2)))
        #expect(!found.values.isEmpty)
        // Stop ends it.
        let task = ServerTask()
        task.cancel()
        let stopped = try await bounded { await ServerOps.size(rig.session, tops: tops, task: task) }
        #expect(stopped == .failure(.cancelled))
    }

    // MARK: F4's upload (R8)

    @Test func editedCopyUploadsUnlessTheServerChanged() async throws {
        let (rig, folder) = try await connected("edit")
        defer { rig.close() }
        try rig.server.seed(folder, ["app.conf": .file("old")])
        chmod(folder + "/app.conf", 0o750)
        let expected = try await bounded { await ServerOps.stamp(rig.session, path: folder + "/app.conf") }
        let opened = try #require(try expected.get())
        let copy = URL(filePath: rig.folder + "/app.conf")
        try Data("new text".utf8).write(to: copy)
        chmod(copy.path(percentEncoded: false), 0o750)
        let uploaded = try await bounded {
            await ServerOps.uploadEdited(rig.session, copy: copy, to: folder + "/app.conf", expected: opened, force: false,
                                         tag: "E00001")
        }
        guard case .uploaded(let now?) = uploaded else { Issue.record("\(uploaded)"); return }
        #expect(text(folder + "/app.conf") == "new text")
        #expect(now.size == 8)
        #expect(mode(folder + "/app.conf") == 0o750)
        // Someone else writes the file: the next save asks instead of overwriting.
        try Data("theirs, longer".utf8).write(to: URL(filePath: folder + "/app.conf"))
        try Data("mine".utf8).write(to: copy)
        let changed = try await bounded {
            await ServerOps.uploadEdited(rig.session, copy: copy, to: folder + "/app.conf", expected: now, force: false,
                                         tag: "E00002")
        }
        #expect(changed == .changed)
        #expect(text(folder + "/app.conf") == "theirs, longer")
        // Replace: forced.
        let forced = try await bounded {
            await ServerOps.uploadEdited(rig.session, copy: copy, to: folder + "/app.conf", expected: now, force: true,
                                         tag: "E00003")
        }
        if case .uploaded = forced {} else { Issue.record("\(forced)") }
        #expect(text(folder + "/app.conf") == "mine")
        #expect(try await rig.names(folder) == ["app.conf"])
        // Gone from the server: treated as changed.
        try files.removeItem(atPath: folder + "/app.conf")
        let gone = try await bounded {
            await ServerOps.uploadEdited(rig.session, copy: copy, to: folder + "/app.conf", expected: now, force: false,
                                         tag: "E00004")
        }
        #expect(gone == .changed)
    }

    // MARK: Owners (R6)

    @Test func ownersByNameAndId() async throws {
        let (rig, folder) = try await connected("owners")
        defer { rig.close() }
        try rig.server.seed(folder, ["a.txt": .file("a"), "sub": .folder])
        let owners = try await bounded { await ServerOps.owners(rig.session, folder: folder) }
        let facts = try owners.get()
        #expect(facts["a.txt"]?.uid == String(getuid()))
        #expect(facts["a.txt"]?.gid == String(getgid()))
        #expect(facts["a.txt"]?.user == NSUserName())
        #expect(facts["sub"] != nil && facts["."] != nil)
        #expect(facts["a.txt"]?.display.contains("(\(getuid()))") == true)
    }

    // MARK: Download to… and Upload from Clipboard (F5's transfer with another folder / the clipboard's files)

    @Test func downloadToAnArbitraryFolder() async throws {
        let (rig, folder) = try await connected("dlto")
        defer { rig.close() }
        try rig.server.seed(folder, ["pack/a.txt": .file("A"), "pack/sub/b.txt": .file("B"), "one.txt": .file("1")])
        let local = rig.folder + "/Chosen Folder ‘ü’"
        try files.createDirectory(atPath: local, withIntermediateDirectories: true)
        // The places the sheet offers can be typed with `~` too.
        #expect(DownloadPlaces.resolve("~/x", home: rig.folder) == rig.folder + "/x")
        let tops = try await entries(rig, folder, ["pack", "one.txt"])
        let walked = try await bounded { await ServerOps.walk(rig.session, tops: tops) }
        var children: [String: [Entry]] = [:]
        for item in try walked.get() where item.entry.kind == .folder {
            children[item.path] = try walked.get().filter { RemotePath.parent(of: $0.path) == item.path }.map(\.entry)
        }
        let items = TransferWalk.remoteItems(tops: tops, children: children)
        let planner = TransferPlanner(direction: .download, items: items, destination: local, options: TransferOptions()) { _ in nil }
        let plan = planner.plan(answers: [:])
        for folderPlan in plan.folders where !folderPlan.merged {
            try files.createDirectory(atPath: folderPlan.target, withIntermediateDirectories: true)
        }
        let temps = plan.files.map { $0.target + ".part" }
        let got = try await rig.run(TransferScript.download(plan.files, temps: temps, keepDates: true))
        #expect((try? got.get()) != nil, "\(got)")
        for (file, temp) in zip(plan.files, temps) {
            #expect(LocalLanding.land(temp: temp, final: file.target, expectedSize: file.item.size, replace: false) == .landed)
        }
        #expect(text(local + "/one.txt") == "1")
        #expect(text(local + "/pack/sub/b.txt") == "B")
        #expect(text(local + "/pack/a.txt") == "A")
    }

    @Test func uploadTheClipboardsFiles() async throws {
        let (rig, folder) = try await connected("clip")
        defer { rig.close() }
        let source = rig.folder + "/copied in finder"
        try files.createDirectory(atPath: source + "/dir", withIntermediateDirectories: true)
        try Data("one".utf8).write(to: URL(filePath: source + "/one.txt"))
        try Data("two".utf8).write(to: URL(filePath: source + "/dir/two.txt"))
        // What Finder's Copy puts on the clipboard, plus a duplicate, a web URL and a file that went away.
        let board = [URL(filePath: source + "/one.txt"), URL(filePath: source + "/dir", directoryHint: .isDirectory),
                     URL(filePath: source + "/one.txt"), URL(string: "https://example.com/a")!, URL(filePath: source + "/gone")]
        let manager = files
        let urls = ClipboardFiles.uploadable(board) { url in manager.fileExists(atPath: url.path(percentEncoded: false)) }
        #expect(urls.count == 2)
        let walked = TransferWalk.local(urls).items
        let planner = TransferPlanner(direction: .upload, items: walked, destination: folder, options: TransferOptions()) { _ in nil }
        let plan = planner.plan(answers: [:])
        if !plan.folders.isEmpty { _ = try await rig.run(TransferScript.makeFolders(plan.folders)) }
        let temps = plan.files.map { RemoteTempName.make(for: $0.target, tag: "Cb0001") }
        _ = try await rig.run(TransferScript.uploadPut(plan.files, temps: temps, keepDates: true)).get()
        for step in TransferScript.uploadLand(plan.files, temps: temps, capabilities: rig.session.capabilities ?? ServerCapabilities(),
                                              keepPermissions: true) {
            #expect((try? await rig.run(step).get()) != nil)
        }
        #expect(text(folder + "/one.txt") == "one")
        #expect(text(folder + "/dir/two.txt") == "two")
        #expect(try await rig.names(folder) == ["dir", "one.txt"])
    }
}
