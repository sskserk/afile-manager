import Foundation

// 030: what `ssh` asks through askpass (research R7), host keys (R8), and its failures in plain language
// (R13). OpenSSH's prompts and messages are English and stable; anything unknown degrades to `.other` or
// `.connection(first line)`.

/// An unknown server key, as `ssh` asks about it.
public struct HostKeyQuestion: Sendable, Equatable {
    public let host: String
    /// Nil for 22 (`ssh` brackets a host only with another port).
    public let port: Int?
    public let keyType: String
    public let fingerprint: String

    public init(host: String, port: Int?, keyType: String, fingerprint: String) {
        self.host = host
        self.port = port
        self.keyType = keyType
        self.fingerprint = fingerprint
    }

    /// `host` or `[host]:port`.
    public var hostText: String { port.map { "[\(host)]:\($0)" } ?? host }
}

/// What a prompt asks (data-model.md `PromptKind`).
public enum PromptKind: Sendable, Equatable {
    case password(user: String?, host: String?)
    case passphrase(path: String)
    case hostKey(HostKeyQuestion)
    /// Anything else, shown verbatim and never saved.
    case other(String)

    /// The case without its values (attempt counting).
    public var family: String {
        switch self {
        case .password: "password"
        case .passphrase: "passphrase"
        case .hostKey: "hostKey"
        case .other: "other"
        }
    }
}

public enum AskPassPrompt {
    /// Classifies a prompt text and `SSH_ASKPASS_PROMPT` (`confirm` for yes/no questions).
    public static func classify(text: String, kind: String?, method: ConnectionAuth) -> PromptKind {
        if text.contains("authenticity of host") || (kind == "confirm" && text.contains("fingerprint")),
           let question = hostKey(text) {
            return .hostKey(question)
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasSuffix("'s password:") {
            let who = trimmed.dropLast("'s password:".count)
            let cleaned = who.hasPrefix("(") ? who.dropFirst() : who
            if let at = cleaned.firstIndex(of: "@") {
                return .password(user: String(cleaned[..<at]), host: String(cleaned[cleaned.index(after: at)...]))
            }
            return .password(user: nil, host: String(cleaned))
        }
        if let path = passphrasePath(trimmed) { return .passphrase(path: path) }
        // Keyboard-interactive "Password:" (PAM), possibly "(user@host) Password:": a password when the
        // connection signs in with one, so a saved password can answer it.
        if method.isPassword {
            var body = Substring(trimmed)
            var user: String?, host: String?
            if body.hasPrefix("("), let close = body.firstIndex(of: ")") {
                let who = body[body.index(after: body.startIndex)..<close]
                if let at = who.firstIndex(of: "@") {
                    user = String(who[..<at])
                    host = String(who[who.index(after: at)...])
                }
                body = body[body.index(after: close)...].drop(while: { $0 == " " })
            }
            if body.lowercased() == "password:" { return .password(user: user, host: host) }
        }
        return .other(text)
    }

    static func passphrasePath(_ text: String) -> String? {
        let prefixes = ["Enter passphrase for key ", "Enter passphrase for "]
        for prefix in prefixes where text.hasPrefix(prefix) {
            var rest = text.dropFirst(prefix.count)
            if rest.hasSuffix(":") { rest = rest.dropLast() }
            rest = Substring(rest.trimmingCharacters(in: .whitespaces))
            if let first = rest.first, first == "'" || first == "\"", rest.last == first, rest.count >= 2 {
                rest = rest.dropFirst().dropLast()
            }
            // "Enter passphrase for key '/x' (will confirm after)" and other trailers are not expected here.
            return rest.isEmpty ? nil : String(rest)
        }
        return nil
    }

    /// `The authenticity of host 'H (ADDR)' can't be established.\nTYPE key fingerprint is SHA256:x.` (OpenSSH 10:
    /// `TYPE key fingerprint is: SHA256:x`).
    static func hostKey(_ text: String) -> HostKeyQuestion? {
        guard let open = text.range(of: "authenticity of host '") else { return nil }
        let afterOpen = text[open.upperBound...]
        guard let close = afterOpen.firstIndex(of: "'") else { return nil }
        var hostPart = String(afterOpen[..<close])
        if let paren = hostPart.range(of: " (") { hostPart = String(hostPart[..<paren.lowerBound]) }
        let (host, port) = splitHost(hostPart)
        guard let keyRange = text.range(of: " key fingerprint is") else { return nil }
        let before = text[..<keyRange.lowerBound]
        let typeStart = before.lastIndex(where: \.isNewline).map { before.index(after: $0) } ?? before.startIndex
        let keyType = before[typeStart...].trimmingCharacters(in: .whitespaces)
        // OpenSSH 10 prints "key fingerprint is: SHA256:…" (with a colon, no full stop); older ones
        // "key fingerprint is SHA256:…." (found against a real server).
        var rest = text[keyRange.upperBound...]
        if rest.hasPrefix(":") { rest = rest.dropFirst() }
        var fingerprint = rest.prefix { !$0.isNewline }
        fingerprint = Substring(fingerprint.trimmingCharacters(in: .whitespaces))
        if fingerprint.hasSuffix(".") { fingerprint = fingerprint.dropLast() }
        guard !host.isEmpty, !keyType.isEmpty, fingerprint.hasPrefix("SHA256:") || fingerprint.hasPrefix("MD5:")
        else { return nil }
        return HostKeyQuestion(host: host, port: port, keyType: keyType, fingerprint: String(fingerprint))
    }

    /// `[host]:2222` → (host, 2222); `host` → (host, nil).
    static func splitHost(_ text: String) -> (String, Int?) {
        if text.hasPrefix("["), let close = text.firstIndex(of: "]") {
            let host = String(text[text.index(after: text.startIndex)..<close])
            let rest = text[text.index(after: close)...]
            return (host, rest.hasPrefix(":") ? Int(rest.dropFirst()) : nil)
        }
        return (text, nil)
    }
}

/// A server key that no longer matches `known_hosts` (US4-7). No override is ever offered.
public struct HostKeyChange: Sendable, Equatable {
    public let host: String
    public let keyType: String
    public let fingerprint: String
    public let file: String?
    public let line: Int?

    public init(host: String, keyType: String, fingerprint: String, file: String?, line: Int?) {
        self.host = host
        self.keyType = keyType
        self.fingerprint = fingerprint
        self.file = file
        self.line = line
    }

    /// `ssh-keygen -R host`, or `ssh-keygen -R "[host]:port"` for another port (FR-072's Copy command). A host
    /// with characters a shell would read is quoted too.
    public var fixCommand: String {
        let plain = !host.isEmpty && host.allSatisfy { $0.isLetter || $0.isNumber || ".-_:".contains($0) }
        return plain ? "ssh-keygen -R \(host)" : "ssh-keygen -R \"\(host)\""
    }

    public static func parse(_ stderr: String) -> HostKeyChange? {
        guard stderr.contains("REMOTE HOST IDENTIFICATION HAS CHANGED") else { return nil }
        let lines = stderr.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        var keyType = "", fingerprint = "", host = ""
        var file: String?, line: Int?
        for (index, text) in lines.enumerated() {
            if text.hasPrefix("The fingerprint for the "), let end = text.range(of: " key sent by the remote host") {
                keyType = String(text[text.index(text.startIndex, offsetBy: "The fingerprint for the ".count)..<end.lowerBound])
                if text.contains(" is"), index + 1 < lines.count {
                    var next = lines[index + 1]
                    if next.hasSuffix(".") { next.removeLast() }
                    fingerprint = next
                }
            } else if text.hasPrefix("Offending "), let range = text.range(of: " key in ") {
                let location = text[range.upperBound...]
                if let colon = location.lastIndex(of: ":"), let number = Int(location[location.index(after: colon)...]) {
                    file = String(location[..<colon])
                    line = number
                } else {
                    file = String(location)
                }
            } else if text.hasPrefix("Host key for "), let range = text.range(of: " has changed") {
                host = String(text[text.index(text.startIndex, offsetBy: "Host key for ".count)..<range.lowerBound])
            }
        }
        return HostKeyChange(host: host, keyType: keyType, fingerprint: fingerprint, file: file, line: line)
    }
}

/// The facts a message is built from: the app's own data, never the server's wording (R13).
public struct RemoteErrorContext: Sendable, Equatable, Hashable {
    public var name: String
    public var host: String
    public var user: String
    public var port: Int
    public var timeout: Int
    /// The path of the command that failed, as the app sent it.
    public var path: String?

    public init(name: String, host: String, user: String = "", port: Int = 22, timeout: Int = 15, path: String? = nil) {
        self.name = name
        self.host = host
        self.user = user
        self.port = port
        self.timeout = timeout
        self.path = path
    }

    public init(_ connection: Connection, path: String? = nil, resolvedUser: String? = nil) {
        self.init(name: connection.name, host: connection.host, user: connection.user ?? resolvedUser ?? "",
                  port: connection.port ?? 22, timeout: connection.options.timeoutSeconds, path: path)
    }

    public func with(path: String?) -> RemoteErrorContext {
        var copy = self
        copy.path = path
        return copy
    }
}

/// Every failure the app explains (data-model.md `RemoteError`).
public enum RemoteError: Error, Sendable, Equatable, Hashable {
    case unknownHost, refused, timeout, noRoute, signInRefused
    case hostKeyChanged(HostKeyChange)
    case hostKeyNotTrusted, noSFTP
    case keyUnreadable(String)
    case keychainUnreadable, noAgent, connectionLost
    case notFound(String), permissionDenied(String), noSpace(String), notADirectory(String), exists(String)
    case startFolderNotFound(String), unusableName(String)
    case noShell, cancelled
    case failed(String)
    case connection(String)
}

extension HostKeyChange: Hashable {}

public enum SSHFailure {
    /// Maps a process's stderr and exit status to a `RemoteError` (R13). The paths come from `context`.
    public static func classify(stderr: String, exitStatus: Int32, context: RemoteErrorContext) -> RemoteError {
        let text = stderr
        let path = context.path ?? ""
        if let change = HostKeyChange.parse(text) { return .hostKeyChanged(change) }
        if text.contains("Could not resolve hostname") { return .unknownHost }
        if text.contains("Connection refused") { return .refused }
        if text.contains("Operation timed out") || text.contains("Connection timed out") { return .timeout }
        if text.contains("No route to host") || text.contains("Network is unreachable") { return .noRoute }
        if text.contains("Permission denied (") || text.contains("Too many authentication failures") {
            return .signInRefused
        }
        if text.contains("Host key verification failed") { return .hostKeyNotTrusted }
        if text.contains("subsystem request failed") { return .noSFTP }
        if text.contains("This service allows sftp connections only") { return .noShell }
        if let range = text.range(of: "Load key \"") {
            let rest = text[range.upperBound...]
            return .keyUnreadable(rest.firstIndex(of: "\"").map { String(rest[..<$0]) } ?? path)
        }
        if text.contains("no such identity") || text.contains("invalid format") { return .keyUnreadable(path) }
        if text.contains("Connection closed by") || text.contains("Broken pipe") || text.contains("Connection reset")
            || (text.contains("Timeout, server") && text.contains("not responding"))
            || text.contains("Control socket connect") || (text.contains("Connection to") && text.contains(" closed")) {
            return .connectionLost
        }
        // `get` of a missing file: `File "/x" not found.`; `ls`: `Can't ls: "/x" not found` (real server).
        if text.contains("No such file or directory") || text.contains("\" not found") { return .notFound(path) }
        if text.contains("is not a directory") || text.contains("Not a directory") { return .notADirectory(path) }
        if text.contains("Permission denied") { return .permissionDenied(path) }
        if text.contains("No space left") || text.contains("Disk quota exceeded") { return .noSpace(path) }
        if text.contains("already exists") || text.contains("File exists") { return .exists(path) }
        if exitStatus == 255 {
            let first = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
            return .connection(first.trimmingCharacters(in: .whitespaces))
        }
        return .failed(path)
    }
}
