import Foundation

/// One item of a copy, relative to the copied item (data-model.md `PlanItem`).
public struct PlanItem: Sendable, Equatable {
    /// "" for the copied item itself, else `sub/name`.
    public let relativePath: String
    public let name: String
    public let kind: ItemKind
    /// Bytes for files and links; 0 for folders.
    public let size: Int64
    public let modified: Date?

    public init(relativePath: String, name: String, kind: ItemKind, size: Int64, modified: Date?) {
        self.relativePath = relativePath
        self.name = name
        self.kind = kind
        self.size = size
        self.modified = modified
    }

    /// The parent's relative path, or `nil` for the copied item itself.
    public var parentPath: String? {
        guard !relativePath.isEmpty else { return nil }
        guard let slash = relativePath.lastIndex(of: "/") else { return "" }
        return String(relativePath[..<slash])
    }

    public var facts: ItemFacts { ItemFacts(kind: kind, size: kind.isFolder ? nil : size, modified: modified) }
}

/// Everything a copy will write, found before writing (data-model.md `CopyPlan`).
public struct CopyPlan: Sendable, Equatable {
    public let source: URL
    /// Pre-order: a folder before its contents; siblings by name.
    public let items: [PlanItem]
    public let totalBytes: Int64
    /// Files and links.
    public let fileCount: Int
    public let folderCount: Int

    public init(source: URL, items: [PlanItem]) {
        self.source = source
        self.items = items
        totalBytes = items.reduce(0) { $0 + $1.size }
        fileCount = items.count(where: { !$0.kind.isFolder })
        folderCount = items.count(where: { $0.kind.isFolder })
    }

    public var root: PlanItem? { items.first }
}

/// Running totals while counting.
public struct ScanTotals: Sendable, Equatable {
    public var bytes: Int64 = 0
    public var files = 0
    public var folders = 0

    public init(bytes: Int64 = 0, files: Int = 0, folders: Int = 0) {
        self.bytes = bytes
        self.files = files
        self.folders = folders
    }
}

/// Walks the source without following links (research R2, R11). Never writes.
public enum CopyScanner {
    /// Thrown when the walk is cancelled.
    public struct Cancelled: Error {}

    /// Lists every item under `source` (itself first). Reports running totals at most every
    /// 100 ms. Sockets, FIFOs and devices are left out. Throws `CopyFailure` or `Cancelled`.
    public static func scan(_ source: URL,
                            isCancelled: () -> Bool = { false },
                            progress: ((ScanTotals) -> Void)? = nil) throws -> CopyPlan {
        var items: [PlanItem] = []
        var totals = ScanTotals()
        let clock = ContinuousClock()
        var lastReport = clock.now

        func visit(_ url: URL, relative: String, name: String) throws {
            if isCancelled() { throw Cancelled() }
            var st = stat()
            guard lstat(url.path, &st) == 0 else {
                let code = errno
                if code == ENOENT || code == ENOTDIR { throw CopyFailure(.sourceGone, path: url.path, reason: String(cString: strerror(code))) }
                throw CopyFailure(.sourceUnreadable, path: url.path, reason: String(cString: strerror(code)))
            }
            guard let kind = FileCopier.kind(of: st) else { return }
            let size: Int64 = kind == .folder ? 0 : Int64(st.st_size)
            items.append(PlanItem(relativePath: relative, name: name, kind: kind, size: size,
                                  modified: FileCopier.modified(of: st)))
            if kind == .folder { totals.folders += 1 } else { totals.files += 1; totals.bytes += size }
            if let progress, clock.now - lastReport >= .milliseconds(100) {
                lastReport = clock.now
                progress(totals)
            }
            guard kind == .folder else { return }
            for child in try FileCopier.childNames(of: url) {
                try visit(url.appending(path: child, directoryHint: .notDirectory),
                          relative: relative.isEmpty ? child : relative + "/" + child, name: child)
            }
        }

        try visit(source, relative: "", name: source.lastPathComponent)
        progress?(totals)
        return CopyPlan(source: source, items: items)
    }
}
