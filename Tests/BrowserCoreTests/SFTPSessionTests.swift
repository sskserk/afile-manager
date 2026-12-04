import Foundation
import Testing
@testable import BrowserCore

// 030 T017: the session state machine with a fake process runner: no process, no network.

@MainActor
final class FakeProcess: RunningProcess {
    let invocation: SSHInvocation
    let stdin: Data?
    let onLine: @MainActor (String) -> Void
    let onExitCallback: @MainActor (ProcessExit) -> Void
    let pid: Int32
    var cancelled = false
    var terminated = false
    var exited = false

    init(invocation: SSHInvocation, stdin: Data?, pid: Int32, onLine: @escaping @MainActor (String) -> Void,
         onExit: @escaping @MainActor (ProcessExit) -> Void) {
        self.invocation = invocation
        self.stdin = stdin
        self.pid = pid
        self.onLine = onLine
        self.onExitCallback = onExit
    }

    var script: String { stdin.map { String(decoding: $0, as: UTF8.self) } ?? "" }
    var isMaster: Bool { invocation.arguments.starts(with: ["-M"]) }
    var isResolve: Bool { invocation.arguments.first == "-G" }
    var isCheck: Bool { invocation.arguments.contains("check") }
    var isClient: Bool { invocation.executable == SSHCommandLine.sftp }

    func cancel() { cancelled = true }
    func terminate() { terminated = true }

    /// Prints lines then exits, as a process would (later, on the main actor).
    func finish(_ lines: [String] = [], status: Int32 = 0, stderr: String = "") {
        guard !exited else { return }
        exited = true
        for line in lines { onLine(line) }
        onExitCallback(ProcessExit(status: status, stderr: stderr))
    }
}

@MainActor
final class FakeRunner: ProcessRunner {
    var started: [FakeProcess] = []
    /// Answers a process when it starts (after the caller got its handle). Nil: the test drives it.
    var respond: ((FakeProcess) -> Void)?

    func start(_ invocation: SSHInvocation, stdin: Data?, onStdoutLine: @escaping @MainActor (String) -> Void,
               onExit: @escaping @MainActor (ProcessExit) -> Void) -> RunningProcess {
        let process = FakeProcess(invocation: invocation, stdin: stdin, pid: Int32(1000 + started.count),
                                  onLine: onStdoutLine, onExit: onExit)
        started.append(process)
        if let respond { DispatchQueue.main.async { MainActor.assumeIsolated { respond(process) } } }
        return process
    }

    var masters: [FakeProcess] { started.filter(\.isMaster) }
    var clients: [FakeProcess] { started.filter(\.isClient) }
}

@MainActor
final class FakeWatcher: FileAppearanceWatcher {
    final class Watch: Cancellable {
        var cancelled = false
        func cancel() { cancelled = true }
    }
    var pending: [(file: String, onAppear: @MainActor () -> Void, watch: Watch)] = []

    func watch(folder: String, file: String, onAppear: @escaping @MainActor () -> Void) -> Cancellable {
        let watch = Watch()
        pending.append((file, onAppear, watch))
        return watch
    }

    /// The control socket appeared.
    func fire() {
        let all = pending
        pending = []
        for item in all where !item.watch.cancelled { item.onAppear() }
    }
}

@MainActor
final class ScriptedPrompter: SessionPrompter {
    var asked: [(PromptKind, Int)] = []
    var answers: [AskPassReply] = []

    func answer(_ prompt: PromptKind, attempt: Int, reply: @escaping @MainActor (AskPassReply) -> Void) {
        asked.append((prompt, attempt))
        reply(answers.isEmpty ? .cancel : answers.removeFirst())
    }
}

@MainActor
@Suite(.serialized) struct SFTPSessionTests {
    static let paths = try! SessionPaths(runFolder: "/tmp/afm-test0000", tag: "AAAAAA", askPassSocket: "/tmp/afm-test0000/a-B")

    func settle() async {
        for _ in 0..<30 { await Task.yield() }
    }

    func makeSession(_ connection: Connection = Connection(name: "prod", host: "prod.example.com", user: "deploy",
                                                            auth: .password(storage: .keychain)),
                     runner: FakeRunner, watcher: FakeWatcher) -> SFTPSession {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return SFTPSession(connection: connection, paths: Self.paths, askPassExecutable: "/app/FileManager", runner: runner,
                           watcher: watcher, environment: ["HOME": "/Users/u"],
                           now: { Date(timeIntervalSince1970: 1_796_000_000) }, calendar: calendar,
                           makeToken: { "token-1" })
    }

    /// Resolve succeeds, check succeeds, the start script prints `startLines`.
    func standardRunner(startLines: [String] = ["sftp> pwd", "Remote working directory: /home/deploy", "sftp> version",
                                                "SFTP protocol version 3"]) -> FakeRunner {
        let runner = FakeRunner()
        runner.respond = { process in
            if process.isResolve { process.finish(["user deploy", "port 22"]) }
            if process.isCheck { process.finish() }
            if process.isClient, process.script.hasPrefix("pwd") { process.finish(startLines) }
        }
        return runner
    }

    func connected(_ session: SFTPSession, _ runner: FakeRunner, _ watcher: FakeWatcher,
                   prompter: ScriptedPrompter = ScriptedPrompter()) async -> Result<ConnectResult, RemoteError> {
        let task = Task { await session.connect(prompter: prompter) }
        await settle()
        watcher.fire()
        await settle()
        return await task.value
    }

    @Test func connectStateSequence() async throws {
        let runner = standardRunner(startLines: ["sftp> pwd", "Remote working directory: /home/deploy", "sftp> version",
                                                 "SFTP protocol version 3", "posix-rename@openssh.com", "hardlink@openssh.com"])
        let watcher = FakeWatcher()
        let session = makeSession(runner: runner, watcher: watcher)
        var states: [ConnectionState] = []
        session.onStateChange = { states.append($0) }
        let result = await connected(session, runner, watcher)
        #expect(try result.get() == ConnectResult(home: "/home/deploy", start: "/home/deploy", startFolderMissing: nil))
        let capabilities = ServerCapabilities(posixRename: true, hardlink: true, copyData: false)
        #expect(states == [.connecting(.resolving), .connecting(.signingIn), .connecting(.starting),
                           .connected(home: "/home/deploy", capabilities: capabilities)])
        #expect(session.resolved?.user == "deploy")
        #expect(session.askPassToken == nil)
        // The master carries the token in its environment only.
        let master = try #require(runner.masters.first)
        #expect(master.invocation.environment["AFM_ASKPASS_TOKEN"] == "token-1")
        #expect(!master.invocation.arguments.contains("token-1"))
        // Connecting again while connected: same result, no new process.
        let count = runner.started.count
        #expect(try await session.connect(prompter: ScriptedPrompter()).get().home == "/home/deploy")
        #expect(runner.started.count == count)
    }

    @Test func promptsReachThePrompterWithAttempts() async throws {
        let runner = standardRunner()
        let watcher = FakeWatcher()
        let session = makeSession(runner: runner, watcher: watcher)
        let prompter = ScriptedPrompter()
        prompter.answers = [.answer(Data("one".utf8)), .answer(Data("two".utf8))]
        let task = Task { await session.connect(prompter: prompter) }
        await settle()
        #expect(session.state == .connecting(.signingIn))
        var replies: [AskPassReply] = []
        let request = AskPassRequest(token: "token-1", prompt: "deploy@prod.example.com's password: ", kind: "")
        #expect(session.handle(request) { replies.append($0) })
        #expect(session.handle(request) { replies.append($0) })
        // A stale token is dropped.
        #expect(!session.handle(AskPassRequest(token: "other", prompt: "x", kind: "")) { _ in })
        #expect(prompter.asked.map(\.1) == [1, 2])
        #expect(prompter.asked.first?.0 == .password(user: "deploy", host: "prod.example.com"))
        #expect(replies == [.answer(Data("one".utf8)), .answer(Data("two".utf8))])
        #expect(session.state == .connecting(.signingIn))
        watcher.fire()
        await settle()
        #expect(try await task.value.get().home == "/home/deploy")
        // After connecting the token is dead.
        #expect(!session.handle(request) { _ in })
    }

    @Test func cancelledPromptEndsAsCancelled() async throws {
        let runner = standardRunner()
        let watcher = FakeWatcher()
        let session = makeSession(runner: runner, watcher: watcher)
        let prompter = ScriptedPrompter()
        let task = Task { await session.connect(prompter: prompter) }
        await settle()
        var reply: AskPassReply?
        _ = session.handle(AskPassRequest(token: "token-1", prompt: "The authenticity of host 'h (1.2.3.4)' can't be established.\nED25519 key fingerprint is SHA256:x.", kind: "confirm")) { reply = $0 }
        #expect(reply == .cancel)
        let master = try #require(runner.masters.first)
        #expect(master.terminated)
        master.finish(status: 255, stderr: "Host key verification failed.")
        #expect(await task.value == .failure(.cancelled))
        #expect(session.state == .notConnected)
    }

    @Test func masterExitDuringSignInFails() async throws {
        let runner = standardRunner()
        let watcher = FakeWatcher()
        let session = makeSession(runner: runner, watcher: watcher)
        let task = Task { await session.connect(prompter: ScriptedPrompter()) }
        await settle()
        try #require(runner.masters.first).finish(status: 255, stderr: "deploy@h: Permission denied (publickey,password).")
        #expect(await task.value == .failure(.signInRefused))
        #expect(session.state == .failed(.signInRefused))
        // A later socket event is ignored.
        watcher.fire()
        #expect(session.state == .failed(.signInRefused))
    }

    @Test func resolveFailureFails() async {
        let runner = FakeRunner()
        runner.respond = { process in
            if process.isResolve { process.finish(status: 255, stderr: "ssh: Could not resolve hostname x: unknown") }
        }
        let session = makeSession(runner: runner, watcher: FakeWatcher())
        #expect(await session.connect(prompter: ScriptedPrompter()) == .failure(.unknownHost))
        #expect(runner.masters.isEmpty)
    }

    @Test func masterExitWhileConnectedDisconnectsEveryUser() async throws {
        let runner = standardRunner()
        let watcher = FakeWatcher()
        let session = makeSession(runner: runner, watcher: watcher)
        _ = await connected(session, runner, watcher)
        session.retain(UserToken("tab-1"))
        session.retain(UserToken("tab-2"))
        var lost: RemoteError?
        session.onDisconnect = { lost = $0 }
        var opResult: Result<[String], RemoteError>?
        session.run([.ls(nil)]) { opResult = $0 }
        try #require(runner.masters.first).finish(status: 255, stderr: "Timeout, server prod.example.com not responding.")
        #expect(session.state == .disconnected(.connectionLost))
        #expect(lost == .connectionLost)
        #expect(opResult == .failure(.connectionLost))
        // New work fails at once with the reason.
        var later: Result<[String], RemoteError>?
        session.run([.pwd]) { later = $0 }
        #expect(later == .failure(.connectionLost))
    }

    @Test func lastReleaseEndsTheMaster() async throws {
        let runner = standardRunner()
        let watcher = FakeWatcher()
        let session = makeSession(runner: runner, watcher: watcher)
        _ = await connected(session, runner, watcher)
        let master = try #require(runner.masters.first)
        session.retain(UserToken("a"))
        session.retain(UserToken("b"))
        session.release(UserToken("a"))
        #expect(!master.terminated)
        session.release(UserToken("unknown"))
        #expect(!master.terminated)
        session.release(UserToken("b"))
        #expect(master.terminated)
        #expect(session.state == .notConnected)
        // Its late exit doesn't turn into a disconnect.
        master.finish(status: 255)
        #expect(session.state == .notConnected)
    }

    @Test func aFifthClientWaitsAndCancelEndsOnlyItsOwn() async throws {
        let runner = standardRunner()
        let watcher = FakeWatcher()
        let session = makeSession(runner: runner, watcher: watcher)
        _ = await connected(session, runner, watcher)
        let before = runner.clients.count
        var results: [Int: Result<[String], RemoteError>] = [:]
        var operations: [SFTPOperation] = []
        for index in 0..<5 {
            operations.append(session.run([.ls("/x\(index)")]) { results[index] = $0 })
        }
        #expect(session.runningCount == 4)
        #expect(session.queuedCount == 1)
        #expect(runner.clients.count == before + 4)
        operations[1].cancel()
        let second = runner.clients[before + 1]
        #expect(second.cancelled)
        #expect(runner.clients[before].cancelled == false)
        #expect(results[1] == .failure(.cancelled))
        // Its process ending frees the slot for the fifth.
        second.finish(status: 143)
        #expect(session.runningCount == 4)
        #expect(session.queuedCount == 0)
        #expect(runner.clients.count == before + 5)
        runner.clients[before].finish(["sftp> ls -lnaf \"/x0\""])
        #expect(results[0] == .success(["sftp> ls -lnaf \"/x0\""]))
        // A queued operation can be cancelled without a process.
        for index in 5..<9 { _ = session.run([.pwd]) { results[index] = $0 } }
        let waiting = session.run([.pwd]) { results[99] = $0 }
        #expect(session.queuedCount >= 1)
        waiting.cancel()
        #expect(results[99] == .failure(.cancelled))
    }

    @Test func listingParsesAndErrorsCarryThePath() async throws {
        let runner = standardRunner()
        let watcher = FakeWatcher()
        let session = makeSession(runner: runner, watcher: watcher)
        _ = await connected(session, runner, watcher)
        runner.respond = { process in
            guard process.isClient else { return }
            if process.script.contains("/srv/site") {
                process.finish(["sftp> cd \"/srv/site\"", "sftp> ls -lnaf",
                                "drwxr-xr-x    ? 0 0 4096 Dec  1 14:03 assets",
                                "-rw-r--r--    ? 0 0 12 Dec  1 14:03 index.html"])
            } else {
                process.finish(["sftp> cd \"/nope\""], status: 1, stderr: "Couldn't stat remote file: No such file or directory")
            }
        }
        let listing = try await session.list("/srv/site").get()
        #expect(listing.entries.map(\.name) == ["assets", "index.html"])
        #expect(RemoteURL.ref(of: listing.entries[1].url)?.path == "/srv/site/index.html")
        #expect(await session.list("/nope") == .failure(.notFound("/nope")))
        #expect(runner.clients.last?.script == "cd /nope\nls -lnaf\n")
    }

    @Test func startFolderFoundOrMissing() async throws {
        let found = standardRunner(startLines: ["sftp> pwd", "Remote working directory: /home/deploy", "sftp> -cd \"site\"",
                                                "sftp> pwd", "Remote working directory: /home/deploy/site", "sftp> version"])
        let watcher = FakeWatcher()
        var connection = Connection(name: "prod", host: "h", auth: .agent, startFolder: "~/site")
        let session = makeSession(connection, runner: found, watcher: watcher)
        #expect(try await connected(session, found, watcher).get()
            == ConnectResult(home: "/home/deploy", start: "/home/deploy/site", startFolderMissing: nil))
        #expect(found.clients.first?.script == "pwd\n-cd site\npwd\nversion\n")

        let missing = standardRunner(startLines: ["sftp> pwd", "Remote working directory: /home/deploy",
                                                  "sftp> -cd \"/missing\"", "sftp> pwd",
                                                  "Remote working directory: /home/deploy", "sftp> version"])
        connection.startFolder = "/missing"
        let other = makeSession(connection, runner: missing, watcher: watcher)
        #expect(try await connected(other, missing, watcher).get()
            == ConnectResult(home: "/home/deploy", start: "/home/deploy", startFolderMissing: "/missing"))
    }

    @Test func noWorkingDirectoryMeansNoSFTP() async {
        let runner = standardRunner(startLines: [])
        runner.respond = { process in
            if process.isResolve { process.finish() }
            if process.isCheck { process.finish() }
            if process.isClient { process.finish(status: 255, stderr: "subsystem request failed on channel 0") }
        }
        let watcher = FakeWatcher()
        let session = makeSession(runner: runner, watcher: watcher)
        #expect(await connected(session, runner, watcher) == .failure(.noSFTP))
        #expect(runner.masters.first?.terminated == true)
    }

    @Test func disconnectDuringConnectCancels() async throws {
        let runner = standardRunner()
        let watcher = FakeWatcher()
        let session = makeSession(runner: runner, watcher: watcher)
        let task = Task { await session.connect(prompter: ScriptedPrompter()) }
        await settle()
        session.disconnect()
        #expect(await task.value == .failure(.cancelled))
        #expect(runner.masters.first?.terminated == true)
        #expect(session.state == .notConnected)
    }
}
