import Foundation
import Testing
@testable import BrowserCore
@testable import SSHTestSupport

// 030 T124 (FR-100): drops, reconnects, concurrency and cleanup against a real server.

@Suite("SFTP real server: lifecycle") @MainActor
struct SFTPServerLifecycleTests {
    @Test func serverStopMidSessionIsALostConnectionThenReconnectWorks() async throws {
        let server = try await LocalSSHServer.startOrSkip()
        defer { server.stop() }
        let folder = try server.makeFolder("drop")
        try server.seed(folder, ["a.txt": .file("a")])
        let rig = try SessionRig(server: server)
        defer { rig.close() }
        try await rig.connected()
        var disconnects: [RemoteError] = []
        rig.session.onDisconnect = { disconnects.append($0) }
        let masters = rig.liveProcesses.map(\.pid)
        #expect(!masters.isEmpty)

        server.stop()
        let dropped = await waitForState(rig.session) { if case .disconnected = $0 { true } else { false } }
        #expect(dropped, "state \(rig.session.state)")
        #expect(disconnects == [.connectionLost])
        #expect(waitForExit(masters))
        #expect(!FileManager.default.fileExists(atPath: rig.paths.controlSocket))
        // Work asked for now fails at once.
        #expect(try await rig.list(folder) == .failure(.connectionLost))

        try await server.restart()
        let again = try await rig.connected()
        #expect(again.home == LocalSSHServer.canonical(SSHCommandLine.userHome))
        #expect(try await rig.names(folder) == ["a.txt"])
    }

    @Test func serverStopDuringAListingEndsIt() async throws {
        let server = try await LocalSSHServer.startOrSkip()
        defer { server.stop() }
        let folder = try server.makeFolder("dropwhile")
        await server.makeFiles(folder, count: 4000) { "f\($0)" }
        let rig = try SessionRig(server: server)
        defer { rig.close() }
        try await rig.connected()
        let session = rig.session
        var results: [Result<SFTPListing, RemoteError>] = []
        for _ in 0..<6 { session.listing(folder) { results.append($0) } }
        server.stop()
        let ended = await within(20) {
            while results.count < 6 { await Task.yield(); try? await Task.sleep(for: .milliseconds(20)) }
            return true
        }
        #expect(ended == true, "\(results.count) of 6 listings ended")
        #expect(results.allSatisfy { if case .failure = $0 { true } else { $0.isSuccessWith4000 } })
    }

    @Test func refusedWhileTheServerIsDown() async throws {
        let server = try await LocalSSHServer.startOrSkip()
        defer { server.stop() }
        server.stop()
        let rig = try SessionRig(server: server)
        defer { rig.close() }
        let started = ContinuousClock.now
        #expect(try await rig.connect() == .failure(.refused))
        // 7 s, not 5: a refused connect is quick, but a full parallel `swift test` can add seconds (031 follow-up).
        #expect(ContinuousClock.now - started < .seconds(7))
    }

    @Test func manyListingsAtOnceOverOneMaster() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        let folder = try server.makeFolder("many")
        var expected: [String: [String]] = [:]
        for index in 0..<10 {
            let names = (0...index).map { "f\($0)" }
            try server.seed(folder, Dictionary(uniqueKeysWithValues: names.map { ("d\(index)/" + $0, SeedItem.file("x")) }))
            expected["d\(index)"] = names.sorted()
        }
        let rig = try SessionRig(server: server)
        defer { rig.close() }
        try await rig.connected()
        let session = rig.session
        var results: [String: Result<SFTPListing, RemoteError>] = [:]
        var peak = 0
        for index in 0..<10 {
            session.listing(folder + "/d\(index)") { results["d\(index)"] = $0 }
            peak = max(peak, session.runningCount)
        }
        #expect(peak <= SFTPSession.maxClients)
        #expect(session.queuedCount == 10 - SFTPSession.maxClients)
        let done = await within(30) {
            while results.count < 10 { try? await Task.sleep(for: .milliseconds(20)) }
            return true
        }
        #expect(done == true)
        for (name, names) in expected {
            #expect((try? results[name]?.get())?.entries.map(\.name).sorted() == names, "\(name)")
        }
        // One master only.
        #expect(rig.liveProcesses.filter { $0.command.contains(" -M ") }.count == 1)
    }

    @Test func stopOneListingLeavesTheOthers() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        let folder = try server.makeFolder("stop")
        try server.seed(folder, ["a": .file("a")])
        let rig = try SessionRig(server: server)
        defer { rig.close() }
        try await rig.connected()
        var first: Result<SFTPListing, RemoteError>?
        let operation = rig.session.listing(folder) { first = $0 }
        operation.cancel()
        #expect(first == .failure(.cancelled))
        #expect(try await rig.names(folder) == ["a"])
        #expect(rig.session.state.isConnected)
    }

    @Test func disconnectLeavesNoProcessAndNoSocket() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        let rig = try SessionRig(server: server)
        defer { rig.close() }
        try await rig.connected()
        let pids = rig.liveProcesses.map(\.pid)
        #expect(pids.count == 1, "\(rig.liveProcesses)")
        let user = UserToken()
        rig.session.retain(user)
        rig.session.release(user) // the last user gone: the master ends
        #expect(rig.session.state == .notConnected)
        #expect(waitForExit(pids))
        #expect(rig.liveProcesses.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: rig.paths.controlSocket))
        // And it connects again.
        try await rig.connected()
        #expect(try await rig.names(try server.makeFolder("again")) == [])
    }

    @Test func socketPathsFitTheRealLimit() async throws {
        // The longest run folder the app accepts still works with the real ssh (its bind adds 17 bytes).
        let server = try await LocalSSHServer.sharedOrSkip()
        let base = "/private/tmp/afm-" + LocalSSHServer.randomTag(4)
        let padding = SessionPaths.maxControlSocketBytes - base.utf8.count - "/x/c-XXXXXX".utf8.count
        let folder = base + "/" + String(repeating: "p", count: padding) + "x"
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(atPath: base) }
        let paths = try SessionPaths(runFolder: folder, tag: "ABCDEF", askPassSocket: folder + "/a")
        #expect(paths.controlSocket.utf8.count == SessionPaths.maxControlSocketBytes)
        #expect(throws: SessionPathError.self) {
            try SessionPaths(runFolder: folder + "y", tag: "ABCDEF", askPassSocket: folder + "/a")
        }
        let home = base + "/home"
        try FileManager.default.createDirectory(atPath: home + "/.ssh", withIntermediateDirectories: true)
        try (server.knownHostsLine + "\n").write(toFile: home + "/.ssh/known_hosts", atomically: true, encoding: .utf8)
        let session = SFTPSession(connection: server.connection(), paths: paths, askPassExecutable: "/usr/bin/false",
                                  runner: LiveProcessRunner(), watcher: LiveFileAppearanceWatcher(),
                                  environment: LocalSSHServer.clientEnvironment(home: home), home: home)
        defer { session.disconnect() }
        let result = await within(20) { await session.connect(prompter: AnswerScript()) }
        guard case .success? = result else {
            Issue.record("connect with a control socket of \(paths.controlSocket.utf8.count) bytes: \(String(describing: result))")
            return
        }
        let pids = LocalSSHServer.processes(containing: paths.controlSocket).map(\.pid)
        #expect(pids.count == 1)
        session.disconnect()
        #expect(waitForExit(pids), "\(LocalSSHServer.processes(containing: paths.controlSocket).map(\.command))")
        // The app's own run folder choice never exceeds it.
        let chosen = SessionPaths.runFolder(tmp: NSTemporaryDirectory(), random: "abcdefgh", uid: getuid())
        #expect(chosen.utf8.count + "/c-XXXXXX".utf8.count <= SessionPaths.maxControlSocketBytes)
        let sandboxed = SessionPaths.runFolder(tmp: "/Users/someone/Library/Containers/com.example.afilemanager/Data/tmp/",
                                               random: "abcdefgh", uid: 501)
        #expect(sandboxed == "/private/tmp/afm-501-abcdefgh")
    }
}

private extension Result where Success == SFTPListing, Failure == RemoteError {
    var isSuccessWith4000: Bool { (try? get())?.entries.count == 4000 }
}
