@testable import BrowserCore
import Testing

// 032 T001: ⌥⌘← / ⌥⌘→ move the divider in steps of 1/40, within the drag's limits.

@Suite("Panel divider steps")
struct PaneSplitStepTests {
    @Test func aStepIsOneFortieth() {
        var split = PaneSplit()
        let moved1 = split.nudge(by: 1, total: 1001, divider: 1)
        #expect(moved1)
        #expect(abs(split.fraction - 0.525) < 1e-9)
        let moved2 = split.nudge(by: -2, total: 1001, divider: 1)
        #expect(moved2)
        #expect(abs(split.fraction - 0.475) < 1e-9)
    }

    @Test func stopsAtTheNarrowestSide() {
        var split = PaneSplit()
        for _ in 0..<100 { split.nudge(by: -1, total: 1001, divider: 1) }
        #expect(abs(split.leftWidth(total: 1001, divider: 1) - PaneSplit.minimumSide) < 1e-6)
        let moved3 = split.nudge(by: -1, total: 1001, divider: 1)
        #expect(!moved3)
        for _ in 0..<100 { split.nudge(by: 1, total: 1001, divider: 1) }
        #expect(abs(1000 - split.leftWidth(total: 1001, divider: 1) - PaneSplit.minimumSide) < 1e-6)
        let moved4 = split.nudge(by: 1, total: 1001, divider: 1)
        #expect(!moved4)
        let moved5 = split.nudge(by: -1, total: 1001, divider: 1)
        #expect(moved5)
    }

    @Test func nothingWhenTooNarrowForTwoSides() {
        var split = PaneSplit()
        let moved6 = split.nudge(by: 1, total: 240, divider: 1)
        #expect(!moved6)
        let moved7 = split.nudge(by: 0, total: 1000, divider: 1)
        #expect(!moved7)
        #expect(split.fraction == 0.5)
    }
}
