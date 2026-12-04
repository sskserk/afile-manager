import Foundation

// 030: reading `~/.ssh/config` for Import (Host aliases) and `ssh -G` output (the effective values).
// Never written (amendment item 3).

/// One `Host` alias that Import can offer.
public struct SSHConfigHost: Sendable, Equatable {
    public let alias: String
    /// The `IdentityFile` named under that Host, if any (`~` kept as written).
    public let identityFile: String?
    public let sourceFile: String

    public init(alias: String, identityFile: String?, sourceFile: String) {
        self.alias = alias
        self.identityFile = identityFile
        self.sourceFile = sourceFile
    }
}

/// The Host aliases of a config file and the files it includes (research R9).
public enum SSHConfigHosts {
    public static let maxDepth = 16

    /// `text` is the main file's text (its name `source`). `includes` resolves an `Include` argument
    /// (relative to `~/.ssh`, globbed) to file paths; `read` gives a file's text. Wildcard (`*`, `?`) and
    /// negated (`!`) patterns are skipped, `Match` blocks are skipped, aliases are de-duplicated ignoring
    /// case, in file order.
    public static func parse(text: String, source: String = "~/.ssh/config",
                             includes: (String) -> [String] = { _ in [] },
                             read: (String) -> String? = { _ in nil }) -> [SSHConfigHost] {
        var result: [SSHConfigHost] = []
        var seen = Set<String>()
        var visited: Set<String> = [source]
        collect(text: text, source: source, depth: 0, includes: includes, read: read, visited: &visited,
                seen: &seen, into: &result)
        return result
    }

    private static func collect(text: String, source: String, depth: Int, includes: (String) -> [String],
                                read: (String) -> String?, visited: inout Set<String>, seen: inout Set<String>,
                                into result: inout [SSHConfigHost]) {
        var current: [String] = []
        var identity: String?
        var inMatch = false
        func flush() {
            for alias in current where seen.insert(alias.lowercased()).inserted {
                result.append(SSHConfigHost(alias: alias, identityFile: identity, sourceFile: source))
            }
            current = []
            identity = nil
        }
        for rawLine in text.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "\n" || $0 == "\r\n" }) {
            let line = rawLine.trimmingCharacters(in: CharacterSet(charactersIn: " \t\r"))
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }
            let (keyword, arguments) = split(line)
            switch keyword.lowercased() {
            case "host":
                flush()
                inMatch = false
                current = arguments.filter { !$0.contains("*") && !$0.contains("?") && !$0.hasPrefix("!") }
            case "match":
                flush()
                inMatch = true
            case "identityfile":
                if !inMatch, !current.isEmpty, identity == nil { identity = arguments.first }
            case "include":
                guard depth < maxDepth else { continue }
                // File order: the aliases above come first.
                flush()
                for argument in arguments {
                    for file in includes(argument) where visited.insert(file).inserted {
                        guard let included = read(file) else { continue }
                        // An Include inside a Host block applies to it; aliases inside are listed anyway.
                        collect(text: included, source: file, depth: depth + 1, includes: includes, read: read,
                                visited: &visited, seen: &seen, into: &result)
                    }
                }
            default:
                break
            }
        }
        flush()
    }

    /// `Keyword args`, `Keyword=args`, quoted arguments.
    static func split(_ line: String) -> (String, [String]) {
        var keyword = ""
        var index = line.startIndex
        while index < line.endIndex, !line[index].isWhitespace, line[index] != "=" {
            keyword.append(line[index])
            index = line.index(after: index)
        }
        var rest = line[index...].drop(while: { $0.isWhitespace })
        if rest.hasPrefix("=") { rest = rest.dropFirst().drop(while: { $0.isWhitespace }) }
        return (keyword, words(String(rest)))
    }

    /// Whitespace-separated words; `"…"` keeps spaces; a `#` outside quotes starts a comment.
    static func words(_ text: String) -> [String] {
        var out: [String] = []
        var word = ""
        var inQuotes = false
        var hasWord = false
        for character in text {
            if character == "\"" {
                inQuotes.toggle()
                hasWord = true
            } else if !inQuotes, character == "#" {
                break
            } else if !inQuotes, character.isWhitespace {
                if hasWord { out.append(word) }
                word = ""
                hasWord = false
            } else {
                word.append(character)
                hasWord = true
            }
        }
        if hasWord { out.append(word) }
        return out
    }
}

/// `ssh -G` output: the values `ssh` would use, read without connecting (research R9).
public struct SSHResolvedConfig: Sendable, Equatable {
    public var hostName: String?
    public var user: String?
    public var port: Int?
    public var identityFiles: [String]
    public var userKnownHostsFiles: [String]
    public var proxyJump: String?
    public var hashKnownHosts: Bool

    public init(hostName: String? = nil, user: String? = nil, port: Int? = nil, identityFiles: [String] = [],
                userKnownHostsFiles: [String] = [], proxyJump: String? = nil, hashKnownHosts: Bool = false) {
        self.hostName = hostName
        self.user = user
        self.port = port
        self.identityFiles = identityFiles
        self.userKnownHostsFiles = userKnownHostsFiles
        self.proxyJump = proxyJump
        self.hashKnownHosts = hashKnownHosts
    }

    /// Lower-case `key value` lines; `~` expanded with `home`.
    public static func parse(_ text: String, home: String = NSHomeDirectory()) -> SSHResolvedConfig {
        var config = SSHResolvedConfig()
        func expand(_ path: String) -> String { ConnectionDraft.expand(path, home: home) }
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard let space = line.firstIndex(of: " ") else { continue }
            let key = line[..<space].lowercased()
            let value = line[line.index(after: space)...].trimmingCharacters(in: .whitespaces)
            switch key {
            case "hostname": config.hostName = value
            case "user": config.user = value
            case "port": config.port = Int(value)
            case "identityfile": config.identityFiles.append(expand(value))
            case "userknownhostsfile":
                config.userKnownHostsFiles = SSHConfigHosts.words(value).map(expand)
            case "proxyjump": config.proxyJump = value == "none" ? nil : value
            case "hashknownhosts": config.hashKnownHosts = value == "yes"
            default: break
            }
        }
        return config
    }
}

extension SSHConfigHosts {
    /// The aliases of `<home>/.ssh/config` and the files it `Include`s (relative names under `<home>/.ssh`,
    /// `~/` expanded, globs matched, in sorted order as `ssh` does). Empty when there is no config. Reads
    /// files only when Import's menu opens (T070); never writes.
    public static func load(home: String = NSHomeDirectory()) -> [SSHConfigHost] {
        let main = home + "/.ssh/config"
        guard let text = readText(main) else { return [] }
        return parse(text: text, source: main, includes: { includeFiles($0, home: home) }, read: readText)
    }

    /// An `Include` argument as files: `~/x` under home, a relative name under `~/.ssh`, globbed.
    static func includeFiles(_ argument: String, home: String) -> [String] {
        let pattern: String
        if argument.hasPrefix("~/") {
            pattern = home + "/" + argument.dropFirst(2)
        } else if argument.hasPrefix("/") {
            pattern = argument
        } else {
            pattern = home + "/.ssh/" + argument
        }
        var result = glob_t()
        defer { globfree(&result) }
        guard glob(pattern, 0, nil, &result) == 0 else { return [] }
        var files: [String] = []
        for index in 0..<Int(result.gl_pathc) {
            if let path = result.gl_pathv[index] { files.append(String(cString: path)) }
        }
        return files.sorted()
    }

    /// A config file's text: a regular file of at most 1 MB, else nil.
    static func readText(_ path: String) -> String? {
        let url = URL(filePath: path, directoryHint: .notDirectory)
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true, (values.fileSize ?? 0) <= 1024 * 1024,
              let data = try? Data(contentsOf: url) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
}

/// 030 US3-9 (T070): the sheet's fields from a `~/.ssh/config` alias and its `ssh -G` values.
public enum SSHConfigImport {
    /// Name and Host = the alias (the name numbered when another connection has it); User and Port as `ssh -G`
    /// resolves them (port 22 left empty: the default); Key file when the alias names an `IdentityFile`, else
    /// SSH agent; "Use ~/.ssh/config for this host" on. The rest of `draft` (id, group, start folder, the
    /// other options) is kept; no secret is touched.
    public static func fill(_ draft: ConnectionDraft, alias host: SSHConfigHost, resolved: SSHResolvedConfig,
                            list: ConnectionList, home: String = NSHomeDirectory()) -> ConnectionDraft {
        var draft = draft
        draft.name = list.isConnectionNameFree(host.alias, for: draft.id) ? host.alias : list.uniqueName(for: host.alias)
        draft.host = host.alias
        draft.user = resolved.user ?? ""
        draft.port = resolved.port.map { $0 == 22 ? "" : String($0) } ?? ""
        if let identity = host.identityFile {
            draft.method = .keyFile
            draft.keyPath = ConnectionDraft.expand(identity, home: home)
        } else {
            draft.method = .agent
        }
        draft.password = nil
        draft.passphrase = nil
        draft.options.useSSHConfig = true
        return draft
    }
}
