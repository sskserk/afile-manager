import Foundation

// 050 FR-001, FR-009 (plan `ArchivePath`): the app's internal URL for a folder or item inside an archive, so the
// pane's navigation, history and tabs work unchanged. Like `RemoteURL` it is never shown and `isFileURL` is false,
// so local-only code refuses it.

/// A place inside an archive: the archive file, the inner path, and (for an archive inside an archive) the place in
/// the outer archive that holds it.
public struct ArchiveRef: Hashable, Sendable {
    /// The archive file on disk (for an inner archive: its private temporary copy, FR-009).
    public let archive: URL
    /// The inner path ("" is the top level).
    public let inner: String
    /// For an archive inside an archive: the outer archive's folder that holds it (where `..` at its top goes).
    public let outer: URL?

    public init(archive: URL, inner: String = "", outer: URL? = nil) {
        self.archive = archive.standardizedFileURL
        self.inner = ArchivePath.clean(inner).path
        self.outer = outer
    }

    public func with(inner: String) -> ArchiveRef { ArchiveRef(archive: archive, inner: inner, outer: outer) }

    /// What `..` opens: the parent folder inside, or at the top the folder that holds the archive.
    public var parent: URL {
        if !inner.isEmpty { return ArchiveURL.make(with(inner: ArchivePath.parent(inner))) }
        return outer ?? archive.deletingLastPathComponent()
    }

    /// The name shown for the archive (an inner archive's own name, not its temporary one).
    public var archiveName: String { archive.lastPathComponent }
}

public enum ArchiveURL {
    public static let scheme = "x-afm-archive"

    public static func make(_ ref: ArchiveRef) -> URL {
        var components = URLComponents()
        components.scheme = scheme
        components.host = ""
        components.path = ref.archive.path
        var query = [URLQueryItem(name: "in", value: ref.inner)]
        if let outer = ref.outer { query.append(URLQueryItem(name: "outer", value: outer.absoluteString)) }
        components.queryItems = query
        return components.url ?? URL(string: "\(scheme):///")!
    }

    public static func ref(of url: URL) -> ArchiveRef? {
        guard url.scheme == scheme, let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              !components.path.isEmpty else { return nil }
        let inner = components.queryItems?.first { $0.name == "in" }?.value ?? ""
        let outer = components.queryItems?.first { $0.name == "outer" }?.value.flatMap(URL.init(string:))
        return ArchiveRef(archive: URL(filePath: components.path), inner: inner, outer: outer)
    }

    public static func isArchive(_ url: URL) -> Bool { url.scheme == scheme }

    /// The top of `archive` (Return on an archive file, FR-001).
    public static func top(of archive: URL, outer: URL? = nil) -> URL {
        make(ArchiveRef(archive: archive, inner: "", outer: outer))
    }

    /// FR-001: the path row's parts, `Downloads › photos.zip › 2024`: the folders down to the archive, then the
    /// archive's name, then the inner folders. `names` maps an inner archive's temporary copy to its own name.
    public static func displayParts(_ ref: ArchiveRef, names: (URL) -> String? = { _ in nil }) -> [String] {
        var parts: [String]
        if let outer = ref.outer, let outerRef = self.ref(of: outer) {
            parts = displayParts(outerRef, names: names)
        } else {
            parts = ref.archive.deletingLastPathComponent().pathComponents.filter { $0 != "/" }
        }
        parts.append(names(ref.archive) ?? ref.archiveName)
        parts.append(contentsOf: ref.inner.split(separator: "/").map(String.init))
        return parts
    }
}
