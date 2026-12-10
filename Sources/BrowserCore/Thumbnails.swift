import Foundation

// 033: Show Thumbnails, one option per tab (spec.md, data-model.md). The rules here decide what the list shows;
// the app's ThumbnailLoader makes the previews and reads the details, for visible rows only.

/// What a row's icon square shows while thumbnails are shown (FR-003).
public enum ThumbnailContent: Sendable, Equatable {
    /// `..`, folders, links to folders: the folder icon.
    case folderIcon
    /// The row's own icon, never a preview: packages, broken links, server items, online-only files (FR-006).
    case iconOnly
    /// A local file (or a link to one) whose contents are on this Mac: a preview when one can be made.
    case preview
}

/// The Show Thumbnails menu items' state for a tab (FR-011).
public struct ThumbnailMenuState: Sendable, Equatable {
    public var enabled: Bool
    public var checked: Bool
    /// Why the item is dimmed (its tooltip), nil when enabled.
    public var note: String?

    public init(enabled: Bool, checked: Bool, note: String? = nil) {
        self.enabled = enabled
        self.checked = checked
        self.note = note
    }
}

public enum ThumbnailRules {
    public static let normalRowHeight = 20.0
    public static let thumbnailRowHeight = 48.0
    /// The icon square's side in points.
    public static let previewSide = 40.0
    /// Cache bounds (research R6).
    public static let imageCacheLimit = 600
    public static let detailCacheLimit = 2_000
    /// 045 FR-003: the previews' decoded bytes at most (a 2× preview is ~25 KB).
    public static let imageCacheBytes = 12 * 1_048_576

    /// The option can apply to the tab: a local folder or a Found list, not a server folder or the Connections list.
    public static func applies(to tab: TabState) -> Bool {
        tab.remote == nil && !tab.isConnections
    }

    /// The option is on and applies (FR-001).
    public static func isShown(_ tab: TabState) -> Bool {
        tab.showsThumbnails && applies(to: tab)
    }

    public static func rowHeight(_ shown: Bool) -> Double {
        shown ? thumbnailRowHeight : normalRowHeight
    }

    /// What a row's square shows (FR-003, FR-006).
    public static func content(for row: Row) -> ThumbnailContent {
        guard let entry = row.entry else { return .folderIcon }
        switch entry.kind {
        case .folder, .linkToFolder: return .folderIcon
        case .package, .brokenLink: return .iconOnly
        case .file, .linkToFile:
            if !entry.url.isFileURL || RemoteURL.isRemote(entry.url) || entry.isOnlineOnly { return .iconOnly }
            return .preview
        }
    }

    /// The menu items' state for `tab` (contracts/thumbnails-ui.md).
    public static func menuState(for tab: TabState) -> ThumbnailMenuState {
        if tab.isConnections { return ThumbnailMenuState(enabled: false, checked: false, note: ThumbnailText.notOnConnections) }
        if tab.remote != nil { return ThumbnailMenuState(enabled: false, checked: false, note: ThumbnailText.notOnServer) }
        return ThumbnailMenuState(enabled: true, checked: tab.showsThumbnails)
    }
}

/// A file's identity for the caches: its path, modification date and size (FR-008). A changed file gets a new key.
public struct ThumbnailKey: Hashable, Sendable {
    public let path: String
    public let modified: Date?
    public let size: Int64?

    public init(path: String, modified: Date?, size: Int64?) {
        self.path = path
        self.modified = modified
        self.size = size
    }

    public init(entry: Entry) {
        self.init(path: entry.url.path(percentEncoded: false), modified: entry.modified, size: entry.size)
    }
}

/// Which details reader a file gets (chosen by the app from its type, research R4).
public enum ThumbnailDetailKind: Sendable, Equatable {
    case image, pdf, video, none
}

/// What the second line says (FR-004).
public enum ThumbnailDetail: Sendable, Equatable {
    case pixels(width: Int, height: Int)
    case pages(Int)
    case duration(seconds: Double)

    /// The size the image shows: EXIF orientations 5–8 are a quarter turn, so width and height swap. Nil when
    /// either is not positive.
    public static func imageSize(width: Int, height: Int, orientation: Int? = nil) -> ThumbnailDetail? {
        guard width > 0, height > 0 else { return nil }
        if let orientation, (5...8).contains(orientation) { return .pixels(width: height, height: width) }
        return .pixels(width: width, height: height)
    }

    public static func pageCount(_ count: Int) -> ThumbnailDetail? {
        count > 0 ? .pages(count) : nil
    }

    public static func duration(_ seconds: Double) -> ThumbnailDetail? {
        seconds.isFinite && seconds > 0 ? .duration(seconds: seconds) : nil
    }
}

/// Every user-visible string of 033.
public enum ThumbnailText {
    public static var menuTitle: String { L10n.tr("thumb.menu") }
    public static var notOnServer: String { L10n.tr("thumb.notOnServer") }
    public static var notOnConnections: String { L10n.tr("thumb.notOnConnections") }
    public static var tabMarkTooltip: String { L10n.tr("thumb.tabMark") }

    /// The tab's accessibility label while the option applies (FR-014).
    public static func tabLabel(_ label: String) -> String { L10n.tr("tab.thumbnailsLabel", label) }

    /// The second line's text.
    public static func detail(_ detail: ThumbnailDetail) -> String {
        switch detail {
        case .pixels(let width, let height): L10n.tr("thumb.pixels", L10n.number(width), L10n.number(height))
        case .pages(let count): L10n.plural("thumb.pages", count)
        case .duration(let seconds): duration(seconds)
        }
    }

    /// `m:ss` under an hour, `h:mm:ss` from an hour on, to the nearest second.
    public static func duration(_ seconds: Double) -> String {
        let total = seconds.isFinite ? max(Int(seconds.rounded()), 0) : 0
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        func two(_ value: Int) -> String { value < 10 ? "0\(value)" : "\(value)" }
        return hours > 0 ? "\(hours):\(two(minutes)):\(two(secs))" : "\(minutes):\(two(secs))"
    }
}

/// 045: what a decoded picture costs in memory (4 bytes a pixel).
public enum PictureCost {
    public static func bytes(width: Int, height: Int) -> Int { max(width, 0) * max(height, 0) * 4 }
}

/// A bounded cache that drops the least recently used entry first (research R6). 045: bounded by count and, when
/// `costLimit` is set, by the total cost of its values (bytes); an item costlier than the limit is not kept.
public struct LRUCache<Key: Hashable, Value> {
    public let limit: Int
    public let costLimit: Int?
    private var values: [Key: (value: Value, stamp: Int, cost: Int)] = [:]
    /// Keys in use order, oldest first; stale stamps are skipped (and compacted now and then).
    private var order: [(key: Key, stamp: Int)] = []
    private var head = 0
    private var clock = 0
    /// The sum of the cached values' costs.
    public private(set) var totalCost = 0

    public init(limit: Int, costLimit: Int? = nil) {
        self.limit = max(limit, 1)
        self.costLimit = costLimit.map { max($0, 1) }
    }

    public var count: Int { values.count }

    /// The value, marked as just used.
    public mutating func value(for key: Key) -> Value? {
        guard let found = values[key] else { return nil }
        touch(key, found.value, cost: found.cost)
        return found.value
    }

    /// The value without marking it used.
    public func peek(_ key: Key) -> Value? { values[key]?.value }

    /// Whether `key` is cached (without marking it used).
    public func contains(_ key: Key) -> Bool { values[key] != nil }

    public mutating func set(_ value: Value, for key: Key, cost: Int = 0) {
        if let costLimit, cost > costLimit {
            remove(key)
            return
        }
        touch(key, value, cost: max(cost, 0))
        while values.count > limit || (costLimit.map { totalCost > $0 } ?? false), head < order.count {
            let oldest = order[head]
            head += 1
            if let found = values[oldest.key], found.stamp == oldest.stamp { remove(oldest.key) }
        }
        if head > 64, head * 2 > order.count {
            order.removeFirst(head)
            head = 0
        }
    }

    public mutating func remove(_ key: Key) {
        guard let found = values.removeValue(forKey: key) else { return }
        totalCost -= found.cost
    }

    /// How many keys match (tests).
    public func count(where matches: (Key) -> Bool) -> Int { values.keys.filter(matches).count }

    /// 045 FR-005: drops every entry whose key matches.
    public mutating func removeAll(where matches: (Key) -> Bool) {
        for key in values.keys where matches(key) { remove(key) }
    }

    public mutating func removeAll() {
        values = [:]
        order = []
        head = 0
        totalCost = 0
    }

    private mutating func touch(_ key: Key, _ value: Value, cost: Int) {
        clock += 1
        totalCost += cost - (values[key]?.cost ?? 0)
        values[key] = (value, clock, cost)
        order.append((key, clock))
    }
}

/// Which tickets (rows) wait for which key (research R5): the first waiter starts the work, the last one to leave
/// cancels it, a result goes to the waiters still there.
public struct ThumbnailWaiters<Key: Hashable> {
    private var byKey: [Key: [Int]] = [:]
    private var keyOf: [Int: Key] = [:]

    public init() {}

    /// Adds `ticket` for `key`; true when it is the key's first waiter (start the work).
    @discardableResult
    public mutating func add(_ ticket: Int, for key: Key) -> Bool {
        keyOf[ticket] = key
        let first = byKey[key]?.isEmpty ?? true
        byKey[key, default: []].append(ticket)
        return first
    }

    /// Removes `ticket`; returns its key when no one waits for it any more (cancel the work).
    public mutating func remove(_ ticket: Int) -> Key? {
        guard let key = keyOf.removeValue(forKey: ticket) else { return nil }
        byKey[key]?.removeAll { $0 == ticket }
        if byKey[key]?.isEmpty ?? true {
            byKey[key] = nil
            return key
        }
        return nil
    }

    /// The tickets waiting for `key`, which stop waiting.
    public mutating func finish(_ key: Key) -> [Int] {
        let tickets = byKey.removeValue(forKey: key) ?? []
        for ticket in tickets { keyOf[ticket] = nil }
        return tickets
    }

    /// The tickets waiting for `key` (they keep waiting).
    public func tickets(for key: Key) -> [Int] { byKey[key] ?? [] }

    public func isWaiting(_ key: Key) -> Bool { !(byKey[key]?.isEmpty ?? true) }
    public var isEmpty: Bool { byKey.isEmpty }
}
