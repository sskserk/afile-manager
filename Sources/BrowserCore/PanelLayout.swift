import Foundation

/// How the window's height is shared between the panes and the terminal under them (012): Far's
/// Ctrl+O, Ctrl+P and Ctrl+Up / Ctrl+Down. Heights are in points; the terminal gets whole rows.
public struct PanelLayout: Sendable, Equatable {
    /// ⌃O: both panes hidden; the terminal fills the area.
    public private(set) var panesHidden = false
    /// The panes were hidden by the app for a full-screen program (alternate screen).
    public private(set) var autoHidden = false
    /// ⌃P: only the active pane is shown.
    public var otherPaneHidden = false
    /// Terminal rows shown under the panes beyond the prompt row (0: panes at full height).
    public private(set) var revealRows = 0
    /// The user brought the panes back to full height with ⌃↓; no automatic reveal until they shift
    /// up or toggle the panes again.
    public private(set) var keptFullHeight = false

    public init() {}

    /// The layout saved with the session (015): terminal rows (clamped to the window when used),
    /// ⌃O and ⌃P. A full-screen program's hiding is never restored.
    public mutating func restore(terminalRows: Int, panesHidden: Bool, otherPaneHidden: Bool) {
        revealRows = max(terminalRows - 1, 0)
        self.panesHidden = panesHidden
        autoHidden = false
        keptFullHeight = false
        self.otherPaneHidden = otherPaneHidden
    }

    /// The terminal rows to save: the prompt row plus the revealed ones.
    public var savedTerminalRows: Int { 1 + revealRows }

    /// ⌃O as the user left it: panes the app hid for a full-screen program are not saved hidden.
    public var savedPanesHidden: Bool { panesHidden && !autoHidden }

    /// The geometry the rules read.
    public struct Space: Sendable, Equatable {
        /// The height above the function key bar.
        public var available: Double
        /// One terminal row.
        public var rowHeight: Double
        /// The least height the panes keep (tab bar, path, about eight list rows).
        public var minPaneHeight: Double

        public init(available: Double, rowHeight: Double, minPaneHeight: Double) {
            self.available = available
            self.rowHeight = rowHeight
            self.minPaneHeight = minPaneHeight
        }

        /// The most rows that can be revealed under the panes.
        public var maxReveal: Int {
            guard rowHeight > 0 else { return 0 }
            return max(0, Int(((available - minPaneHeight) / rowHeight).rounded(.down)) - 1)
        }

        /// Rows that fit in the whole area.
        public var allRows: Int {
            guard rowHeight > 0 else { return 1 }
            return max(1, Int((available / rowHeight).rounded(.down)))
        }
    }

    /// The terminal's rows for `space`.
    public func terminalRows(in space: Space) -> Int {
        panesHidden ? space.allRows : 1 + min(revealRows, space.maxReveal)
    }

    /// ⌃↑ (`+1`) / ⌃↓ (`-1`): shift the panes by rows. Returns whether anything changed.
    @discardableResult
    public mutating func shift(by rows: Int, in space: Space) -> Bool {
        guard !panesHidden else { return false }
        let old = min(revealRows, space.maxReveal)
        revealRows = min(max(old + rows, 0), space.maxReveal)
        if rows < 0, revealRows == 0 { keptFullHeight = true }
        if rows > 0 { keptFullHeight = false }
        return revealRows != old
    }

    /// A command started from the panes while only the prompt row showed (Far shows its user screen
    /// for every command): show a third of the area (at least five rows), unless the user chose full
    /// height with ⌃↓. Returns whether anything changed.
    @discardableResult
    public mutating func revealForCommand(in space: Space) -> Bool {
        guard !panesHidden, !keptFullHeight, min(revealRows, space.maxReveal) == 0 else { return false }
        let third = space.rowHeight > 0 ? Int((space.available / 3 / space.rowHeight).rounded(.down)) : 0
        revealRows = min(max(5, third) - 1, space.maxReveal)
        return revealRows > 0
    }

    /// The divider was dragged: the terminal gets `rows` rows (snapped to whole rows, clamped).
    /// Dragging it down to the prompt row counts as choosing full-height panes. Returns whether
    /// anything changed.
    @discardableResult
    public mutating func setTerminalRows(_ rows: Int, in space: Space) -> Bool {
        guard !panesHidden else { return false }
        let old = min(revealRows, space.maxReveal)
        revealRows = min(max(rows - 1, 0), space.maxReveal)
        keptFullHeight = revealRows == 0
        return revealRows != old
    }

    /// The terminal's rows for `height` points of terminal (whole rows, at least one).
    public static func rows(forHeight height: Double, rowHeight: Double) -> Int {
        guard rowHeight > 0 else { return 1 }
        return max(1, Int((height / rowHeight).rounded()))
    }

    /// A double-click on the divider: the one-row command line ⇄ a half-window terminal.
    @discardableResult
    public mutating func toggleHalf(in space: Space) -> Bool {
        guard !panesHidden else { return false }
        if min(revealRows, space.maxReveal) > 0 { return setTerminalRows(1, in: space) }
        let half = space.rowHeight > 0 ? Int((space.available / 2 / space.rowHeight).rounded(.down)) : 1
        return setTerminalRows(max(2, half), in: space)
    }

    /// ⌃O: hide or show the panes by hand.
    public mutating func togglePanes() {
        panesHidden.toggle()
        autoHidden = false
        keptFullHeight = false
    }

    /// A full-screen program entered (`true`) or left the alternate screen. Returns whether the
    /// panes' visibility changed: they hide on entry, and come back on exit only if the app hid them.
    @discardableResult
    public mutating func alternateScreen(_ on: Bool) -> Bool {
        if on {
            guard !panesHidden else { return false }
            panesHidden = true
            autoHidden = true
            return true
        }
        guard autoHidden else { return false }
        panesHidden = false
        autoHidden = false
        return true
    }
}
