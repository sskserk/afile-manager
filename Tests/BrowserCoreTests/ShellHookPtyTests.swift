import Foundation
import Testing
@testable import BrowserCore
@testable import SSHTestSupport

/// 016: the zsh session hook on a real `/bin/zsh` in a pty. The shell gets a throwaway HOME (with a
/// tiny `.zshrc`) in a temp folder and `HISTFILE=/dev/null`, so the user's dotfiles, history and
/// session file are never read or written. The waits below belong to the test only: the app itself
/// has no timer and never polls.
@Suite(.serialized) struct ShellHookPtyTests {
    @Test func theFollowIsInvisibleKeepsTheLineAndTheNewestWins() throws {
        let tree = try TempTree()
        let a = try tree.folder("a dir")
        let b = try tree.folder("b 'q' dir")
        let c = try tree.folder("c")
        let shell = try PtyShell(tree: tree, start: a)
        defer { shell.stop() }
        let pipe = shell.integration.appending(path: ShellIntegration.followPipeName)

        // The hook announces the follow at its first prompt.
        #expect(shell.waitFor("\u{1B}]7701;follow=1\u{07}"))

        // Text on the line; two requests at once: the newest wins, and the line survives.
        shell.type("echo kept")
        #expect(shell.waitFor("echo kept"))
        var mark = shell.mark
        #expect(FollowChannel.send(ShellIntegration.followRequest(folder: tree.root.path)!, to: pipe))
        #expect(FollowChannel.send(ShellIntegration.followRequest(folder: b.path)!, to: pipe))
        #expect(shell.waitFor("\u{1B}]7;file://", after: mark))
        #expect(shell.waitFor("b 'q' dir> echo kept", after: mark))
        mark = shell.mark
        shell.type(" \"[$PWD]\"\r")
        #expect(shell.waitFor("kept [\(b.path)]", after: mark))
        #expect(!shell.text(after: mark).contains("cd "))

        // During a command nothing is applied; it is at the next prompt.
        mark = shell.mark
        shell.type("sleep 1; echo \"<$PWD>\"\r")
        #expect(shell.waitFor("\u{1B}]133;C", after: mark))
        #expect(FollowChannel.send(ShellIntegration.followRequest(folder: c.path)!, to: pipe))
        #expect(shell.waitFor("<\(b.path)>", after: mark))
        mark = shell.mark
        #expect(shell.waitFor("c> ", after: mark))
        shell.type("echo \"<$PWD>\"\r")
        #expect(shell.waitFor("<\(c.path)>", after: mark))

        // A folder that can't be entered: the shell stays, nothing is printed.
        mark = shell.mark
        #expect(FollowChannel.send(ShellIntegration.followRequest(folder: tree.root.path + "/missing")!, to: pipe))
        #expect(shell.waitFor("\u{1B}]7;file://", after: mark))
        shell.type("echo \"<$PWD>\"\r")
        #expect(shell.waitFor("<\(c.path)>", after: mark))
        #expect(!shell.text(after: mark).contains("no such file"))

        // No history entry for the follows; the pipe is the shell's, not its children's.
        mark = shell.mark
        shell.type("fc -ln 1 | tr '\\n' '|'; echo '#end'\r")
        #expect(shell.waitFor("#end\r\n", after: mark))
        let history = shell.text(after: mark)
        #expect(!history.contains("|cd") && !history.contains("__fm"))
        mark = shell.mark
        // `''` splits each marker, so only the output (not the echoed line) holds it whole.
        shell.type("[[ -e /dev/fd/$__fm_fd ]] && echo SHELL-''HAS; /bin/sh -c \"[ -e /dev/fd/$__fm_fd ] && echo CHILD-''HAS || echo CHILD-''NOT\"\r")
        #expect(shell.waitFor("CHILD-NOT", after: mark) || shell.waitFor("CHILD-HAS", after: mark, seconds: 0))
        let fds = shell.text(after: mark)
        #expect(fds.contains("SHELL-HAS") && fds.contains("CHILD-NOT") && !fds.contains("CHILD-HAS"))
    }

    @Test func bashGetsNoFollow() throws {
        let tree = try TempTree()
        let shell = try PtyShell(tree: tree, start: tree.root, path: "/bin/bash")
        defer { shell.stop() }
        #expect(shell.waitFor("\u{1B}]133;A"))
        shell.type("echo \"<$PWD>\" && cd / && echo '#end'\r")
        #expect(shell.waitFor("#end\r\n"))
        #expect(shell.waitFor("\u{1B}]7;file://"))
        #expect(!shell.text(after: 0).contains("7701"))
    }
}

/// A shell on a pty, started with the session hooks and a throwaway HOME inside `tree`.
private final class PtyShell {
    let integration: URL
    private let process = Process()
    private let master: Int32
    private var output = Data()

    init(tree: TempTree, start: URL, path: String = "/bin/zsh") throws {
        let home = try tree.folder("home")
        // The only "dotfile": a plain prompt (the folder's last name) and no history file.
        try Data("PS1='%1~> '\nHISTFILE=/dev/null\nSAVEHIST=0\n".utf8).write(to: home.appending(path: ".zshrc"))
        try Data("PS1='\\W> '\nHISTFILE=/dev/null\n".utf8).write(to: home.appending(path: ".bash_profile"))
        integration = try ShellIntegration.install(in: tree.root)
        let environment = ["HOME": home.path, "PATH": "/usr/bin:/bin", "HISTFILE": "/dev/null",
                           "USER": NSUserName(), "SHELL": path]
        let plan = ShellLaunch.plan(shell: path, integrationFolder: integration, environment: environment)
        var master: Int32 = 0
        var slave: Int32 = 0
        var size = winsize(ws_row: 24, ws_col: 200, ws_xpixel: 0, ws_ypixel: 0)
        guard openpty(&master, &slave, nil, nil, &size) == 0 else { throw CocoaError(.fileReadUnknown) }
        self.master = master
        let handle = FileHandle(fileDescriptor: slave, closeOnDealloc: true)
        process.executableURL = URL(filePath: path)
        process.arguments = plan.args.isEmpty ? ["-i"] : plan.args
        process.environment = Dictionary(uniqueKeysWithValues: plan.environment.map {
            let parts = $0.split(separator: "=", maxSplits: 1).map(String.init)
            return (parts[0], parts.count > 1 ? parts[1] : "")
        })
        process.currentDirectoryURL = start
        process.standardInput = handle
        process.standardOutput = handle
        process.standardError = handle
        try process.run()
        try handle.close()
    }

    var mark: Int { output.count }

    func type(_ text: String) {
        let bytes = Array(text.utf8)
        _ = bytes.withUnsafeBytes { write(master, $0.baseAddress, $0.count) }
    }

    func text(after offset: Int) -> String {
        String(decoding: output.suffix(from: min(offset, output.count)), as: UTF8.self)
    }

    /// Reads until `needle` appears after `offset`, for at most `seconds`.
    func waitFor(_ needle: String, after offset: Int = 0, seconds: Double = 8) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while true {
            if text(after: offset).contains(needle) { return true }
            let left = end.timeIntervalSinceNow
            guard left > 0 else { return false }
            var poller = pollfd(fd: master, events: Int16(POLLIN), revents: 0)
            guard poll(&poller, 1, Int32(left * 1000)) > 0 else { continue }
            var buffer = [UInt8](repeating: 0, count: 4096)
            let count = read(master, &buffer, buffer.count)
            guard count > 0 else { return text(after: offset).contains(needle) }
            output.append(contentsOf: buffer.prefix(count))
        }
    }

    /// An interactive shell ignores SIGTERM and may be blocked writing to the pty: hang up, then kill.
    func stop() {
        close(master)
        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        process.waitUntilExit()
        ShellIntegration.remove(integration)
    }
}
