import Darwin
import Foundation

/// 024: a path typed into a pane's path field, read back into a folder or a file (spec FR-003, FR-004,
/// data-model.md `TypedPath`). cmdr's Go to folder rules (`~`, absolute, relative to the pane, leading
/// `..` steps up) with 021's display form (`Google Drive/…`) understood. `..` is lexical, like the
/// pane's own `..` row.
public enum TypedPath {
    /// Where typed text leads.
    public enum Outcome: Sendable, Equatable {
        /// Nothing to go to (empty text).
        case empty
        /// A folder (or package, or a link to one).
        case folder(URL)
        /// A file: show its folder with the cursor on `name`.
        case file(folder: URL, name: String)
        /// Nothing is there.
        case notFound(URL)
    }

    /// The text as the user meant it: surrounding whitespace and newlines trimmed (a paste), one pair of
    /// matching quotes removed, a `file://` URL turned into its path.
    public static func clean(_ text: String) -> String {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.count >= 2, let first = text.first, first == "\"" || first == "'", text.last == first {
            text = String(text.dropFirst().dropLast())
        }
        if text.lowercased().hasPrefix("file://"), let url = URL(string: text), url.isFileURL {
            text = url.path(percentEncoded: false)
        }
        return text
    }

    /// The absolute path `text` names; nil for empty text, or relative text with no `base`. Reads no disk.
    public static func resolve(_ text: String, base: URL?, home: URL, display: DisplayPaths) -> URL? {
        let text = display.expand(clean(text))
        if text.isEmpty { return nil }
        var parts: [String]
        var rest: Substring
        if text == "~" || text.hasPrefix("~/") {
            parts = components(home.standardizedFileURL.path(percentEncoded: false))
            rest = text.dropFirst()
        } else if text.hasPrefix("/") {
            parts = []
            rest = Substring(text)
        } else {
            guard let base else { return nil }
            parts = components(base.standardizedFileURL.path(percentEncoded: false))
            rest = Substring(text)
        }
        for part in rest.split(separator: "/", omittingEmptySubsequences: true) {
            switch part {
            case ".": continue
            case "..": if !parts.isEmpty { parts.removeLast() }
            default: parts.append(String(part))
            }
        }
        return URL(filePath: "/" + parts.joined(separator: "/"), directoryHint: .notDirectory)
    }

    /// `resolve`, then one `stat` (through links) to tell a folder from a file.
    public static func locate(_ text: String, base: URL?, home: URL, display: DisplayPaths) -> Outcome {
        guard let url = resolve(text, base: base, home: home, display: display) else { return .empty }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false), isDirectory: &isDirectory) else {
            return .notFound(url)
        }
        let folder = URL(filePath: url.path(percentEncoded: false), directoryHint: .isDirectory)
        if isDirectory.boolValue { return .folder(folder) }
        guard let parent = PathRules.parent(of: url) else { return .folder(folder) }
        return .file(folder: parent, name: url.lastPathComponent)
    }

    static func components(_ path: String) -> [String] {
        path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
    }
}

/// 024: Tab completion of the path field's last component (spec FR-007 – FR-011, data-model.md
/// `PathCompletion`). Shell-like: unique → completed, several → their common prefix, else a list.
public enum PathCompletion {
    /// What to complete: the entries of `folder` whose names start with `prefix`; the text before the
    /// prefix (`head`) is kept exactly as typed.
    public struct Query: Sendable, Equatable {
        public let folder: URL
        public let head: String
        public let prefix: String

        public init(folder: URL, head: String, prefix: String) {
            self.folder = folder
            self.head = head
            self.prefix = prefix
        }
    }

    /// One entry that may complete the text.
    public struct Candidate: Sendable, Equatable, Hashable {
        public let name: String
        /// A folder, package or link to a folder: completed with a trailing `/`.
        public let isFolder: Bool
        public let isHidden: Bool

        public init(name: String, isFolder: Bool, isHidden: Bool = false) {
            self.name = name
            self.isFolder = isFolder
            self.isHidden = isHidden
        }
    }

    /// What one Tab does.
    public enum Step: Sendable, Equatable {
        /// The field's new text.
        case completed(String)
        /// Nothing more in common: offer these (already sorted).
        case choices([Candidate])
        case noMatch
    }

    /// The folder to read and the split of `text`; nil when the folder part names nothing (relative
    /// text without a base) or the text is `~` alone (see `step(for:)`).
    public static func query(for text: String, base: URL?, home: URL, display: DisplayPaths) -> Query? {
        guard text != "~" else { return nil }
        let head: String
        let prefix: String
        if let slash = text.lastIndex(of: "/") {
            head = String(text[...slash])
            prefix = String(text[text.index(after: slash)...])
        } else {
            head = ""
            prefix = text
        }
        guard let folder = TypedPath.resolve(head.isEmpty ? "." : head, base: base, home: home, display: display)
        else { return nil }
        return Query(folder: folder, head: head, prefix: prefix)
    }

    /// The entries offered for `prefix`: case-insensitive prefix match; hidden entries only for a `.`
    /// prefix or when hidden files are shown; folders first, each group in Finder order.
    public static func candidates(prefix: String, from entries: [Candidate], showHidden: Bool) -> [Candidate] {
        let allowHidden = showHidden || prefix.hasPrefix(".")
        return entries
            .filter { (allowHidden || !$0.isHidden) && hasPrefix($0.name, prefix) }
            .sorted { a, b in
                if a.isFolder != b.isFolder { return a.isFolder }
                return a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
    }

    /// The longest prefix all `names` share, ignoring letter case; its characters are the first name's.
    public static func commonPrefix(_ names: [String]) -> String {
        guard var common = names.first.map(Array.init) else { return "" }
        for name in names.dropFirst() {
            let other = Array(name)
            var count = 0
            while count < common.count, count < other.count,
                  String(common[count]).caseInsensitiveCompare(String(other[count])) == .orderedSame {
                count += 1
            }
            common = Array(common.prefix(count))
            if common.isEmpty { break }
        }
        return String(common)
    }

    /// One Tab on `query` given its sorted `matches`.
    public static func step(_ query: Query, matches: [Candidate]) -> Step {
        guard let first = matches.first else { return .noMatch }
        if matches.count == 1 {
            return .completed(completion(query, first))
        }
        let common = commonPrefix(matches.map(\.name))
        if common.count > query.prefix.count {
            return .completed(query.head + common)
        }
        return .choices(matches)
    }

    /// The text after picking `candidate`.
    public static func completion(_ query: Query, _ candidate: Candidate) -> String {
        query.head + candidate.name + (candidate.isFolder ? "/" : "")
    }

    /// The whole Tab: the step for `text`, listing `query.folder` with `list`. `~` alone becomes `~/`.
    public static func step(for text: String, base: URL?, home: URL, display: DisplayPaths, showHidden: Bool,
                            list: (URL) -> [Candidate]?) -> Step {
        if text == "~" { return .completed("~/") }
        guard let query = query(for: text, base: base, home: home, display: display),
              let entries = list(query.folder) else { return .noMatch }
        return step(query, matches: candidates(prefix: query.prefix, from: entries, showHidden: showHidden))
    }

    /// The candidates of a folder already listed (the pane's own): no disk read.
    public static func candidates(of listing: FolderListing) -> [Candidate] {
        listing.entries.map { Candidate(name: $0.name, isFolder: $0.kind.isFolderLike, isHidden: $0.isHidden) }
    }

    /// Reads one folder's names and folder-ness (FR-010): no file contents, nothing recursive. nil when
    /// the folder can't be read.
    public static func list(_ folder: URL) -> [Candidate]? {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .isHiddenKey]
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: folder.resolvingSymlinksInPath(), includingPropertiesForKeys: keys, options: [])
        else { return nil }
        return urls.map { url in
            let name = url.lastPathComponent
            let values = try? url.resourceValues(forKeys: Set(keys))
            var isFolder = values?.isDirectory ?? false
            if values?.isSymbolicLink == true {
                var info = stat()
                isFolder = stat(url.path(percentEncoded: false), &info) == 0 && (info.st_mode & S_IFMT) == S_IFDIR
            }
            return Candidate(name: name, isFolder: isFolder, isHidden: name.hasPrefix(".") || values?.isHidden == true)
        }
    }

    static func hasPrefix(_ name: String, _ prefix: String) -> Bool {
        prefix.isEmpty || name.range(of: prefix, options: [.anchored, .caseInsensitive]) != nil
    }
}

/// 024: the path field's words.
public enum PathEditText {
    public static let label = L10n.tr("fav.pathLabel")
    public static let help = L10n.tr("path.help")
    /// The path display's help: how to start typing.
    public static let fieldHelp = L10n.tr("path.fieldHelp")
    public static let placeholder = L10n.tr("path.placeholder")
    public static let notFound = L10n.tr("path.notFound")
    public static let choicesTitle = L10n.tr("path.choicesTitle")
    public static let goToFolder = L10n.tr("path.goToFolder")
    /// The matches menu shows at most this many rows.
    public static let maxChoices = 500

    public static func more(_ count: Int) -> String { L10n.plural("path.more", count) }
}
