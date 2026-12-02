import Dispatch
import Foundation

/// Writes the session when it changes, coalesced (015 FR-010, research R2; Constitution II):
///
/// - A change that matters re-arms **one** one-shot dispatch, `delay` after the last change. Nothing
///   repeats, nothing polls; an idle app has nothing armed.
/// - A cursor move only marks the state dirty; it is written with the next write or at quit.
/// - `flush()` (window closing, quit) writes at once, and only if something changed.
/// - The same bytes as on disk are never written again.
/// - While restoring is off, nothing is written and what was saved is gone.
@MainActor
public final class SessionSaver {
    /// 1 s after the last change (research R2).
    public static let defaultDelay: DispatchTimeInterval = .seconds(1)

    private let store: SessionStore
    private let delay: DispatchTimeInterval
    private let queue: DispatchQueue
    /// The state to save, asked for when a write happens.
    public var snapshot: (() -> SessionState?)?
    /// A write was armed (`true`) or is no longer (`false`): the app keeps macOS from ending it
    /// suddenly meanwhile (research R8). Always called in balanced pairs.
    public var onPendingChange: ((Bool) -> Void)?

    public private(set) var isEnabled: Bool
    public private(set) var isDirty = false
    private var pending: DispatchWorkItem?
    /// The bytes on disk (loaded at launch, or last written); nil when nothing is saved.
    public private(set) var lastWritten: Data?
    /// How many times the store was written (tests, verification).
    public private(set) var writeCount = 0

    public init(store: SessionStore, enabled: Bool, delay: DispatchTimeInterval = SessionSaver.defaultDelay,
                queue: DispatchQueue = .main) {
        self.store = store
        self.isEnabled = enabled
        self.delay = delay
        self.queue = queue
    }

    public var isPending: Bool { pending != nil }

    /// Reads and validates what is saved. Nil when restoring is off or nothing valid is saved.
    public func load(home: URL) -> SessionState? {
        guard isEnabled, let data = store.read(), let state = SessionCodec.decode(data, home: home) else { return nil }
        lastWritten = data
        return state
    }

    /// Something that matters changed (`arm`), or only the cursor moved (`arm: false`).
    public func changed(arm: Bool = true) {
        guard isEnabled else { return }
        isDirty = true
        guard arm else { return }
        let wasPending = pending != nil
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.fire() }
        }
        pending = work
        if !wasPending { onPendingChange?(true) }
        queue.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// Writes now if anything changed (window closing, quit). A pending write is reported as done
    /// only after the bytes are on disk: macOS may end the app the moment it may (research R8).
    public func flush() {
        let wasPending = pending != nil
        pending?.cancel()
        pending = nil
        defer { if wasPending { onPendingChange?(false) } }
        guard isEnabled, isDirty, let state = snapshot?() else { return }
        isDirty = false
        let data = SessionCodec.encode(state)
        guard data != lastWritten else { return }
        do {
            try store.write(data)
            lastWritten = data
            writeCount += 1
        } catch {
            // Not writable now (permissions, disk full): kept dirty, tried again on the next change.
            isDirty = true
        }
    }

    /// Clear Saved Session: the saved session is deleted; nothing is written until the next change.
    public func clear() {
        cancelPending()
        store.remove()
        lastWritten = nil
        isDirty = false
    }

    /// The General pane's checkbox: off deletes what is saved and stops saving; on saves the
    /// current state (coalesced).
    public func setEnabled(_ enabled: Bool) {
        guard enabled != isEnabled else { return }
        if enabled {
            isEnabled = true
            changed()
        } else {
            clear()
            isEnabled = false
        }
    }

    private func fire() {
        guard pending != nil else { return }
        flush()
    }

    private func cancelPending() {
        guard let work = pending else { return }
        work.cancel()
        pending = nil
        onPendingChange?(false)
    }
}
