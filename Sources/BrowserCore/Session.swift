import Foundation

// 015: the session the app saves so it comes back as it was (spec "Saved session", data-model.md).
// Only the current state: no history. Every field is listed in the spec (Constitution III v2.0.0).

/// A rectangle in screen coordinates (AppKit's, bottom-left origin).
public struct SessionRect: Sendable, Equatable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public var maxX: Double { x + width }
    public var maxY: Double { y + height }

    /// The overlap's area with `other` (0 when apart).
    public func intersectionArea(with other: SessionRect) -> Double {
        let w = min(maxX, other.maxX) - max(x, other.x)
        let h = min(maxY, other.maxY) - max(y, other.y)
        return w > 0 && h > 0 ? w * h : 0
    }
}

/// One saved tab (data-model.md TabSession).
public struct TabSession: Sendable, Equatable {
    public var folder: String
    public var sort: SortOrder
    public var pinned: Bool
    public var cursorName: String?
    /// 033: Show Thumbnails (spec "Persisted state"); off when missing.
    public var thumbnails: Bool
    /// 035: Show as Tree and its open folders, relative to `folder` (FR-022); off / empty when missing.
    public var tree: Bool
    public var treeOpen: [String]
    /// 037: Show Hidden Files (FR-013); written only when on.
    public var hidden: Bool
    /// 039: Ribbon Mode (FR-001); written only when on, off when missing.
    public var ribbon: Bool

    public init(folder: String, sort: SortOrder = .default, pinned: Bool = false, cursorName: String? = nil,
                thumbnails: Bool = false, tree: Bool = false, treeOpen: [String] = [], hidden: Bool = false,
                ribbon: Bool = false) {
        self.folder = folder
        self.sort = sort
        self.pinned = pinned
        self.cursorName = cursorName
        self.thumbnails = thumbnails
        self.tree = tree
        self.treeOpen = Array(treeOpen.filter(TreeRules.isValidRelative).prefix(TreeRules.maxSavedOpen))
        self.hidden = hidden
        self.ribbon = ribbon
    }

    public init(_ tab: TabState) {
        var path = tab.folder.standardizedFileURL.path(percentEncoded: false)
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        self.init(folder: path, sort: tab.sort, pinned: tab.pinned, cursorName: tab.cursorName,
                  thumbnails: tab.showsThumbnails, tree: tab.showsTree,
                  treeOpen: TreeRules.relativePaths(tab.treeOpen, in: path), hidden: tab.showsHidden,
                  ribbon: tab.showsRibbon)
    }

    /// A new tab (new id) for this saved place.
    public var tabState: TabState {
        TabState(folder: URL(filePath: folder, directoryHint: .isDirectory), sort: sort,
                 cursorName: cursorName, pinned: pinned, showsThumbnails: thumbnails, showsTree: tree,
                 treeOpen: TreeRules.absolutePaths(treeOpen, in: folder), showsHidden: hidden,
                 showsRibbon: ribbon)
    }
}

/// One pane's saved tabs (data-model.md PaneSession).
public struct PaneSession: Sendable, Equatable {
    public private(set) var tabs: [TabSession]
    public private(set) var activeIndex: Int

    /// At least one tab (else one on `home`), at most `TabList.maxTabs`; the index clamped.
    public init(tabs: [TabSession], activeIndex: Int, home: URL) {
        var kept = Array(tabs.prefix(TabList.maxTabs))
        if kept.isEmpty { kept = [TabSession(folder: SessionCodec.path(home))] }
        self.tabs = kept
        self.activeIndex = kept.indices.contains(activeIndex) ? activeIndex : 0
    }

    public static func home(_ home: URL) -> PaneSession {
        PaneSession(tabs: [], activeIndex: 0, home: home)
    }

    /// 037: every tab with Show Hidden Files `on` (an old session's window-wide value, FR-013).
    func withHidden(_ on: Bool) -> PaneSession {
        var copy = self
        for index in copy.tabs.indices { copy.tabs[index].hidden = on }
        return copy
    }
}

/// The side panel that was shown (013).
public struct PanelSession: Sendable, Equatable {
    public var side: Side
    public var kind: PanelKind

    public init(side: Side, kind: PanelKind) {
        self.side = side
        self.kind = kind
    }
}

/// The Settings window's pane (015 extension): the one shown when Settings next opens.
public enum SettingsPane: String, Sendable, Equatable, CaseIterable {
    /// 043: Appearance sits between General and Terminal.
    case general, appearance, terminal
    /// 050 FR-100–FR-101: after Terminal.
    case archives
}

/// Everything restored at launch (spec restore table, "Yes" rows).
public struct SessionState: Sendable, Equatable {
    public static let version = 1

    public var left: PaneSession
    public var right: PaneSession
    public var activeSide: Side = .left
    /// 037: the last-used Show Hidden Files, the value of a new tab that has no tab to take it from (FR-012, FR-013);
    /// each saved tab has its own. An old session (no tab has its own) gives this to every tab.
    public var showHidden = false
    /// The left side's share of the width (013's `PaneSplit`).
    public var splitFraction = 0.5
    /// Terminal rows under the panes (012), 1 = the prompt row only.
    public var terminalRows = 1
    /// ⌃O (by the user, not by a full-screen program).
    public var panesHidden = false
    /// ⌃P.
    public var otherPaneHidden = false
    public var panel: PanelSession?
    public var windowFrame: SessionRect?
    public var functionKeyBar = true
    /// 015 extension: the viewer's and editor's word wrap (F2 / ⌥⌘W, one setting for both, as 011
    /// carries it across F6). A fresh F3 / F4 starts with it (cmdr's `viewer.wordWrap`).
    public var fileViewWrap = false
    /// 015 extension: the Settings pane last shown.
    public var settingsPane: SettingsPane = .general
    // 016: no terminal folder. The shell follows the active pane (Far), so it is not saved; a 015
    // file's `terminalFolder` is ignored on read, like any unknown key.

    public init(left: PaneSession, right: PaneSession) {
        self.left = left
        self.right = right
    }

    /// The first-launch state: a home tab per pane and every default.
    public static func firstLaunch(home: URL) -> SessionState {
        SessionState(left: .home(home), right: .home(home))
    }

    public func pane(_ side: Side) -> PaneSession { side == .left ? left : right }
}

/// The JSON form of `SessionState`, with validation on read (spec FR-012, research R4).
public enum SessionCodec {
    /// A file larger than this is not read.
    public static let maxBytes = 256 * 1024
    public static let splitRange: ClosedRange<Double> = 0.05...0.95
    public static let rowsRange: ClosedRange<Int> = 1...1000
    public static let frameSizeRange: ClosedRange<Double> = 100...100_000
    public static let maxNameBytes = 1024

    // MARK: Encode

    public static func encode(_ state: SessionState) -> Data {
        var object: [String: Any] = [
            "version": SessionState.version,
            "left": pane(state.left),
            "right": pane(state.right),
            "activeSide": side(state.activeSide),
            "showHidden": state.showHidden,
            // 037 FR-013: tabs carry their own `hidden`; a file without this key is read as an old one.
            "hiddenPerTab": true,
            "splitFraction": state.splitFraction,
            "terminalRows": state.terminalRows,
            "panesHidden": state.panesHidden,
            "otherPaneHidden": state.otherPaneHidden,
            "functionKeyBar": state.functionKeyBar,
            "viewerWrap": state.fileViewWrap,
            "settingsPane": state.settingsPane.rawValue,
        ]
        if let panel = state.panel { object["panel"] = ["side": side(panel.side), "kind": kind(panel.kind)] }
        if let frame = state.windowFrame {
            object["windowFrame"] = ["x": frame.x, "y": frame.y, "width": frame.width, "height": frame.height]
        }
        // Every value is a JSON type, so serialization can't fail; `?? Data()` is never used.
        return (try? JSONSerialization.data(withJSONObject: object,
                                            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])) ?? Data()
    }

    private static func pane(_ pane: PaneSession) -> [String: Any] {
        ["activeTab": pane.activeIndex, "tabs": pane.tabs.map(tab)]
    }

    private static func tab(_ tab: TabSession) -> [String: Any] {
        var object: [String: Any] = [
            "folder": tab.folder,
            "sortColumn": column(tab.sort.column),
            "sortAscending": tab.sort.ascending,
            "pinned": tab.pinned,
            "thumbnails": tab.thumbnails,
            "tree": tab.tree,
        ]
        if !tab.treeOpen.isEmpty { object["treeOpen"] = tab.treeOpen }
        if let name = tab.cursorName { object["cursorName"] = name }
        if tab.hidden { object["hidden"] = true }
        if tab.ribbon { object["ribbon"] = true }
        return object
    }

    // MARK: Decode

    /// The saved state, or nil when nothing may be restored: too large, not JSON, not an object, or
    /// another version. A single bad field falls back to its default on its own.
    public static func decode(_ data: Data, home: URL) -> SessionState? {
        guard data.count <= maxBytes,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let version = integer(object["version"]), version == SessionState.version else { return nil }
        var state = SessionState(left: pane(object["left"], home: home), right: pane(object["right"], home: home))
        if let raw = object["activeSide"] as? String, let side = side(raw) { state.activeSide = side }
        if let value = boolean(object["showHidden"]) { state.showHidden = value }
        // 037 FR-013: a session saved before Show Hidden Files was per tab (no tab has the key): every tab takes the
        // window-wide value.
        if boolean(object["hiddenPerTab"]) != true, !hasPerTabHidden(object["left"]), !hasPerTabHidden(object["right"]) {
            state.left = state.left.withHidden(state.showHidden)
            state.right = state.right.withHidden(state.showHidden)
        }
        if let value = number(object["splitFraction"]), value.isFinite {
            state.splitFraction = min(max(value, splitRange.lowerBound), splitRange.upperBound)
        }
        if let value = integer(object["terminalRows"]), rowsRange.contains(value) { state.terminalRows = value }
        if let value = boolean(object["panesHidden"]) { state.panesHidden = value }
        if let value = boolean(object["otherPaneHidden"]) { state.otherPaneHidden = value }
        if let panel = object["panel"] as? [String: Any], let rawSide = panel["side"] as? String,
           let side = side(rawSide), let rawKind = panel["kind"] as? String, let kind = kind(rawKind) {
            state.panel = PanelSession(side: side, kind: kind)
        }
        state.windowFrame = frame(object["windowFrame"])
        if let value = boolean(object["functionKeyBar"]) { state.functionKeyBar = value }
        if let value = boolean(object["viewerWrap"]) { state.fileViewWrap = value }
        if let raw = object["settingsPane"] as? String, let pane = SettingsPane(rawValue: raw) { state.settingsPane = pane }
        return state
    }

    private static func pane(_ raw: Any?, home: URL) -> PaneSession {
        guard let object = raw as? [String: Any], let rawTabs = object["tabs"] as? [Any] else { return .home(home) }
        let tabs = rawTabs.compactMap(tab)
        // 015 extension: `columnWidths` (written by earlier builds of 2026-12-02) is ignored, like any
        // unknown key: AppKit's own column autosave keeps the widths (spec FR-017).
        return PaneSession(tabs: tabs, activeIndex: integer(object["activeTab"]) ?? 0, home: home)
    }

    /// Whether some tab of a pane's JSON has its own `hidden` key (037).
    private static func hasPerTabHidden(_ raw: Any?) -> Bool {
        guard let object = raw as? [String: Any], let tabs = object["tabs"] as? [Any] else { return false }
        return tabs.contains { ($0 as? [String: Any])?["hidden"] != nil }
    }

    private static func tab(_ raw: Any) -> TabSession? {
        guard let object = raw as? [String: Any], let folder = object["folder"] as? String,
              isAbsolutePath(folder) else { return nil }
        let column = (object["sortColumn"] as? String).flatMap(column) ?? .name
        let ascending = boolean(object["sortAscending"]) ?? column.defaultAscending
        var name = object["cursorName"] as? String
        // 035: a tree tab's cursor may be inside an open folder: its path relative to the tab's folder.
        let tree = boolean(object["tree"]) ?? false
        if let value = name, !isValidName(value),
           !(tree && TreeRules.isValidRelative(value) && value.utf8.count <= 4 * maxNameBytes) { name = nil }
        return TabSession(folder: folder, sort: SortOrder(column: column, ascending: ascending),
                          pinned: boolean(object["pinned"]) ?? false, cursorName: name,
                          thumbnails: boolean(object["thumbnails"]) ?? false,
                          tree: tree,
                          treeOpen: (object["treeOpen"] as? [Any])?.compactMap { $0 as? String } ?? [],
                          hidden: boolean(object["hidden"]) ?? false,
                          ribbon: boolean(object["ribbon"]) ?? false)
    }

    private static func frame(_ raw: Any?) -> SessionRect? {
        guard let object = raw as? [String: Any], let x = number(object["x"]), let y = number(object["y"]),
              let width = number(object["width"]), let height = number(object["height"]),
              [x, y, width, height].allSatisfy(\.isFinite),
              frameSizeRange.contains(width), frameSizeRange.contains(height) else { return nil }
        return SessionRect(x: x, y: y, width: width, height: height)
    }

    // MARK: Rules

    /// A path the app can show: absolute, and no NUL.
    public static func isAbsolutePath(_ path: String) -> Bool {
        path.hasPrefix("/") && !path.contains("\0")
    }

    /// One entry name: non-empty, no `/`, no NUL, not too long.
    static func isValidName(_ name: String) -> Bool {
        !name.isEmpty && !name.contains("/") && !name.contains("\0") && name.utf8.count <= maxNameBytes
    }

    static func path(_ url: URL) -> String {
        var path = url.standardizedFileURL.path(percentEncoded: false)
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return path
    }

    private static func side(_ side: Side) -> String { side == .left ? "left" : "right" }
    private static func side(_ raw: String) -> Side? {
        switch raw {
        case "left": .left
        case "right": .right
        default: nil
        }
    }

    private static func kind(_ kind: PanelKind) -> String { kind == .info ? "info" : "quickView" }
    private static func kind(_ raw: String) -> PanelKind? {
        switch raw {
        case "info": .info
        case "quickView": .quickView
        default: nil
        }
    }

    private static func column(_ column: SortColumn) -> String {
        switch column {
        case .name: "name"
        case .ext: "ext"
        case .size: "size"
        case .modified: "modified"
        }
    }

    private static func column(_ raw: String) -> SortColumn? {
        switch raw {
        case "name": .name
        case "ext": .ext
        case "size": .size
        case "modified": .modified
        default: nil
        }
    }

    /// A JSON boolean only (not 0 / 1).
    private static func boolean(_ raw: Any?) -> Bool? {
        guard let value = raw as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID() else { return nil }
        return value.boolValue
    }

    /// A JSON number that is not a boolean.
    private static func number(_ raw: Any?) -> Double? {
        guard let value = raw as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID() else { return nil }
        return value.doubleValue
    }

    /// A whole JSON number that is not a boolean.
    private static func integer(_ raw: Any?) -> Int? {
        guard let value = number(raw), value.isFinite, value.rounded() == value,
              abs(value) < Double(Int32.max) else { return nil }
        return Int(value)
    }
}
