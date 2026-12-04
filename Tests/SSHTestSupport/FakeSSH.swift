import Foundation
import BrowserCore

// 030 T126 (FR-103): a fake `ssh`/`sftp` for fast session tests with real processes but no server.
//
// One shell script plays both programs (`SSHTools(ssh: script, sftp: script)`). It reads its canned answers from
// `$HOME/fake/` (HOME is one of the few variables the app passes to ssh), so each test writes its own:
//   master       "ok" (default): create the control socket file and wait; "refuse": print the text in
//                `master-stderr` and exit 255; "hang": never sign in (a server that doesn't answer)
//   password     (030 follow-up) when present, the master signs in with this password first: it asks
//                `$SSH_ASKPASS "fake@fake.example.com's password: "` (the app's real askpass helper, over its
//                socket) up to three times, as ssh does, then refuses like a server ("Permission denied (…)")
//   home         the folder `pwd` prints (default /home/fake)
//   ls/<path>    what `ls -lnaf` prints after `cd <path>` (path with `/` as `_`); missing: `cd` fails
//   log          every command line run, appended
// Use `FakeSSH(folder:)`, then `fake.tools`, `fake.environment` and `fake.paths` to build an SFTPSession.

struct FakeSSH {
    let folder: String
    let home: String
    let script: String
    let paths: SessionPaths

    init() throws {
        folder = LocalSSHServer.canonical(NSTemporaryDirectory()) + "/aff-" + LocalSSHServer.randomTag(6)
        home = folder + "/home"
        script = folder + "/fake-ssh"
        try FileManager.default.createDirectory(atPath: home + "/fake/ls", withIntermediateDirectories: true)
        try Self.body.write(toFile: script, atomically: true, encoding: .utf8)
        chmod(script, 0o755)
        paths = try SessionPaths(runFolder: folder, tag: "FAKE01", askPassSocket: folder + "/a")
    }

    var tools: SSHTools { SSHTools(ssh: script, sftp: script) }
    var environment: [String: String] { LocalSSHServer.clientEnvironment(home: home) }

    func set(_ name: String, _ text: String) throws {
        try text.write(toFile: home + "/fake/" + name, atomically: true, encoding: .utf8)
    }

    func listing(_ path: String, _ lines: [String]) throws {
        try set("ls/" + path.replacingOccurrences(of: "/", with: "_"), lines.joined(separator: "\n") + "\n")
    }

    var log: [String] {
        ((try? String(contentsOfFile: home + "/fake/log", encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    }

    @MainActor
    func session(_ connection: Connection = Connection(name: "fake", host: "fake.example.com", user: "fake", auth: .agent,
                                                       options: ConnectionOptions(useSSHConfig: false))) -> SFTPSession {
        SFTPSession(connection: connection, paths: paths, askPassExecutable: "/usr/bin/false", runner: LiveProcessRunner(),
                    watcher: LiveFileAppearanceWatcher(), environment: environment, tools: tools, home: home)
    }

    func remove() { try? FileManager.default.removeItem(atPath: folder) }

    /// How many times the fake master asked for its password.
    var passwordAsks: Int {
        ((try? String(contentsOfFile: home + "/fake/asked", encoding: .utf8)) ?? "").split(separator: "\n").count
    }

    static let body = #"""
    #!/bin/sh
    F="$HOME/fake"
    echo "$*" >> "$F/log"
    case " $* " in
    *" -G "*)
        echo "user fake"; echo "hostname fake.example.com"; echo "port 22"; echo "userknownhostsfile $HOME/kh"
        exit 0 ;;
    *" -O check "*|*" -O exit "*)
        exit 0 ;;
    *" -M "*)
        if [ -f "$F/password" ]; then
            want=$(cat "$F/password"); n=0
            while :; do
                got=$("$SSH_ASKPASS" "fake@fake.example.com's password: ") || {
                    echo "fake: askpass ended" >&2; exit 255; }
                echo "asked" >> "$F/asked"
                [ "$got" = "$want" ] && break
                n=$((n+1))
                if [ $n -ge 3 ]; then
                    echo "fake@fake.example.com: Permission denied (publickey,password)." >&2; exit 255
                fi
                echo "Permission denied, please try again." >&2
            done
        fi
        mode=$(cat "$F/master" 2>/dev/null || echo ok)
        if [ "$mode" = refuse ]; then cat "$F/master-stderr" >&2; exit 255; fi
        if [ "$mode" = hang ]; then trap 'exit 255' TERM INT; while :; do sleep 1 & wait $!; done; fi
        sock=""; prev=""
        for a in "$@"; do [ "$prev" = "-S" ] && sock="$a"; prev="$a"; done
        : > "$sock"
        trap 'rm -f "$sock"; exit 0' TERM INT
        while :; do sleep 1 & wait $!; done ;;
    *" -b - "*)
        home=$(cat "$F/home" 2>/dev/null || echo /home/fake)
        cwd="$home"
        while IFS= read -r line; do
            echo "sftp> $line"
            cmd="${line#-}"
            case "$cmd" in
            pwd) echo "Remote working directory: $cwd" ;;
            version) echo "SFTP protocol version 3" ;;
            "cd "*)
                target=$(printf '%s' "${cmd#cd }" | sed 's/\\\(.\)/\1/g')
                key=$(printf '%s' "$target" | tr '/' '_')
                if [ -f "$F/ls/$key" ]; then cwd="$target"
                else
                    echo "Couldn't canonicalize: No such file or directory" >&2
                    [ "$cmd" = "$line" ] && exit 1
                fi ;;
            "ls -lnaf") cat "$F/ls/$(printf '%s' "$cwd" | tr '/' '_')" ;;
            *) echo "Unknown command" >&2; exit 1 ;;
            esac
        done
        exit 0 ;;
    esac
    echo "fake-ssh: unexpected $*" >&2
    exit 2
    """#
}
