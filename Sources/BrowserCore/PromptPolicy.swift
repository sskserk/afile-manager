import Foundation

// 030 US4: how a connect answers `ssh`'s questions (research R7, spec FR-017, FR-069–FR-071). The sheets are the
// app's; the rules are here, so they are tested with an `InMemorySecretStore` and a scripted presenter.

/// The box a secret sheet shows under its field.
public enum PromptBox: Sendable, Equatable {
    /// "Save in my keychain" (off).
    case saveInKeychain
    /// "Replace the saved password if this one works" (on).
    case replaceSaved
    /// "Save the passphrase in my keychain" (off).
    case savePassphrase

    public var title: String {
        switch self {
        case .saveInKeychain: L10n.tr("sftp.password.save")
        case .replaceSaved: L10n.tr("sftp.signInFailed.replace")
        case .savePassphrase: L10n.tr("sftp.passphrase.save")
        }
    }

    public var startsOn: Bool { self == .replaceSaved }
}

/// What a secret sheet asks (contracts/connections-ui.md "Approved mockups").
public struct SecretPrompt: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        /// "Password for user@host" (FR-070).
        case password
        /// "Can't sign in to ‹name›" (FR-071).
        case signInFailed
        case passphrase
        /// The server's own question, verbatim, never saved.
        case question
    }

    public var kind: Kind
    public var title: String
    /// The line under the title.
    public var detail: String?
    /// A warning (the keychain couldn't be read, the passphrase was not accepted).
    public var notice: String?
    public var box: PromptBox?

    public init(kind: Kind, title: String, detail: String? = nil, notice: String? = nil, box: PromptBox? = nil) {
        self.kind = kind
        self.title = title
        self.detail = detail
        self.notice = notice
        self.box = box
    }

    /// The default button: Connect, Try Again, Unlock, Send.
    public var okTitle: String {
        switch kind {
        case .password: L10n.tr("sftp.sheet.connect")
        case .signInFailed: L10n.tr("sftp.edit.tryAgain")
        case .passphrase: L10n.tr("sftp.passphrase.unlock")
        case .question: L10n.tr("sftp.question.send")
        }
    }
}

/// The sheets that answer prompts (the app's ConnectionPrompts). Each callback runs exactly once.
@MainActor
public protocol PromptPresenter: AnyObject {
    func askHostKey(_ question: HostKeyQuestion, done: @escaping (_ trust: Bool, _ remember: Bool) -> Void)
    /// `box`: the state of the prompt's box when it has one.
    func askSecret(_ prompt: SecretPrompt, done: @escaping (_ secret: String?, _ box: Bool) -> Void)
}

/// One connect's prompt policy: a saved secret answers the first question; a later password question means it
/// was rejected and the sign-in failed sheet asks; secrets typed with a box on are written only after the sign-in
/// worked (`commit`); a server's own question is never saved; SSH agent connections never read the store.
@MainActor
public final class PromptPolicy: SessionPrompter {
    public let connection: Connection
    public let secrets: SecretStore
    public weak var ui: PromptPresenter?
    private var oneTimePassword: Data?
    /// Trust with Remember: the host key goes to known_hosts after the connect.
    public private(set) var remember = false
    /// A secret to write once connected.
    public private(set) var pendingWrite: (SecretKey, Data)?
    /// "Save in my keychain" on an Ask every time password: the connection switches to the keychain.
    public private(set) var switchToKeychain = false
    /// The passphrase box was on: the connection saves its passphrase from now on.
    public private(set) var savePassphrase = false
    /// The first password answer came from the keychain.
    private var offeredSaved = false

    public init(connection: Connection, secrets: SecretStore, ui: PromptPresenter, oneTimePassword: Data?) {
        self.connection = connection
        self.secrets = secrets
        self.ui = ui
        self.oneTimePassword = oneTimePassword
    }

    /// Forgets every secret it holds (after the connect, whatever its outcome).
    public func wipe() {
        if var data = oneTimePassword { AskPassWipe.wipe(&data) }
        oneTimePassword = nil
        if var data = pendingWrite?.1 { AskPassWipe.wipe(&data) }
        pendingWrite = nil
    }

    /// After a successful connect: the secret the user chose to keep goes to the keychain. Returns whether one
    /// was written. Never called after a failure, so a rejected secret is never stored.
    @discardableResult
    public func commit() -> Bool {
        guard let (key, data) = pendingWrite else { return false }
        return (try? secrets.write(data, for: key)) != nil
    }

    public func answer(_ prompt: PromptKind, attempt: Int, reply: @escaping @MainActor (AskPassReply) -> Void) {
        guard let ui else { return reply(.cancel) }
        switch prompt {
        case .hostKey(let question):
            ui.askHostKey(question) { [weak self] trust, remember in
                self?.remember = trust && remember
                reply(trust ? .answer(Data("yes".utf8)) : .cancel)
            }
        case .password(let user, let host):
            passwordAnswer(user: user, host: host, attempt: attempt, reply: reply)
        case .passphrase(let path):
            passphraseAnswer(path: path, attempt: attempt, reply: reply)
        case .other(let text):
            // Verbatim, never saved (US4-5, US4-6).
            ui.askSecret(SecretPrompt(kind: .question, title: RemoteText.questionTitle(connection.host), detail: text)) { secret, _ in
                reply(secret.map { .answer(Data($0.utf8)) } ?? .cancel)
            }
        }
    }

    private var savesPassword: Bool { connection.auth == .password(storage: .keychain) }

    private func passwordAnswer(user: String?, host: String?, attempt: Int, reply: @escaping @MainActor (AskPassReply) -> Void) {
        let key = ConnectionList.passwordKey(connection)
        var notice: String?
        if attempt == 1 {
            if let typed = oneTimePassword {
                oneTimePassword = nil
                return reply(.answer(typed))
            }
            if savesPassword {
                switch secrets.read(key) {
                case .found(let data):
                    offeredSaved = true
                    return reply(.answer(data))
                case .denied, .failed:
                    notice = RemoteText.message(.keychainUnreadable, RemoteErrorContext(connection))
                case .missing:
                    break
                }
            }
        }
        let address = RemoteText.userAtHost(user: user ?? connection.user, host: host ?? connection.host)
        let prompt: SecretPrompt
        if attempt > 1 {
            // FR-071: the sign-in failed sheet.
            prompt = SecretPrompt(kind: .signInFailed, title: L10n.tr("sftp.signInFailed.title", connection.name),
                                  detail: L10n.tr(offeredSaved ? "sftp.signInFailed.saved" : "sftp.signInFailed.typed", address),
                                  box: offeredSaved ? .replaceSaved : (savesPassword ? nil : .saveInKeychain))
        } else {
            // FR-070: "Ask every time" (or a keychain item that is missing or unreadable).
            prompt = SecretPrompt(kind: .password, title: RemoteText.passwordTitle(user: user ?? connection.user,
                                                                                    host: host ?? connection.host),
                                  detail: savesPassword ? nil : L10n.tr("sftp.password.askEachTime", connection.name),
                                  notice: notice, box: savesPassword ? nil : .saveInKeychain)
        }
        ui?.askSecret(prompt) { [weak self] secret, box in
            guard let self, let secret else { return reply(.cancel) }
            let data = Data(secret.utf8)
            if let old = self.pendingWrite?.1 {
                var wiped = old
                AskPassWipe.wipe(&wiped)
            }
            self.pendingWrite = nil
            switch prompt.box {
            case .replaceSaved?:
                if box { self.pendingWrite = (key, data) }
            case .saveInKeychain?:
                if box {
                    self.pendingWrite = (key, data)
                    self.switchToKeychain = true
                }
            case nil where self.savesPassword:
                // Saved by choice in the sheet, but missing or unreadable: kept once it works.
                self.pendingWrite = (key, data)
            default:
                break
            }
            reply(.answer(data))
        }
    }

    private func passphraseAnswer(path: String, attempt: Int, reply: @escaping @MainActor (AskPassReply) -> Void) {
        let key = SecretKey.passphrase(keyPath: path)
        var notice: String?
        if attempt == 1, case .keyFile(_, true) = connection.auth {
            switch secrets.read(key) {
            case .found(let data): return reply(.answer(data))
            case .denied, .failed: notice = RemoteText.message(.keychainUnreadable, RemoteErrorContext(connection))
            case .missing: break
            }
        }
        if attempt > 1 { notice = L10n.tr("sftp.passphrase.rejected") }
        let saves = if case .keyFile(_, true) = connection.auth { true } else { false }
        // A saved passphrase that was rejected: replaced only when the box stays on and the new one works.
        let box: PromptBox? = saves ? (attempt > 1 ? .replaceSaved : nil) : .savePassphrase
        let prompt = SecretPrompt(kind: .passphrase, title: RemoteText.passphraseTitle(path), notice: notice, box: box)
        ui?.askSecret(prompt) { [weak self] secret, on in
            guard let self, let secret else { return reply(.cancel) }
            let data = Data(secret.utf8)
            self.pendingWrite = nil
            switch box {
            case .savePassphrase?:
                if on {
                    self.pendingWrite = (key, data)
                    self.savePassphrase = true
                }
            case .replaceSaved?:
                if on { self.pendingWrite = (key, data) }
            default:
                // Saved by choice in the sheet, but missing or unreadable: kept once it works.
                self.pendingWrite = (key, data)
            }
            reply(.answer(data))
        }
    }
}

/// 030 T077: what can be known to fail before `ssh` starts: a key file that can't be read, or SSH agent sign-in
/// with no agent socket. Pure; the file checks are injected.
public enum PreConnectCheck {
    public static func problem(_ connection: Connection, environment: [String: String],
                               isReadable: (String) -> Bool = { FileManager.default.isReadableFile(atPath: $0) },
                               exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> RemoteError? {
        switch connection.auth {
        case .keyFile(let path, _):
            let full = path.hasPrefix("~/") ? SSHCommandLine.userHome + path.dropFirst() : path
            return isReadable(full) ? nil : .keyUnreadable(path)
        case .agent:
            // With ~/.ssh/config in use, IdentityFile lines may sign in without an agent: only a missing socket
            // with the config off is certain to fail.
            guard !connection.options.useSSHConfig else { return nil }
            guard let socket = environment["SSH_AUTH_SOCK"], !socket.isEmpty, exists(socket) else { return .noAgent }
            return nil
        case .password:
            return nil
        }
    }
}
