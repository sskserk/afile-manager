import Dispatch
import Foundation

/// What a side panel shows, reduced to what decides whether it must refresh (013 research R2).
public struct PanelKey: Sendable, Equatable, Hashable {
    /// The file pane's folder path.
    public var folder: String?
    /// The cursor item's name; nil on `..` or in an empty list.
    public var item: String?
    /// The cursor is on `..`.
    public var isParent: Bool
    /// The selected names, sorted (Info shows the selection summary).
    public var selection: [String]
    /// How many times the file pane re-read or re-ordered its rows.
    public var reread: Int

    public init(folder: String?, item: String?, isParent: Bool, selection: [String] = [], reread: Int = 0) {
        self.folder = folder
        self.item = item
        self.isParent = isParent
        self.selection = selection.sorted()
        self.reread = reread
    }
}

/// How soon a changed key is shown.
public enum PanelUrgency: Sendable, Equatable {
    /// At once: the first show, another folder, a re-read, a selection change.
    case now
    /// After the cursor settles: the item under the cursor changed.
    case settle
}

extension PanelKey {
    /// Nil when nothing the panel shows changed.
    public func urgency(from old: PanelKey?) -> PanelUrgency? {
        guard let old else { return .now }
        if old == self { return nil }
        if old.folder != folder { return .now }
        if old.item != item || old.isParent != isParent { return .settle }
        // Same item: a re-read or a selection change. Cheap and wanted at once.
        return .now
    }
}

/// Coalesces rapid changes (Constitution II): a change that must settle schedules **one** one-shot
/// dispatch after `delay`, replaced by the next change; nothing repeats and nothing polls. A held
/// arrow key (repeats every 30–80 ms) therefore fires once, `delay` after it is released.
@MainActor
public final class SettleGate<Key: Equatable & Sendable> {
    public let delay: DispatchTimeInterval
    private let queue: DispatchQueue
    private var pending: (key: Key, work: DispatchWorkItem)?
    /// The last key handed to `fire`.
    public private(set) var lastFired: Key?
    /// How many times `fire` ran (tests).
    public private(set) var fireCount = 0

    /// 013: 120 ms after the last cursor move.
    public static var cursorDelay: DispatchTimeInterval { .milliseconds(120) }

    public init(delay: DispatchTimeInterval = SettleGate.cursorDelay, queue: DispatchQueue = .main) {
        self.delay = delay
        self.queue = queue
    }

    public var isPending: Bool { pending != nil }

    /// Hands `key` to `fire` now or once it settles.
    public func submit(_ key: Key, urgency: PanelUrgency, fire: @escaping @MainActor (Key) -> Void) {
        if let pending, pending.key == key, urgency == .settle { return }
        cancelPending()
        switch urgency {
        case .now:
            run(key, fire)
        case .settle:
            if key == lastFired { return } // back on what is shown: nothing to do
            let work = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, let pending = self.pending, pending.key == key else { return }
                    self.pending = nil
                    self.run(key, fire)
                }
            }
            pending = (key, work)
            queue.asyncAfter(deadline: .now() + delay, execute: work)
        }
    }

    /// Drops what is pending and forgets what was shown (the panel closed or was hidden).
    public func reset() {
        cancelPending()
        lastFired = nil
    }

    private func cancelPending() {
        pending?.work.cancel()
        pending = nil
    }

    private func run(_ key: Key, _ fire: @MainActor (Key) -> Void) {
        lastFired = key
        fireCount += 1
        fire(key)
    }
}
