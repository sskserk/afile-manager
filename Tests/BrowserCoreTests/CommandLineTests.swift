import Foundation
import Testing
@testable import BrowserCore

/// 012: the command line's rules (quoting, insertions, OSC reports, the follow state machine, the
/// shell launch and hooks, the layout, the key table). Writes only in temp folders.
@Suite struct CommandLineTests {
    // MARK: ShellQuote

    @Test func quotesOnlyWhatNeedsIt() {
        #expect(ShellQuote.word("notes.txt") == "notes.txt")
        #expect(ShellQuote.word("/usr/local/bin") == "/usr/local/bin")
        #expect(ShellQuote.word("a-b_c+d=e:f,g@h%i") == "a-b_c+d=e:f,g@h%i")
        #expect(ShellQuote.word("My File.txt") == "'My File.txt'")
        #expect(ShellQuote.word("it's") == #"'it'\''s'"#)
        #expect(ShellQuote.word("$HOME*;|&`") == "'$HOME*;|&`'")
        #expect(ShellQuote.word("") == "''")
        #expect(ShellQuote.word("~") == "'~'")
        #expect(ShellQuote.word("Résumé") == "'Résumé'")
    }

    @Test func controlCharactersAreNeverRaw() {
        let quoted = ShellQuote.word("a\nb\tc\u{7}d'e\\f")
        #expect(quoted == #"$'a\nb\tc\x07d\'e\\f'"#)
        #expect(!quoted.unicodeScalars.contains(where: ShellQuote.isControl))
        #expect(ShellQuote.word("x\r") == #"$'x\r'"#)
        #expect(ShellQuote.word("\u{7F}") == #"$'\x7F'"#)
    }

    // MARK: CommandInsertion

    func entry(_ path: String, _ kind: EntryKind = .file) -> Row {
        let url = URL(filePath: path, directoryHint: kind.isFolderLike ? .isDirectory : .notDirectory)
        return .entry(Entry(url: url, name: url.lastPathComponent, kind: kind, size: 1, modified: nil, isHidden: false))
    }

    @Test func insertsNamesPathsAndFolders() {
        let left = PaneSnapshot(folder: URL(filePath: "/Users/me/Docs", directoryHint: .isDirectory),
                                cursor: entry("/Users/me/Docs/My File.txt"))
        let right = PaneSnapshot(folder: URL(filePath: "/tmp", directoryHint: .isDirectory),
                                 cursor: entry("/tmp/build", .folder))
        func text(_ kind: CommandInsertion, active: Side = .left) -> String? {
            active == .left ? kind.text(active: left, other: right, activeSide: .left)
                : kind.text(active: right, other: left, activeSide: .right)
        }
        #expect(text(.activeName) == "'My File.txt' ")
        #expect(text(.otherName) == "build ")
        #expect(text(.activeFullPath) == "'/Users/me/Docs/My File.txt' ")
        #expect(text(.otherFullPath) == "/tmp/build ")
        #expect(text(.leftFolder) == "/Users/me/Docs/ ")
        #expect(text(.rightFolder) == "/tmp/ ")
        #expect(text(.activeFolder) == "/Users/me/Docs/ ")
        #expect(text(.otherFolder) == "/tmp/ ")
        // From the right pane, left / right stay left / right; active / other swap.
        #expect(text(.leftFolder, active: .right) == "/Users/me/Docs/ ")
        #expect(text(.activeFolder, active: .right) == "/tmp/ ")
        #expect(text(.activeName, active: .right) == "build ")
    }

    @Test func insertionOnParentRootAndNoCursor() {
        let folder = URL(filePath: "/Users/me", directoryHint: .isDirectory)
        let parent = PaneSnapshot(folder: folder, cursor: .parent(URL(filePath: "/Users", directoryHint: .isDirectory)))
        #expect(CommandInsertion.activeName.text(active: parent, other: parent, activeSide: .left) == ".. ")
        #expect(CommandInsertion.activeFullPath.text(active: parent, other: parent, activeSide: .left) == "/Users/me/ ")
        let root = PaneSnapshot(folder: URL(filePath: "/", directoryHint: .isDirectory), cursor: nil)
        #expect(CommandInsertion.activeFolder.text(active: root, other: root, activeSide: .left) == "/ ")
        #expect(CommandInsertion.activeName.text(active: root, other: root, activeSide: .left) == nil)
        let loading = PaneSnapshot(folder: nil, cursor: nil)
        #expect(CommandInsertion.activeFolder.text(active: loading, other: loading, activeSide: .left) == nil)
        let odd = PaneSnapshot(folder: folder, cursor: entry("/Users/me/two\nlines"))
        #expect(CommandInsertion.activeName.text(active: odd, other: odd, activeSide: .left) == #"$'two\nlines' "#)
    }

    // MARK: TerminalReports

    @Test func parsesOSC7() {
        #expect(OSC7.path(fromPayload: "file:///Users/me") == "/Users/me")
        #expect(OSC7.path(fromPayload: "file://localhost/tmp/") == "/tmp")
        #expect(OSC7.path(fromPayload: "file://mac.local/My%20Dir%20e%CC%81", localHosts: ["mac.local"]) == "/My Dir e\u{301}")
        #expect(OSC7.path(fromPayload: "file://other.host/tmp", localHosts: ["mac.local"]) == nil)
        #expect(OSC7.path(fromPayload: "http://x/tmp") == nil)
        #expect(OSC7.path(fromPayload: "file://") == nil)
        #expect(OSC7.path(fromPayload: "file:///a%0Ab") == nil)
        #expect(OSC7.path(fromPayload: "file:///") == "/")
        // The shell's $HOST is gethostname(); ProcessInfo.hostName may differ (DNS) and is not used.
        var buffer = [CChar](repeating: 0, count: 256)
        #expect(gethostname(&buffer, buffer.count) == 0)
        let host = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        #expect(OSC7.path(fromPayload: "file://\(host)/tmp") == "/tmp")
    }

    @Test func parsesPromptMarks() {
        #expect(PromptMark(payload: "A") == .promptStart)
        #expect(PromptMark(payload: "A;cl=m") == .promptStart)
        #expect(PromptMark(payload: "C") == .commandStart)
        #expect(PromptMark(payload: "D;0") == .commandEnd(status: 0))
        #expect(PromptMark(payload: "D;130") == .commandEnd(status: 130))
        #expect(PromptMark(payload: "D") == .commandEnd(status: nil))
        #expect(PromptMark(payload: "B") == nil)
        #expect(PromptMark(payload: "") == nil)
    }

    // MARK: ShellFollow (016: Far's model, the shell follows the active pane)

    /// A shell at its prompt in `/a`, with the follow handler, the pane in `/a`.
    func idle() -> ShellFollow {
        var follow = ShellFollow { $0 == $1 }
        _ = follow.paneFolder("/a")
        _ = follow.folderReported("/a")
        _ = follow.prompt()
        _ = follow.followSupported()
        return follow
    }

    @Test func followsThePaneWhenIdle() {
        var follow = idle()
        #expect(follow.inFlight == nil && follow.canFollow)
        do { let r = follow.paneFolder("/b"); #expect(r == .sendFollow("/b")) }
        // One in flight: the next ones wait for its answer, and only the newest is kept.
        do { let r = follow.paneFolder("/c"); #expect(r == nil) }
        do { let r = follow.paneFolder("/d"); #expect(r == nil) }
        do { let r = follow.folderReported("/b"); #expect(r == .sendFollow("/d")) }
        do { let r = follow.folderReported("/d"); #expect(r == nil) }
        #expect(follow.shellFolder == "/d" && follow.inFlight == nil)
        // The same folder again (a re-render, or Tab between panes on one folder): nothing.
        do { let r = follow.paneFolder("/d"); #expect(r == nil) }
    }

    @Test func tabToTheOtherPaneIsAPaneFolderEvent() {
        var follow = idle()
        // Tab: the newly active pane's folder.
        do { let r = follow.paneFolder("/right"); #expect(r == .sendFollow("/right")) }
        do { let r = follow.folderReported("/right"); #expect(r == nil) }
        // Tab back.
        do { let r = follow.paneFolder("/a"); #expect(r == .sendFollow("/a")) }
    }

    @Test func waitsWhileACommandRuns() {
        var follow = idle()
        follow.commandStarted()
        do { let r = follow.paneFolder("/b"); #expect(r == nil) }
        do { let r = follow.paneFolder("/c"); #expect(r == nil) }
        follow.commandEnded()
        _ = follow.folderReported("/a")
        // At the next prompt the newest pane folder goes.
        do { let r = follow.prompt(); #expect(r == .sendFollow("/c")) }
    }

    @Test func waitsWhileAFullScreenProgramShows() {
        var follow = idle()
        do { let r = follow.fullScreen(true); #expect(r == nil) }
        do { let r = follow.paneFolder("/b"); #expect(r == nil) }
        do { let r = follow.prompt(); #expect(r == nil) }
        do { let r = follow.fullScreen(false); #expect(r == .sendFollow("/b")) }
        // A program inside a command: the prompt after it sends.
        var command = idle()
        command.commandStarted()
        _ = command.fullScreen(true)
        _ = command.paneFolder("/v")
        do { let r = command.fullScreen(false); #expect(r == nil) }
        do { let r = command.prompt(); #expect(r == .sendFollow("/v")) }
    }

    @Test func waitsAfterAKeyTypedIntoTheTerminal() {
        var typed = idle()
        typed.typedIntoTerminal()
        do { let r = typed.paneFolder("/b"); #expect(r == nil) }
        do { let r = typed.prompt(); #expect(r == .sendFollow("/b")) }
        // Text forwarded from the panes is plain text on the line: no wait.
        var forwarded = idle()
        forwarded.forwardedText()
        do { let r = forwarded.paneFolder("/b"); #expect(r == .sendFollow("/b")) }
    }

    @Test func neverFollowsWithoutTheHandler() {
        // bash, fish, tcsh: no OSC 7701, nothing is ever sent.
        var follow = ShellFollow { $0 == $1 }
        _ = follow.paneFolder("/a")
        _ = follow.folderReported("/a")
        _ = follow.prompt()
        do { let r = follow.paneFolder("/b"); #expect(r == nil) }
        do { let r = follow.prompt(); #expect(r == nil) }
        // Its own cd still moves the pane.
        do { let r = follow.folderReported("/usr"); #expect(r == .movePane("/usr")) }
        // zsh's announcement starts it; a shell that ended stops it.
        _ = follow.paneFolder("/b")
        do { let r = follow.followSupported(); #expect(r == .sendFollow("/b")) }
        follow.shellEnded()
        #expect(!follow.canFollow && follow.inFlight == nil && follow.shellFolder == nil)
    }

    @Test func aWriteNobodyReadsStopsTheFollow() {
        var follow = idle()
        do { let r = follow.paneFolder("/b"); #expect(r == .sendFollow("/b")) }
        follow.sendFailed()
        #expect(follow.inFlight == nil && !follow.canFollow)
        do { let r = follow.paneFolder("/c"); #expect(r == nil) }
        do { let r = follow.followSupported(); #expect(r == .sendFollow("/c")) }
    }

    @Test func aNewShellIsSentBackToThePane() {
        var follow = ShellFollow { $0 == $1 }
        _ = follow.paneFolder("/usr")
        // The user's .zshrc went to ~/projects while the shell started: the pane doesn't move.
        do { let r = follow.folderReported("/projects"); #expect(r == nil) }
        do { let r = follow.prompt(); #expect(r == nil) }
        do { let r = follow.followSupported(); #expect(r == .sendFollow("/usr")) }
        do { let r = follow.folderReported("/usr"); #expect(r == nil) }
        // Started where the pane is: nothing to do.
        var plain = ShellFollow { $0 == $1 }
        _ = plain.paneFolder("/usr")
        do { let r = plain.folderReported("/usr"); #expect(r == nil) }
        _ = plain.prompt()
        do { let r = plain.followSupported(); #expect(r == nil) }
    }

    @Test func thePaneFollowsTheShellsOwnCd() {
        var follow = idle()
        follow.commandStarted()
        do { let r = follow.folderReported("/x"); #expect(r == .movePane("/x")) }
        #expect(follow.wanted == "/x")
        // The pane then reports /x: nothing goes back.
        do { let r = follow.paneFolder("/x"); #expect(r == nil) }
        // The same folder again is no news.
        do { let r = follow.folderReported("/x"); #expect(r == nil) }
    }

    @Test func aCommandsCdBeatsAPaneMoveDuringIt() {
        var racing = idle()
        racing.commandStarted()
        _ = racing.paneFolder("/b")
        do { let r = racing.folderReported("/x"); #expect(r == .movePane("/x")) }
        do { let r = racing.prompt(); #expect(r == nil) }
        #expect(racing.shellFolder == "/x" && racing.wanted == "/x")
    }

    @Test func aFolderThatCantBeEnteredIsNotRetried() {
        var follow = idle()
        do { let r = follow.paneFolder("/locked"); #expect(r == .sendFollow("/locked")) }
        do { let r = follow.folderReported("/a"); #expect(r == nil) }
        #expect(follow.failed == "/locked")
        do { let r = follow.prompt(); #expect(r == nil) }
        do { let r = follow.paneFolder("/locked"); #expect(r == nil) }
        do { let r = follow.paneFolder("/b"); #expect(r == .sendFollow("/b")) }
        #expect(follow.failed == nil)
    }

    @Test func aFolderThatCantBeSentIsNotFollowed() {
        var follow = idle()
        do { let r = follow.paneFolder("/a\u{0}b"); #expect(r == nil) }
        do { let r = follow.paneFolder("relative"); #expect(r == nil) }
        do { let r = follow.paneFolder("/" + String(repeating: "x", count: 600)); #expect(r == nil) }
        do { let r = follow.paneFolder("/b"); #expect(r == .sendFollow("/b")) }
    }

    @Test func promptAndCommandMarks() {
        var follow = ShellFollow()
        _ = follow.prompt()
        #expect(follow.atPrompt && !follow.commandRunning)
        follow.commandStarted()
        #expect(!follow.atPrompt && follow.commandRunning)
        follow.commandEnded()
        #expect(!follow.commandRunning)
    }

    @Test func lineTrackingAndSymlinks() throws {
        var follow = idle()
        follow.forwardedText()
        #expect(follow.lineHasText)
        follow.lineCleared()
        #expect(!follow.lineHasText)
        follow.forwardedText()
        _ = follow.prompt()
        #expect(!follow.lineHasText)

        let tree = try TempTree()
        let real = try tree.folder("real")
        try tree.link("alias", to: real.path)
        let alias = tree.root.appending(path: "alias").path
        #expect(ShellFollow.sameFolder(real.path, alias))
        #expect(!ShellFollow.sameFolder(real.path, tree.root.path))
        // The pane shows the link, the shell reports the target: no follow, no ping-pong.
        var linked = ShellFollow()
        _ = linked.paneFolder(alias)
        _ = linked.folderReported(real.path)
        _ = linked.prompt()
        do { let r = linked.followSupported(); #expect(r == nil) }
        do { let r = linked.folderReported(tree.root.path); #expect(r == .movePane(tree.root.path)) }
    }

    // MARK: Shell launch and hooks

    @Test func launchPlans() throws {
        let folder = URL(filePath: "/tmp/FileManager-shell-X", directoryHint: .isDirectory)
        let env = ["HOME": "/Users/me", "PATH": "/usr/bin", "ZDOTDIR": "/Users/me/.config/zsh"]
        let zsh = ShellLaunch.plan(shell: "/bin/zsh", integrationFolder: folder, environment: env)
        #expect(zsh.kind == .zsh && zsh.execName == "-zsh" && zsh.args.isEmpty)
        #expect(zsh.environment.contains("ZDOTDIR=/tmp/FileManager-shell-X"))
        #expect(zsh.environment.contains("FM_USER_ZDOTDIR=/Users/me/.config/zsh"))
        #expect(zsh.environment.contains("TERM=xterm-256color"))
        #expect(zsh.environment.contains("LANG=en_US.UTF-8"))
        #expect(zsh.environment.contains("PATH=/usr/bin"))

        let bash = ShellLaunch.plan(shell: "/bin/bash", integrationFolder: folder, environment: ["LANG": "de_DE.UTF-8"])
        #expect(bash.kind == .bash && bash.execName == nil)
        #expect(bash.args == ["--rcfile", "/tmp/FileManager-shell-X/bashrc", "-i"])
        #expect(bash.environment.contains("LANG=de_DE.UTF-8"))

        let fish = ShellLaunch.plan(shell: "/opt/homebrew/bin/fish", integrationFolder: folder, environment: [:])
        #expect(fish.kind == .other && fish.execName == "-fish" && fish.args.isEmpty)
        #expect(!fish.environment.contains { $0.hasPrefix("ZDOTDIR=") })
        let bare = ShellLaunch.plan(shell: "/bin/zsh", integrationFolder: nil, environment: [:])
        #expect(bare.kind == .other && bare.execName == "-zsh")

        #expect(ShellLaunch.shellPath(environment: ["SHELL": "/bin/bash"]) == "/bin/bash")
        #expect(ShellLaunch.shellPath(environment: ["SHELL": "/nope/zsh"]) == "/bin/zsh")
        #expect(ShellLaunch.shellPath(environment: [:]) == "/bin/zsh")
        #expect(ShellLaunch.shellPath(environment: ["SHELL": "zsh"]) == "/bin/zsh")
    }

    @Test func installsPrivateScriptsThatParse() throws {
        let tree = try TempTree()
        let folder = try ShellIntegration.install(in: tree.root)
        let attrs = try FileManager.default.attributesOfItem(atPath: folder.path)
        #expect((attrs[.posixPermissions] as? Int) == 0o700)
        for name in [ShellIntegration.zshenvName, ShellIntegration.bashrcName] {
            let file = folder.appending(path: name).path
            #expect((try FileManager.default.attributesOfItem(atPath: file)[.posixPermissions] as? Int) == 0o600)
        }
        // Parse only (-n): nothing in the scripts is run.
        #expect(try syntaxCheck("/bin/zsh", folder.appending(path: ShellIntegration.zshenvName)) == 0)
        #expect(try syntaxCheck("/bin/bash", folder.appending(path: ShellIntegration.bashrcName)) == 0)
        // 016: the follow pipe, private to the user.
        let pipe = folder.appending(path: ShellIntegration.followPipeName).path
        let pipeAttrs = try FileManager.default.attributesOfItem(atPath: pipe)
        #expect((pipeAttrs[.posixPermissions] as? Int) == 0o600)
        var info = stat()
        #expect(lstat(pipe, &info) == 0 && info.st_mode & S_IFMT == S_IFIFO)
        // zsh: the pipe handler, announced by 7701; no key binding and no bytes through the terminal.
        let zsh = ShellIntegration.zshenv
        #expect(zsh.contains("zle -F -w") && zsh.contains("7701;follow=1") && zsh.contains("-o cloexec"))
        #expect(zsh.contains("cd -q --") && zsh.contains("zle reset-prompt"))
        #expect(!zsh.contains("bindkey") && !zsh.contains("5000~"))
        // bash (US4): reports only; nothing binds a key or reads the pipe.
        let bash = ShellIntegration.bashrc
        let bashCode = bash.split(separator: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("#") }
        #expect(!bashCode.contains { $0.contains("bind") || $0.contains("7701") || $0.contains("follow") })
        for script in [zsh, bash] {
            #expect(script.contains("]133;A") && script.contains("]7;file://"))
        }
        ShellIntegration.remove(tree.root) // not ours by name: kept
        #expect(FileManager.default.fileExists(atPath: tree.root.path))
        ShellIntegration.remove(folder)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
        // Left over by a crash: removed at launch; other folders are kept.
        let stale = try ShellIntegration.install(in: tree.root)
        let other = try tree.folder("FileManager-other")
        ShellIntegration.removeStale(in: tree.root)
        #expect(!FileManager.default.fileExists(atPath: stale.path))
        #expect(FileManager.default.fileExists(atPath: other.path))
    }

    func syntaxCheck(_ shell: String, _ file: URL) throws -> Int32 {
        let process = Process()
        process.executableURL = URL(filePath: shell)
        process.arguments = ["-n", file.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }

    @Test func followRequestsAndCapability() {
        #expect(ShellIntegration.followRequest(folder: "/tmp/a b") == Array("/tmp/a b".utf8) + [0])
        // Any byte but NUL travels as is: no quoting, nothing to run.
        #expect(ShellIntegration.followRequest(folder: "/tmp/a\u{7}\nb'$(x)")?.last == 0)
        #expect(ShellIntegration.followRequest(folder: "/tmp/é")?.count == "/tmp/é".utf8.count + 1)
        #expect(ShellIntegration.followRequest(folder: "") == nil)
        #expect(ShellIntegration.followRequest(folder: "tmp") == nil)
        #expect(ShellIntegration.followRequest(folder: "/a\u{0}b") == nil)
        let longest = "/" + String(repeating: "x", count: ShellIntegration.maxRequestBytes - 2)
        #expect(ShellIntegration.followRequest(folder: longest)?.count == ShellIntegration.maxRequestBytes)
        #expect(ShellIntegration.followRequest(folder: longest + "x") == nil)
        #expect(FollowCapability.isSupported(payload: "follow=1"))
        #expect(!FollowCapability.isSupported(payload: "follow=0"))
        #expect(!FollowCapability.isSupported(payload: ""))
    }

    @Test func theChannelWritesOnlyToAReadPipe() throws {
        let tree = try TempTree()
        let pipe = tree.root.appending(path: "follow")
        #expect(mkfifo(pipe.path, 0o600) == 0)
        let request = ShellIntegration.followRequest(folder: "/tmp/x")!
        // Nobody reads: refused at once, nothing blocks.
        #expect(!FollowChannel.send(request, to: pipe))
        // A reader (as zsh's sysopen -rw): the bytes arrive whole, in order.
        let reader = open(pipe.path, O_RDWR | O_NONBLOCK)
        #expect(reader >= 0)
        defer { close(reader) }
        #expect(FollowChannel.send(request, to: pipe))
        #expect(FollowChannel.send(ShellIntegration.followRequest(folder: "/y")!, to: pipe))
        var buffer = [UInt8](repeating: 0, count: 64)
        let count = read(reader, &buffer, buffer.count)
        #expect(Array(buffer.prefix(max(count, 0))) == request + Array("/y".utf8) + [0])
        // Not a FIFO, or a link to one: refused.
        let file = try tree.file("plain")
        #expect(!FollowChannel.send(request, to: file))
        #expect(try Data(contentsOf: file).isEmpty)
        try tree.link("link", to: pipe.path)
        #expect(!FollowChannel.send(request, to: tree.root.appending(path: "link")))
        #expect(!FollowChannel.send(request, to: tree.root.appending(path: "missing")))
    }

    @Test func shellKinds() {
        #expect(ShellKind(path: "/bin/zsh") == .zsh && ShellKind(path: "/usr/local/bin/bash") == .bash)
        #expect(ShellKind(path: "/bin/tcsh") == .other && !ShellKind.other.hasHooks)
    }

    // MARK: PanelLayout

    let space = PanelLayout.Space(available: 600, rowHeight: 15, minPaneHeight: 300)

    @Test func shiftsWithinBounds() {
        var layout = PanelLayout()
        #expect(layout.terminalRows(in: space) == 1)
        #expect(space.maxReveal == 19)
        do { let r = layout.shift(by: -1, in: space); #expect(!r) }
        do { let r = layout.shift(by: 1, in: space); #expect(r) }
        #expect(layout.terminalRows(in: space) == 2)
        layout.shift(by: 100, in: space)
        #expect(layout.terminalRows(in: space) == 20)
        do { let r = layout.shift(by: 1, in: space); #expect(!r) }
        layout.shift(by: -100, in: space)
        #expect(layout.revealRows == 0)
        // A smaller window clamps what was revealed.
        layout.shift(by: 10, in: space)
        let small = PanelLayout.Space(available: 400, rowHeight: 15, minPaneHeight: 300)
        #expect(layout.terminalRows(in: small) == 1 + small.maxReveal)
    }

    @Test func dividerSnapsAndToggles() {
        // 600 pt, 15 pt rows, panes keep 300 pt: up to 20 terminal rows.
        #expect(PanelLayout.rows(forHeight: 15, rowHeight: 15) == 1)
        #expect(PanelLayout.rows(forHeight: 52, rowHeight: 15) == 3)  // 3.47 → 3
        #expect(PanelLayout.rows(forHeight: 53, rowHeight: 15) == 4)  // 3.53 → 4
        #expect(PanelLayout.rows(forHeight: 2, rowHeight: 15) == 1)
        var layout = PanelLayout()
        do { let r = layout.setTerminalRows(8, in: space); #expect(r) }
        #expect(layout.terminalRows(in: space) == 8)
        layout.setTerminalRows(500, in: space)
        #expect(layout.terminalRows(in: space) == 20)
        layout.setTerminalRows(1, in: space)
        #expect(layout.terminalRows(in: space) == 1 && layout.keptFullHeight)
        do { let r = layout.revealForCommand(in: space); #expect(!r) }
        // Double-click: one row ⇄ half the window (20 rows of 40 fit the 20-row limit).
        do { let r = layout.toggleHalf(in: space); #expect(r) }
        #expect(layout.terminalRows(in: space) == 20 && !layout.keptFullHeight)
        do { let r = layout.toggleHalf(in: space); #expect(r) }
        #expect(layout.terminalRows(in: space) == 1)
        let tall = PanelLayout.Space(available: 1200, rowHeight: 15, minPaneHeight: 300)
        var big = PanelLayout()
        big.toggleHalf(in: tall)
        #expect(big.terminalRows(in: tall) == 40)
        // Not while the panes are hidden.
        big.togglePanes()
        do { let r = big.setTerminalRows(3, in: tall); #expect(!r) }
        do { let r = big.toggleHalf(in: tall); #expect(!r) }
    }

    @Test func hidesRevealsAndAlternateScreen() {
        var layout = PanelLayout()
        do { let r = layout.revealForCommand(in: space); #expect(r) }
        #expect(layout.terminalRows(in: space) == 13) // a third of 40 rows
        do { let r = layout.revealForCommand(in: space); #expect(!r) } // once
        // ⌃↓ back to full height is kept: no automatic reveal until ⌃↑ or ⌃O.
        var kept = PanelLayout()
        kept.shift(by: 2, in: space)
        kept.shift(by: -2, in: space)
        do { let r = kept.revealForCommand(in: space); #expect(!r) }
        kept.shift(by: 1, in: space)
        kept.shift(by: -1, in: space)
        kept.togglePanes()
        kept.togglePanes()
        do { let r = kept.revealForCommand(in: space); #expect(r) }
        layout.togglePanes()
        #expect(layout.panesHidden && layout.terminalRows(in: space) == 40)
        do { let r = layout.shift(by: 1, in: space); #expect(!r) }
        // Hidden by hand: a full-screen program's exit does not bring them back.
        do { let r = layout.alternateScreen(true); #expect(!r) }
        do { let r = layout.alternateScreen(false); #expect(!r) }
        #expect(layout.panesHidden)
        layout.togglePanes()
        do { let r = layout.alternateScreen(true); #expect(r && layout.autoHidden) }
        do { let r = layout.alternateScreen(false); #expect(r && !layout.panesHidden) }
        let tiny = PanelLayout.Space(available: 320, rowHeight: 15, minPaneHeight: 300)
        var cramped = PanelLayout()
        do { let r = cramped.revealForCommand(in: tiny); #expect(!r) }
    }

    // MARK: CommandLineKeys

    func key(_ code: UInt16, _ chars: String = "", _ mods: KeyModifiers = []) -> KeyPress {
        KeyPress(keyCode: code, characters: chars, modifiers: mods)
    }

    @Test func typingAndTheSelectionKeys() {
        #expect(CommandLineKeys.action(for: key(0, "a"), lineHasText: false) == .type("a"))
        #expect(CommandLineKeys.action(for: key(0, "A", .shift), lineHasText: false) == .type("A"))
        #expect(CommandLineKeys.action(for: key(0, "ф"), lineHasText: false) == .type("ф"))
        #expect(CommandLineKeys.action(for: key(0, "å", .option), lineHasText: false) == .type("å"))
        for selection in [" ", "+", "-", "*"] {
            #expect(CommandLineKeys.action(for: key(0, selection), lineHasText: false) == nil)
            #expect(CommandLineKeys.action(for: key(0, selection), lineHasText: true) == .type(selection))
        }
        #expect(CommandLineKeys.action(for: key(49, " ", .shift), lineHasText: false) == nil) // ⇧Space: Quick Look
        #expect(CommandLineKeys.action(for: key(0, "a", .command), lineHasText: true) == nil)
        #expect(CommandLineKeys.action(for: key(126, "\u{F700}"), lineHasText: true) == nil) // ↑: the list
        #expect(CommandLineKeys.action(for: key(48, "\t"), lineHasText: true) == nil) // Tab: panes
        #expect(CommandLineKeys.action(for: key(115, "\u{F729}"), lineHasText: true) == nil) // Home: the list
    }

    @Test func returnEscapeAndEditing() {
        #expect(CommandLineKeys.action(for: key(36, "\r"), lineHasText: false) == nil)
        #expect(CommandLineKeys.action(for: key(36, "\r"), lineHasText: true) == .run)
        #expect(CommandLineKeys.action(for: key(76, "\u{3}"), lineHasText: true) == .run)
        #expect(CommandLineKeys.action(for: key(53, "\u{1B}"), lineHasText: false) == nil)
        #expect(CommandLineKeys.action(for: key(53, "\u{1B}"), lineHasText: true) == .clearLine)
        #expect(CommandLineKeys.action(for: key(16, "\u{19}", .control), lineHasText: true) == .clearLine)
        #expect(CommandLineKeys.action(for: key(51, "\u{7F}"), lineHasText: false) == nil) // ⌫: parent folder
        #expect(CommandLineKeys.action(for: key(51, "\u{7F}"), lineHasText: true) == .send([0x7F], marksText: true))
        #expect(CommandLineKeys.action(for: key(123, "", .option), lineHasText: true) == .send([0x1B, 0x62], marksText: true))
        #expect(CommandLineKeys.action(for: key(124, "", .command), lineHasText: true) == .send([0x05], marksText: true))
        #expect(CommandLineKeys.action(for: key(51, "", .option), lineHasText: true) == .send([0x1B, 0x7F], marksText: true))
        #expect(CommandLineKeys.action(for: key(117, ""), lineHasText: true) == .send([0x1B, 0x5B, 0x33, 0x7E], marksText: true))
        #expect(CommandLineKeys.action(for: key(40, "\u{B}", .control), lineHasText: true) == .send([0x0B], marksText: true))
        #expect(CommandLineKeys.action(for: key(40, "\u{B}", .control), lineHasText: false) == nil)
    }

    @Test func farControlKeys() {
        let control: KeyModifiers = [.control]
        let controlShift: KeyModifiers = [.control, .shift]
        #expect(CommandLineKeys.action(for: key(36, "\r", control), lineHasText: false) == .insert(.activeName))
        #expect(CommandLineKeys.action(for: key(38, "\n", control), lineHasText: false) == .insert(.activeName))
        #expect(CommandLineKeys.action(for: key(36, "\r", controlShift), lineHasText: false) == .insert(.otherName))
        #expect(CommandLineKeys.action(for: key(3, "\u{6}", control), lineHasText: false) == .insert(.activeFullPath))
        #expect(CommandLineKeys.action(for: key(41, ";", control), lineHasText: false) == .insert(.otherFullPath))
        #expect(CommandLineKeys.action(for: key(33, "\u{1B}", control), lineHasText: false) == .insert(.leftFolder))
        #expect(CommandLineKeys.action(for: key(30, "\u{1D}", control), lineHasText: false) == .insert(.rightFolder))
        #expect(CommandLineKeys.action(for: key(33, "{", controlShift), lineHasText: false) == .insert(.activeFolder))
        #expect(CommandLineKeys.action(for: key(30, "}", controlShift), lineHasText: false) == .insert(.otherFolder))
        #expect(CommandLineKeys.action(for: key(14, "\u{5}", control), lineHasText: false) == .send([0x1B, 0x5B, 0x41], marksText: true))
        #expect(CommandLineKeys.action(for: key(7, "\u{18}", control), lineHasText: false) == .send([0x1B, 0x5B, 0x42], marksText: true))
        #expect(CommandLineKeys.action(for: key(100, "\u{F70B}", .option), lineHasText: false) == .historySearch)
        #expect(CommandLineKeys.action(for: key(8, "\u{3}", control), lineHasText: false) == .interrupt)
        #expect(CommandLineKeys.action(for: key(31, "\u{F}", control), lineHasText: false) == .togglePanels)
        #expect(CommandLineKeys.action(for: key(35, "\u{10}", control), lineHasText: false) == .toggleOtherPane)
        #expect(CommandLineKeys.action(for: key(126, "\u{F700}", control), lineHasText: false) == .shiftPanels(1))
        #expect(CommandLineKeys.action(for: key(125, "\u{F701}", control), lineHasText: false) == .shiftPanels(-1))
        #expect(CommandLineKeys.action(for: key(48, "\t", control), lineHasText: false) == nil) // ⌃Tab: 004
    }

    @Test func pasteTextAndPrompts() {
        #expect(CommandLineKeys.pasteText("ls -la\nrm -rf x\n") == "ls -la")
        #expect(CommandLineKeys.pasteText("a\tb\u{1B}c") == "a b c")
        #expect(CommandLineKeys.pasteText("") == "")
        #expect(CommandLineText.placeholderPrompt(folder: "/Users/me/dev/project", home: "/Users/me") == "~/dev/project>")
        #expect(CommandLineText.placeholderPrompt(folder: "/Users/me", home: "/Users/me/") == "~>")
        #expect(CommandLineText.placeholderPrompt(folder: "/Users/meow", home: "/Users/me") == "/Users/meow>")
        #expect(CommandLineText.placeholderPrompt(folder: "/", home: "/Users/me") == "/>")
        #expect(CommandLineText.placeholderPrompt(folder: nil, home: "/Users/me") == ">")
        // 016 FR-008: shortened to the width, the last folder kept.
        let long = "/Users/me/dev/a-rather-long-folder/another-one/project"
        #expect(CommandLineText.placeholderPrompt(folder: long, home: "/Users/me", width: 80) ==
                "~/dev/a-rather-long-folder/another-one/project>")
        let short = CommandLineText.placeholderPrompt(folder: long, home: "/Users/me", width: 24)
        #expect(short == "~/dev/a-rather…/project>")
        #expect(short.count == 24)
        let tail = CommandLineText.placeholderPrompt(folder: "/x/" + String(repeating: "n", count: 30), home: "/Users/me", width: 12)
        #expect(tail == "…nnnnnnnnnn>" && tail.count == 12)
        #expect(CommandLineText.placeholderPrompt(folder: "/Users/me", home: "/Users/me", width: 10) == "~>")
        // Too narrow to shorten sensibly (no layout yet): unchanged.
        #expect(CommandLineText.placeholderPrompt(folder: long, home: "/Users/me", width: 0) ==
                "~/dev/a-rather-long-folder/another-one/project>")
        #expect(CommandLineText.placeholderPrompt(folder: long, home: "/Users/me", width: 7).hasSuffix("project>"))
        #expect(CommandLineText.paneFollowed(.left, folder: "/Users/me/Documents") == "Left pane: Documents")
        #expect(CommandLineText.paneFollowed(.right, folder: "/") == "Right pane: /")
        #expect(CommandLineText.inserted("'a b' ") == "Inserted 'a b'")
        #expect(CommandLineText.panelsMenuTitle == "Show/Hide Panels")
        #expect(CommandLineText.terminalRows(1) == "1 row" && CommandLineText.terminalRows(12) == "12 rows")
    }
}

/// 001 FR-L02: the command line keeps ← while it has text; an empty line leaves it to the list.
@Suite struct LeftArrowCommandLineTests {
    @Test func leftBelongsToALineWithText() {
        let left = KeyPress(keyCode: 123, characters: "\u{F702}", modifiers: [])
        guard case .send(let bytes, _) = CommandLineKeys.action(for: left, lineHasText: true) else {
            Issue.record("← with text should edit the line")
            return
        }
        #expect(bytes == [0x1B, 0x5B, 0x44])
        #expect(CommandLineKeys.action(for: left, lineHasText: false) == nil)
    }
}
