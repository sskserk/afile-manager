import Foundation
import Testing
@testable import BrowserCore
@testable import SSHTestSupport

// 030 T121 (FR-100): a passphrase-protected key, answered through the built app executable in its askpass helper
// mode (ssh → helper → private socket → the session's prompt rules), against a real server.

@Suite("SFTP real server: askpass") @MainActor
struct SFTPServerAskPassTests {
    @Test func rightPassphraseConnects() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        _ = try LocalSSHServer.appExecutableOrSkip()
        let rig = try SessionRig(server: server, connection: server.connection(key: server.passphraseKey))
        defer { rig.close() }
        let prompter = AnswerScript { kind, _ in
            if case .passphrase = kind { return .answer(Data(LocalSSHServer.passphrase.utf8)) }
            return .cancel
        }
        _ = try await rig.connected(prompter)
        #expect(prompter.kinds == ["passphrase"])
        #expect(prompter.asked.first?.0 == .passphrase(path: server.passphraseKey))
        #expect(try await rig.names(try server.makeFolder("pp")) == [])
    }

    @Test func wrongPassphraseIsAskedAgainThenRefused() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        _ = try LocalSSHServer.appExecutableOrSkip()
        let rig = try SessionRig(server: server, connection: server.connection(key: server.passphraseKey))
        defer { rig.close() }
        let prompter = AnswerScript { _, _ in .answer(Data("wrong".utf8)) }
        let result = try await rig.connect(prompter)
        #expect(result == .failure(.signInRefused))
        // ssh asks again (attempt 2, 3: the sheet then says the passphrase was not accepted).
        #expect(prompter.asked.map(\.1) == [1, 2, 3])
        #expect(prompter.kinds.allSatisfy { $0 == "passphrase" })
        #expect(rig.liveProcesses.isEmpty)
    }

    @Test func wrongThenRightPassphrase() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        _ = try LocalSSHServer.appExecutableOrSkip()
        let rig = try SessionRig(server: server, connection: server.connection(key: server.passphraseKey))
        defer { rig.close() }
        let prompter = AnswerScript { _, attempt in .answer(Data((attempt == 1 ? "wrong" : LocalSSHServer.passphrase).utf8)) }
        _ = try await rig.connected(prompter)
        #expect(prompter.asked.map(\.1) == [1, 2])
    }

    @Test func cancelEndsTheConnectAsCancelled() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        _ = try LocalSSHServer.appExecutableOrSkip()
        let rig = try SessionRig(server: server, connection: server.connection(key: server.passphraseKey))
        defer { rig.close() }
        let prompter = AnswerScript { _, _ in .cancel }
        let result = try await rig.connect(prompter)
        #expect(result == .failure(.cancelled))
        #expect(prompter.asked.count == 1)
        #expect(rig.session.state == .notConnected)
        #expect(rig.liveProcesses.isEmpty)
    }

    @Test func passphraseFromTheSavedSecretsThroughPromptPolicy() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        _ = try LocalSSHServer.appExecutableOrSkip()
        let connection = Connection(name: "pp", host: server.host, port: server.port, user: server.user,
                                    auth: .keyFile(path: server.passphraseKey, savePassphrase: true),
                                    options: ConnectionOptions(timeoutSeconds: 10, useSSHConfig: false))
        let rig = try SessionRig(server: server, connection: connection)
        defer { rig.close() }
        let secrets = InMemorySecretStore()
        try secrets.write(Data(LocalSSHServer.passphrase.utf8), for: .passphrase(keyPath: server.passphraseKey))
        let ui = SheetScript()
        let policy = PromptPolicy(connection: connection, secrets: secrets, ui: ui, oneTimePassword: nil)
        _ = try await rig.connected(policy)
        #expect(ui.secretPrompts.isEmpty)
    }

    @Test func helperModeOfTheAppAnswersOverTheSocket() async throws {
        let app = try LocalSSHServer.appExecutableOrSkip()
        let folder = LocalSSHServer.canonical(NSTemporaryDirectory()) + "/afh-" + LocalSSHServer.randomTag(6)
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: folder) }
        var seen: [AskPassRequest] = []
        let server = try AskPassServer(socketPath: folder + "/a") { request, reply in
            seen.append(request)
            switch request.prompt {
            case "secret?": reply(.answer(Data("s3cr3t ü".utf8)))
            case "cancel?": reply(.cancel)
            default: return false
            }
            return true
        }
        defer { server.close() }
        let environment = ["AFM_ASKPASS_SOCKET": folder + "/a", "AFM_ASKPASS_TOKEN": "tok", "SSH_ASKPASS_PROMPT": ""]
        // The tool runs off the main actor (the server answers on it).
        let answered = await Task.detached { try? LocalSSHServer.runTool(app, ["secret?"], environment: environment) }.value
        #expect(answered?.status == 0)
        #expect(answered?.stdout == "s3cr3t ü\n")
        let cancelled = await Task.detached { try? LocalSSHServer.runTool(app, ["cancel?"], environment: environment) }.value
        #expect(cancelled?.status == 1)
        #expect(cancelled?.stdout == "")
        let dropped = await Task.detached { try? LocalSSHServer.runTool(app, ["unknown"], environment: environment) }.value
        #expect(dropped?.status == 1)
        #expect(seen.map(\.token) == ["tok", "tok", "tok"])
        // No socket: a failure, not a hang.
        let unreachable = await Task.detached {
            try? LocalSSHServer.runTool(app, ["x"], environment: ["AFM_ASKPASS_SOCKET": folder + "/none"])
        }.value
        #expect(unreachable?.status == 2)
    }
}

/// The app's sheets, scripted.
@MainActor
final class SheetScript: PromptPresenter {
    var hostKeyQuestions: [HostKeyQuestion] = []
    var secretPrompts: [SecretPrompt] = []
    var trust = true
    var remember = false
    var secret: (SecretPrompt) -> (String?, Bool) = { _ in (nil, false) }

    func askHostKey(_ question: HostKeyQuestion, done: @escaping (Bool, Bool) -> Void) {
        hostKeyQuestions.append(question)
        done(trust, remember)
    }

    func askSecret(_ prompt: SecretPrompt, done: @escaping (String?, Bool) -> Void) {
        secretPrompts.append(prompt)
        let (value, box) = secret(prompt)
        done(value, box)
    }
}
