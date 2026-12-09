import Foundation

// 030: the exact `ssh` / `sftp` processes the app starts (research R2, R3, R9; contracts/sftp-transport.md).
// Pure builders, tested by exact argument arrays. A secret is never in an argument or the environment.

/// One process to start.
public struct SSHInvocation: Sendable, Equatable {
    public let executable: String
    public let arguments: [String]
    public let environment: [String: String]

    public init(executable: String, arguments: [String], environment: [String: String]) {
        self.executable = executable
        self.arguments = arguments
        self.environment = environment
    }
}

/// Why a path can't be used.
public enum SessionPathError: Error, Sendable, Equatable {
    /// A Unix socket path must fit in `sockaddr_un` (104 bytes); the app keeps them ≤ 100.
    case tooLong(String)
}

/// The `ssh` and `sftp` programs (the system's; tests may point them at a fake, FR-102).
public struct SSHTools: Sendable, Equatable {
    public var ssh: String
    public var sftp: String

    public init(ssh: String, sftp: String) {
        self.ssh = ssh
        self.sftp = sftp
    }

    public static let system = SSHTools(ssh: "/usr/bin/ssh", sftp: "/usr/bin/sftp")
}

/// The run folder's files of one connection (research R3): control socket, askpass socket, private
/// known-hosts file.
public struct SessionPaths: Sendable, Equatable {
    /// A Unix socket path must fit in `sockaddr_un` (104 bytes, with its NUL). The askpass socket is bound by the
    /// app itself.
    public static let maxSocketPathBytes = 103
    /// `ssh` binds the control socket first as `<path>.<16 random characters>` and then renames it, so its path
    /// must leave room for those 17 bytes (found against a real server, FR-104): 103 − 17.
    public static let maxControlSocketBytes = 86

    public let runFolder: String
    public let controlSocket: String
    public let askPassSocket: String
    public let knownHostsFile: String

    /// `tag` is 6 random characters; `askPassSocket` is the run's one askpass socket.
    public init(runFolder: String, tag: String, askPassSocket: String) throws(SessionPathError) {
        let folder = runFolder.hasSuffix("/") ? String(runFolder.dropLast()) : runFolder
        self.runFolder = folder
        controlSocket = folder + "/c-" + tag
        knownHostsFile = folder + "/k-" + tag
        self.askPassSocket = askPassSocket
        if controlSocket.utf8.count > Self.maxControlSocketBytes { throw .tooLong(controlSocket) }
        if askPassSocket.utf8.count > Self.maxSocketPathBytes { throw .tooLong(askPassSocket) }
    }

    /// A run folder `afm/<8>` under `tmp` (042), or under `/private/tmp` when `tmp` is so long that a socket
    /// path would not fit (research R3).
    public static func runFolder(tmp: String, random: String, uid: UInt32) -> String {
        let base = tmp.hasSuffix("/") ? String(tmp.dropLast()) : tmp
        return runFolder(candidate: base + "/" + AppTempRun.folderName + "/" + random, random: random, uid: uid)
    }

    /// `candidate`, or `/private/tmp/afm-<uid>-<8>` when a control socket in it would pass the limit.
    public static func runFolder(candidate: String, random: String, uid: UInt32) -> String {
        // The longest name inside: "/c-XXXXXX" (9 bytes), the control socket.
        if candidate.utf8.count + 9 <= maxControlSocketBytes { return candidate }
        return "/private/tmp/afm-\(uid)-" + random
    }
}

/// The askpass variables of a master (research R7). The token is not a secret; it routes a prompt.
public struct AskPassEnv: Sendable, Equatable {
    public let executable: String
    public let socket: String
    public let token: String

    public init(executable: String, socket: String, token: String) {
        self.executable = executable
        self.socket = socket
        self.token = token
    }

    public static let socketVariable = "AFM_ASKPASS_SOCKET"
    public static let tokenVariable = "AFM_ASKPASS_TOKEN"
}

public enum SSHCommandLine {
    public static let ssh = SSHTools.system.ssh
    public static let sftp = SSHTools.system.sftp

    /// The user's real home folder from the user record (not `$HOME`, and not a sandbox container): where `ssh`
    /// itself looks for `~/.ssh`.
    public static var userHome: String {
        if let entry = getpwuid(getuid()), let dir = entry.pointee.pw_dir { return String(cString: dir) }
        return NSHomeDirectory()
    }
    /// The environment keys taken from the app's own environment; nothing else passes (R9).
    public static let allowedEnvironment = ["HOME", "USER", "LOGNAME", "PATH", "SSH_AUTH_SOCK", "TMPDIR"]
    public static let locale = "en_US.UTF-8"

    /// The signed-in master (`ssh -M -N`), with every option of R9 in order.
    public static func master(_ c: Connection, resolved: SSHResolvedConfig, paths: SessionPaths, askPass: AskPassEnv,
                              base: [String: String], tools: SSHTools = .system, home: String = userHome) -> SSHInvocation {
        var args = ["-M", "-N"]
        if !c.options.useSSHConfig { args += ["-F", "/dev/null"] }
        args += ["-S", paths.controlSocket, "-o", "ControlPersist=no", "-o", "BatchMode=no",
                 "-o", "StrictHostKeyChecking=ask", "-o", "UpdateHostKeys=no",
                 "-o", "UserKnownHostsFile=" + knownHostsFiles(paths: paths, resolved: resolved, useConfig: c.options.useSSHConfig,
                                                               home: home)
                    .map(quoteConfigValue).joined(separator: " "),
                 "-o", "ConnectTimeout=\(c.options.timeoutSeconds)"]
        if c.options.keepAlive { args += ["-o", "ServerAliveInterval=60", "-o", "ServerAliveCountMax=3"] }
        if c.options.compression { args += ["-o", "Compression=yes"] }
        args += ["-o", "ClearAllForwardings=yes", "-o", "ForwardAgent=no", "-o", "ForwardX11=no",
                 "-o", "PermitLocalCommand=no", "-o", "RequestTTY=no", "-o", "EscapeChar=none",
                 "-o", "LogLevel=ERROR"]
        switch c.auth {
        case .password:
            // FR-073: three tries, `ssh`'s own count (the server may stop earlier).
            args += ["-o", "PreferredAuthentications=keyboard-interactive,password", "-o", "PubkeyAuthentication=no",
                     "-o", "NumberOfPasswordPrompts=3"]
        case .keyFile(let path, _):
            args += ["-i", path, "-o", "IdentitiesOnly=yes", "-o", "PreferredAuthentications=publickey"]
        case .agent:
            args += ["-o", "PreferredAuthentications=publickey"]
        }
        if let port = c.port { args += ["-p", String(port)] }
        if let user = c.user { args += ["-l", user] }
        args += ["--", c.host]
        return SSHInvocation(executable: tools.ssh, arguments: args, environment: environment(base: base, askPass: askPass))
    }

    /// The known-hosts files: the private one first (where `ssh` writes an accepted key), then the user's
    /// effective ones (`~/.ssh/known_hosts` when the config is off or names none).
    public static func knownHostsFiles(paths: SessionPaths, resolved: SSHResolvedConfig, useConfig: Bool,
                                       home: String = userHome) -> [String] {
        let user = useConfig && !resolved.userKnownHostsFiles.isEmpty
            ? resolved.userKnownHostsFiles : [home + "/.ssh/known_hosts"]
        return [paths.knownHostsFile] + user.filter { $0 != paths.knownHostsFile }
    }

    /// A value with spaces goes in double quotes for ssh's config parser.
    static func quoteConfigValue(_ value: String) -> String {
        value.contains(where: \.isWhitespace) ? "\"\(value)\"" : value
    }

    /// A short `sftp -b -` client over the master (script on stdin). It never prompts (`-b` = BatchMode),
    /// reads no config, and can't open its own TCP connection (R2).
    /// `verbose` adds `-vv`: the start script reads the server's SFTP extensions from those debug lines, because
    /// `version` prints only the protocol number (found against a real server).
    public static func client(paths: SessionPaths, host: String, base: [String: String],
                              tools: SSHTools = .system, verbose: Bool = false) -> SSHInvocation {
        SSHInvocation(executable: tools.sftp,
                      arguments: (verbose ? ["-vv"] : []) + ["-b", "-", "-F", "/dev/null", "-o", "ControlMaster=no",
                                  "-o", "ControlPath=" + paths.controlSocket, "-o", "ProxyCommand=/usr/bin/false",
                                  "-o", "LogLevel=ERROR", "--", host],
                      environment: environment(base: base, askPass: nil))
    }

    /// 031: one command in the server's shell over the master (research R1): never prompts, never dials on its own,
    /// no pty. stdin is the runner's `/dev/null`.
    public static func exec(paths: SessionPaths, host: String, command: String, base: [String: String],
                            tools: SSHTools = .system) -> SSHInvocation {
        SSHInvocation(executable: tools.ssh,
                      arguments: muxOptions(paths) + ["-o", "BatchMode=yes", "-T", "--", host, command],
                      environment: environment(base: base, askPass: nil))
    }

    /// 031 (⌥⌘T): an interactive shell on the server in `folder`, over the master (030 contract "Open SSH Terminal
    /// Here"). The remote command is an argument; nothing is typed into the session.
    public static func terminal(paths: SessionPaths, host: String, folder: String, base: [String: String],
                                tools: SSHTools = .system) -> SSHInvocation {
        var environment = environment(base: base, askPass: nil)
        if let term = base["TERM"] { environment["TERM"] = term } else { environment["TERM"] = "xterm-256color" }
        return SSHInvocation(executable: tools.ssh,
                             arguments: muxOptions(paths) + ["-t", "--", host, RemoteShell.terminalCommand(folder: folder)],
                             environment: environment)
    }

    /// A client of the master only: no config, no master of its own, no TCP connection if the master is gone.
    private static func muxOptions(_ paths: SessionPaths) -> [String] {
        ["-F", "/dev/null", "-o", "ControlMaster=no", "-o", "ControlPath=" + paths.controlSocket,
         "-o", "ProxyCommand=/usr/bin/false", "-o", "LogLevel=ERROR"]
    }

    /// `ssh -O check`: the master is up (readiness, R3).
    public static func check(paths: SessionPaths, host: String, base: [String: String],
                             tools: SSHTools = .system) -> SSHInvocation {
        control("check", socket: paths.controlSocket, host: host, base: base, tools: tools)
    }

    /// `ssh -O exit`: asks a master to end (crash cleanup, R3).
    public static func exit(paths: SessionPaths, host: String, base: [String: String],
                            tools: SSHTools = .system) -> SSHInvocation {
        control("exit", socket: paths.controlSocket, host: host, base: base, tools: tools)
    }

    /// `ssh -O exit` for a leftover socket of a crashed run (no network: the control socket only).
    public static func exitStale(socket: String, base: [String: String], tools: SSHTools = .system) -> SSHInvocation {
        control("exit", socket: socket, host: "afm", base: base, tools: tools)
    }

    private static func control(_ command: String, socket: String, host: String, base: [String: String],
                                tools: SSHTools) -> SSHInvocation {
        SSHInvocation(executable: tools.ssh,
                      arguments: ["-F", "/dev/null", "-S", socket, "-o", "LogLevel=ERROR", "-O", command, "--", host],
                      environment: environment(base: base, askPass: nil))
    }

    /// `ssh -G`: the effective configuration, without connecting (R9).
    public static func resolve(_ c: Connection, base: [String: String], tools: SSHTools = .system) -> SSHInvocation {
        var args = ["-G"]
        if !c.options.useSSHConfig { args += ["-F", "/dev/null"] }
        if let port = c.port { args += ["-p", String(port)] }
        if let user = c.user { args += ["-l", user] }
        args += ["--", c.host]
        return SSHInvocation(executable: tools.ssh, arguments: args, environment: environment(base: base, askPass: nil))
    }

    /// `ssh -G` for an Import alias.
    public static func resolve(alias: String, base: [String: String], tools: SSHTools = .system) -> SSHInvocation {
        SSHInvocation(executable: tools.ssh, arguments: ["-G", "--", alias], environment: environment(base: base, askPass: nil))
    }

    /// The allow-list of the app's environment plus the pinned locale; the master also gets the askpass
    /// variables. Nothing else, and never a secret.
    public static func environment(base: [String: String], askPass: AskPassEnv?) -> [String: String] {
        var result: [String: String] = [:]
        for key in allowedEnvironment { if let value = base[key] { result[key] = value } }
        result["LC_ALL"] = locale
        if let askPass {
            result["SSH_ASKPASS"] = askPass.executable
            result["SSH_ASKPASS_REQUIRE"] = "force"
            result[AskPassEnv.socketVariable] = askPass.socket
            result[AskPassEnv.tokenVariable] = askPass.token
        }
        return result
    }
}
