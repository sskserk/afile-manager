import Foundation
import Testing
@testable import BrowserCore

/// 018: the tab strip and favourites bar layout rules; 017: the folder field's text.
@Suite struct HeaderLayoutTests {
    // MARK: 018: the tab strip

    let plus = TabStripLayout.plusWidth
    let overflow = TabStripLayout.overflowWidth

    @Test func tabsShareTheWidthUpToTheMaximum() {
        let fit = TabStripLayout.fit(stripWidth: 300 + plus, count: 3, activeIndex: 0)
        #expect(fit.visible == [0, 1, 2])
        #expect(fit.hidden.isEmpty)
        #expect(!fit.overflows)
        #expect(fit.tabWidth == 100)
        // A wide strip caps each tab at 220.
        #expect(TabStripLayout.fit(stripWidth: 2000, count: 2, activeIndex: 1).tabWidth == 220)
        // Exactly 64 each still fits.
        let edge = TabStripLayout.fit(stripWidth: 64 * 4 + plus, count: 4, activeIndex: 3)
        #expect(edge.visible == [0, 1, 2, 3])
        #expect(edge.tabWidth == 64)
    }

    @Test func extraTabsOverflowAndTheActiveTabStaysVisible() {
        // 10 tabs, room for 3 at 64 after "» N" and "+".
        let width = plus + overflow + 64 * 3 + 10
        let first = TabStripLayout.fit(stripWidth: width, count: 10, activeIndex: 1)
        #expect(first.visible == [0, 1, 2])
        #expect(first.hidden == [3, 4, 5, 6, 7, 8, 9])
        #expect(first.overflows)
        #expect(first.tabWidth >= TabStripLayout.minTabWidth)
        // The active tab beyond the fold takes the last visible place.
        let late = TabStripLayout.fit(stripWidth: width, count: 10, activeIndex: 7)
        #expect(late.visible == [0, 1, 7])
        #expect(late.hidden == [2, 3, 4, 5, 6, 8, 9])
        #expect(late.visible.count + late.hidden.count == 10)
    }

    @Test func tinyStripsAlwaysShowOneTab() {
        let one = TabStripLayout.fit(stripWidth: 10, count: 1, activeIndex: 0)
        #expect(one.visible == [0])
        #expect(one.hidden.isEmpty)
        let many = TabStripLayout.fit(stripWidth: 40, count: 5, activeIndex: 4)
        #expect(many.visible == [4])
        #expect(many.hidden == [0, 1, 2, 3])
        #expect(many.tabWidth >= 0)
        #expect(TabStripLayout.fit(stripWidth: 500, count: 0, activeIndex: 0).visible.isEmpty)
    }

    @Test func visibleTabsGrowWithTheStrip() {
        var last = 0
        for width in stride(from: 0.0, through: 1400, by: 9) {
            let fit = TabStripLayout.fit(stripWidth: width, count: 10, activeIndex: 5)
            #expect(fit.visible.contains(5))
            #expect(fit.visible.count >= last)
            #expect(fit.tabWidth <= TabStripLayout.maxTabWidth)
            last = fit.visible.count
        }
        #expect(last == 10)
    }

    @Test func dropSlotsMapToTheList() {
        #expect(TabStripLayout.listIndex(forSlot: 0, visible: [0, 1, 7], count: 10) == 0)
        #expect(TabStripLayout.listIndex(forSlot: 2, visible: [0, 1, 7], count: 10) == 7)
        #expect(TabStripLayout.listIndex(forSlot: 3, visible: [0, 1, 7], count: 10) == 10)
        #expect(TabStripLayout.listIndex(forSlot: 3, visible: [0, 1, 2], count: 3) == 3)
    }

    // MARK: 018: the favourites bar

    /// The room between ★ and ★▾: 2·10 padding + 16 glyph + 6 + 6 + 34 = 82.
    let barFixed = 60.0 // padding 2×10, gap 6, ★▾ button 34

    @Test func everythingFitsWithTheHint() {
        let fit = FavoritesBarLayout.fit(barWidth: barFixed + 80 + 6 + 70 + 6 + 200, chipWidths: [80, 70],
                                         hintWidth: 200)
        #expect(fit == FavoritesBarFit(visibleChips: 2, showsHint: true))
    }

    @Test func theHintGoesFirstThenChipsFromTheRight() {
        let widths = [80.0, 70, 90]
        let chips = 80.0 + 6 + 70 + 6 + 90
        #expect(FavoritesBarLayout.fit(barWidth: barFixed + chips + 6 + 199, chipWidths: widths, hintWidth: 200)
                == FavoritesBarFit(visibleChips: 3, showsHint: false))
        #expect(FavoritesBarLayout.fit(barWidth: barFixed + chips - 1, chipWidths: widths, hintWidth: 200)
                == FavoritesBarFit(visibleChips: 2, showsHint: false))
        #expect(FavoritesBarLayout.fit(barWidth: barFixed + 80, chipWidths: widths, hintWidth: 200).visibleChips == 1)
        #expect(FavoritesBarLayout.fit(barWidth: barFixed + 79, chipWidths: widths, hintWidth: 200).visibleChips == 0)
        // The prefix rule: a wide chip is never skipped to show a later narrow one.
        #expect(FavoritesBarLayout.fit(barWidth: barFixed + 50, chipWidths: [100, 20], hintWidth: 0).visibleChips == 0)
        var last = 0
        for width in stride(from: 0.0, through: 900, by: 7) {
            let count = FavoritesBarLayout.fit(barWidth: width, chipWidths: [60, 60, 60, 60], hintWidth: 150).visibleChips
            #expect(count >= last)
            last = count
        }
    }

    @Test func emptyAndTinyBars() {
        #expect(FavoritesBarLayout.fit(barWidth: barFixed + 150, chipWidths: [], hintWidth: 150)
                == FavoritesBarFit(visibleChips: 0, showsHint: true))
        #expect(FavoritesBarLayout.fit(barWidth: barFixed + 149, chipWidths: [], hintWidth: 150)
                == FavoritesBarFit(visibleChips: 0, showsHint: false))
        #expect(FavoritesBarLayout.fit(barWidth: 0, chipWidths: [40], hintWidth: 10)
                == FavoritesBarFit(visibleChips: 0, showsHint: false))
    }

    @Test func chipWidthClamps() {
        #expect(FavoritesBarLayout.chipWidth(textWidth: 0) == FavoritesBarLayout.minChipWidth)
        #expect(FavoritesBarLayout.chipWidth(textWidth: 40.2) == 41 + 18 + 14 + 4)
        #expect(FavoritesBarLayout.chipWidth(textWidth: 900) == FavoritesBarLayout.maxChipWidth)
    }

    @Test func pathTextSplits() {
        let home = URL(filePath: "/Users/me", directoryHint: .isDirectory)
        func split(_ path: String) -> [String] {
            let parts = PathText.split(URL(filePath: path, directoryHint: .isDirectory), home: home)
            return [parts.parent, parts.name]
        }
        #expect(split("/Users/me") == ["", "~"])
        #expect(split("/Users/me/") == ["", "~"])
        #expect(split("/Users/me/dev/slack") == ["~/dev/", "slack"])
        #expect(split("/Users/me/dev") == ["~/", "dev"])
        #expect(split("/") == ["", "/"])
        #expect(split("/Volumes/USB/x") == ["/Volumes/USB/", "x"])
        #expect(split("/Users/meadow/x") == ["/Users/meadow/", "x"]) // a prefix only is not home
        #expect(split("/tmp") == ["/", "tmp"])
        #expect(PathText.fullPath(URL(filePath: "/Users/me/dev/", directoryHint: .isDirectory)) == "/Users/me/dev")
    }
}
