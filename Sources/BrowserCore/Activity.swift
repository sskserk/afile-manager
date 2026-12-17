import Foundation

/// 049: what kind of work an activity is; picks its icon.
public enum ActivityKind: String, Sendable, CaseIterable {
    case copy, move, trash, delete, upload, download, serverOperation, size, find, list, mount, eject, save, connect, read
    /// 050: archiving, extracting or testing, and changing an archive.
    case archive, extract

    /// The SF Symbol the line shows.
    public var symbol: String {
        switch self {
        case .copy: "doc.on.doc"
        case .move: "arrow.right.doc.on.clipboard"
        case .trash: "trash"
        case .delete: "trash.slash"
        case .upload: "arrow.up.circle"
        case .download: "arrow.down.circle"
        case .serverOperation: "server.rack"
        case .size: "scalemass"
        case .find: "magnifyingglass"
        case .list: "list.bullet"
        case .mount: "externaldrive.connected.to.line.below"
        case .eject: "eject"
        case .save: "square.and.arrow.down"
        case .connect: "network"
        case .read: "folder"
        case .archive: "archivebox"
        case .extract: "arrow.up.bin"
        }
    }
}

/// 049: one running item's identity.
public struct ActivityID: Hashable, Sendable {
    let raw: Int
}

/// 049 FR-001: one item of running work, as the line draws it.
public struct Activity: Sendable, Equatable {
    public let id: ActivityID
    public let kind: ActivityKind
    /// What it does now ("Copying 12 of 340 files · 1.2 of 4 GB").
    public var text: String
    /// Done part, 0…1; nil while the amount is not known (an indeterminate bar).
    public var fraction: Double?
    /// FR-004: it waits for the user's answer.
    public var waiting: Bool
    /// FR-007: the panes that show it.
    public var sides: Set<Side>
    public var canStop: Bool
    /// FR-009: Stop was pressed; the × stays, dimmed, until the work ends.
    public var stopping = false
    /// FR-002: a click opens its sheet.
    public var canOpen: Bool
    public let started: ContinuousClock.Instant
}

/// How an item ended (FR-005).
public enum ActivityEnd: Sendable, Equatable {
    /// A clean success; the text (if any) shows for the usual 5 s (046).
    case done(String?)
    /// A failure or a partial result: stays until replaced or the user navigates.
    case failed(String)
    /// Stopped by the user: stays, saying what was done.
    case stopped(String?)
}

/// 049 FR-001/FR-003: what one pane's line shows: its most recent item and how many others run in the window.
public struct ActivityLine: Sendable, Equatable {
    public let activity: Activity
    public let others: Int

    public init(activity: Activity, others: Int) {
        self.activity = activity
        self.others = others
    }
}

/// 049: the running work of one window. Coordinators start, update and finish items; the panes draw `line(on:)`.
/// Events only: an update arriving sooner than `redrawInterval` after the last redraw is folded into one redraw at
/// the end of the interval (a one-shot task), so the line redraws at most 4 times a second (Cost).
@MainActor
public final class ActivityCenter {
    /// Oldest first.
    public private(set) var items: [Activity] = []
    public var redrawInterval: Duration = .milliseconds(250)
    /// Redraw the lines.
    public var onChange: (() -> Void)?
    /// FR-010: say this to VoiceOver (start and waiting only; the end is the result notice).
    public var onAnnounce: ((String) -> Void)?
    /// FR-005: show the result in these panes.
    public var onResult: ((Set<Side>, String, NoticeLifetime) -> Void)?

    private var stops: [ActivityID: () -> Void] = [:]
    private var opens: [ActivityID: () -> Void] = [:]
    private var next = 0
    private var lastRedraw: ContinuousClock.Instant?
    private var pendingRedraw: Task<Void, Never>?

    public init() {}

    public var isEmpty: Bool { items.isEmpty }

    /// Starts an item and redraws at once. `stop` is the work's own Stop; `open` brings back its sheet.
    @discardableResult
    public func start(_ kind: ActivityKind, text: String, sides: Set<Side>, fraction: Double? = nil,
                      stop: (() -> Void)? = nil, open: (() -> Void)? = nil) -> ActivityID {
        next += 1
        let id = ActivityID(raw: next)
        items.append(Activity(id: id, kind: kind, text: text, fraction: fraction, waiting: false, sides: sides,
                              canStop: stop != nil, canOpen: open != nil, started: .now))
        stops[id] = stop
        opens[id] = open
        onAnnounce?(text)
        redrawNow()
        return id
    }

    public func activity(_ id: ActivityID) -> Activity? { items.first { $0.id == id } }

    /// New text or amount; coalesced (Cost). `fraction` nil keeps the old amount; `.some(nil)` makes it unknown.
    public func update(_ id: ActivityID, text: String? = nil, fraction: Double?? = nil) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        var item = items[index]
        if let text { item.text = text }
        if let fraction { item.fraction = fraction.map { min(1, max(0, $0)) } }
        guard item != items[index] else { return }
        items[index] = item
        redrawSoon()
    }

    /// FR-004: waiting for the user's answer, or not any more. Redraws at once; the start of a wait is announced.
    public func setWaiting(_ id: ActivityID, _ waiting: Bool) {
        guard let index = items.firstIndex(where: { $0.id == id }), items[index].waiting != waiting else { return }
        items[index].waiting = waiting
        if waiting { onAnnounce?(ActivityText.waiting) }
        redrawNow()
    }

    /// A sheet appeared or went: whether a click on the line can bring it back.
    public func setOpen(_ id: ActivityID, _ open: (() -> Void)?) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        opens[id] = open
        guard items[index].canOpen != (open != nil) else { return }
        items[index].canOpen = open != nil
        redrawNow()
    }

    /// The work's Stop is gone (it is stopping); the × dims.
    public func setStoppable(_ id: ActivityID, _ stoppable: Bool) {
        guard let index = items.firstIndex(where: { $0.id == id }), items[index].canStop != stoppable else { return }
        items[index].canStop = stoppable && stops[id] != nil
        items[index].stopping = !stoppable && stops[id] != nil
        redrawNow()
    }

    /// FR-005: the item goes; its result shows as a notice in its panes.
    public func finish(_ id: ActivityID, _ end: ActivityEnd) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        let item = items.remove(at: index)
        stops[id] = nil
        opens[id] = nil
        switch end {
        case .done(let text?): onResult?(item.sides, text, .timed)
        case .done(nil): break
        case .failed(let text): onResult?(item.sides, text, .untilReplaced)
        case .stopped(let text): onResult?(item.sides, text ?? ActivityText.stopped, .untilReplaced)
        }
        redrawNow()
    }

    /// The × (FR-009): the work's own Stop, which ends in `finish`.
    public func stop(_ id: ActivityID) {
        guard let index = items.firstIndex(where: { $0.id == id }), items[index].canStop, let stop = stops[id] else { return }
        items[index].canStop = false
        items[index].stopping = true
        redrawNow()
        stop()
    }

    /// FR-031: Stop on everything still running.
    public func stopAll() {
        for item in items { stop(item.id) }
    }

    /// FR-002/FR-004: a click on the line's text.
    public func open(_ id: ActivityID) {
        opens[id]?()
    }

    /// FR-001/FR-003: the most recent item this pane shows, and how many other items the window runs.
    public func line(on side: Side) -> ActivityLine? {
        guard let item = items.last(where: { $0.sides.contains(side) }) else { return nil }
        return ActivityLine(activity: item, others: items.count - 1)
    }

    /// FR-008: Swap panes moves each item with its pane's contents.
    public func swapSides() {
        for index in items.indices {
            items[index].sides = Set(items[index].sides.map { $0 == .left ? Side.right : Side.left })
        }
        redrawNow()
    }

    /// FR-032: the Dock bar's amount: the mean of the known amounts; nil when none is known.
    public var overallFraction: Double? {
        let known = items.compactMap(\.fraction)
        guard !known.isEmpty, known.count == items.count else { return nil }
        return known.reduce(0, +) / Double(known.count)
    }

    /// FR-032: when the oldest running item started.
    public var oldestStart: ContinuousClock.Instant? { items.map(\.started).min() }

    // MARK: Redrawing (Cost: at most one redraw per `redrawInterval` for updates)

    private func redrawNow() {
        pendingRedraw?.cancel()
        pendingRedraw = nil
        lastRedraw = .now
        onChange?()
    }

    private func redrawSoon() {
        guard pendingRedraw == nil else { return }
        let now = ContinuousClock.now
        guard let lastRedraw, now - lastRedraw < redrawInterval else { return redrawNow() }
        let wait = redrawInterval - (now - lastRedraw)
        pendingRedraw = Task { [weak self] in
            try? await Task.sleep(for: wait)
            guard !Task.isCancelled, let self else { return }
            self.pendingRedraw = nil
            self.lastRedraw = .now
            self.onChange?()
        }
    }
}

/// 049: the line's words. Progress wording comes from each kind's own text (CopyText, DeleteText, RemoteText…).
public enum ActivityText {
    public static let waiting = L10n.tr("act.waiting")
    public static let stopped = L10n.tr("act.stopped")
    public static let label = L10n.tr("act.label")
    public static let listTitle = L10n.tr("act.list")
    public static let stopTip = L10n.tr("act.stopTip")
    public static let openTip = L10n.tr("act.openTip")
    public static let inBackground = L10n.tr("sftp.progress.background")

    /// "+2 more".
    public static func more(_ count: Int) -> String { L10n.tr("act.more", L10n.number(count)) }

    /// The text the line shows: "Waiting for your answer · Copying 340 files" while waiting.
    public static func line(_ activity: Activity) -> String {
        activity.waiting ? "\(waiting) · \(activity.text)" : activity.text
    }

    /// FR-030: "Wait for “Copying 340 files” to finish".
    public static func busy(_ text: String) -> String { L10n.tr("act.busy", text) }

    /// FR-031: the quit/close question.
    public static let quitTitle = L10n.tr("act.quit.title")
    public static let quitMessage = L10n.tr("act.quit.message")
    public static let quitStop = L10n.tr("act.quit.stop")
    public static let closeStop = L10n.tr("act.close.stop")

    /// FR-024: "Saving “notes.txt”…", "Saving “notes.txt” to Build server…", "Saved “notes.txt”".
    public static func saving(_ name: String) -> String { L10n.tr("act.saving", name) }
    public static func savingTo(_ name: String, _ server: String) -> String { L10n.tr("act.savingTo", name, server) }
    public static func saved(_ name: String) -> String { L10n.tr("act.saved", name) }

    /// FR-025: "Ejecting “media”…".
    public static func ejecting(_ name: String) -> String { L10n.tr("act.ejecting", name) }

    /// FR-023: "Downloading “log.txt”… 3 of 12 MB".
    public static func downloading(_ name: String, done: Int64, total: Int64) -> String {
        total > 0 ? L10n.tr("act.downloadingOf", name, CopyText.bytesOf(done: done, total: total))
            : L10n.tr("act.downloading", name)
    }

    /// FR-027: "Calculating the size of “Photos”… 1.2 GB so far".
    public static func sizing(_ name: String, bytes: Int64) -> String {
        bytes > 0 ? L10n.tr("act.sizingSoFar", name, SizeText.string(bytes: bytes)) : L10n.tr("act.sizing", name)
    }

    /// FR-029: "Reading “Downloads”… 3,000 items".
    public static func reading(_ name: String, items: Int) -> String {
        items > 0 ? L10n.tr("act.readingCount", name, L10n.number(items)) : L10n.tr("act.reading", name)
    }

    /// FR-026: "Searching… 1,204 folders, 37 found".
    public static func searching(folders: Int, found: Int) -> String {
        L10n.tr("act.searching", L10n.number(folders), L10n.number(found))
    }

    /// FR-022: a server operation's count, "Deleting on Build server… 12 of 40".
    public static func serverOperation(_ title: String, done: Int, total: Int) -> String {
        total > 0 ? "\(title) \(L10n.tr("act.of", L10n.number(done), L10n.number(total)))" : title
    }
}
