import Foundation
import Testing
@testable import BrowserCore

/// 030 US4 (T074): how a connect answers `ssh`'s questions. A scripted presenter answers the sheets; the keychain
/// is an `InMemorySecretStore`. Nothing connects.
@MainActor
@Suite struct PromptPolicyTests {
    /// Answers each secret sheet from a script and records what it was shown.
    final class Script: PromptPresenter {
        var answers: [(String?, Bool)]
        var shown: [SecretPrompt] = []
        var hostKeys = 0
        init(_ answers: [(String?, Bool)]) { self.answers = answers }

        func askHostKey(_ question: HostKeyQuestion, done: @escaping (Bool, Bool) -> Void) {
            hostKeys += 1
            done(true, true)
        }

        func askSecret(_ prompt: SecretPrompt, done: @escaping (String?, Bool) -> Void) {
            shown.append(prompt)
            let answer = answers.isEmpty ? (nil, false) : answers.removeFirst()
            done(answer.0, answer.1)
        }
    }

    let saved = Connection(name: "Raspberry Pi", host: "pi.local", user: "pi", auth: .password(storage: .keychain))
    let ask = Connection(name: "NAS backups", host: "nas.local", user: "admin", auth: .password(storage: .ask))

    func reply(_ policy: PromptPolicy, _ prompt: PromptKind, attempt: Int) -> AskPassReply? {
        var result: AskPassReply?
        policy.answer(prompt, attempt: attempt) { result = $0 }
        return result
    }

    @Test func savedPasswordFirstThenSignInFailedSheet() throws {
        let store = InMemorySecretStore()
        let key = ConnectionList.passwordKey(saved)
        try store.write(Data("old".utf8), for: key)
        let ui = Script([("new", true)])
        let policy = PromptPolicy(connection: saved, secrets: store, ui: ui, oneTimePassword: nil)
        #expect(reply(policy, .password(user: "pi", host: "pi.local"), attempt: 1) == .answer(Data("old".utf8)))
        #expect(ui.shown.isEmpty)
        #expect(reply(policy, .password(user: "pi", host: "pi.local"), attempt: 2) == .answer(Data("new".utf8)))
        let sheet = try #require(ui.shown.first)
        #expect(sheet.kind == .signInFailed)
        #expect(sheet.title == L10n.tr("sftp.signInFailed.title", "Raspberry Pi"))
        #expect(sheet.detail == L10n.tr("sftp.signInFailed.saved", "pi@pi.local"))
        #expect(sheet.box == .replaceSaved)
        #expect(sheet.okTitle == L10n.tr("sftp.edit.tryAgain"))
        // Nothing is written until the connect worked.
        #expect(store.items[key] == Data("old".utf8))
        #expect(policy.commit())
        #expect(store.items[key] == Data("new".utf8))
    }

    @Test func replaceOffKeepsTheOldItem() throws {
        let store = InMemorySecretStore()
        let key = ConnectionList.passwordKey(saved)
        try store.write(Data("old".utf8), for: key)
        let policy = PromptPolicy(connection: saved, secrets: store, ui: Script([("new", false)]), oneTimePassword: nil)
        _ = reply(policy, .password(user: nil, host: nil), attempt: 1)
        _ = reply(policy, .password(user: nil, host: nil), attempt: 2)
        #expect(!policy.commit())
        #expect(store.items[key] == Data("old".utf8))
    }

    @Test func cancelKeepsTheOldItemAndCancels() throws {
        let store = InMemorySecretStore()
        try store.write(Data("old".utf8), for: ConnectionList.passwordKey(saved))
        let policy = PromptPolicy(connection: saved, secrets: store, ui: Script([(nil, false)]), oneTimePassword: nil)
        _ = reply(policy, .password(user: nil, host: nil), attempt: 1)
        #expect(reply(policy, .password(user: nil, host: nil), attempt: 2) == .cancel)
        #expect(!policy.commit())
        #expect(store.writes == 1)
    }

    @Test func askEveryTimeWithSaveSwitchesToTheKeychainAfterSuccess() throws {
        let store = InMemorySecretStore()
        let ui = Script([("pw", true)])
        let policy = PromptPolicy(connection: ask, secrets: store, ui: ui, oneTimePassword: nil)
        #expect(reply(policy, .password(user: "admin", host: "nas.local"), attempt: 1) == .answer(Data("pw".utf8)))
        let sheet = try #require(ui.shown.first)
        #expect(sheet.kind == .password)
        #expect(sheet.detail == L10n.tr("sftp.password.askEachTime", "NAS backups"))
        #expect(sheet.box == .saveInKeychain)
        #expect(!sheet.box!.startsOn)
        #expect(store.items.isEmpty)
        #expect(policy.switchToKeychain)
        #expect(policy.commit())
        #expect(store.items[ConnectionList.passwordKey(ask)] == Data("pw".utf8))
    }

    @Test func typedPasswordRejectedSaysSoWithoutReplace() throws {
        let ui = Script([("again", false)])
        let policy = PromptPolicy(connection: ask, secrets: InMemorySecretStore(), ui: ui,
                                  oneTimePassword: Data("typed".utf8))
        #expect(reply(policy, .password(user: nil, host: nil), attempt: 1) == .answer(Data("typed".utf8)))
        _ = reply(policy, .password(user: nil, host: nil), attempt: 2)
        let sheet = try #require(ui.shown.first)
        #expect(sheet.kind == .signInFailed)
        #expect(sheet.detail == L10n.tr("sftp.signInFailed.typed", "admin@nas.local"))
        #expect(sheet.box == .saveInKeychain)
    }

    @Test func deniedKeychainFallsBackToThePromptWithANotice() throws {
        let store = InMemorySecretStore()
        store.readResult = .denied
        let ui = Script([("pw", false)])
        let policy = PromptPolicy(connection: saved, secrets: store, ui: ui, oneTimePassword: nil)
        #expect(reply(policy, .password(user: nil, host: nil), attempt: 1) == .answer(Data("pw".utf8)))
        let sheet = try #require(ui.shown.first)
        #expect(sheet.kind == .password)
        #expect(sheet.notice == RemoteText.message(.keychainUnreadable, RemoteErrorContext(saved)))
        // A keychain connection keeps what was typed once it works.
        #expect(sheet.box == nil)
        #expect(policy.pendingWrite != nil)
    }

    @Test func agentNeverReadsTheStoreAndQuestionsAreNeverSaved() throws {
        let store = InMemorySecretStore()
        store.readResult = .found(Data("x".utf8))
        let agent = Connection(name: "a", host: "h", auth: .agent)
        let ui = Script([("123456", true)])
        let policy = PromptPolicy(connection: agent, secrets: store, ui: ui, oneTimePassword: nil)
        #expect(reply(policy, .other("Verification code:"), attempt: 1) == .answer(Data("123456".utf8)))
        let sheet = try #require(ui.shown.first)
        #expect(sheet.kind == .question)
        #expect(sheet.detail == "Verification code:")
        #expect(sheet.box == nil)
        #expect(!policy.commit())
        #expect(store.writes == 0)
    }

    @Test func passphraseRejectedSaysSoAndReplacesOnlyWithTheBox() throws {
        let path = "/Users/u/.ssh/id_ed25519"
        let keyed = Connection(name: "k", host: "h", auth: .keyFile(path: path, savePassphrase: true))
        let store = InMemorySecretStore()
        try store.write(Data("old".utf8), for: .passphrase(keyPath: path))
        let ui = Script([("new", true)])
        let policy = PromptPolicy(connection: keyed, secrets: store, ui: ui, oneTimePassword: nil)
        #expect(reply(policy, .passphrase(path: path), attempt: 1) == .answer(Data("old".utf8)))
        #expect(reply(policy, .passphrase(path: path), attempt: 2) == .answer(Data("new".utf8)))
        let sheet = try #require(ui.shown.first)
        #expect(sheet.notice == L10n.tr("sftp.passphrase.rejected"))
        #expect(sheet.box == .replaceSaved)
        #expect(policy.commit())
        #expect(store.items[.passphrase(keyPath: path)] == Data("new".utf8))
    }

    @Test func hostKeyTrustWithRemember() {
        let ui = Script([])
        let policy = PromptPolicy(connection: ask, secrets: InMemorySecretStore(), ui: ui, oneTimePassword: nil)
        let question = HostKeyQuestion(host: "nas.local", port: nil, keyType: "ED25519", fingerprint: "SHA256:x")
        #expect(reply(policy, .hostKey(question), attempt: 1) == .answer(Data("yes".utf8)))
        #expect(policy.remember)
    }

    @Test func preConnectChecks() {
        let keyed = Connection(name: "k", host: "h", auth: .keyFile(path: "/k/id", savePassphrase: false))
        #expect(PreConnectCheck.problem(keyed, environment: [:], isReadable: { _ in false }) == .keyUnreadable("/k/id"))
        #expect(PreConnectCheck.problem(keyed, environment: [:], isReadable: { _ in true }) == nil)
        var agent = Connection(name: "a", host: "h", auth: .agent)
        agent.options.useSSHConfig = false
        #expect(PreConnectCheck.problem(agent, environment: [:], exists: { _ in true }) == .noAgent)
        #expect(PreConnectCheck.problem(agent, environment: ["SSH_AUTH_SOCK": "/tmp/s"], exists: { _ in false }) == .noAgent)
        #expect(PreConnectCheck.problem(agent, environment: ["SSH_AUTH_SOCK": "/tmp/s"], exists: { _ in true }) == nil)
        agent.options.useSSHConfig = true
        #expect(PreConnectCheck.problem(agent, environment: [:], exists: { _ in false }) == nil)
        #expect(PreConnectCheck.problem(ask, environment: [:]) == nil)
    }

    // MARK: Changed host key (FR-072)

    @Test func savedFingerprintFromTheKnownHostsLine() throws {
        let tree = try TempTree()
        // A well-known test vector: the ED25519 key blob of all zero bytes' base64 is not a real key, but the
        // fingerprint is only SHA-256 over the decoded bytes, as ssh-keygen -l computes it.
        let blob = Data("abc".utf8).base64EncodedString()
        let file = tree.root.appending(path: "known_hosts")
        try "# comment\nweb-1.example.com ssh-ed25519 \(blob) note\n@revoked old.example.com ssh-rsa \(blob)\n"
            .write(to: file, atomically: true, encoding: .utf8)
        // SHA-256("abc") = ba7816bf…, base64 without padding.
        let expected = "SHA256:ungWv48Bz+pBQUDeXa4iI7ADYaOWF3qctBD/YfIAFa0"
        #expect(KnownHosts.fingerprint(file: file.path, line: 2) == expected)
        #expect(KnownHosts.fingerprint(file: file.path, line: 3) == expected)
        #expect(KnownHosts.fingerprint(file: file.path, line: 1) == nil)
        #expect(KnownHosts.fingerprint(file: file.path, line: 9) == nil)
        #expect(KnownHosts.fingerprint(file: tree.root.appending(path: "none").path, line: 1) == nil)
    }

    @Test func fixCommandIsPlainForAPlainHost() {
        let plain = HostKeyChange(host: "web-1.example.com", keyType: "ED25519", fingerprint: "", file: nil, line: nil)
        #expect(plain.fixCommand == "ssh-keygen -R web-1.example.com")
        let port = HostKeyChange(host: "[web-1.example.com]:2222", keyType: "", fingerprint: "", file: nil, line: nil)
        #expect(port.fixCommand == "ssh-keygen -R \"[web-1.example.com]:2222\"")
        let odd = HostKeyChange(host: "a;b", keyType: "", fingerprint: "", file: nil, line: nil)
        #expect(odd.fixCommand == "ssh-keygen -R \"a;b\"")
    }

    @Test func lostBarCountsMinutesWhenDrawn() {
        let since = Date(timeIntervalSince1970: 1_000)
        #expect(RemoteText.lostBar(since: since, now: since.addingTimeInterval(30)) == L10n.tr("sftp.lost.justNow"))
        #expect(RemoteText.lostBar(since: since, now: since.addingTimeInterval(125)) == L10n.plural("sftp.lost.minutes", 2))
        #expect(RemoteText.lostBar(since: since, now: since.addingTimeInterval(125)).contains("2 min ago"))
    }
}
