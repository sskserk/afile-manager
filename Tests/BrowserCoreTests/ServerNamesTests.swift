import Foundation
import Testing
@testable import BrowserCore

// 031 (T006): names, relative targets, places, quoting, exact commands and plans of the server menu's operations.

@Suite struct ServerNamesTests {
    // MARK: Names

    @Test func nameProblems() {
        let here: Set<String> = ["a.txt", "logs"]
        #expect(ServerNames.problem("new", existing: here) == nil)
        #expect(ServerNames.problem("", existing: here) == .empty)
        #expect(ServerNames.problem("   ", existing: here) == .empty)
        #expect(ServerNames.problem(".", existing: here) == .dots)
        #expect(ServerNames.problem("..", existing: here) == .dots)
        #expect(ServerNames.problem("a/b", existing: here) == .slash)
        #expect(ServerNames.problem("a\nb", existing: here) == .unusable)
        #expect(ServerNames.problem(String(repeating: "é", count: 200), existing: here) == .tooLong)
        #expect(ServerNames.problem("logs", existing: here) == .exists("logs"))
        // Renaming: its own name may stay; a case change is a new name.
        #expect(ServerNames.problem("a.txt", existing: here, allowed: "a.txt") == nil)
        #expect(ServerNames.problem("A.txt", existing: here, allowed: "a.txt") == nil)
        #expect(ServerNames.problem(" leading", existing: here) == nil)
        #expect(NameProblem.exists("logs").message == "“logs” already exists here.")
        #expect(NameProblem.slash.message == "A name can’t contain “/”.")
    }

    @Test func finderCopyNames() {
        #expect(ServerNames.copyName("app.conf", isFolder: false, taken: ["app.conf"]) == "app copy.conf")
        #expect(ServerNames.copyName("app.conf", isFolder: false, taken: ["app.conf", "app copy.conf"]) == "app copy 2.conf")
        #expect(ServerNames.copyName("app.conf", isFolder: false, taken: ["app copy.conf", "app copy 2.conf"]) == "app copy 3.conf")
        #expect(ServerNames.copyName("releases", isFolder: true, taken: []) == "releases copy")
        #expect(ServerNames.copyName("v1.2", isFolder: true, taken: []) == "v1.2 copy")
        #expect(ServerNames.copyName(".env", isFolder: false, taken: []) == ".env copy")
        #expect(ServerNames.copyName("archive.tar.gz", isFolder: false, taken: []) == "archive.tar copy.gz")
        #expect(ServerNames.copyName("trailing.", isFolder: false, taken: []) == "trailing. copy")
    }

    @Test func linkNames() {
        #expect(ServerNames.linkName(targetName: "2.4", sameFolder: false) == "2.4")
        #expect(ServerNames.linkName(targetName: "2.4", sameFolder: true) == "2.4 link")
    }

    @Test func relativeTargets() {
        #expect(RemotePath.relative("/var/www/releases/2.4", from: "/var/www") == "releases/2.4")
        #expect(RemotePath.relative("/var/www/shared/x", from: "/var/www/releases") == "../shared/x")
        #expect(RemotePath.relative("/etc/hosts", from: "/var/www") == "../../etc/hosts")
        #expect(RemotePath.relative("/var/www", from: "/var/www") == ".")
        #expect(RemotePath.relative("/var", from: "/var/www/a") == "../..")
        #expect(RemotePath.relative("/a b/c", from: "/") == "a b/c")
        #expect(RemotePath.relative("/x/", from: "/x/y/") == "..")
    }

    // MARK: Download to… (no history: current places)

    @Test func downloadPlaces() {
        let list = DownloadPlaces.list(paneFolders: ["/Users/me/dev/dist", "/Users/me/dev/dist/", "/Users/me/Desktop"],
                                       favorites: ["/Users/me/Documents", "/Users/me/dev/dist"], home: "/Users/me")
        #expect(list == ["/Users/me/dev/dist", "/Users/me/Desktop", "/Users/me/Documents", "/Users/me/Downloads", "/Users/me"])
        let many = DownloadPlaces.list(paneFolders: (0..<20).map { "/f\($0)" }, favorites: [], home: "/h")
        #expect(many.count == DownloadPlaces.limit)
        #expect(DownloadPlaces.resolve("~/Downloads", home: "/Users/me") == "/Users/me/Downloads")
        #expect(DownloadPlaces.resolve("~", home: "/Users/me") == "/Users/me")
        #expect(DownloadPlaces.resolve(" /tmp/x/ ", home: "/Users/me") == "/tmp/x")
        #expect(DownloadPlaces.resolve("relative/path", home: "/Users/me") == nil)
        #expect(DownloadPlaces.resolve("", home: "/Users/me") == nil)
    }

    @Test func clipboardFiles() {
        let urls = [URL(filePath: "/a.txt"), URL(string: "https://example.com/x")!, URL(filePath: "/gone"),
                    URL(filePath: "/a.txt"), URL(filePath: "/dir/")]
        let kept = ClipboardFiles.uploadable(urls) { $0.path(percentEncoded: false) != "/gone" }
        #expect(kept.map { $0.path(percentEncoded: false) } == ["/a.txt", "/dir/"])
    }

    // MARK: Shell commands (research R1, R3)

    @Test func posixQuoting() {
        #expect(RemoteShell.quote("plain") == "'plain'")
        #expect(RemoteShell.quote("a b") == "'a b'")
        #expect(RemoteShell.quote("it's") == #"'it'\''s'"#)
        #expect(RemoteShell.quote("$(rm -rf /)") == "'$(rm -rf /)'")
        #expect(RemoteShell.quote("") == "''")
    }

    @Test func copyCommandNeverReplaces() {
        #expect(RemoteShell.copyCommand(source: "/srv/a b", target: "/srv/a b copy")
            == "[ ! -e '/srv/a b copy' ] && [ ! -h '/srv/a b copy' ] && cp -R -p -- '/srv/a b' '/srv/a b copy'")
        #expect(RemoteShell.copyOutcome(ExecResult(status: 0, stdout: [], stderr: "")) == .done)
        #expect(RemoteShell.copyOutcome(ExecResult(status: 1, stdout: [], stderr: "")) == .exists)
        #expect(RemoteShell.copyOutcome(ExecResult(status: 1, stdout: [], stderr: "cp: x: Permission denied\n"))
            == .failed("cp: x: Permission denied"))
    }

    @Test func probe() {
        #expect(RemoteShell.probeCommand == "echo afm-shell-ok")
        #expect(RemoteShell.probeVerdict(ExecResult(status: 0, stdout: ["afm-shell-ok"], stderr: "")) == .available)
        #expect(RemoteShell.probeVerdict(ExecResult(status: 0, stdout: ["motd", "afm-shell-ok"], stderr: "")) == .available)
        #expect(RemoteShell.probeVerdict(ExecResult(status: 0, stdout: [], stderr: "")) == .sftpOnly)
        #expect(RemoteShell.probeVerdict(ExecResult(status: 1, stdout: ["This account is currently not available."], stderr: "")) == .sftpOnly)
        #expect(RemoteShell.probeVerdict(ExecResult(status: 1, stdout: ["afm-shell-ok"], stderr: "")) == .sftpOnly)
    }

    @Test func terminalCommand() {
        #expect(RemoteShell.terminalCommand(folder: "/var/www/it's") == #"cd '/var/www/it'\''s'; exec "$SHELL" -l"#)
    }

    // MARK: Invocations (exact arguments)

    func paths() throws -> SessionPaths {
        try SessionPaths(runFolder: "/tmp/afm-x", tag: "abc123", askPassSocket: "/tmp/afm-x/a")
    }

    @Test func execInvocation() throws {
        let invocation = SSHCommandLine.exec(paths: try paths(), host: "build-01.example.com", command: "echo hi",
                                             base: ["HOME": "/Users/me", "SECRET": "x", "PATH": "/usr/bin"])
        #expect(invocation.executable == "/usr/bin/ssh")
        #expect(invocation.arguments == ["-F", "/dev/null", "-o", "ControlMaster=no", "-o", "ControlPath=/tmp/afm-x/c-abc123",
                                         "-o", "ProxyCommand=/usr/bin/false", "-o", "LogLevel=ERROR", "-o", "BatchMode=yes",
                                         "-T", "--", "build-01.example.com", "echo hi"])
        #expect(invocation.environment["SECRET"] == nil)
        #expect(invocation.environment["LC_ALL"] == SSHCommandLine.locale)
        #expect(invocation.environment["SSH_ASKPASS"] == nil)
    }

    @Test func terminalInvocation() throws {
        let invocation = SSHCommandLine.terminal(paths: try paths(), host: "h", folder: "/srv", base: ["HOME": "/h"])
        #expect(invocation.arguments == ["-F", "/dev/null", "-o", "ControlMaster=no", "-o", "ControlPath=/tmp/afm-x/c-abc123",
                                         "-o", "ProxyCommand=/usr/bin/false", "-o", "LogLevel=ERROR", "-t", "--", "h",
                                         #"cd '/srv'; exec "$SHELL" -l"#])
        #expect(invocation.environment["TERM"] == "xterm-256color")
        #expect(SSHCommandLine.terminal(paths: try paths(), host: "h", folder: "/", base: ["TERM": "vt100"]).environment["TERM"] == "vt100")
    }

    @Test func scriptLines() throws {
        #expect(try SFTPBatch.script([.symlink(target: "releases/2.4", link: "/var/www/current")])
            == "ln -s releases/2.4 /var/www/current\n")
        #expect(try SFTPBatch.script([.symlink(target: "../a b", link: "/x/l")]) == "ln -s ../a\\ b /x/l\n")
        #expect(try SFTPBatch.script([.lsNames("/var/www")]) == "ls -la /var/www\n")
    }

    // MARK: Plans

    @Test func linkPlans() {
        #expect(LinkPlan.make(target: "r/2.4", link: "/w/current", replace: false, posixRename: true, tag: "T")
            == LinkPlan(commands: [.symlink(target: "r/2.4", link: "/w/current")], cleanup: []))
        let atomic = LinkPlan.make(target: "r/2.4", link: "/w/current", replace: true, posixRename: true, tag: "T")
        #expect(atomic.commands == [.symlink(target: "r/2.4", link: "/w/.current.afm-T"), .rename("/w/.current.afm-T", "/w/current", replace: true)])
        #expect(atomic.cleanup == [.ignoringErrors(.rm("/w/.current.afm-T"))])
        let plain = LinkPlan.make(target: "r/2.4", link: "/w/current", replace: true, posixRename: false, tag: "T")
        #expect(plain.commands == [.symlink(target: "r/2.4", link: "/w/.current.afm-T"), .rm("/w/current"),
                                   .rename("/w/.current.afm-T", "/w/current", replace: false)])
    }

    func entry(_ path: String, _ kind: EntryKind, size: Int64? = nil, mode: UInt16? = nil) -> Entry {
        let ref = RemoteRef(connection: ConnectionID(), path: path)
        return Entry(url: RemoteURL.make(ref), name: RemotePath.lastComponent(path), kind: kind, size: size, modified: nil,
                     isHidden: false, permissions: mode)
    }

    @Test func treePlans() {
        let top = entry("/w/site", .folder, mode: 0o750)
        let children: [String: [Entry]] = [
            "/w/site": [entry("/w/site/b.txt", .file, size: 10, mode: 0o644), entry("/w/site/sub", .folder, mode: 0o700),
                        entry("/w/site/link", .linkToFile, mode: 0o777)],
            "/w/site/sub": [entry("/w/site/sub/run.sh", .file, size: 5, mode: 0o744)],
        ]
        let items = RemoteTree.items(tops: [top, entry("/w/a.txt", .file, size: 3, mode: 0o600)], children: children)
        #expect(items.map(\.path) == ["/w/site", "/w/site/b.txt", "/w/site/link", "/w/site/sub", "/w/site/sub/run.sh", "/w/a.txt"])
        #expect(items.map(\.depth) == [0, 1, 1, 1, 2, 0])
        #expect(RemoteTree.deleteCommands(items) == [
            .rm("/w/site/b.txt"), .rm("/w/site/link"), .rm("/w/site/sub/run.sh"), .rm("/w/a.txt"),
            .rmdir("/w/site/sub"), .rmdir("/w/site"),
        ])
        var edit = PermissionEdit(modes: [0o750])
        edit.set(2, 0, .on) // o+r
        edit.set(2, 2, .on) // o+x
        let commands = RemoteTree.chmodCommands(items, edit: edit, onlyFoldersX: true)
        // Links are never changed; files without x don't get o+x under X; mixed bits (none here) kept.
        #expect(!commands.contains { if case .chmod(_, let p) = $0 { p == "/w/site/link" } else { false } })
        func mode(_ path: String) -> UInt16? {
            for command in commands { if case .chmod(let m, let p) = command, p == path { return m } }
            return nil
        }
        // The edit is from one 0750 folder plus o+rx: rwxr-xr-x, specials off. Under X the files without an
        // execute bit get no x: b.txt stays 0644 (no command), a.txt 0600 becomes 0644.
        #expect(mode("/w/site") == 0o755)
        #expect(mode("/w/site/b.txt") == nil)
        #expect(mode("/w/site/sub") == 0o755)
        #expect(mode("/w/site/sub/run.sh") == 0o755)
        #expect(mode("/w/a.txt") == 0o644)
        #expect(commands.count == 4)
        // Without X every item gets the bits.
        let plain = RemoteTree.chmodCommands(items, edit: edit, onlyFoldersX: false)
        #expect(plain.contains(.chmod(0o755, "/w/site/b.txt")) && plain.contains(.chmod(0o755, "/w/a.txt")))
        // Nothing to change: no command.
        #expect(RemoteTree.chmodCommands([RemoteTreeItem(entry: top, depth: 0)], edit: PermissionEdit(modes: [0o750]),
                                         onlyFoldersX: true).isEmpty)
        #expect(RemoteTree.size(items) == RemoteSize(bytes: 18, files: 4, folders: 2))
    }

    // MARK: Insertion keys (030 contract, local session)

    @Test func remoteInsertion() {
        let id = ConnectionID()
        let file = entry("/srv/a b.txt", .file)
        let place = RemotePlace(prefix: "deploy@prod.example.com:", folder: "/srv")
        let active = PaneSnapshot(folder: nil, cursor: .entry(Entry(url: RemoteURL.make(RemoteRef(connection: id, path: "/srv/a b.txt")),
                                                                    name: file.name, kind: .file, size: 1, modified: nil,
                                                                    isHidden: false)), remote: place)
        let local = PaneSnapshot(folder: URL(filePath: "/Users/me"), cursor: nil)
        #expect(CommandInsertion.activeFullPath.text(active: active, other: local, activeSide: .left)
            == "'deploy@prod.example.com:/srv/a b.txt' ")
        #expect(CommandInsertion.activeFolder.text(active: active, other: local, activeSide: .left)
            == "deploy@prod.example.com:/srv/ ")
        #expect(CommandInsertion.activeName.text(active: active, other: local, activeSide: .left) == "'a b.txt' ")
        let parent = PaneSnapshot(folder: nil, cursor: .parent(URL(filePath: "/")), remote: RemotePlace(prefix: "h:", folder: "/"))
        #expect(CommandInsertion.activeFullPath.text(active: parent, other: local, activeSide: .left) == "h:/ ")
        #expect(CommandInsertion.otherFolder.text(active: local, other: active, activeSide: .left) == "deploy@prod.example.com:/srv/ ")
        let connection = Connection(name: "x", host: "prod.example.com", port: nil, user: nil, auth: .agent, startFolder: nil,
                                    options: ConnectionOptions())
        #expect(RemotePlace.prefix(connection, resolvedUser: "deploy") == "deploy@prod.example.com:")
        #expect(RemotePlace.prefix(connection, resolvedUser: nil) == "prod.example.com:")
    }
}
