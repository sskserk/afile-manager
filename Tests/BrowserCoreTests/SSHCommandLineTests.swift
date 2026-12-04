import Foundation
import Testing
@testable import BrowserCore

/// 030 T013: the exact processes (contracts/sftp-transport.md "Fixed process shapes").
@Suite struct SSHCommandLineTests {
    static let base = ["HOME": "/Users/u", "USER": "u", "LOGNAME": "u", "PATH": "/usr/bin:/bin",
                       "SSH_AUTH_SOCK": "/private/tmp/agent.sock", "TMPDIR": "/var/folders/x/T/",
                       "DISPLAY": ":0", "SSH_ASKPASS": "/usr/X11/askpass", "TERM": "xterm", "SECRET_TOKEN": "nope",
                       "LANG": "de_DE.UTF-8"]
    static let paths = try! SessionPaths(runFolder: "/var/folders/x/T/afm-abcdefgh", tag: "XXXXXX",
                                         askPassSocket: "/var/folders/x/T/afm-abcdefgh/a-YYYYYY")
    static let askPass = AskPassEnv(executable: "/Applications/AFile Manager.app/Contents/MacOS/FileManager",
                                    socket: paths.askPassSocket, token: "0123456789abcdef0123456789abcdef")

    func connection(_ auth: ConnectionAuth, options: ConnectionOptions = ConnectionOptions()) -> Connection {
        Connection(name: "prod", host: "prod.example.com", port: 2222, user: "deploy", auth: auth, options: options)
    }

    @Test func masterWithKeyFile() {
        let resolved = SSHResolvedConfig(userKnownHostsFiles: ["/Users/u/.ssh/known_hosts", "/Users/u/.ssh/known_hosts2"])
        let invocation = SSHCommandLine.master(connection(.keyFile(path: "/Users/u/.ssh/id_ed25519", savePassphrase: false)),
                                               resolved: resolved, paths: Self.paths, askPass: Self.askPass, base: Self.base)
        #expect(invocation.executable == "/usr/bin/ssh")
        #expect(invocation.arguments == [
            "-M", "-N", "-S", "/var/folders/x/T/afm-abcdefgh/c-XXXXXX", "-o", "ControlPersist=no", "-o", "BatchMode=no",
            "-o", "StrictHostKeyChecking=ask", "-o", "UpdateHostKeys=no",
            "-o", "UserKnownHostsFile=/var/folders/x/T/afm-abcdefgh/k-XXXXXX /Users/u/.ssh/known_hosts /Users/u/.ssh/known_hosts2",
            "-o", "ConnectTimeout=15", "-o", "ServerAliveInterval=60", "-o", "ServerAliveCountMax=3",
            "-o", "ClearAllForwardings=yes", "-o", "ForwardAgent=no", "-o", "ForwardX11=no", "-o", "PermitLocalCommand=no",
            "-o", "RequestTTY=no", "-o", "EscapeChar=none", "-o", "LogLevel=ERROR",
            "-i", "/Users/u/.ssh/id_ed25519", "-o", "IdentitiesOnly=yes", "-o", "PreferredAuthentications=publickey",
            "-p", "2222", "-l", "deploy", "--", "prod.example.com",
        ])
        #expect(invocation.environment == [
            "HOME": "/Users/u", "USER": "u", "LOGNAME": "u", "PATH": "/usr/bin:/bin",
            "SSH_AUTH_SOCK": "/private/tmp/agent.sock", "TMPDIR": "/var/folders/x/T/", "LC_ALL": "en_US.UTF-8",
            "SSH_ASKPASS": Self.askPass.executable, "SSH_ASKPASS_REQUIRE": "force",
            "AFM_ASKPASS_SOCKET": Self.paths.askPassSocket, "AFM_ASKPASS_TOKEN": Self.askPass.token,
        ])
    }

    @Test func masterPerMethodAndOption() {
        let off = ConnectionOptions(keepAlive: false, compression: true, timeoutSeconds: 30, useSSHConfig: false)
        let password = SSHCommandLine.master(connection(.password(storage: .ask), options: off), resolved: SSHResolvedConfig(),
                                             paths: Self.paths, askPass: Self.askPass, base: Self.base).arguments
        #expect(password.starts(with: ["-M", "-N", "-F", "/dev/null", "-S"]))
        #expect(!password.contains("ServerAliveInterval=60"))
        #expect(password.contains("Compression=yes"))
        #expect(password.contains("ConnectTimeout=30"))
        #expect(password.contains("PreferredAuthentications=keyboard-interactive,password"))
        #expect(password.contains("PubkeyAuthentication=no"))
        // FR-073: three password tries, ssh's own count.
        #expect(password.contains("NumberOfPasswordPrompts=3"))
        #expect(password.contains("UserKnownHostsFile=/var/folders/x/T/afm-abcdefgh/k-XXXXXX " + NSHomeDirectory() + "/.ssh/known_hosts"))
        let agent = SSHCommandLine.master(Connection(name: "a", host: "alias", auth: .agent), resolved: SSHResolvedConfig(),
                                          paths: Self.paths, askPass: Self.askPass, base: Self.base).arguments
        #expect(agent.suffix(4) == ["-o", "PreferredAuthentications=publickey", "--", "alias"])
        #expect(!agent.contains("-p") && !agent.contains("-l") && !agent.contains("-i"))
        // Every master carries the guards (contract guarantee 2).
        for args in [password, agent] {
            for guardOption in ["ClearAllForwardings=yes", "ForwardAgent=no", "UpdateHostKeys=no", "StrictHostKeyChecking=ask",
                                "BatchMode=no"] {
                #expect(args.contains(guardOption))
            }
        }
    }

    @Test func knownHostsValueQuotesSpaces() {
        let paths = try! SessionPaths(runFolder: "/tmp/a b", tag: "XXXXXX", askPassSocket: "/tmp/a b/a-1")
        let files = SSHCommandLine.knownHostsFiles(paths: paths, resolved: SSHResolvedConfig(userKnownHostsFiles: ["/k"]),
                                                   useConfig: true)
        #expect(files == ["/tmp/a b/k-XXXXXX", "/k"])
        #expect(SSHCommandLine.quoteConfigValue("/tmp/a b/k") == "\"/tmp/a b/k\"")
    }

    @Test func clientCheckExitResolve() {
        let client = SSHCommandLine.client(paths: Self.paths, host: "prod.example.com", base: Self.base)
        #expect(client.executable == "/usr/bin/sftp")
        #expect(client.arguments == ["-b", "-", "-F", "/dev/null", "-o", "ControlMaster=no",
                                     "-o", "ControlPath=/var/folders/x/T/afm-abcdefgh/c-XXXXXX",
                                     "-o", "ProxyCommand=/usr/bin/false", "-o", "LogLevel=ERROR", "--", "prod.example.com"])
        #expect(client.environment["SSH_ASKPASS"] == nil)
        #expect(client.environment["AFM_ASKPASS_TOKEN"] == nil)
        #expect(SSHCommandLine.check(paths: Self.paths, host: "h", base: Self.base).arguments
            == ["-F", "/dev/null", "-S", Self.paths.controlSocket, "-o", "LogLevel=ERROR", "-O", "check", "--", "h"])
        #expect(SSHCommandLine.exit(paths: Self.paths, host: "h", base: Self.base).arguments
            == ["-F", "/dev/null", "-S", Self.paths.controlSocket, "-o", "LogLevel=ERROR", "-O", "exit", "--", "h"])
        #expect(SSHCommandLine.resolve(connection(.agent), base: Self.base).arguments
            == ["-G", "-p", "2222", "-l", "deploy", "--", "prod.example.com"])
        #expect(SSHCommandLine.resolve(connection(.agent, options: ConnectionOptions(useSSHConfig: false)), base: Self.base)
            .arguments == ["-G", "-F", "/dev/null", "-p", "2222", "-l", "deploy", "--", "prod.example.com"])
        #expect(SSHCommandLine.resolve(alias: "prod", base: Self.base).arguments == ["-G", "--", "prod"])
    }

    @Test func environmentAllowList() {
        let env = SSHCommandLine.environment(base: Self.base, askPass: nil)
        #expect(Set(env.keys) == ["HOME", "USER", "LOGNAME", "PATH", "SSH_AUTH_SOCK", "TMPDIR", "LC_ALL"])
        #expect(env["LC_ALL"] == "en_US.UTF-8")
        #expect(env["DISPLAY"] == nil && env["TERM"] == nil && env["SECRET_TOKEN"] == nil && env["LANG"] == nil)
    }

    @Test func noSecretInAnyArgument() {
        let secret = "hunter2-secret"
        var draft = ConnectionDraft(name: "p", host: "h", method: .password)
        draft.password = secret
        let c = draft.connection()
        let all = [
            SSHCommandLine.master(c, resolved: SSHResolvedConfig(), paths: Self.paths, askPass: Self.askPass, base: Self.base),
            SSHCommandLine.client(paths: Self.paths, host: "h", base: Self.base),
            SSHCommandLine.check(paths: Self.paths, host: "h", base: Self.base),
            SSHCommandLine.resolve(c, base: Self.base),
        ]
        for invocation in all {
            #expect(!invocation.arguments.joined().contains(secret))
            #expect(!invocation.environment.values.joined().contains(secret))
            // The token routes prompts; it is only ever in the master's environment, never an argument.
            #expect(!invocation.arguments.joined().contains(Self.askPass.token))
        }
    }

    @Test func socketPathLengthGuard() {
        let sixty = "/" + String(repeating: "t", count: 59)
        let folder = SessionPaths.runFolder(tmp: sixty, random: "abcdefgh", uid: 501)
        #expect(folder == sixty + "/afm-abcdefgh")
        let long = "/" + String(repeating: "t", count: 95)
        #expect(SessionPaths.runFolder(tmp: long, random: "abcdefgh", uid: 501) == "/private/tmp/afm-501-abcdefgh")
        #expect(throws: SessionPathError.self) {
            try SessionPaths(runFolder: long, tag: "XXXXXX", askPassSocket: "/tmp/a")
        }
        #expect(throws: Never.self) {
            try SessionPaths(runFolder: folder, tag: "XXXXXX", askPassSocket: folder + "/a-YYYYYY")
        }
    }
}
