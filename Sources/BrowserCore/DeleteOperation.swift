import Darwin
import Foundation
import Synchronization

/// What the progress sheet shows (022 FR-011).
public struct DeleteProgress: Sendable, Equatable {
    public enum Phase: Sendable, Equatable {
        case trashing
        case deleting
    }

    public let phase: Phase
    /// Top-level items finished, of `total`.
    public let done: Int
    public let total: Int
    /// The entry being removed (a file inside a folder during a permanent delete).
    public let currentName: String

    public init(phase: Phase, done: Int, total: Int, currentName: String) {
        self.phase = phase
        self.done = done
        self.total = total
        self.currentName = currentName
    }
}

/// Why one item (or an entry inside it) wasn't removed.
public struct DeleteFailure: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        /// The volume has no Trash (FAT, exFAT, network shares).
        case noTrash
        /// Permissions, or a locked item.
        case permission
        /// A permanent delete reached another volume mounted inside (or the item is a mount point);
        /// refused before anything in the item was deleted (cmdr: a mount is a wall).
        case mountInside
        case other
    }

    public let kind: Kind
    /// The path the failure is about.
    public let path: String
    /// The system's short reason.
    public let reason: String

    public init(_ kind: Kind, path: String, reason: String) {
        self.kind = kind
        self.path = path
        self.reason = reason
    }

    /// From a `errno` value.
    public static func posix(_ code: Int32, path: String) -> DeleteFailure {
        let kind: Kind = (code == EACCES || code == EPERM) ? .permission : .other
        return DeleteFailure(kind, path: path, reason: String(cString: strerror(code)))
    }

    /// From an error thrown by the trash step.
    public static func trash(_ error: any Error, path: String) -> DeleteFailure {
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain, ns.code == NSFeatureUnsupportedError {
            return DeleteFailure(.noTrash, path: path, reason: "this volume has no Trash")
        }
        if let posix = (ns.domain == NSPOSIXErrorDomain ? ns : ns.userInfo[NSUnderlyingErrorKey] as? NSError),
           posix.domain == NSPOSIXErrorDomain {
            return .posix(Int32(posix.code), path: path)
        }
        if ns.domain == NSCocoaErrorDomain, ns.code == NSFileWriteNoPermissionError {
            return DeleteFailure(.permission, path: path, reason: String(cString: strerror(EACCES)))
        }
        return DeleteFailure(.other, path: path, reason: ns.localizedDescription)
    }
}

/// What happened to one top-level item.
public enum DeleteItemOutcome: Sendable, Equatable {
    /// In the Trash, deleted, or already gone.
    case removed
    /// Nothing of it was removed.
    case failed(DeleteFailure)
    /// A folder of which some contents were removed; nil when a cancel stopped it.
    case partlyDeleted(DeleteFailure?)
    /// Not reached (a cancel came first).
    case notStarted
}

/// The result of a delete.
public struct DeleteSummary: Sendable, Equatable {
    public let mode: DeleteMode
    public let items: [URL]
    public let outcomes: [DeleteItemOutcome]
    public let cancelled: Bool

    public init(mode: DeleteMode, items: [URL], outcomes: [DeleteItemOutcome], cancelled: Bool) {
        self.mode = mode
        self.items = items
        self.outcomes = outcomes
        self.cancelled = cancelled
    }

    /// The items that are gone.
    public var removed: [URL] { zip(items, outcomes).filter { $0.1 == .removed }.map(\.0) }
    /// Items not reached.
    public var untouched: Int { outcomes.count(where: { $0 == .notStarted }) }
    /// Every item gone, nothing cancelled.
    public var isCleanSuccess: Bool { !cancelled && outcomes.allSatisfy { $0 == .removed } }
}

/// One delete (022): the Trash item by item, or a permanent delete that scans each item first (never
/// following links, refusing a mount inside), then removes files and links, then folders deepest-first.
/// `run` blocks; call it off the main thread. `cancel` may be called from any thread and stops before the
/// next entry; nothing is rolled back.
public final class DeleteOperation: Sendable {
    public typealias Trash = @Sendable (URL) throws -> Void

    /// The system Trash (the volume's own).
    public static let systemTrash: Trash = { url in
        try FileManager.default.trashItem(at: url, resultingItemURL: nil)
    }

    public let items: [URL]
    public let mode: DeleteMode
    private let trash: Trash
    /// The device of a path (`lstat`, not following links); injectable for the mount tests.
    private let device: @Sendable (String) -> Int32?
    private let cancelFlag = Atomic<Bool>(false)

    public convenience init(items: [URL], mode: DeleteMode, trash: @escaping Trash = DeleteOperation.systemTrash) {
        self.init(items: items, mode: mode, trash: trash, device: DeleteOperation.lstatDevice)
    }

    init(items: [URL], mode: DeleteMode, trash: @escaping Trash, device: @escaping @Sendable (String) -> Int32?) {
        self.items = items
        self.mode = mode
        self.trash = trash
        self.device = device
    }

    public func cancel() { cancelFlag.store(true, ordering: .relaxed) }
    public var isCancelled: Bool { cancelFlag.load(ordering: .relaxed) }

    public func run(progress: @escaping @Sendable (DeleteProgress) -> Void = { _ in }) -> DeleteSummary {
        var outcomes = Array(repeating: DeleteItemOutcome.notStarted, count: items.count)
        for (index, url) in items.enumerated() {
            if isCancelled { break }
            let path = url.path(percentEncoded: false)
            let report = { (name: String) in
                progress(DeleteProgress(phase: self.mode == .trash ? .trashing : .deleting, done: index,
                                        total: self.items.count, currentName: name))
            }
            report(url.lastPathComponent)
            // Already gone counts as done (cmdr already_gone).
            guard Self.exists(path) else { outcomes[index] = .removed; continue }
            switch mode {
            case .trash:
                do {
                    try trash(url)
                    outcomes[index] = .removed
                } catch {
                    outcomes[index] = Self.exists(path) ? .failed(.trash(error, path: path)) : .removed
                }
            case .permanent:
                outcomes[index] = deletePermanently(path, report: report)
            }
        }
        progress(DeleteProgress(phase: mode == .trash ? .trashing : .deleting, done: items.count, total: items.count,
                                currentName: ""))
        return DeleteSummary(mode: mode, items: items, outcomes: outcomes, cancelled: isCancelled)
    }

    // MARK: - Permanent delete

    private struct Plan {
        var files: [String] = []
        /// Pre-order; removed in reverse (children before their parent).
        var folders: [String] = []
    }

    private enum ScanStop: Error {
        case cancelled
        case failed(DeleteFailure)
    }

    private func deletePermanently(_ path: String, report: (String) -> Void) -> DeleteItemOutcome {
        let plan: Plan
        do {
            plan = try scan(path)
        } catch ScanStop.cancelled {
            return .notStarted
        } catch ScanStop.failed(let failure) {
            return .failed(failure)
        } catch {
            return .failed(DeleteFailure(.other, path: path, reason: error.localizedDescription))
        }
        var removedAny = false
        let stop = { (failure: DeleteFailure?) -> DeleteItemOutcome in
            removedAny ? .partlyDeleted(failure) : (failure.map(DeleteItemOutcome.failed) ?? .notStarted)
        }
        for file in plan.files {
            if isCancelled { return stop(nil) }
            report((file as NSString).lastPathComponent)
            if unlink(file) != 0, errno != ENOENT { return stop(.posix(errno, path: file)) }
            removedAny = true
        }
        for folder in plan.folders.reversed() {
            if isCancelled { return stop(nil) }
            report((folder as NSString).lastPathComponent)
            if rmdir(folder) != 0, errno != ENOENT { return stop(.posix(errno, path: folder)) }
            removedAny = true
        }
        return .removed
    }

    /// Lists everything to remove under `path`, refusing the whole item when another volume is mounted
    /// in it (or it is one).
    private func scan(_ path: String) throws -> Plan {
        var info = stat()
        guard lstat(path, &info) == 0 else { throw ScanStop.failed(.posix(errno, path: path)) }
        guard (info.st_mode & S_IFMT) == S_IFDIR else { return Plan(files: [path]) }
        let parent = (path as NSString).deletingLastPathComponent
        guard let root = device(path) else { throw ScanStop.failed(.posix(errno, path: path)) }
        if let parentDevice = device(parent), parentDevice != root {
            throw ScanStop.failed(Self.mountFailure(path))
        }
        var plan = Plan()
        var pending = [path]
        while let folder = pending.popLast() {
            if isCancelled { throw ScanStop.cancelled }
            plan.folders.append(folder)
            let names: [String]
            do {
                names = try FileManager.default.contentsOfDirectory(atPath: folder)
            } catch {
                throw ScanStop.failed(.trash(error, path: folder))
            }
            for name in names {
                let child = folder + "/" + name
                var childInfo = stat()
                guard lstat(child, &childInfo) == 0 else {
                    if errno == ENOENT { continue }
                    throw ScanStop.failed(.posix(errno, path: child))
                }
                if (childInfo.st_mode & S_IFMT) == S_IFDIR {
                    if let childDevice = device(child), childDevice != root { throw ScanStop.failed(Self.mountFailure(child)) }
                    pending.append(child)
                } else {
                    plan.files.append(child)
                }
            }
        }
        // Pre-order with a stack still puts every parent before its children, so the reverse removes
        // children first.
        return plan
    }

    private static func mountFailure(_ path: String) -> DeleteFailure {
        DeleteFailure(.mountInside, path: path, reason: "another disk is mounted there")
    }

    static let lstatDevice: @Sendable (String) -> Int32? = { path in
        var info = stat()
        return lstat(path, &info) == 0 ? info.st_dev : nil
    }

    static func exists(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0
    }
}
