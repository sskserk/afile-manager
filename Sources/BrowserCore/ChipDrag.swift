import Foundation

/// What a chip press ends in (034 data-model.md).
public enum ChipDragOutcome: Sendable, Equatable {
    /// Never passed the threshold and released inside the chip: 018's click.
    case click
    /// Dropped at another place: the favourite goes to list position `to`.
    case move(to: Int)
    /// Nothing: released outside without a drag, at the start place, or far off the bar.
    case none
}

/// 034: a press on a favourite chip and, past the threshold, its drag along the bar (spec D1–D10). Pure: fed with
/// pointer positions in the bar's coordinates (flipped, y down), it says where the chip lands, where every chip is
/// shown meanwhile, and what the release does. Only the visible chips take part; they are the first favourites, so
/// a landing place is a list index.
public struct ChipDrag: Sendable, Equatable {
    public enum Phase: Sendable, Equatable {
        /// Not past the threshold: still a click.
        case pressed
        /// Past it: a reorder (never back to a click).
        case dragging
    }

    /// Horizontal points before a press becomes a drag (the tab strip's 5 pt, research R2).
    public static let threshold: Double = 5

    public let source: Int
    /// The visible chips' x and width at press time.
    public let lefts: [Double]
    public let widths: [Double]
    public let gap: Double
    /// The chips' vertical extent (a click must be released inside the chip).
    public let top: Double
    public let height: Double
    /// The bar's height: more than this above or below the bar cancels (spec D6).
    public let barHeight: Double
    public let startX: Double
    public let startY: Double
    public private(set) var x: Double
    public private(set) var y: Double
    public private(set) var phase: Phase = .pressed

    /// Nil when `source` is not one of the chips, or the frames don't match.
    public init?(source: Int, lefts: [Double], widths: [Double], gap: Double, top: Double, height: Double,
                 barHeight: Double, x: Double, y: Double) {
        guard lefts.count == widths.count, lefts.indices.contains(source) else { return nil }
        self.source = source
        self.lefts = lefts
        self.widths = widths
        self.gap = gap
        self.top = top
        self.height = height
        self.barHeight = barHeight
        startX = x
        startY = y
        self.x = x
        self.y = y
    }

    /// Something to reorder: at least two visible chips.
    public var canDrag: Bool { lefts.count > 1 }

    public var isDragging: Bool { phase == .dragging }

    /// The pointer moved to (`x`, `y`).
    public mutating func move(x: Double, y: Double) {
        self.x = x
        self.y = y
        if phase == .pressed, canDrag, abs(x - startX) >= Self.threshold { phase = .dragging }
    }

    /// More than one bar height above or below the bar: the preview shows the original order and a release cancels.
    public var isOutside: Bool { y < -barHeight || y > 2 * barHeight }

    /// The pointer is over the pressed chip's own place.
    public var isInsideSource: Bool {
        x >= lefts[source] && x < lefts[source] + widths[source] && y >= top && y < top + height
    }

    /// The dragged chip's x: it follows the pointer, kept within the visible chips' span.
    public var draggedLeft: Double {
        guard isDragging, let first = lefts.first, let last = lefts.indices.last else { return lefts[source] }
        let end = lefts[last] + widths[last]
        return min(max(lefts[source] + (x - startX), first), end - widths[source])
    }

    /// Where the chip lands (research R3): it passes a chip on its right once its right edge is past that chip's
    /// home centre, and a chip on its left once its left edge is before that chip's home centre. A pure function
    /// of the pointer (never of the animation), rising with it, and every place is reachable whatever the widths.
    public var target: Int {
        guard isDragging, !isOutside else { return source }
        let left = draggedLeft, right = left + widths[source]
        return lefts.indices.filter { index in
            let centre = lefts[index] + widths[index] / 2
            return index < source ? centre < left : index > source && centre < right
        }.count
    }

    /// The chips' order in the preview: the others, with the dragged one at `target`.
    public var order: [Int] {
        var order = lefts.indices.filter { $0 != source }
        order.insert(source, at: target)
        return order
    }

    /// Each chip's x in the preview, by chip index; the dragged chip's entry is its landing slot.
    public var previewLefts: [Double] {
        guard isDragging, !isOutside else { return lefts }
        var result = lefts
        var x = lefts.first ?? 0
        for index in order {
            result[index] = x
            x += widths[index] + gap
        }
        return result
    }

    /// What releasing the button now does. Esc and losing the app's focus are `.none`, decided by the caller.
    public func release() -> ChipDragOutcome {
        switch phase {
        case .pressed:
            return isInsideSource ? .click : .none
        case .dragging:
            let target = target
            return isOutside || target == source ? .none : .move(to: target)
        }
    }
}
