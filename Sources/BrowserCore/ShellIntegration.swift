import Foundation

/// Which shell the terminal runs, for its session hooks (012).
public enum ShellKind: Sendable, Equatable {
    case zsh, bash, other

    public init(path: String) {
        switch (path as NSString).lastPathComponent {
        case "zsh": self = .zsh
        case "bash": self = .bash
        default: self = .other
        }
    }

    /// Whether the hooks (OSC 7, OSC 133) are installed. Only zsh also gets the follow handler,
    /// which it announces with `ShellIntegration.followCapabilityCode` once it is registered (016).
    public var hasHooks: Bool { self != .other }
}

/// How the terminal starts the user's login shell (012, research R4–R5).
public struct ShellLaunchPlan: Sendable, Equatable {
    public let executable: String
    public let args: [String]
    /// argv[0]; a leading `-` makes a login shell.
    public let execName: String?
    /// `NAME=value` strings.
    public let environment: [String]
    public let kind: ShellKind
}

public enum ShellLaunch {
    /// The fallback when `$SHELL` is unset or not executable.
    public static let fallbackShell = "/bin/zsh"

    /// The shell to run: `$SHELL` when it is an executable file, else zsh.
    public static func shellPath(environment: [String: String],
                                 isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }) -> String {
        if let shell = environment["SHELL"], shell.hasPrefix("/"), isExecutable(shell) { return shell }
        return fallbackShell
    }

    /// The launch for `shell`, with the session hooks in `integrationFolder` (from
    /// `ShellIntegration.install`), based on the app's `environment`.
    public static func plan(shell: String, integrationFolder: URL?, environment: [String: String]) -> ShellLaunchPlan {
        let kind = integrationFolder == nil ? .other : ShellKind(path: shell)
        let name = (shell as NSString).lastPathComponent
        var env = environment
        env["TERM"] = "xterm-256color"
        env["COLORTERM"] = "truecolor"
        env["TERM_PROGRAM"] = "FileManager"
        if env["LANG"] == nil, env["LC_ALL"] == nil, env["LC_CTYPE"] == nil { env["LANG"] = "en_US.UTF-8" }
        env["FM_USER_ZDOTDIR"] = nil
        var args: [String] = []
        switch kind {
        case .zsh:
            if let user = environment["ZDOTDIR"] { env["FM_USER_ZDOTDIR"] = user }
            env["ZDOTDIR"] = integrationFolder?.path(percentEncoded: false).trimmingTrailingSlash
        case .bash:
            if let folder = integrationFolder {
                args = ["--rcfile", folder.appending(path: ShellIntegration.bashrcName).path(percentEncoded: false), "-i"]
            }
        case .other:
            break
        }
        let execName: String? = kind == .bash ? nil : "-" + name
        let pairs = env.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
        return ShellLaunchPlan(executable: shell, args: args, execName: execName, environment: pairs, kind: kind)
    }
}

/// The session-only hooks for zsh and bash (012, research R5–R6). They report the folder (OSC 7) and
/// the prompt marks (OSC 133). zsh also reads a private named pipe through which the app keeps it, at
/// its idle prompt and invisibly, in the active pane's folder (016, research R1–R4). The user's
/// dotfiles are sourced, never changed.
public enum ShellIntegration {
    public static let zshenvName = ".zshenv"
    public static let bashrcName = "bashrc"
    /// The named pipe (FIFO) in the private folder that the zsh follow handler reads.
    public static let followPipeName = "follow"
    /// The private OSC code with which the zsh hook says the follow handler is in place (payload
    /// `follow=1`). The app sends nothing before it.
    public static let followCapabilityCode = 7701
    /// The longest request: a pipe write up to this size is atomic, so a request never arrives
    /// split or mixed with another (`PIPE_BUF`).
    public static let maxRequestBytes = Int(PIPE_BUF)

    /// What the app writes into the pipe to move the shell to `folder`: its bytes and a NUL. Nil for
    /// an empty or relative path, a path holding NUL, or one too long for one atomic write.
    public static func followRequest(folder: String) -> [UInt8]? {
        let bytes = Array(folder.utf8)
        guard bytes.first == UInt8(ascii: "/"), !bytes.contains(0),
              bytes.count + 1 <= maxRequestBytes else { return nil }
        return bytes + [0]
    }

    /// Creates a private folder (0700) in `base` holding the hook scripts (0600).
    public static func install(in base: URL = FileManager.default.temporaryDirectory) throws -> URL {
        let folder = base.appending(path: "FileManager-shell-\(UUID().uuidString)", directoryHint: .isDirectory)
        let files = FileManager.default
        try files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        for (name, text) in [(zshenvName, zshenv), (bashrcName, bashrc)] {
            let url = folder.appending(path: name, directoryHint: .notDirectory)
            guard files.createFile(atPath: url.path(percentEncoded: false), contents: Data(text.utf8),
                                   attributes: [.posixPermissions: 0o600]) else {
                try? files.removeItem(at: folder)
                throw CocoaError(.fileWriteUnknown)
            }
        }
        // 016: the follow pipe. Without it the shell still runs; the hook then announces no follow.
        _ = mkfifo(folder.appending(path: followPipeName).path(percentEncoded: false), 0o600)
        return folder
    }

    /// Removes a folder made by `install` (only one of ours: checked by name).
    public static func remove(_ folder: URL) {
        guard folder.lastPathComponent.hasPrefix("FileManager-shell-") else { return }
        try? FileManager.default.removeItem(at: folder)
    }

    /// At launch: removes hook folders left by an earlier run that ended without cleaning up (a
    /// crash). zsh reads them only while starting, so even a live shell doesn't need them later.
    public static func removeStale(in base: URL = FileManager.default.temporaryDirectory) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: base.path(percentEncoded: false))) ?? []
        for name in names where name.hasPrefix("FileManager-shell-") {
            remove(base.appending(path: name, directoryHint: .isDirectory))
        }
    }

    /// zsh: `ZDOTDIR` points here. The user's `ZDOTDIR` is put back first, so zsh reads the user's
    /// `.zprofile`, `.zshrc` and `.zlogin` as always.
    public static let zshenv = #"""
    # FileManager terminal (features 012, 016): session hooks. Sources the user's own files; changes none.
    builtin typeset -g __fm_pipe="$ZDOTDIR/follow"
    if [[ -n "${FM_USER_ZDOTDIR+X}" ]]; then
      builtin export ZDOTDIR="$FM_USER_ZDOTDIR"
      builtin unset FM_USER_ZDOTDIR
    else
      builtin unset ZDOTDIR
    fi
    {
      builtin typeset __fm_file="${ZDOTDIR-$HOME}/.zshenv"
      [[ ! -r "$__fm_file" ]] || builtin source -- "$__fm_file"
    } always {
      builtin unset __fm_file
      if [[ -o interactive ]]; then
        __fm_osc7() {
          builtin emulate -L zsh -o extendedglob
          local LC_ALL=C
          builtin printf '\e]7;file://%s%s\a' "$HOST" "${PWD//(#m)[^A-Za-z0-9\/._~-]/%${(l:2::0:)$(( [##16] #MATCH ))}}"
        }
        __fm_precmd() {
          local __fm_status=$?
          if [[ -n $__fm_ran ]]; then
            builtin printf '\e]133;D;%s\a' "$__fm_status"
            builtin unset __fm_ran
          fi
          __fm_osc7
          builtin printf '\e]133;A\a'
          # Once, after the user's .zshrc: open the follow pipe (close-on-exec, so programs never
          # inherit it) and watch it while the line editor waits for a key (016).
          # `__fm_fd` is declared base 10 first: `__fm_osc7`'s `[##16]` would otherwise leak into the
          # integer `sysopen` creates (fd 12 read back as "C").
          if [[ -z $__fm_bound ]]; then
            __fm_bound=1
            builtin typeset -gi 10 __fm_fd
            if [[ -p $__fm_pipe ]] && builtin zmodload -F zsh/system b:sysopen 2>/dev/null &&
               builtin sysopen -rw -o cloexec -u __fm_fd "$__fm_pipe" 2>/dev/null; then
              builtin zle -N __fm_follow
              builtin zle -F -w $__fm_fd __fm_follow
              builtin printf '\e]7701;follow=1\a'
            fi
          fi
        }
        # zle calls this only while it waits for a key at the prompt, when the app wrote folders
        # (each ended by NUL) into the pipe: go to the newest, quietly, keep the line, redraw.
        __fm_follow() {
          local __fm_req= __fm_last= __fm_fn
          while IFS= builtin read -r -t 0 -d '' -u $1 __fm_req; do __fm_last=$__fm_req; done
          [[ -n $__fm_last ]] || return 0
          builtin cd -q -- "$__fm_last" 2>/dev/null
          __fm_osc7
          for __fm_fn in precmd $precmd_functions; do
            [[ $__fm_fn == __fm_precmd ]] && continue
            (( $+functions[$__fm_fn] )) && "$__fm_fn" >/dev/null 2>&1
          done
          builtin zle reset-prompt
        }
        __fm_preexec() {
          __fm_ran=1
          builtin printf '\e]133;C\a'
        }
        builtin autoload -Uz add-zsh-hook
        add-zsh-hook precmd __fm_precmd
        add-zsh-hook preexec __fm_preexec
      else
        builtin unset __fm_pipe
      fi
    }

    """#

    /// bash: `--rcfile` this file. It runs bash's login files first, then adds the hooks.
    public static let bashrc = #"""
    # FileManager terminal (feature 012): bash's login files, then session hooks. Changes no file.
    if [ -r /etc/profile ]; then . /etc/profile; fi
    if [ -r "$HOME/.bash_profile" ]; then . "$HOME/.bash_profile"
    elif [ -r "$HOME/.bash_login" ]; then . "$HOME/.bash_login"
    elif [ -r "$HOME/.profile" ]; then . "$HOME/.profile"
    fi
    __fm_osc7() {
      local LC_ALL=C p="$PWD" out= c n i
      for (( i = 0; i < ${#p}; i++ )); do
        c=${p:i:1}
        case $c in
          [A-Za-z0-9/._~-]) out+=$c ;;
          *) printf -v n '%d' "'$c"; printf -v c '%%%02X' $(( (n + 256) % 256 )); out+=$c ;;
        esac
      done
      printf '\e]7;file://%s%s\a' "$HOSTNAME" "$out"
    }
    __fm_precmd() {
      local s=$?
      printf '\e]133;D;%s\a' "$s"
      __fm_osc7
      printf '\e]133;A\a'
    }
    # The active pane follows this shell's `cd` (OSC 7). bash doesn't follow the panes (016 research
    # R5): `bind -x` can't redraw the prompt, and nothing is ever typed onto the user's line.
    PROMPT_COMMAND="__fm_precmd${PROMPT_COMMAND:+; $PROMPT_COMMAND}"

    """#
}

/// Writes one follow request into the zsh hook's pipe (016, data-model.md Follow request).
public enum FollowChannel {
    /// Never blocks. False when nobody reads the pipe (the shell was replaced), the path is not a
    /// FIFO (or is a link), or the write didn't go through whole.
    public static func send(_ bytes: [UInt8], to pipe: URL) -> Bool {
        guard !bytes.isEmpty, bytes.count <= ShellIntegration.maxRequestBytes else { return false }
        let fd = open(pipe.path(percentEncoded: false), O_WRONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFIFO else { return false }
        let written = bytes.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
        return written == bytes.count
    }
}
