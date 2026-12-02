import Foundation
import Synchronization

/// The result of an explicit size calculation (013, Far's F3 on a folder).
public struct FolderSize: Sendable, Equatable {
    public var files = 0
    public var folders = 0
    /// Logical bytes of the files.
    public var bytes: Int64 = 0
    /// Bytes allocated on disk.
    public var allocated: Int64 = 0
    /// Folders that could not be read.
    public var unreadable = 0

    public init(files: Int = 0, folders: Int = 0, bytes: Int64 = 0, allocated: Int64 = 0, unreadable: Int = 0) {
        self.files = files
        self.folders = folders
        self.bytes = bytes
        self.allocated = allocated
        self.unreadable = unreadable
    }

    public var items: Int { files + folders }
}

/// A cancel flag shared with the background calculation.
public final class SizeCancel: Sendable {
    private let flag = Atomic<Bool>(false)

    public init() {}

    public func cancel() { flag.store(true, ordering: .relaxed) }
    public var isCancelled: Bool { flag.load(ordering: .relaxed) }
}

/// Where a calculation stands, for the panel.
public enum SizeState: Sendable, Equatable {
    case notCalculated
    case calculating(FolderSize)
    case done(FolderSize, Date)
    case cancelled
}

/// Recursive sizes, only on request (Constitution II): never automatic, cancellable, links not
/// followed, hidden items and package contents included (research R7).
public enum FolderSizer {
    private final class Unreadable: @unchecked Sendable {
        var count = 0
    }

    /// Nil when cancelled. A top-level folder is not counted itself, only its contents; a top-level
    /// file counts as a file. `progress` gets the running total every `progressEvery` items, on the
    /// calling thread.
    public static func measure(_ urls: [URL], cancel: SizeCancel, progressEvery: Int = 2000,
                               progress: ((FolderSize) -> Void)? = nil) -> FolderSize? {
        var total = FolderSize()
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey, .totalFileAllocatedSizeKey]
        var seen = 0
        for url in urls {
            if cancel.isCancelled { return nil }
            let top = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey,
                                                        .totalFileAllocatedSizeKey])
            guard top?.isDirectory == true else {
                total.files += 1
                total.bytes += Int64(top?.fileSize ?? 0)
                total.allocated += Int64(top?.totalFileAllocatedSize ?? 0)
                continue
            }
            let unreadable = Unreadable()
            guard let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys, options: [],
                                                                  errorHandler: { _, _ in
                                                                      unreadable.count += 1
                                                                      return true
                                                                  }) else {
                total.unreadable += 1
                continue
            }
            for case let child as URL in enumerator {
                if cancel.isCancelled { return nil }
                let values = try? child.resourceValues(forKeys: Set(keys))
                if values?.isDirectory == true, values?.isSymbolicLink != true {
                    total.folders += 1
                } else {
                    total.files += 1
                    total.bytes += Int64(values?.fileSize ?? 0)
                    total.allocated += Int64(values?.totalFileAllocatedSize ?? 0)
                }
                seen += 1
                if seen % progressEvery == 0 { progress?(total) }
            }
            total.unreadable += unreadable.count
        }
        return cancel.isCancelled ? nil : total
    }
}
