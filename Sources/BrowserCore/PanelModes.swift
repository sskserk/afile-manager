import Foundation

extension Side {
    /// The side across the window.
    public var other: Side { self == .left ? .right : .left }
}

/// What a side shows in place of its file list (013, Far Manager's Ctrl+L / Ctrl+Q panels).
public enum PanelKind: Sendable, Equatable, Hashable {
    /// Far's Info panel: this Mac, the disk, the folder, the item, the description file.
    case info
    /// Far's Quick View panel: the content of the file pane's cursor item.
    case quickView
}

/// What a toggle did.
public enum PanelChange: Sendable, Equatable {
    /// `side` stopped showing its file list and shows `kind`.
    case shown(Side, PanelKind)
    /// The panel on `side` changed kind.
    case switched(Side, PanelKind)
    /// `side` shows its file list again.
    case closed(Side)
}

/// Which side shows a panel (013 data-model.md). Far keeps the mode per panel (side), not per tab;
/// at most one side is a panel, so the other side, the *file pane*, always stays a list.
public struct PanelModes: Sendable, Equatable {
    public private(set) var panelSide: Side?
    public private(set) var kind: PanelKind?

    public init() {}

    /// What `side` shows: a panel kind, or nil for its file list.
    public func kind(of side: Side) -> PanelKind? {
        side == panelSide ? kind : nil
    }

    public var hasPanel: Bool { panelSide != nil }

    /// The side that must stay a file list: the other side of a panel, else the active side.
    public func fileSide(active: Side) -> Side {
        panelSide?.other ?? active
    }

    /// ⌃L / ⌃Q (Far): the side opposite the file pane shows `kind`; the same key again brings its
    /// list back; the other key switches the panel's kind.
    @discardableResult
    public mutating func toggle(_ kind: PanelKind, active: Side) -> PanelChange {
        if let side = panelSide {
            if self.kind == kind {
                panelSide = nil
                self.kind = nil
                return .closed(side)
            }
            self.kind = kind
            return .switched(side, kind)
        }
        let side = active.other
        panelSide = side
        self.kind = kind
        return .shown(side, kind)
    }

    /// Swap panes (Far Ctrl+U): the panel changes sides.
    public mutating func swapSides() {
        panelSide = panelSide?.other
    }

    /// Back to two file lists.
    public mutating func closeAll() {
        panelSide = nil
        kind = nil
    }
}
