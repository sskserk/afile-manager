import Testing
@testable import BrowserCore

/// 034: the favourite chip drag's rules (data-model.md ChipDrag): threshold, landing place, clamping, the cancel
/// band, the preview and the outcome. Pure values, no AppKit.
@Suite struct ChipDragTests {
    // Four chips of different widths, 6 pt apart, from x = 10: [10, 70) [76, 176) [182, 222) [228, 308).
    static let widths: [Double] = [60, 100, 40, 80]
    static let lefts: [Double] = [10, 76, 182, 228]

    func drag(_ source: Int, x: Double? = nil, y: Double = 16) -> ChipDrag {
        let startX = x ?? Self.lefts[source] + Self.widths[source] / 2
        return ChipDrag(source: source, lefts: Self.lefts, widths: Self.widths, gap: 6, top: 4, height: 24,
                        barHeight: 32, x: startX, y: y)!
    }

    @Test func refusesABadPress() {
        #expect(ChipDrag(source: 4, lefts: Self.lefts, widths: Self.widths, gap: 6, top: 4, height: 24, barHeight: 32,
                         x: 0, y: 0) == nil)
        #expect(ChipDrag(source: 0, lefts: [10], widths: [60, 40], gap: 6, top: 4, height: 24, barHeight: 32,
                         x: 0, y: 0) == nil)
    }

    @Test func thresholdIsFivePointsHorizontally() {
        var d = drag(0, x: 30)
        d.move(x: 34.9, y: 16)
        #expect(d.phase == .pressed)
        d.move(x: 30, y: 30) // vertical only: still a press
        #expect(d.phase == .pressed)
        d.move(x: 25, y: 16)
        #expect(d.phase == .dragging)
        d.move(x: 30, y: 16) // back: stays a drag
        #expect(d.phase == .dragging)
        #expect(d.release() == .none)
    }

    @Test func aPressClicksWhenReleasedInsideTheChip() {
        var d = drag(1, x: 120, y: 16)
        d.move(x: 122, y: 20)
        #expect(d.release() == .click)
        d.move(x: 122, y: 40) // below the chip (4 + 24)
        #expect(d.release() == .none)
        d.move(x: 70, y: 16) // 50 pt sideways: a drag
        #expect(d.phase == .dragging)
    }

    @Test func pressOutsideTheChipAfterAWobbleIsNoClick() {
        var d = drag(2, x: 200, y: 16)
        d.move(x: 203, y: 2) // above the chip's top (4)
        #expect(d.phase == .pressed)
        #expect(d.release() == .none)
    }

    @Test func movingRightLandsPastEachHomeCentre() {
        // Chip 0's right edge starts at 70; the others' home centres are 126, 202, 268.
        var d = drag(0, x: 30)
        d.move(x: 30 + 55, y: 16) // right edge 125
        #expect(d.target == 0)
        #expect(d.release() == .none)
        d.move(x: 30 + 57, y: 16) // 127
        #expect(d.target == 1)
        #expect(d.release() == .move(to: 1))
        #expect(d.order == [1, 0, 2, 3])
        #expect(d.previewLefts == [116, 10, 182, 228])
        d.move(x: 30 + 132, y: 16) // 202: not past chip 2's centre
        #expect(d.target == 1)
        d.move(x: 30 + 133, y: 16)
        #expect(d.target == 2)
        d.move(x: 2000, y: 16) // clamped to the last chip's right edge
        #expect(d.draggedLeft == 248)
        #expect(d.target == 3)
        #expect(d.order == [1, 2, 3, 0])
        #expect(d.previewLefts == [248, 10, 116, 162])
    }

    @Test func movingLeftLandsPastEachHomeCentre() {
        var d = drag(3, x: 250) // left edge 228
        d.move(x: 250 - 25, y: 16) // left edge 203: chip 2's centre 202 is still left of it
        #expect(d.target == 3)
        d.move(x: 250 - 27, y: 16) // 201
        #expect(d.target == 2)
        #expect(d.release() == .move(to: 2))
        d.move(x: -1000, y: 16)
        #expect(d.draggedLeft == 10)
        #expect(d.target == 0)
        #expect(d.order == [3, 0, 1, 2])
        #expect(d.previewLefts == [96, 162, 268, 10])
    }

    /// Every place is reachable, from every chip, whatever the widths (a wide chip passes a narrow end chip).
    @Test func landingMovesOneWayWithThePointer() {
        for source in Self.lefts.indices {
            var d = drag(source)
            var last = -1
            for x in stride(from: -400.0, through: 800, by: 1) {
                d.move(x: x, y: 16)
                guard d.phase == .dragging else { continue }
                #expect(d.target >= last)
                last = d.target
            }
            #expect(last == Self.lefts.count - 1)
            d.move(x: -400, y: 16)
            #expect(d.target == 0)
        }
    }

    @Test func farAboveOrBelowShowsTheOriginalOrderAndCancels() {
        var d = drag(0, x: 30)
        d.move(x: 200, y: 16)
        #expect(d.target == 2)
        d.move(x: 200, y: -32) // exactly one bar height above: still in
        #expect(!d.isOutside && d.target == 2)
        d.move(x: 200, y: -33)
        #expect(d.isOutside)
        #expect(d.target == 0)
        #expect(d.previewLefts == Self.lefts)
        #expect(d.release() == .none)
        d.move(x: 200, y: 65) // more than one bar height below the bar (32 + 32)
        #expect(d.isOutside)
        d.move(x: 200, y: 64)
        #expect(!d.isOutside)
        #expect(d.release() == .move(to: 2)) // back in: the drag resumes
    }

    @Test func oneChipNeverDrags() {
        var d = ChipDrag(source: 0, lefts: [10], widths: [60], gap: 6, top: 4, height: 24, barHeight: 32, x: 30, y: 16)!
        #expect(!d.canDrag)
        d.move(x: 300, y: 16)
        #expect(d.phase == .pressed)
        d.move(x: 31, y: 16)
        #expect(d.release() == .click)
    }

    @Test func previewWithoutADragIsHome() {
        let d = drag(1)
        #expect(d.previewLefts == Self.lefts)
        #expect(d.order == [0, 1, 2, 3])
        #expect(d.draggedLeft == 76)
    }
}
