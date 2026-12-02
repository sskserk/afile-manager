import Foundation

/// The folder field's text (017 research R6): the parent in the secondary colour, the name in
/// semibold; `~` for the home folder.
public enum PathText {
    /// `("~/dev/", "slack")` for `~/dev/slack`; `("", "~")` for home; `("", "/")` for the root.
    public static func split(_ folder: URL, home: URL) -> (parent: String, name: String) {
        let path = trimmed(folder.standardizedFileURL.path(percentEncoded: false))
        let homePath = trimmed(home.standardizedFileURL.path(percentEncoded: false))
        if path == "/" { return ("", "/") }
        if path == homePath { return ("", "~") }
        var display = path
        // 019: inside a cloud drive, `Google Drive/My Drive/…` instead of the account folder's path.
        if let friendly = CloudDrives.friendlyPath(folder, home: home) {
            display = friendly
        } else if homePath != "/", path.hasPrefix(homePath + "/") {
            display = "~" + path.dropFirst(homePath.count)
        }
        guard let slash = display.lastIndex(of: "/") else { return ("", display) }
        return (String(display[...slash]), String(display[display.index(after: slash)...]))
    }

    /// The tooltip and VoiceOver value: the full path.
    public static func fullPath(_ folder: URL) -> String {
        trimmed(folder.standardizedFileURL.path(percentEncoded: false))
    }

    private static func trimmed(_ path: String) -> String {
        var path = path
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return path.isEmpty ? "/" : path
    }
}

/// The result of fitting a pane's tabs into its strip (018 data-model.md `TabStripLayout`).
public struct TabStripFit: Sendable, Equatable {
    /// The list indices shown, in strip order.
    public let visible: [Int]
    /// The list indices in the "» N" menu, in list order.
    public let hidden: [Int]
    public let tabWidth: Double
    public var overflows: Bool { !hidden.isEmpty }

    public init(visible: [Int], hidden: [Int], tabWidth: Double) {
        self.visible = visible
        self.hidden = hidden
        self.tabWidth = tabWidth
    }
}

/// 018's Finder-style tab strip: equal-width tabs between `minTabWidth` and `maxTabWidth`; the tabs
/// that don't fit go into the "» N" menu before "+", and the active tab is always one of the shown ones.
public enum TabStripLayout {
    public static let height: Double = 28
    public static let minTabWidth: Double = 64
    public static let maxTabWidth: Double = 220
    public static let plusWidth: Double = 28
    public static let overflowWidth: Double = 44
    /// 020: the location button at the strip's left end; the tabs fit in the rest.
    public static let locationWidth: Double = 34

    public static func fit(stripWidth: Double, count: Int, activeIndex: Int) -> TabStripFit {
        guard count > 0 else { return TabStripFit(visible: [], hidden: [], tabWidth: 0) }
        let available = max(stripWidth - plusWidth, 0)
        if count == 1 || Double(count) * minTabWidth <= available {
            let width = min(maxTabWidth, (available / Double(count)).rounded(.down))
            return TabStripFit(visible: Array(0..<count), hidden: [], tabWidth: width)
        }
        let space = max(available - overflowWidth, 0)
        let n = min(max(1, Int((space / minTabWidth).rounded(.down))), count - 1)
        var visible = Array(0..<n)
        let active = min(max(activeIndex, 0), count - 1)
        if active >= n { visible[n - 1] = active }
        let shown = Set(visible)
        let hidden = (0..<count).filter { !shown.contains($0) }
        let width = min(maxTabWidth, (space / Double(n)).rounded(.down))
        return TabStripFit(visible: visible, hidden: hidden, tabWidth: width)
    }

    /// A drop slot among the shown tabs (0…visible.count, see `TabDrop.slot`) as a slot of the whole
    /// list: before the shown tab at `slot`, or the list's end past the last shown one.
    public static func listIndex(forSlot slot: Int, visible: [Int], count: Int) -> Int {
        guard slot >= 0 else { return visible.first ?? 0 }
        return slot < visible.count ? visible[slot] : count
    }
}

/// The result of fitting the favourites bar (018 data-model.md `FavoritesBarLayout`).
public struct FavoritesBarFit: Sendable, Equatable {
    public let visibleChips: Int
    public let showsHint: Bool

    public init(visibleChips: Int, showsHint: Bool) {
        self.visibleChips = visibleChips
        self.showsHint = showsHint
    }
}

/// 018's window-wide favourites bar: ★ glyph, chips, hint, ★▾. When space is short the hint goes
/// first, then chips leave from the right one at a time; a chip is never partly shown.
public enum FavoritesBarLayout {
    public static let height: Double = 32
    public static let padding: Double = 10
    public static let gap: Double = 6
    public static let starButtonWidth: Double = 34
    public static let controlHeight: Double = 24
    public static let iconWidth: Double = 14
    public static let iconGap: Double = 4
    public static let chipSidePadding: Double = 9
    public static let minChipWidth: Double = 44
    public static let maxChipWidth: Double = 180

    /// A chip's width for a label `textWidth` points wide (12 pt, medium weight), icon included.
    public static func chipWidth(textWidth: Double) -> Double {
        min(max(textWidth.rounded(.up) + 2 * chipSidePadding + iconWidth + iconGap, minChipWidth), maxChipWidth)
    }

    /// The room between the bar's left edge and the ★▾ button. The leading ★ glyph was removed
    /// (2026-12-02, user request), so the chips start at the padding.
    public static func space(barWidth: Double) -> Double {
        barWidth - 2 * padding - gap - starButtonWidth
    }

    public static func fit(barWidth: Double, chipWidths: [Double], hintWidth: Double) -> FavoritesBarFit {
        let space = space(barWidth: barWidth)
        guard space > 0 else { return FavoritesBarFit(visibleChips: 0, showsHint: false) }
        let all = chipWidths.reduce(0, +) + gap * Double(max(chipWidths.count - 1, 0))
        let withHint = all + (chipWidths.isEmpty ? 0 : gap) + hintWidth
        if withHint <= space { return FavoritesBarFit(visibleChips: chipWidths.count, showsHint: true) }
        var used = 0.0
        var count = 0
        for width in chipWidths {
            let next = used + (count > 0 ? gap : 0) + width
            if next > space { break }
            used = next
            count += 1
        }
        return FavoritesBarFit(visibleChips: count, showsHint: false)
    }
}
