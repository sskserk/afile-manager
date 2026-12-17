import Foundation
import Synchronization

// 050 plan "BrowserCore": the two in-process archive engines (libarchive and the LZMA SDK's 7z handler) behind one
// set of types. Engines are synchronous and run on a background queue; they stream through bounded buffers and
// report progress by callback (Cost: memory flat whatever the archive's size).

/// Why archive work failed (FR-115: the message names the archive and, where there is one, the entry).
public enum ArchiveError: Error, Sendable, Equatable {
    /// The names are hidden and no password was given (FR-004).
    case needsPassword
    /// FR-082: "That password didn't work".
    case wrongPassword
    /// FR-086.
    case protectedRAR
    case notArchive
    /// Damaged data or headers; the detail is the library's own words (never a password).
    case damaged(String)
    /// A method the libraries don't have.
    case unsupported(String)
    /// A file couldn't be read, created or written.
    case io(String)
    /// Stop was pressed.
    case stopped
    /// FR-022, FR-062.
    case noSpace(missing: Int64)
    /// FR-063, FR-125.
    case refused(String)
    /// FR-064: the new archive didn't read back.
    case readBack(String)

    /// The short reason, without the archive's name.
    public var reason: String {
        switch self {
        case .needsPassword, .wrongPassword: ArchiveText.wrongPassword
        case .protectedRAR: ArchiveText.protectedRAR
        case .notArchive: ArchiveText.notAnArchive
        case .damaged: ArchiveText.damaged
        case .unsupported: ArchiveText.unsupported
        case .io(let detail): detail.isEmpty ? ArchiveText.readFailed : detail
        case .stopped: ActivityText.stopped
        case .noSpace(let missing): ArchiveText.notEnoughSpace(missing: missing)
        case .refused(let reason): reason
        case .readBack: ArchiveText.readBackFailed
        }
    }

    /// "photos.zip: damaged data" (FR-115).
    public func message(archive: String) -> String {
        ArchiveText.archiveError(archive: archive, reason: reason)
    }
}

/// Progress of one job, as the sheet and the activity line show it.
public struct ArchiveProgress: Sendable, Equatable {
    public var bytesDone: Int64 = 0
    public var bytesTotal: Int64 = 0
    public var itemsDone = 0
    public var itemsTotal = 0
    public var current = ""
    /// Archiving: the new archive's size so far.
    public var written: Int64 = 0

    public init(bytesTotal: Int64 = 0, itemsTotal: Int = 0) {
        self.bytesTotal = bytesTotal
        self.itemsTotal = itemsTotal
    }

    public var fraction: Double? {
        bytesTotal > 0 ? min(1, Double(bytesDone) / Double(bytesTotal)) : (itemsTotal > 0 ? Double(itemsDone) / Double(itemsTotal) : nil)
    }
}

/// The Stop button: checked between blocks; never blocks.
public final class ArchiveStop: Sendable {
    private let flag = Atomic<Bool>(false)
    public init() {}
    public func stop() { flag.store(true, ordering: .relaxed) }
    public var isStopped: Bool { flag.load(ordering: .relaxed) }
}

/// Coalesces progress reports to at most `perSecond` a second (Cost: events, at most 4 redraws a second).
final class ProgressThrottle {
    private let report: (ArchiveProgress) -> Void
    private let interval: Duration
    private var last: ContinuousClock.Instant?

    init(perSecond: Int = 8, _ report: @escaping (ArchiveProgress) -> Void) {
        self.report = report
        interval = .milliseconds(1000 / max(1, perSecond))
    }

    func send(_ progress: ArchiveProgress, force: Bool = false) {
        let now = ContinuousClock.now
        if !force, let last, now - last < interval { return }
        last = now
        report(progress)
    }
}

/// What the engines hand each extracted (or tested) entry to.
public protocol ArchiveEntrySink: AnyObject {
    /// Before the entry's data: true to receive it. `extras` are the entry's extended attributes where the format
    /// keeps them (tar).
    func begin(_ item: ArchiveItem, extras: [(name: String, value: [UInt8])]) -> Bool
    /// A block of the entry's data at `offset`. False stops the job (the sink keeps its own error).
    func write(_ bytes: UnsafeRawBufferPointer, at offset: Int64) -> Bool
    /// After the entry: nil when its data was complete and correct.
    func end(_ item: ArchiveItem, error: ArchiveError?)
}

/// An item to put into a new archive (FR-040): a file, a folder or a link on disk, and its name inside.
public struct ArchiveSource: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        case file(URL)
        case folder
        case link(String)
    }

    public var path: String
    public var kind: Kind
    public var size: Int64
    public var modified: Date?
    public var permissions: UInt16
    /// The item on disk (for metadata such as extended attributes); nil for a made-up folder.
    public var disk: URL?

    public init(path: String, kind: Kind, size: Int64 = 0, modified: Date? = nil, permissions: UInt16 = 0o644,
                disk: URL? = nil) {
        self.path = path
        self.kind = kind
        self.size = size
        self.modified = modified
        self.permissions = permissions
        self.disk = disk
    }

    public var isFolder: Bool { kind == .folder }
}

/// How a new archive is written (FR-040, FR-080, FR-091, FR-100).
public struct ArchiveWriteOptions: Sendable, Equatable {
    public var format: ArchiveFormat
    public var level: ArchiveLevel
    public var encryption: ArchiveEncryption
    public var hideNames: Bool
    /// 7z only: parts of this many bytes; nil = one file.
    public var splitBytes: Int64?
    /// 7z: one solid block (FR-100, off by default).
    public var solid: Bool

    public init(format: ArchiveFormat, level: ArchiveLevel = .normal, encryption: ArchiveEncryption = .aes256,
                hideNames: Bool = false, splitBytes: Int64? = nil, solid: Bool = false) {
        self.format = format
        self.level = level
        self.encryption = encryption
        self.hideNames = hideNames
        self.splitBytes = splitBytes
        self.solid = solid
    }
}

/// One entry of a rewritten archive (FR-060, FR-061): an old entry kept (maybe renamed), or something new.
public enum RewriteItem: Sendable, Equatable {
    /// `item` is an index into the listing's `items`; `path` its (new) inner path.
    case keep(item: Int, path: String)
    case add(ArchiveSource)
}

/// The engine interface both engines implement.
protocol ArchiveEngine {
    static func list(_ archive: URL, format: ArchiveFormat, password: ArchiveSecret?, encoding: NameEncoding?,
                     stop: ArchiveStop) throws(ArchiveError) -> ArchiveListing
    /// Streams `indices` (nil: every entry) to `sink`; test mode is a sink that drops the data. Damaged entries are
    /// reported to `sink.end` and don't stop the rest (FR-025).
    static func extract(_ listing: ArchiveListing, indices: [Int]?, password: ArchiveSecret?, stop: ArchiveStop,
                        progress: ((ArchiveProgress) -> Void)?, sink: ArchiveEntrySink) throws(ArchiveError)
    /// Writes a new archive at `output` (nothing is left there on failure or stop).
    static func create(_ output: URL, sources: [ArchiveSource], options: ArchiveWriteOptions, password: ArchiveSecret?,
                       stop: ArchiveStop, progress: ((ArchiveProgress) -> Void)?) throws(ArchiveError)
    /// Writes `items` as a new archive at `output`, reading kept entries from `listing`.
    static func rewrite(_ listing: ArchiveListing, to output: URL, items: [RewriteItem], options: ArchiveWriteOptions,
                        oldPassword: ArchiveSecret?, newPassword: ArchiveSecret?, stop: ArchiveStop,
                        progress: ((ArchiveProgress) -> Void)?) throws(ArchiveError)
}

/// The engine for a format (plan: chosen per job from `ArchiveFormat`).
enum Engines {
    static func engine(for format: ArchiveFormat) -> ArchiveEngine.Type {
        format.engine == .sevenZip ? SevenZipEngine.self : LibArchiveEngine.self
    }
}

/// A sink that only checks (Test, FR-024) and counts.
final class TestSink: ArchiveEntrySink {
    var damaged: [(path: String, error: ArchiveError)] = []
    var good = 0
    var bytes: Int64 = 0
    /// Stop after this many bytes of one entry (a password check needs only the start of the data).
    var limit: Int64?
    var stoppedAtLimit = false
    private var current: Int64 = 0

    func begin(_ item: ArchiveItem, extras: [(name: String, value: [UInt8])]) -> Bool {
        current = 0
        return true
    }

    func write(_ bytes: UnsafeRawBufferPointer, at offset: Int64) -> Bool {
        current += Int64(bytes.count)
        self.bytes += Int64(bytes.count)
        if let limit, current >= limit {
            stoppedAtLimit = true
            return false
        }
        return true
    }

    func end(_ item: ArchiveItem, error: ArchiveError?) {
        if let error { damaged.append((item.path, error)) } else if !item.isFolder { good += 1 }
    }
}

/// The public entry points (one per job kind) over the engines.
public enum ArchiveReader {
    /// Lists `archive` (FR-001: names and sizes only, never the contents). For a split 7z pass the first part.
    public static func list(_ archive: URL, format: ArchiveFormat? = nil, password: ArchiveSecret? = nil,
                            encoding: NameEncoding? = nil, stop: ArchiveStop = ArchiveStop()) throws(ArchiveError)
        -> ArchiveListing
    {
        guard let format = format ?? ArchiveDetection.format(of: archive) else { throw .notArchive }
        return try Engines.engine(for: format).list(archive, format: format, password: password, encoding: encoding,
                                                    stop: stop)
    }

    /// Streams entries to `sink` (extracting, viewing, testing).
    public static func extract(_ listing: ArchiveListing, indices: [Int]?, password: ArchiveSecret?,
                               stop: ArchiveStop = ArchiveStop(), progress: ((ArchiveProgress) -> Void)? = nil,
                               sink: ArchiveEntrySink) throws(ArchiveError) {
        try Engines.engine(for: listing.format).extract(listing, indices: indices, password: password, stop: stop,
                                                        progress: progress, sink: sink)
    }

    /// FR-024: reads every entry and checks it.
    public static func test(_ listing: ArchiveListing, password: ArchiveSecret?, stop: ArchiveStop = ArchiveStop(),
                            progress: ((ArchiveProgress) -> Void)? = nil) throws(ArchiveError) -> ArchiveTestResult {
        let sink = TestSink()
        try extract(listing, indices: nil, password: password, stop: stop, progress: progress, sink: sink)
        if sink.damaged.contains(where: { $0.error == .wrongPassword }) { throw .wrongPassword }
        return ArchiveTestResult(good: sink.good, damaged: sink.damaged.map { ArchiveEntryFailure(path: $0.path, error: $0.error) })
    }

    /// FR-082: whether `password` opens the protected entries (checks the smallest one; nothing is written).
    public static func passwordWorks(_ listing: ArchiveListing, password: ArchiveSecret) -> Bool {
        let protected = listing.items.indices.filter { listing.items[$0].encrypted && !listing.items[$0].isFolder }
        guard let smallest = protected.min(by: { listing.items[$0].size < listing.items[$1].size }) else { return true }
        let sink = TestSink()
        sink.limit = 1 << 20
        do {
            try extract(listing, indices: [smallest], password: password, sink: sink)
        } catch {
            if error == .stopped, sink.stoppedAtLimit { return true }
            return false
        }
        return sink.damaged.isEmpty || sink.stoppedAtLimit
    }
}

public struct ArchiveEntryFailure: Sendable, Equatable {
    public let path: String
    public let error: ArchiveError
}

public struct ArchiveTestResult: Sendable, Equatable {
    public let good: Int
    public let damaged: [ArchiveEntryFailure]

    /// FR-024: "18,240 items read, no errors" / "2 files are damaged; the other 410 can be extracted".
    public var text: String {
        damaged.isEmpty ? ArchiveText.testOK(items: good) : ArchiveText.testDamaged(damaged: damaged.count, good: good)
    }
}
