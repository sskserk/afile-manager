import Foundation

/// Where the divider between the two sides sits (013 bug fix): a share of the width that only the
/// user's divider drag changes. Turning a side into a panel, a swap, a window resize, a panel's
/// content or ⌃P (hiding the other pane and showing it again, 015 extension: no longer a reset to
/// half) never moves it. It is saved with the session (015).
public struct PaneSplit: Sendable, Equatable {
    /// The left side's share of the width without the divider, 0…1.
    public private(set) var fraction: Double = 0.5
    /// A side is never narrower than this while both show.
    public static let minimumSide: Double = 120

    public init() {}

    /// A share restored from the session (015), kept within 0.05…0.95.
    public init(fraction: Double) {
        self.fraction = fraction.isFinite ? min(max(fraction, 0.05), 0.95) : 0.5
    }

    /// Why the left side's width changed.
    public enum Cause: Sendable, Equatable {
        /// The user is dragging the divider.
        case dividerDrag
        /// Anything else: layout after a toggle or swap, a window resize, content.
        case layout
    }

    /// Records the left side's new width. Only a divider drag is kept; returns whether it changed.
    @discardableResult
    public mutating func leftWidthChanged(to width: Double, total: Double, divider: Double, cause: Cause) -> Bool {
        guard cause == .dividerDrag else { return false }
        let available = total - divider
        guard available > 2 * Self.minimumSide else { return false }
        let clamped = min(max(width, Self.minimumSide), available - Self.minimumSide)
        let new = clamped / available
        guard abs(new - fraction) > 0.0005 else { return false }
        fraction = new
        return true
    }

    /// One keyboard step (032): 1/40 of the width the two sides share.
    public static let step: Double = 0.025

    /// ⌥⌘← (negative) / ⌥⌘→ (positive), 032: moves the divider by whole steps, never leaving a side
    /// narrower than `minimumSide`. Returns whether it moved.
    @discardableResult
    public mutating func nudge(by steps: Int, total: Double, divider: Double) -> Bool {
        let available = total - divider
        guard steps != 0, available > 2 * Self.minimumSide else { return false }
        let low = Self.minimumSide / available, high = 1 - low
        let new = min(max(fraction + Double(steps) * Self.step, low), high)
        guard abs(new - fraction) > 0.0005 else { return false }
        fraction = new
        return true
    }

    /// The left side's width for a split of `total` points.
    public func leftWidth(total: Double, divider: Double) -> Double {
        (total - divider) * fraction
    }
}
