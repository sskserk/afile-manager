import Foundation
import Synchronization
import Testing
@testable import BrowserCore

/// 028: the git branch of a tab's folder, found without git (temp folders with fake `.git` entries).
@Suite struct GitRepoTests {
    // MARK: HEAD

    @Test func headParsing() {
        #expect(GitHead.parse("ref: refs/heads/develop\n") == .branch("develop"))
        #expect(GitHead.parse("ref: refs/heads/feature/x-1") == .branch("feature/x-1"))
        #expect(GitHead.parse("ref:refs/heads/main") == .branch("main"))
        #expect(GitHead.parse("ref: refs/remotes/origin/main") == .branch("origin/main"))
        #expect(GitHead.parse("ref: refs/tags/v1") == .branch("v1"))
        #expect(GitHead.parse("ref: HEAD2") == .branch("HEAD2"))
        let sha1 = "1A2B3C4D5E6F708192A3B4C5D6E7F8091A2B3C4D"
        #expect(GitHead.parse(sha1 + "\n") == .detached("1a2b3c4"))
        #expect(GitHead.parse(String(repeating: "ab", count: 32)) == .detached("ababab" + "a"))
        for junk in ["", "\n", "ref:", "ref: refs/heads/", "hello", "1a2b3c4", String(repeating: "z", count: 40)] {
            #expect(GitHead.parse(junk) == nil, "\(junk)")
        }
        #expect(GitHead.branch("x").name == "x")
        #expect(GitHead.detached("1a2b3c4").name == "1a2b3c4")
    }

    @Test func gitDirFile() {
        #expect(GitRepo.gitDirectory(fromFile: "gitdir: /r/.git/worktrees/w\n", base: "/w") == "/r/.git/worktrees/w")
        #expect(GitRepo.gitDirectory(fromFile: "gitdir: ../.git/modules/sub", base: "/r/sub") == "/r/.git/modules/sub")
        #expect(GitRepo.gitDirectory(fromFile: "gitdir:", base: "/r") == nil)
        #expect(GitRepo.gitDirectory(fromFile: "nonsense", base: "/r") == nil)
    }

    // MARK: Real temp folders (the live file system)

    @Test func repoRootAndSubfolder() throws {
        let tree = try TempTree()
        let repo = try tree.folder("repo")
        try tree.folder("repo/.git")
        try "ref: refs/heads/develop\n".write(to: repo.appending(path: ".git/HEAD"), atomically: true, encoding: .utf8)
        let sub = try tree.folder("repo/src/web")
        let expected = GitLocation(root: repo.standardizedFileURL, head: .branch("develop"))
        #expect(GitRepo.locate(repo, home: tree.root)?.head == .branch("develop"))
        #expect(GitRepo.locate(sub, home: tree.root)?.head == expected.head)
        #expect(GitRepo.locate(sub, home: tree.root)?.root.path(percentEncoded: false).hasSuffix("/repo/") == true)
        let outside = try tree.folder("plain")
        #expect(GitRepo.locate(outside, home: tree.root) == nil)
    }

    @Test func detachedAndUnborn() throws {
        let tree = try TempTree()
        let repo = try tree.folder("r")
        try tree.folder("r/.git")
        let head = repo.appending(path: ".git/HEAD")
        try "0123456789abcdef0123456789abcdef01234567\n".write(to: head, atomically: true, encoding: .utf8)
        #expect(GitRepo.locate(repo, home: tree.root)?.head == .detached("0123456"))
        try "ref: refs/heads/main\n".write(to: head, atomically: true, encoding: .utf8) // fresh `git init`
        #expect(GitRepo.locate(repo, home: tree.root)?.head == .branch("main"))
        try "garbage".write(to: head, atomically: true, encoding: .utf8)
        #expect(GitRepo.locate(repo, home: tree.root) == nil)
    }

    @Test func worktreeAndSubmoduleFiles() throws {
        let tree = try TempTree()
        try tree.folder("main/.git/worktrees/wt")
        try tree.folder("main/.git/modules/sub")
        try "ref: refs/heads/main\n".write(to: tree.root.appending(path: "main/.git/HEAD"), atomically: true, encoding: .utf8)
        try "ref: refs/heads/hotfix\n".write(to: tree.root.appending(path: "main/.git/worktrees/wt/HEAD"),
                                           atomically: true, encoding: .utf8)
        try "abcdefabcdefabcdefabcdefabcdefabcdefabcd\n".write(to: tree.root.appending(path: "main/.git/modules/sub/HEAD"),
                                                            atomically: true, encoding: .utf8)
        // A linked worktree: absolute gitdir.
        let wt = try tree.folder("wt")
        try "gitdir: \(tree.root.path(percentEncoded: false))/main/.git/worktrees/wt\n"
            .write(to: wt.appending(path: ".git"), atomically: true, encoding: .utf8)
        #expect(GitRepo.locate(wt, home: tree.root)?.head == .branch("hotfix"))
        // A submodule: relative gitdir.
        let sub = try tree.folder("main/sub")
        try "gitdir: ../.git/modules/sub\n".write(to: sub.appending(path: ".git"), atomically: true, encoding: .utf8)
        #expect(GitRepo.locate(sub, home: tree.root)?.head == .detached("abcdefa"))
        #expect(GitRepo.locate(try tree.folder("main/sub/deep"), home: tree.root)?.head == .detached("abcdefa"))
        // A gitdir pointing nowhere: no badge, and the walk stops there (first hit).
        let broken = try tree.folder("main/broken")
        try "gitdir: /nowhere/at/all\n".write(to: broken.appending(path: ".git"), atomically: true, encoding: .utf8)
        #expect(GitRepo.locate(broken, home: tree.root) == nil)
    }

    @Test func bareRepositoryIsNotAWorkingCopy() throws {
        let tree = try TempTree()
        let bare = try tree.folder("bare.git")
        try "ref: refs/heads/main\n".write(to: bare.appending(path: "HEAD"), atomically: true, encoding: .utf8)
        #expect(GitRepo.locate(bare, home: tree.root) == nil)
    }

    // MARK: Fake file system: limits, skipped places, what is read

    final class Fake: Sendable {
        let dirs: Set<String>
        let files: [String: String]
        let volumeRoot: String
        let isLocal: Bool
        let log = Mutex<[String]>([])

        init(dirs: Set<String> = [], files: [String: String] = [:], volumeRoot: String = "/", isLocal: Bool = true) {
            self.dirs = dirs
            self.files = files
            self.volumeRoot = volumeRoot
            self.isLocal = isLocal
        }

        var fs: GitFileSystem {
            GitFileSystem(
                kind: { path in
                    self.log.withLock { $0.append("stat " + path) }
                    return self.dirs.contains(path) ? .directory : self.files[path] != nil ? .file : nil
                },
                read: { path in
                    self.log.withLock { $0.append("read " + path) }
                    return self.files[path]
                },
                volume: { _ in (self.volumeRoot, self.isLocal) })
        }

        var entries: [String] { log.withLock { $0 } }
    }

    static let home = URL(filePath: "/Users/someone", directoryHint: .isDirectory)

    @Test func walkStopsAtHomeAndReadsOnlyHead() {
        let fake = Fake(dirs: ["/Users/.git"], files: ["/Users/.git/HEAD": "ref: refs/heads/x"])
        #expect(GitRepo.locate(URL(filePath: "/Users/someone/a/b"), home: Self.home, fs: fake.fs) == nil)
        #expect(fake.entries == ["stat /Users/someone/a/b/.git", "stat /Users/someone/a/.git", "stat /Users/someone/.git"])

        let hit = Fake(dirs: ["/Users/someone/a/.git"], files: ["/Users/someone/a/.git/HEAD": "ref: refs/heads/dev\n"])
        let location = GitRepo.locate(URL(filePath: "/Users/someone/a/b"), home: Self.home, fs: hit.fs)
        #expect(location == GitLocation(root: URL(filePath: "/Users/someone/a", directoryHint: .isDirectory), head: .branch("dev")))
        #expect(hit.entries == ["stat /Users/someone/a/b/.git", "stat /Users/someone/a/.git", "read /Users/someone/a/.git/HEAD"])
    }

    @Test func walkOutsideHomeStopsAtVolumeRoot() {
        let fake = Fake(dirs: ["/Volumes/.git"], volumeRoot: "/Volumes/Disk")
        #expect(GitRepo.locate(URL(filePath: "/Volumes/Disk/p"), home: Self.home, fs: fake.fs) == nil)
        #expect(fake.entries == ["stat /Volumes/Disk/p/.git", "stat /Volumes/Disk/.git"])
        let root = Fake()
        #expect(GitRepo.locate(URL(filePath: "/opt/x"), home: Self.home, fs: root.fs) == nil)
        #expect(root.entries == ["stat /opt/x/.git", "stat /opt/.git", "stat /.git"])
        // A disk image mounted inside home: never crosses its mount point.
        let image = Fake(dirs: ["/Users/someone/.git"], volumeRoot: "/Users/someone/mnt")
        #expect(GitRepo.locate(URL(filePath: "/Users/someone/mnt/q"), home: Self.home, fs: image.fs) == nil)
        #expect(image.entries == ["stat /Users/someone/mnt/q/.git", "stat /Users/someone/mnt/.git"])
    }

    @Test func cloudDrivesAndNetworkVolumesAreNeverChecked() {
        let cloud = Fake(dirs: ["/Users/someone/Library/CloudStorage/GoogleDrive-user@example.com/My Drive/.git"])
        #expect(GitRepo.locate(URL(filePath: "/Users/someone/Library/CloudStorage/GoogleDrive-user@example.com/My Drive"),
                               home: Self.home, fs: cloud.fs) == nil)
        #expect(cloud.entries.isEmpty)
        let network = Fake(dirs: ["/Volumes/share/.git"], volumeRoot: "/Volumes/share", isLocal: false)
        #expect(GitRepo.locate(URL(filePath: "/Volumes/share"), home: Self.home, fs: network.fs) == nil)
        #expect(network.entries.isEmpty)
    }

    @Test func gitFileFollowsGitdirOnly() {
        let fake = Fake(files: ["/Users/someone/w/.git": "gitdir: ../r/.git/worktrees/w\n",
                                "/Users/someone/r/.git/worktrees/w/HEAD": "ref: refs/heads/fix\n"])
        #expect(GitRepo.locate(URL(filePath: "/Users/someone/w"), home: Self.home, fs: fake.fs)?.head == .branch("fix"))
        #expect(fake.entries == ["stat /Users/someone/w/.git", "read /Users/someone/w/.git",
                                 "read /Users/someone/r/.git/worktrees/w/HEAD"])
    }

    // MARK: Text and layout

    @Test func texts() {
        let folder = URL(filePath: "/Users/someone/dev/wheel/school/web", directoryHint: .isDirectory)
        let location = GitLocation(root: URL(filePath: "/Users/someone/dev/wheel/school", directoryHint: .isDirectory),
                                   head: .branch("develop"))
        #expect(GitText.tooltip(folder: folder, location: location, home: Self.home)
            == "~/dev/wheel/school/web — git: develop (repository: ~/dev/wheel/school)")
        #expect(GitText.shortPath(URL(filePath: "/opt/x"), home: Self.home) == "/opt/x")
        #expect(GitText.shortPath(Self.home, home: Self.home) == "~")
        #expect(GitText.accessibilityLabel("web", head: .branch("develop")) == "web, git branch develop")
        #expect(GitText.accessibilityLabel("web", head: .detached("1a2b3c4")) == "web, git commit 1a2b3c4")
        #expect(GitText.menuTitle("web", head: .branch("develop")) == "web — develop")

        let tab = TabState(folder: folder, pinned: true)
        #expect(TabText.accessibilityLabel(for: tab, git: location) == "web, pinned, git branch develop")
        #expect(TabText.accessibilityLabel(for: tab, git: nil) == "web, pinned")
        #expect(TabText.tooltip(for: folder, git: nil) == "/Users/someone/dev/wheel/school/web")
        #expect(TabText.overflowItemTitle(for: folder, git: location, home: Self.home) == "web — develop")
        #expect(TabText.overflowItemTitle(for: folder, git: nil, home: Self.home) == "web")
    }

    @Test func badgeWidthKeepsTheNameFirst() {
        let natural = GitBadgeLayout.naturalWidth(textWidth: 50)
        #expect(natural == 69) // 4 + 9 + 2 + 50 + 4
        // Plenty of room: natural width.
        #expect(GitBadgeLayout.width(room: 200, nameWidth: 40, badgeWidth: natural) == natural)
        // Some room: shortened to what is left after the name and the gap.
        #expect(GitBadgeLayout.width(room: 100, nameWidth: 40, badgeWidth: natural) == 56)
        // Too little: hidden.
        #expect(GitBadgeLayout.width(room: 70, nameWidth: 40, badgeWidth: natural) == nil)
        // A short badge that fits whole is shown even below the minimum.
        #expect(GitBadgeLayout.width(room: 70, nameWidth: 40, badgeWidth: 25) == 25)
        #expect(GitBadgeLayout.width(room: 70, nameWidth: 40, badgeWidth: 0) == nil)
        // The narrowest tab (64 pt − 2 × 22 side space): never a badge.
        #expect(GitBadgeLayout.width(room: TabStripLayout.minTabWidth - 44, nameWidth: 10, badgeWidth: natural) == nil)
    }
}
