import Foundation

// 035: Show as Tree, one option per tab (spec.md, data-model.md). Everything here is pure: the model reads folders
// off the main thread and hands their entries in; the app's cell only draws the lines computed here.

// MARK: - Guides

/// The guide lines of one row (FR-010): which ancestor levels continue past it, whether it is its folder's last
/// child, and whether a short line runs down from under its icon to its first child.
public struct TreeGuides: Sendable, Equatable {
    /// One per ancestor level, outermost first: that level has more siblings below (│ full height).
    public var continues: [Bool]
    /// The row is its folder's last child: └ (top half) instead of ├ (full height).
    public var isLast: Bool
    /// An open folder with visible children (or `..` over the root's entries): the stub down to the next row.
    public var stub: Bool
    /// The `..` row: no levels, only the stub at the first level's position.
    public var isParentRow: Bool
    /// A row that can open (FR-D01): the disclosure arrow takes the place of the branch.
    public var disclosure: Bool

    public init(continues: [Bool] = [], isLast: Bool = false, stub: Bool = false, isParentRow: Bool = false,
                disclosure: Bool = false) {
        self.continues = continues
        self.isLast = isLast
        self.stub = stub
        self.isParentRow = isParentRow
        self.disclosure = disclosure
    }

    /// The row's level: 0 for the root's entries; −1 for `..`.
    public var depth: Int { isParentRow ? -1 : continues.count }
}

/// One straight segment in a row's box (flipped: y grows downwards, 0 is the row's top).
public struct GuideLine: Sendable, Equatable {
    public var x1: Double
    public var y1: Double
    public var x2: Double
    public var y2: Double

    public init(x1: Double, y1: Double, x2: Double, y2: Double) {
        self.x1 = x1
        self.y1 = y1
        self.x2 = x2
        self.y2 = y2
    }

    public var isVertical: Bool { x1 == x2 }
}

/// Turns a row's guide flags into segments (research R7, FR-D05): 22 pt per level, the level's line under the centre
/// of the parent's 16 pt icon, the branch (files) or the disclosure arrow (folders) at mid-row, the icon right after
/// the row's own slot.
public enum TreeGuideLayout {
    public static let indent = 22.0
    /// The line's offset into its slot: the centre of a 16 pt icon that starts at the slot's left edge.
    static let lineOffset = 8.0
    /// The disclosure arrow's box (FR-D01): right of the line, ending before the icon.
    public static let disclosureSide = 10.0

    /// Where the row's icon starts: after its own level's slot; `..` at the left edge.
    public static func iconX(depth: Int) -> Double {
        depth < 0 ? 0 : Double(depth + 1) * indent
    }

    /// The x of level `level`'s vertical line.
    public static func lineX(level: Int) -> Double {
        Double(level) * indent + lineOffset
    }

    /// The left edge of the disclosure arrow's box on a row of `depth` (FR-D01).
    public static func disclosureX(depth: Int) -> Double {
        lineX(level: depth) + 3
    }

    /// The x range that toggles a folder row on a click (FR-D02): the row's whole own slot, up to its icon.
    public static func disclosureZone(depth: Int) -> ClosedRange<Double> {
        Double(max(depth, 0)) * indent ... iconX(depth: depth)
    }

    public static func lines(_ guides: TreeGuides, rowHeight: Double, iconSide: Double) -> [GuideLine] {
        let height = max(rowHeight, 0)
        let mid = height / 2
        let stubTop = min(mid + iconSide / 2, height)
        if guides.isParentRow {
            guard guides.stub, stubTop < height else { return [] }
            return [GuideLine(x1: lineX(level: 0), y1: stubTop, x2: lineX(level: 0), y2: height)]
        }
        var out: [GuideLine] = []
        for (level, continues) in guides.continues.enumerated() where continues {
            out.append(GuideLine(x1: lineX(level: level), y1: 0, x2: lineX(level: level), y2: height))
        }
        let depth = guides.depth
        let x = lineX(level: depth)
        out.append(GuideLine(x1: x, y1: 0, x2: x, y2: guides.isLast ? mid : height))
        if !guides.disclosure {
            out.append(GuideLine(x1: x, y1: mid, x2: iconX(depth: depth), y2: mid))
        }
        if guides.stub, stubTop < height {
            let child = lineX(level: depth + 1)
            out.append(GuideLine(x1: child, y1: stubTop, x2: child, y2: height))
        }
        return out
    }

    /// The x positions where vertical segments touch the row's top (`top`) or bottom edge (tests: continuity).
    public static func edgeXs(_ lines: [GuideLine], rowHeight: Double, top: Bool) -> Set<Double> {
        Set(lines.filter { $0.isVertical && (top ? min($0.y1, $0.y2) == 0 : max($0.y1, $0.y2) == rowHeight) }.map(\.x1))
    }
}

// MARK: - Rows

/// What the tree knows about one row (data-model.md).
public struct TreeRowInfo: Sendable, Equatable {
    /// 0 = the root's entries; −1 = `..`.
    public var depth: Int
    public var guides: TreeGuides
    /// A folder or a link to a folder (FR-003).
    public var canOpen: Bool
    public var isOpen: Bool
    /// The visible children of an open, loaded folder.
    public var count: Int?
    /// `FolderTree.key` of an openable entry.
    public var path: String?

    public init(depth: Int, guides: TreeGuides, canOpen: Bool = false, isOpen: Bool = false, count: Int? = nil,
                path: String? = nil) {
        self.depth = depth
        self.guides = guides
        self.canOpen = canOpen
        self.isOpen = isOpen
        self.count = count
        self.path = path
    }
}

/// The rows of a tree and what to do next (read, watch).
public struct TreeLayout: Sendable, Equatable {
    public var rows: [Row] = []
    /// One per row.
    public var info: [TreeRowInfo] = []
    /// Open folders that have a row but no contents yet: read these.
    public var pending: [URL] = []
    /// Open folders that have a row and contents, in row order: watch these (the first `TreeRules.maxWatched`).
    public var shownOpen: [URL] = []

    public init() {}
}

/// The open folders of a tab's tree and their last contents (research R3). Paths are absolute and standardised, so
/// a new root keeps whatever is inside it.
public struct FolderTree: Sendable, Equatable {
    public private(set) var open: Set<String>
    /// The raw entries of each loaded open folder (identity = name; the build gives nested rows their identity).
    public private(set) var children: [String: [Entry]] = [:]

    public init(open: [String] = []) {
        self.open = Set(open.map(Self.normalized))
    }

    /// A folder's key: its standardised path without a trailing slash (links are not resolved).
    public static func key(_ url: URL) -> String {
        normalized(url.standardizedFileURL.path(percentEncoded: false))
    }

    static func normalized(_ path: String) -> String {
        var path = path
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return path
    }

    /// Whether `path` is `ancestor` or inside it.
    public static func isInside(_ path: String, _ ancestor: String) -> Bool {
        if ancestor == "/" { return path.hasPrefix("/") }
        return path == ancestor || path.hasPrefix(ancestor + "/")
    }

    public func isOpen(_ path: String) -> Bool { open.contains(path) }
    public func isLoaded(_ path: String) -> Bool { children[path] != nil }

    /// Every open folder, sorted (what the tab saves).
    public var openPaths: [String] { open.sorted() }

    public mutating func open(_ path: String) {
        open.insert(Self.normalized(path))
    }

    /// Closes `path` and every open folder inside it; their contents are dropped.
    public mutating func close(_ path: String) {
        open = open.filter { !Self.isInside($0, path) }
        children = children.filter { !Self.isInside($0.key, path) }
    }

    public mutating func closeAll() {
        open = []
        children = [:]
    }

    public mutating func setChildren(_ entries: [Entry], for path: String) {
        children[path] = entries
    }

    /// A folder that is gone or can't be read: closed and forgotten, silently (FR-007).
    public mutating func forget(_ path: String) {
        close(path)
    }

    /// A new root: what is outside it is forgotten (FR-006).
    public mutating func keepInside(_ root: String) {
        open = open.filter { $0 != root && Self.isInside($0, root) }
        children = children.filter { $0.key != root && Self.isInside($0.key, root) }
    }

    /// Open folders whose parent's contents are known but no longer list them (deleted or renamed, also while the
    /// app was closed) are forgotten silently (FR-022). Hidden folders still listed stay open.
    public mutating func pruneMissing(root: String, rootEntries: [Entry]) {
        for path in open {
            let parent = Self.normalized((path as NSString).deletingLastPathComponent)
            guard let entries = parent == root ? rootEntries : children[parent] else { continue }
            if !entries.contains(where: { TreeRules.canOpen($0.kind) && Self.key($0.url) == path }) { forget(path) }
        }
    }

    /// Drops the loaded contents of folders that are not inside `root` (memory), keeping them open.
    public mutating func dropContents(outside root: String) {
        children = children.filter { Self.isInside($0.key, root) }
    }

    /// The rows: `..`, then the root's entries, each open folder's entries under it, one level deeper (FR-002).
    public func build(root: URL, entries: [Entry], parent: URL?, showHidden: Bool, sort: SortOrder) -> TreeLayout {
        var layout = TreeLayout()
        let top = Self.visible(entries, showHidden: showHidden, sort: sort)
        if let parent {
            layout.rows.append(.parent(parent))
            layout.info.append(TreeRowInfo(depth: -1, guides: TreeGuides(stub: !top.isEmpty, isParentRow: true)))
        }
        walk(top, prefix: "", continues: [], showHidden: showHidden, sort: sort, into: &layout)
        return layout
    }

    /// Nested deeper than this is never shown (a guard against link loops the user opened by hand).
    static let maxDepth = 64

    private func walk(_ entries: [Entry], prefix: String, continues: [Bool], showHidden: Bool, sort: SortOrder,
                      into layout: inout TreeLayout) {
        for (index, original) in entries.enumerated() {
            var entry = original
            entry.identity = prefix + original.name
            let last = index == entries.count - 1
            let canOpen = TreeRules.canOpen(entry.kind)
            let path = canOpen ? Self.key(entry.url) : nil
            let isOpen = path.map { open.contains($0) } ?? false && continues.count < Self.maxDepth
            let kids = isOpen ? path.flatMap { children[$0] }.map { Self.visible($0, showHidden: showHidden, sort: sort) } : nil
            layout.rows.append(.entry(entry))
            layout.info.append(TreeRowInfo(depth: continues.count,
                                           guides: TreeGuides(continues: continues, isLast: last,
                                                              stub: !(kids?.isEmpty ?? true), disclosure: canOpen),
                                           canOpen: canOpen, isOpen: isOpen, count: kids?.count, path: path))
            guard isOpen else { continue }
            if let kids {
                layout.shownOpen.append(entry.url)
                walk(kids, prefix: entry.identity + "/", continues: continues + [!last], showHidden: showHidden,
                     sort: sort, into: &layout)
            } else {
                layout.pending.append(entry.url)
            }
        }
    }

    /// One folder's entries as the tree shows them: hidden ones filtered, the tab's sort, folders first.
    static func visible(_ entries: [Entry], showHidden: Bool, sort: SortOrder) -> [Entry] {
        Sorting.sorted(showHidden ? entries : entries.filter { !$0.isHidden }, by: sort)
    }
}

// MARK: - Rules

/// What ← or → does on the cursor row (FR-004).
public enum TreeKeyAction: Sendable, Equatable {
    /// Read and show this folder's contents.
    case open(URL)
    /// Close this open folder (`FolderTree.key`).
    case close(String)
    /// Move the cursor to this row.
    case moveTo(Int)
    case none
}

/// Every rule of the tree (data-model.md `TreeRules`).
public enum TreeRules {
    /// Open folders watched at most per pane (research R5).
    public static let maxWatched = 64
    /// Open folders saved per tab (FR-022).
    public static let maxSavedOpen = 200
    /// ⌥→'s bounds (research R4).
    public static let expandAllDepth = 8
    public static let expandAllFolders = 200
    public static let expandAllEntries = 5_000

    /// The option can apply to the tab: a local folder (not a server, the Connections list or a Found list).
    public static func applies(to tab: TabState) -> Bool {
        tab.remote == nil && !tab.isConnections && !tab.isFound
    }

    /// The option is on and applies.
    public static func isShown(_ tab: TabState) -> Bool {
        tab.showsTree && applies(to: tab)
    }

    /// The menu items' state for `tab` (contracts/tree-ui.md).
    public static func menuState(for tab: TabState) -> ThumbnailMenuState {
        if tab.isConnections { return ThumbnailMenuState(enabled: false, checked: false, note: ThumbnailText.notOnConnections) }
        if tab.remote != nil { return ThumbnailMenuState(enabled: false, checked: false, note: ThumbnailText.notOnServer) }
        if tab.isFound { return ThumbnailMenuState(enabled: false, checked: false, note: TreeText.notOnFound) }
        // 039 FR-004: dimmed while the ribbon is shown.
        if RibbonRules.dimsOtherViews(tab) { return RibbonRules.dimmedByRibbon }
        return ThumbnailMenuState(enabled: true, checked: tab.showsTree)
    }

    /// Folders and links to folders open in place; packages, files and broken links are leaves (FR-003).
    public static func canOpen(_ kind: EntryKind) -> Bool {
        kind == .folder || kind == .linkToFolder
    }

    /// → (FR-004).
    public static func rightKey(rows: [Row], info: [TreeRowInfo], cursor: Int) -> TreeKeyAction {
        guard rows.indices.contains(cursor), info.indices.contains(cursor), let entry = rows[cursor].entry else {
            return .none
        }
        let row = info[cursor]
        guard row.canOpen else { return .none }
        if !row.isOpen { return .open(entry.url) }
        let next = cursor + 1
        if info.indices.contains(next), info[next].depth == row.depth + 1 { return .moveTo(next) }
        return .none
    }

    /// ← (FR-004).
    public static func leftKey(rows: [Row], info: [TreeRowInfo], cursor: Int) -> TreeKeyAction {
        guard rows.indices.contains(cursor), info.indices.contains(cursor), rows[cursor].entry != nil else { return .none }
        let row = info[cursor]
        // FR-P01: never closes; climbs to the parent row, and from the root level to the first row.
        guard row.depth > 0 else { return cursor > 0 ? .moveTo(0) : .none }
        var index = cursor - 1
        while index >= 0 {
            if info[index].depth == row.depth - 1 { return .moveTo(index) }
            index -= 1
        }
        return .none
    }

    /// The identities of `identity`'s folders, outermost first ("src", "src/core" for "src/core/x").
    static func ancestors(of identity: String) -> [String] {
        var out: [String] = []
        var current = ""
        let parts = identity.split(separator: "/", omittingEmptySubsequences: false).dropLast()
        for part in parts {
            current = current.isEmpty ? String(part) : current + "/" + part
            out.append(current)
        }
        return out
    }

    /// The marked items a command acts on: an item inside another marked folder is covered by it (FR-011).
    public static func covered(_ entries: [Entry]) -> [Entry] {
        let folders = Set(entries.filter { $0.kind.isFolderLike }.map(\.identity))
        guard !folders.isEmpty else { return entries }
        return entries.filter { entry in !ancestors(of: entry.identity).contains(where: folders.contains) }
    }

    /// The item's folder relative to the root: "src/core" for "src/core/x.swift", "" for a root-level item.
    public static func relativeFolder(of identity: String) -> String {
        guard let slash = identity.lastIndex(of: "/") else { return "" }
        return String(identity[..<slash])
    }

    /// The folder text before an item in the delete dialog (029's form, ending in "/"): "src/core/" for an item in
    /// root/src/core, nil for one directly in the root (the dialog's From line says the root).
    public static func deletePrefix(of url: URL, root: URL) -> String? {
        let rootPath = FolderTree.key(root)
        let parent = FolderTree.key(url.deletingLastPathComponent())
        guard parent != rootPath, FolderTree.isInside(parent, rootPath) else { return nil }
        return String(parent.dropFirst(rootPath == "/" ? 1 : rootPath.count + 1)) + "/"
    }

    /// Rule 7 (FR-014): the one folder a copy into the tree goes to, or nil.
    public static func copyTarget(rows: [Row], cursor: Int, selection: Selection) -> URL? {
        let marked = covered(selection.entries(in: rows))
        if !marked.isEmpty {
            guard marked.count == 1, canOpen(marked[0].kind) else { return nil }
            return marked[0].url
        }
        guard rows.indices.contains(cursor), let entry = rows[cursor].entry, canOpen(entry.kind) else { return nil }
        return entry.url
    }

    /// A drag over a tree (FR-015): a folder row or `..`, highlighted alone; nil anywhere else (refused).
    public static func dropTarget(rows: [Row], row: Int) -> DropTarget? {
        guard rows.indices.contains(row) else { return nil }
        switch rows[row] {
        case .parent(let parent): return DropTarget(folder: parent, place: .row(row))
        case .entry(let entry) where canOpen(entry.kind): return DropTarget(folder: entry.url, place: .row(row))
        case .entry: return nil
        }
    }

    /// The copies' paths (FR-013): side by side in `folder`, or under their folders relative to the root.
    public static func transferTargets(sources: [URL], relativeFolders: [String], into folder: URL,
                                       keepFolders: Bool) -> [URL] {
        sources.enumerated().map { index, source in
            let relative = relativeFolders.indices.contains(index) ? relativeFolders[index] : ""
            let base = keepFolders && !relative.isEmpty
                ? folder.appending(path: relative, directoryHint: .isDirectory) : folder
            return base.appending(path: source.lastPathComponent, directoryHint: .notDirectory)
        }
    }

    /// Per-target refusals for "Keep their folders" (research R9): an item already at its target, a folder landing
    /// in itself. Reads the disk; never writes.
    public static func checkTargets(sources: [URL], targets: [URL], into folder: URL, moving: Bool) -> TargetCheck {
        for (source, target) in zip(sources, targets) {
            if let a = FileCopier.identity(target), a == FileCopier.identity(source) {
                return TargetCheck(refusal: L10n.tr("target.alreadyHere", source.lastPathComponent))
            }
            if FileCopier.lands(inside: source, target: target) {
                return TargetCheck(refusal: L10n.tr(moving ? "target.intoSelf.move" : "target.intoSelf.copy",
                                                    source.lastPathComponent))
            }
        }
        return CopyTarget.checkFolder(folder, moving: moving)
    }

    /// "docs/, src/core/" for the dialog's choice: each folder once, in order; the root's items add nothing.
    public static func folderList(_ relativeFolders: [String]) -> String {
        var seen = Set<String>()
        var out: [String] = []
        for folder in relativeFolders where !folder.isEmpty && seen.insert(folder).inserted { out.append(folder + "/") }
        return out.joined(separator: ", ")
    }

    /// The status bar's right part in a tree (FR-012): "4 marked in 3 folders · 61 KB", else 023's totals.
    public static func totals(rows: [Row], selection: Selection, knownFolderBytes: (URL) -> Int64? = { _ in nil })
        -> StatusTotals
    {
        let marked = covered(selection.entries(in: rows))
        guard !marked.isEmpty else { return StatusLine.totals(rows: rows, selection: Selection()) }
        var bytes: Int64 = 0
        var sized = 0
        var unknownFolders = 0
        for entry in marked {
            if entry.kind.isFolderLike {
                if let known = knownFolderBytes(entry.url) {
                    bytes += known
                    sized += 1
                } else {
                    unknownFolders += 1
                }
            } else {
                bytes += entry.size ?? 0
                sized += 1
            }
        }
        let folders = Set(marked.map { relativeFolder(of: $0.identity) }).count
        var text = TreeText.marked(marked.count, folders: folders) + StatusLine.separator
        if sized == 0 {
            text += CopyText.count(unknownFolders, .folder)
        } else {
            text += SizeText.string(bytes: bytes)
            if unknownFolders > 0 { text += " + " + CopyText.count(unknownFolders, .folder) }
        }
        return StatusTotals(text: text, isSelection: true)
    }

    /// After folders close: the cursor stays on its row if still shown, else on its nearest shown folder.
    public static func cursorAfterClose(oldRows: [Row], oldCursor: Int, newRows: [Row]) -> Int {
        guard !newRows.isEmpty else { return 0 }
        guard oldRows.indices.contains(oldCursor) else { return min(max(oldCursor, 0), newRows.count - 1) }
        guard let identity = oldRows[oldCursor].entry?.identity else { return 0 }
        let index = Dictionary(newRows.enumerated().compactMap { offset, row in row.entry.map { ($0.identity, offset) } },
                               uniquingKeysWith: { a, _ in a })
        if let found = index[identity] { return found }
        for ancestor in ancestors(of: identity).reversed() {
            if let found = index[ancestor] { return found }
        }
        return min(oldCursor, newRows.count - 1)
    }

    /// A saved open folder (relative to the tab's folder) that may be restored: not empty, not absolute, no `.` or
    /// `..` parts (FR-022).
    public static func isValidRelative(_ path: String) -> Bool {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.hasSuffix("/"), path.count <= 4_096 else { return false }
        return !path.split(separator: "/", omittingEmptySubsequences: false).contains { $0.isEmpty || $0 == "." || $0 == ".." }
    }

    /// Absolute open paths → paths relative to `folder` (inside it only, at most `maxSavedOpen`).
    public static func relativePaths(_ open: [String], in folder: String) -> [String] {
        let root = FolderTree.normalized(folder)
        let prefix = root == "/" ? "/" : root + "/"
        return Array(open.filter { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }
            .filter(isValidRelative).sorted().prefix(maxSavedOpen))
    }

    /// Relative paths → absolute paths under `folder`.
    public static func absolutePaths(_ relative: [String], in folder: String) -> [String] {
        let root = FolderTree.normalized(folder)
        return relative.filter(isValidRelative).prefix(maxSavedOpen).map { root == "/" ? "/" + $0 : root + "/" + $0 }
    }
}

// MARK: - ⌥→

/// ⌥→'s breadth-first read (FR-005, research R4). Pure: the caller passes the reader and runs it off the main thread.
public enum TreeExpandAll {
    public struct Result: Sendable {
        /// Each folder opened with its entries, in the order they were opened.
        public var loaded: [(path: String, entries: [Entry])] = []
        /// A bound stopped it.
        public var capped = false
        public var opened: Int { loaded.count }
    }

    /// Opens `start` and the folders inside it: never links or packages, never hidden folders unless `showHidden`;
    /// `known` contents are reused instead of read; a folder that can't be read is skipped.
    public static func run(start: URL, known: [String: [Entry]] = [:], showHidden: Bool,
                           depth maxDepth: Int = TreeRules.expandAllDepth,
                           folders maxFolders: Int = TreeRules.expandAllFolders,
                           entries maxEntries: Int = TreeRules.expandAllEntries,
                           isCancelled: () -> Bool = { false },
                           read: (URL) -> [Entry]?) -> Result {
        var result = Result()
        var queue: [(url: URL, depth: Int)] = [(start, 0)]
        var head = 0
        var total = 0
        while head < queue.count {
            if isCancelled() { break }
            let (url, depth) = queue[head]
            head += 1
            if result.loaded.count >= maxFolders {
                result.capped = true
                break
            }
            let key = FolderTree.key(url)
            guard let entries = known[key] ?? read(url) else { continue }
            result.loaded.append((key, entries))
            total += entries.count
            if total >= maxEntries {
                result.capped = head < queue.count || entries.contains { opens($0, showHidden: showHidden) }
                break
            }
            let next = entries.filter { opens($0, showHidden: showHidden) }
            guard !next.isEmpty else { continue }
            if depth >= maxDepth {
                result.capped = true
                continue
            }
            queue.append(contentsOf: next.map { ($0.url, depth + 1) })
        }
        return result
    }

    static func opens(_ entry: Entry, showHidden: Bool) -> Bool {
        entry.kind == .folder && (showHidden || !entry.isHidden)
    }
}

// MARK: - Text

/// Every user-visible string of 035.
public enum TreeText {
    public static var menuTitle: String { L10n.tr("tree.menu") }
    public static var notOnFound: String { L10n.tr("tree.notOnFound") }
    public static var tabMarkTooltip: String { L10n.tr("tree.tabMark") }
    public static var expand: String { L10n.tr("tree.expand") }
    public static var collapse: String { L10n.tr("tree.collapse") }
    public static var expandAllInside: String { L10n.tr("tree.expandAllInside") }
    public static var collapseAll: String { L10n.tr("tree.collapseAll") }
    public static var makeRoot: String { L10n.tr("tree.makeRoot") }
    public static var copyHere: String { L10n.tr("tree.copyHere") }
    public static var moveHere: String { L10n.tr("tree.moveHere") }
    public static var chooseOneFolder: String { L10n.tr("tree.chooseOneFolder") }
    public static var sideBySide: String { L10n.tr("tree.sideBySide") }

    /// "Keep their folders (docs/, src/core/)".
    public static func keepFolders(_ list: String) -> String { L10n.tr("tree.keepFolders", list) }

    /// The tab's accessibility label while the option applies (FR-020).
    public static func tabLabel(_ label: String) -> String { L10n.tr("tab.treeLabel", label) }

    /// A folder's item count ("3 items").
    public static func items(_ count: Int) -> String { CopyText.count(count, .item) }

    /// "4 marked in 3 folders".
    public static func marked(_ count: Int, folders: Int) -> String {
        L10n.tr("tree.status.marked", L10n.plural("tree.marked", count), L10n.plural("tree.inFolders", folders))
    }

    /// ⌥→ stopped at a bound.
    public static func expandCapped(_ opened: Int) -> String { L10n.plural("tree.expandCapped", opened) }

    /// VoiceOver: a folder row's state.
    public static func expanded(_ label: String) -> String { L10n.tr("tree.ax.expanded", label) }
    public static func collapsed(_ label: String) -> String { L10n.tr("tree.ax.collapsed", label) }
}
