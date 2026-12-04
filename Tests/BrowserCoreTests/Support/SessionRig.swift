import Foundation
import Testing
@testable import BrowserCore

// 030 FR-100: one real `SFTPSession` against a `LocalSSHServer`, wired the way `ConnectionManager` wires it (a run
// folder, the askpass socket routing to the session, the live process runner), with a throwaway HOME.

/// True for the first caller only.
final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if done { return false }
        done = true
        return true
    }
}

/// Waits for `body` at most `seconds`; nil when it took longer (the test then fails instead of hanging).
@MainActor
func within<T: Sendable>(_ seconds: Double, _ body: @escaping @MainActor () async -> T) async -> T? {
    let once = OnceFlag()
    return await withCheckedContinuation { (continuation: CheckedContinuation<T?, Never>) in
        Task { @MainActor in
            let value = await body()
            if once.claim() { continuation.resume(returning: value) }
        }
        Task {
            try? await Task.sleep(for: .seconds(seconds))
            if once.claim() { continuation.resume(returning: nil) }
        }
    }
}

/// Answers prompts from a script and records them.
@MainActor
final class AnswerScript: SessionPrompter {
    var asked: [(PromptKind, Int)] = []
    var answer: (PromptKind, Int) -> AskPassReply

    init(_ answer: @escaping (PromptKind, Int) -> AskPassReply = { _, _ in .cancel }) {
        self.answer = answer
    }

    func answer(_ prompt: PromptKind, attempt: Int, reply: @escaping @MainActor (AskPassReply) -> Void) {
        asked.append((prompt, attempt))
        reply(answer(prompt, attempt))
    }

    var kinds: [String] { asked.map(\.0.family) }
}

@MainActor
final class SessionRig {
    let server: LocalSSHServer
    /// Short private folder: run folder (sockets), HOME.
    let folder: String
    let home: String
    let knownHosts: String
    let paths: SessionPaths
    let session: SFTPSession
    private var askPass: AskPassServer?

    /// `trustHost`: the throwaway known_hosts already trusts the server. `askPassExecutable`: default the built app.
    init(server: LocalSSHServer, connection: Connection? = nil, trustHost: Bool = true,
         askPassExecutable: String? = nil) throws {
        self.server = server
        folder = LocalSSHServer.canonical(NSTemporaryDirectory()) + "/afr-" + LocalSSHServer.randomTag(6)
        home = folder + "/home"
        knownHosts = home + "/.ssh/known_hosts"
        try FileManager.default.createDirectory(atPath: home + "/.ssh", withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        chmod(folder, 0o700)
        if trustHost { try (server.knownHostsLine + "\n").write(toFile: knownHosts, atomically: true, encoding: .utf8) }
        paths = try SessionPaths(runFolder: folder, tag: LocalSSHServer.randomTag(6), askPassSocket: folder + "/a-sock")
        session = SFTPSession(connection: connection ?? server.connection(), paths: paths,
                              askPassExecutable: askPassExecutable ?? LocalSSHServer.appExecutable ?? "/usr/bin/false",
                              runner: LiveProcessRunner(), watcher: LiveFileAppearanceWatcher(),
                              environment: LocalSSHServer.clientEnvironment(home: home), home: home)
        weak let weakSession = session
        askPass = try AskPassServer(socketPath: paths.askPassSocket) { request, reply in
            weakSession?.handle(request, reply: reply) ?? false
        }
    }

    /// Connects (bounded); records a failure and throws when it timed out.
    @discardableResult
    func connect(_ prompter: SessionPrompter = AnswerScript(), seconds: Double = 20) async throws
        -> Result<ConnectResult, RemoteError> {
        let session = self.session
        guard let result = await within(seconds, { await session.connect(prompter: prompter) }) else {
            let alive = LocalSSHServer.processes(containing: folder).map { "\($0.pid) \($0.ppid) \($0.command)" }
            Issue.record("connect did not finish within \(seconds) s; state \(session.state)\nprocesses:\n\(alive.joined(separator: "\n"))")
            throw CancellationError()
        }
        return result
    }

    /// Connects and expects success.
    @discardableResult
    func connected(_ prompter: SessionPrompter = AnswerScript()) async throws -> ConnectResult {
        let result = try await connect(prompter)
        switch result {
        case .success(let connected): return connected
        case .failure(let error):
            Issue.record("connect failed: \(error)\nsshd log:\n\(server.logText.suffix(2000))")
            throw error
        }
    }

    /// Lists a folder (bounded).
    func list(_ path: String, seconds: Double = 30) async throws -> Result<SFTPListing, RemoteError> {
        let session = self.session
        guard let result = await within(seconds, { await session.list(path) }) else {
            Issue.record("listing \(path) did not finish within \(seconds) s")
            throw CancellationError()
        }
        return result
    }

    /// Runs a script (bounded).
    func run(_ commands: [SFTPCommand], path: String? = nil, seconds: Double = 30) async throws
        -> Result<[String], RemoteError> {
        let session = self.session
        let result: Result<[String], RemoteError>? = await within(seconds) {
            await withCheckedContinuation { continuation in
                session.run(commands, path: path) { continuation.resume(returning: $0) }
            }
        }
        guard let result else {
            Issue.record("script did not finish within \(seconds) s")
            throw CancellationError()
        }
        return result
    }

    /// The names of a listing, sorted.
    func names(_ path: String) async throws -> [String] {
        try await list(path).get().entries.map(\.name).sorted()
    }

    /// The `ssh` processes of this rig still alive (its control socket in their command line).
    var liveProcesses: [LocalSSHServer.ProcessRow] { LocalSSHServer.processes(containing: paths.controlSocket) }

    func close() {
        session.disconnect()
        askPass?.close()
        askPass = nil
        try? FileManager.default.removeItem(atPath: folder)
    }
}

/// Waits (bounded, event-driven) until `session` reaches a state matching `match`.
@MainActor
func waitForState(_ session: SFTPSession, seconds: Double = 20, _ match: @escaping (ConnectionState) -> Bool) async -> Bool {
    if match(session.state) { return true }
    let previous = session.onStateChange
    defer { session.onStateChange = previous }
    let result: Bool? = await within(seconds) {
        await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            if match(session.state) { return continuation.resume(returning: true) }
            var resumed = false
            session.onStateChange = { state in
                previous?(state)
                if !resumed, match(state) {
                    resumed = true
                    continuation.resume(returning: true)
                }
            }
        }
    }
    return result ?? false
}

/// Waits (bounded) for every process in `pids` to end, by waiting on kqueue process-exit events.
func waitForExit(_ pids: [Int32], seconds: Double = 10) -> Bool {
    let queue = kqueue()
    guard queue >= 0 else { return false }
    defer { close(queue) }
    var pending = Set<Int32>()
    for pid in pids {
        var event = kevent(ident: UInt(pid), filter: Int16(EVFILT_PROC), flags: UInt16(EV_ADD | EV_ONESHOT),
                           fflags: NOTE_EXIT, data: 0, udata: nil)
        if kevent(queue, &event, 1, nil, 0, nil) == 0 { pending.insert(pid) }
    }
    let deadline = Date().addingTimeInterval(seconds)
    while !pending.isEmpty {
        let left = deadline.timeIntervalSinceNow
        guard left > 0 else { return false }
        var timeout = timespec(tv_sec: Int(left), tv_nsec: Int((left - floor(left)) * 1e9))
        var out = kevent()
        let count = kevent(queue, nil, 0, &out, 1, &timeout)
        if count > 0 { pending.remove(Int32(out.ident)) } else if count == 0 { return false }
    }
    return true
}
