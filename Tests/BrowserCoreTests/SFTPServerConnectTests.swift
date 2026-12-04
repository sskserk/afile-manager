import Foundation
import Testing
@testable import BrowserCore
@testable import SSHTestSupport

// 030 T120 (FR-100): connecting to a real local sshd: the master, its control socket, host keys.

@Suite("SFTP real server: connect") @MainActor
struct SFTPServerConnectTests {
    @Test func connectsWithAKeyAndFindsHome() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        let rig = try SessionRig(server: server)
        defer { rig.close() }
        let started = ContinuousClock.now
        let connected = try await rig.connected()
        let took = ContinuousClock.now - started
        #expect(connected.home == LocalSSHServer.canonical(SSHCommandLine.userHome))
        #expect(connected.start == connected.home)
        #expect(connected.startFolderMissing == nil)
        #expect(rig.session.state.isConnected)
        #expect(rig.session.askPassToken == nil)
        // The control socket is a socket, in the run folder, owned by the user.
        var info = stat()
        #expect(lstat(rig.paths.controlSocket, &info) == 0)
        #expect(info.st_mode & S_IFMT == S_IFSOCK)
        // Not stuck behind ConnectTimeout (10 s) and its fallbacks: well under the rig's 20 s bound even when a full
        // parallel `swift test` loads the machine (a real hang fails in `rig.connected()` first).
        #expect(took < .seconds(18), "connect took \(took)")
        // `ssh -G` ran: the resolved user is the server's user.
        #expect(rig.session.resolved?.user == server.user)
    }

    @Test func startFolderIsUsedOrReportedMissing() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        let folder = try server.makeFolder("start")
        let rig = try SessionRig(server: server, connection: server.connection(startFolder: folder))
        defer { rig.close() }
        let connected = try await rig.connected()
        #expect(connected.start == folder)
        #expect(connected.startFolderMissing == nil)

        let missing = folder + "/nope"
        let other = try SessionRig(server: server, connection: server.connection(startFolder: missing))
        defer { other.close() }
        let result = try await other.connected()
        #expect(result.start == result.home)
        #expect(result.startFolderMissing == missing)
    }

    @Test func unknownHostKeyTrustedIsWrittenToThePrivateFileOnly() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        _ = try LocalSSHServer.appExecutableOrSkip()
        let rig = try SessionRig(server: server, trustHost: false)
        defer { rig.close() }
        let prompter = AnswerScript { kind, _ in
            if case .hostKey = kind { return .answer(Data("yes".utf8)) }
            return .cancel
        }
        _ = try await rig.connected(prompter)
        #expect(prompter.kinds == ["hostKey"])
        guard case .hostKey(let question)? = prompter.asked.first?.0 else {
            Issue.record("no host key question: \(prompter.asked)")
            return
        }
        #expect(question.host == "127.0.0.1")
        #expect(question.port == server.port)
        #expect(question.keyType == "ED25519")
        #expect(question.fingerprint.hasPrefix("SHA256:"))
        #expect(question.fingerprint == KnownHosts.fingerprint(ofLine: server.knownHostsLine))
        // ssh wrote the accepted key to the private file (first in UserKnownHostsFile), not HOME's.
        let privateText = (try? String(contentsOfFile: rig.paths.knownHostsFile, encoding: .utf8)) ?? ""
        #expect(privateText.contains(server.hostKeyPublic.split(separator: " ")[1]))
        #expect(!FileManager.default.fileExists(atPath: rig.knownHosts))
    }

    @Test func unknownHostKeyRejectedDoesNotConnect() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        _ = try LocalSSHServer.appExecutableOrSkip()
        let rig = try SessionRig(server: server, trustHost: false)
        defer { rig.close() }
        let prompter = AnswerScript { _, _ in .cancel }
        let result = try await rig.connect(prompter)
        #expect(prompter.kinds == ["hostKey"], "\(prompter.asked)")
        #expect(result == .failure(.cancelled))
        #expect(!rig.session.state.isConnected)
        #expect(!FileManager.default.fileExists(atPath: rig.paths.controlSocket))
        let privateText = (try? String(contentsOfFile: rig.paths.knownHostsFile, encoding: .utf8)) ?? ""
        #expect(privateText.isEmpty)
        #expect(rig.liveProcesses.isEmpty)
    }

    @Test func changedHostKeyIsRefusedWithoutAQuestion() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        let rig = try SessionRig(server: server, trustHost: false)
        defer { rig.close() }
        // known_hosts holds another key for this host and port.
        let other = rig.folder + "/other_key"
        try LocalSSHServer.runTool("/usr/bin/ssh-keygen", ["-q", "-t", "ed25519", "-N", "", "-f", other])
        let otherPublic = try String(contentsOfFile: other + ".pub", encoding: .utf8).split(separator: " ").prefix(2)
            .joined(separator: " ")
        try "[127.0.0.1]:\(server.port) \(otherPublic)\n".write(toFile: rig.knownHosts, atomically: true, encoding: .utf8)
        let prompter = AnswerScript { _, _ in .answer(Data("yes".utf8)) }
        let result = try await rig.connect(prompter)
        #expect(prompter.asked.isEmpty)
        guard case .failure(.hostKeyChanged(let change)) = result else {
            Issue.record("expected hostKeyChanged, got \(result)")
            return
        }
        #expect(change.file == rig.knownHosts)
        #expect(change.line == 1)
        #expect(change.fingerprint == KnownHosts.fingerprint(ofLine: server.knownHostsLine))
        #expect(rig.liveProcesses.isEmpty)
    }

    @Test func wrongKeyIsSignInRefused() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        let rig = try SessionRig(server: server)
        defer { rig.close() }
        let stranger = rig.folder + "/stranger"
        try LocalSSHServer.runTool("/usr/bin/ssh-keygen", ["-q", "-t", "ed25519", "-N", "", "-f", stranger])
        rig.session.update(server.connection(key: stranger).withID(rig.session.connection.id))
        let result = try await rig.connect()
        #expect(result == .failure(.signInRefused))
    }

    @Test func refusedPortFailsFast() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        var connection = server.connection()
        connection.port = 1 // nothing listens there
        let rig = try SessionRig(server: server, connection: connection)
        defer { rig.close() }
        let result = try await rig.connect()
        #expect(result == .failure(.refused))
    }

    @Test func connectingTwiceSharesOneMaster() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        let rig = try SessionRig(server: server)
        defer { rig.close() }
        async let first = rig.connect()
        async let second = rig.connect()
        let (a, b) = try await (first, second)
        #expect(a == b)
        #expect(rig.liveProcesses.filter { $0.command.contains(" -M ") }.count == 1)
    }
}

extension Connection {
    /// The same values under another id (tests).
    func withID(_ id: ConnectionID) -> Connection {
        Connection(id: id, name: name, host: host, port: port, user: user, auth: auth, startFolder: startFolder,
                   options: options, group: group, lastUsed: lastUsed)
    }
}
