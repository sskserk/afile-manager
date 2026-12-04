import Foundation

// 030: `sftp -b -` scripts (research R6) and their echoed output.

public enum SFTPQuoteError: Error, Sendable, Equatable {
    /// A line break, a NUL or a replacement character (bytes that weren't UTF-8): a script line can't carry it.
    case unusable(String)
}

/// Quoting for `sftp`'s own argument splitter (`makeargv`): no quotes, a `\` before every ASCII character other
/// than letters, digits and `/._-`. Unquoted, `\x` is a literal `x` for every command, and a glob character stays
/// escaped for the server-side glob, which reads it as literal. Inside `"…"` a glob character can't be escaped at
/// all (`"a\*"` looks for `a\*`, `"a*"` globs): found against a real server, so double quotes are never used.
public enum SFTPQuote {
    public static func path(_ p: String) throws(SFTPQuoteError) -> String {
        guard isUsable(p) else { throw .unusable(p) }
        var out = ""
        for scalar in p.unicodeScalars {
            if scalar.isASCII, !plain(scalar) { out.append("\\") }
            out.unicodeScalars.append(scalar)
        }
        return out
    }

    private static func plain(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar {
        case "a"..."z", "A"..."Z", "0"..."9", "/", ".", "_", "-": true
        default: false
        }
    }

    /// Whether a name or path can go into a script line.
    public static func isUsable(_ p: String) -> Bool {
        !p.unicodeScalars.contains { $0 == "\n" || $0 == "\r" || $0 == "\0" || $0 == "\u{FFFD}" }
    }
}

/// One line of a script (data-model.md `SFTPCommand`).
public enum SFTPCommand: Sendable, Equatable {
    case cd(String)
    case pwd
    /// `ls -lnaf [path]`.
    case ls(String?)
    /// `ls -lna path`: one file's size and date (`sftp`'s `ls` has no `-d`; found against a real server).
    case lsItem(String)
    case mkdir(String, ignoreExisting: Bool)
    case rm(String)
    case rmdir(String)
    /// `get [-p] remote local`: `preserve` keeps the dates and mode.
    case get(String, String, preserve: Bool = true)
    /// `put [-p] local remote`.
    case put(String, String, preserve: Bool = true)
    /// `chmod <octal> path`.
    case chmod(UInt16, String)
    /// `replace` false gives `rename -l`, which fails when the target exists.
    case rename(String, String, replace: Bool)
    case link(String, String)
    /// 031: `ln -s target link`. `sftp` makes the link's path absolute but keeps the target as given, so a relative
    /// target stays relative (research R4).
    case symlink(target: String, link: String)
    /// 031: `ls -la path`: the server's own long names (owner and group by name, research R6).
    case lsNames(String)
    case version
    /// Any of the above, its failure not ending the script (`-` prefix).
    indirect case ignoringErrors(SFTPCommand)

    /// The line without its `-` prefix.
    func line() throws(SFTPQuoteError) -> String {
        switch self {
        case .cd(let path): "cd " + (try SFTPQuote.path(path))
        case .pwd: "pwd"
        case .ls(let path): try path.map { p throws(SFTPQuoteError) in "ls -lnaf " + (try SFTPQuote.path(p)) } ?? "ls -lnaf"
        case .lsItem(let path): "ls -lna " + (try SFTPQuote.path(path))
        case .mkdir(let path, _): "mkdir " + (try SFTPQuote.path(path))
        case .rm(let path): "rm " + (try SFTPQuote.path(path))
        case .rmdir(let path): "rmdir " + (try SFTPQuote.path(path))
        case .get(let remote, let local, let preserve):
            (preserve ? "get -p " : "get ") + (try SFTPQuote.path(remote)) + " " + (try SFTPQuote.path(local))
        case .put(let local, let remote, let preserve):
            (preserve ? "put -p " : "put ") + (try SFTPQuote.path(local)) + " " + (try SFTPQuote.path(remote))
        case .chmod(let mode, let path): "chmod " + String(mode, radix: 8) + " " + (try SFTPQuote.path(path))
        case .rename(let from, let to, let replace):
            (replace ? "rename " : "rename -l ") + (try SFTPQuote.path(from)) + " " + (try SFTPQuote.path(to))
        case .link(let from, let to): "ln " + (try SFTPQuote.path(from)) + " " + (try SFTPQuote.path(to))
        case .symlink(let target, let link): "ln -s " + (try SFTPQuote.path(target)) + " " + (try SFTPQuote.path(link))
        case .lsNames(let path): "ls -la " + (try SFTPQuote.path(path))
        case .version: "version"
        case .ignoringErrors(let inner): try inner.line()
        }
    }

    var ignoresErrors: Bool {
        switch self {
        case .ignoringErrors: true
        case .mkdir(_, let ignore): ignore
        default: false
        }
    }
}

/// One echoed command and the lines it printed.
public struct SFTPBatchSection: Sendable, Equatable {
    /// The command as echoed, without `sftp> ` (and without a `-` prefix).
    public let command: String
    public let lines: [String]

    public init(command: String, lines: [String]) {
        self.command = command
        self.lines = lines
    }
}

public enum SFTPBatch {
    public static let echoPrefix = "sftp> "

    /// The script: one line per command, a leading `-` when its failure must not end the script.
    public static func script(_ commands: [SFTPCommand]) throws(SFTPQuoteError) -> String {
        var out = ""
        for command in commands {
            out += (command.ignoresErrors ? "-" : "") + (try command.line()) + "\n"
        }
        return out
    }

    /// Splits stdout on `sftp> ` echo lines. Lines before the first echo are dropped.
    public static func sections(_ lines: [String]) -> [SFTPBatchSection] {
        var result: [SFTPBatchSection] = []
        var command: String?
        var body: [String] = []
        for line in lines {
            if line.hasPrefix(echoPrefix) {
                if let command { result.append(SFTPBatchSection(command: command, lines: body)) }
                var echoed = String(line.dropFirst(echoPrefix.count))
                if echoed.hasPrefix("-") { echoed.removeFirst() }
                command = echoed
                body = []
            } else if command != nil {
                body.append(line)
            }
        }
        if let command { result.append(SFTPBatchSection(command: command, lines: body)) }
        return result
    }

    /// A failure `sftp` reports on stderr while still exiting 0: `ls` of a folder it may enter but not read
    /// (`remote readdir("/x"): Permission denied`), found against a real server; the listing would look empty.
    public static func isSoftFailure(stderr: String) -> Bool {
        stderr.contains("remote readdir(") || stderr.contains("Couldn't read directory")
    }

    /// stderr without `debug1:`/`debug2:`/`debug3:` lines.
    public static func withoutDebugLines(_ stderr: String) -> String {
        guard stderr.contains("debug") else { return stderr }
        return stderr.split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.hasPrefix("debug1: ") && !$0.hasPrefix("debug2: ") && !$0.hasPrefix("debug3: ") }
            .joined(separator: "\n")
    }

    public static func sections(_ stdout: String) -> [SFTPBatchSection] {
        sections(stdout.split(separator: "\n", omittingEmptySubsequences: false).map(String.init))
    }
}
