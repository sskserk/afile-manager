import Foundation

/// One tab's horizontal extent on its bar.
public struct TabSpan: Sendable, Equatable {
    public let minX: Double
    public let maxX: Double

    public init(minX: Double, maxX: Double) {
        self.minX = minX
        self.maxX = maxX
    }
}

/// Where a dragged tab lands (data-model.md `TabDrop`), a port of FileManager's
/// `tab-drop-slot.ts`. A bar with `n` tabs has `n + 1` slots: slot `k` is the gap before tab
/// `k`, slot `n` the end.
public enum TabDrop {
    public enum Resolution: Sendable, Equatable {
        case move(toIndex: Int)
        case unchanged
        case refused
    }

    /// The slot under `x`: a tab's left half lands before it, its right half after it; past
    /// the last tab's middle (the empty strip, the `+` button) is the end.
    public static func slot(at x: Double, in spans: [TabSpan]) -> Int {
        var slot = 0
        for span in spans {
            if x <= (span.minX + span.maxX) / 2 { break }
            slot += 1
        }
        return slot
    }

    /// The x of the insertion line for `slot`: a tab edge at either end, the middle of the gap
    /// otherwise.
    public static func lineX(slot: Int, in spans: [TabSpan], barMinX: Double) -> Double {
        guard let first = spans.first, let last = spans.last else { return barMinX }
        if slot <= 0 { return first.minX }
        if slot >= spans.count { return last.maxX }
        return (spans[slot - 1].maxX + spans[slot].minX) / 2
    }

    /// What releasing on `slot` does. In the tab's own bar, the two slots touching it mean
    /// "stay"; another bar refuses when full.
    public static func resolve(slot: Int, sourceIndex: Int, targetCount: Int, samePane: Bool,
                               maxTabs: Int = TabList.maxTabs) -> Resolution {
        if samePane {
            let toIndex = slot > sourceIndex ? slot - 1 : slot
            return toIndex == sourceIndex ? .unchanged : .move(toIndex: toIndex)
        }
        if targetCount >= maxTabs { return .refused }
        return .move(toIndex: slot)
    }
}
