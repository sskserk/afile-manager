import Foundation

// 031: commands run in the server's own shell over the connection's master (`ssh … -- host <command>`, research
// R1, R3). Pure builders and readers; `SFTPSession.exec` runs them.

/// Whether the server gives this account a shell (031 R1). Probed once per connect.
public enum ShellAvailability: Sendable, Equatable {
    /// Not probed yet on this connection (or the probe hasn't answered): shell items stay hidden.
    case unknown
    case available
    /// SFTP only (`ForceCommand internal-sftp`, `nologin`, a restricted shell…).
    case sftpOnly
}

/// What an `ssh` exec printed and how it ended.
public struct ExecResult: Sendable, Equatable {
    public let status: Int32
    public let stdout: [String]
    public let stderr: String

    public init(status: Int32, stdout: [String], stderr: String) {
        self.status = status
        self.stdout = stdout
        self.stderr = stderr
    }
}

public enum RemoteShell {
    /// One word for a POSIX shell (and fish): always single quotes, `'` as `'\''`. Every byte inside single quotes
    /// is literal there, so nothing in a name can run.
    public static func quote(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
    }

    /// The probe's command and the one line that means "a shell ran it".
    public static let probeAnswer = "afm-shell-ok"
    public static let probeCommand = "echo " + probeAnswer

    /// The probe's verdict from what the exec printed (031 R1).
    public static func probeVerdict(_ result: ExecResult) -> ShellAvailability {
        result.status == 0 && result.stdout.contains(probeAnswer) ? .available : .sftpOnly
    }

    /// `cp -R -p` of `source` to `target` on the server, only when nothing (not even a dangling link) is at `target`
    /// (031 R3). `cp` would otherwise copy into an existing folder.
    public static func copyCommand(source: String, target: String) -> String {
        let t = quote(target)
        return "[ ! -e \(t) ] && [ ! -h \(t) ] && cp -R -p -- \(quote(source)) \(t)"
    }

    /// How a copy command ended.
    public enum CopyOutcome: Sendable, Equatable {
        case done
        /// Something is already at the target; nothing was copied.
        case exists
        case failed(String)
    }

    /// Exit 0: copied; non-zero without a message: the existence test said no; else `cp`'s message.
    public static func copyOutcome(_ result: ExecResult) -> CopyOutcome {
        if result.status == 0 { return .done }
        let message = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        return message.isEmpty ? .exists : .failed(message)
    }

    /// The remote command of an SSH terminal session: the folder, then the user's login shell (030 contract).
    public static func terminalCommand(folder: String) -> String {
        "cd \(quote(folder)); exec \"$SHELL\" -l"
    }
}
