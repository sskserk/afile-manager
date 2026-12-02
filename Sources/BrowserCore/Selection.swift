import Foundation

/// The marked items of one pane, separate from the cursor (006 data-model.md `Selection`).
///
/// FileManager's rules (`selection-state.svelte.ts`, `pane-pointer.ts`), ported one to one. Every
/// operation takes the pane's current rows; the `..` row is never selected. Items are kept by name,
/// which is unique within the shown folder and survives re-reads and re-sorts (research R1).
public struct Selection: Sendable, Equatable {
    /// Names of the selected entries.
    public private(set) var names: Set<String> = []
    /// Where a ⇧-click range starts (row index), while the range lasts.
    public private(set) var anchor: Int?
    /// The previous ⇧-click's end, for shrinking.
    public private(set) var rangeEnd: Int?
    /// The range removes instead of adds (its anchor was selected when it started).
    public private(set) var deselecting = false
    /// The entry the previous ⌘-click changed (Finder: it never rejoins as the cursor row).
    public private(set) var lastCommandClicked: String?

    public init() {}

    public var isEmpty: Bool { names.isEmpty }
    public var count: Int { names.count }

    public func isSelected(_ row: Row) -> Bool {
        guard let entry = row.entry else { return false }
        return names.contains(entry.name)
    }

    public func isSelected(name: String) -> Bool {
        names.contains(name)
    }

    /// The selected entries in list order (FileManager reads its selection top to bottom).
    public func entries(in rows: [Row]) -> [Entry] {
        guard !names.isEmpty else { return [] }
        return rows.compactMap { row in
            guard let entry = row.entry, names.contains(entry.name) else { return nil }
            return entry
        }
    }

    // MARK: - Keyboard

    /// Space / Insert: flips the row. Returns the new state, or nil for `..` or no row.
    @discardableResult
    public mutating func toggle(at index: Int, rows: [Row]) -> Bool? {
        guard rows.indices.contains(index), let entry = rows[index].entry else { return nil }
        if names.remove(entry.name) != nil { return false }
        names.insert(entry.name)
        return true
    }

    /// Shift + a movement key: toggle the row the cursor leaves, then set every row it passes to
    /// that state; the landing row joins only when the move overflowed (hit the top or bottom).
    /// From `..` the fill selects.
    public mutating func fill(from old: Int, to new: Int, overflow: Bool, rows: [Row]) {
        guard rows.indices.contains(old) else { return }
        let oldIsParent = rows[old].entry == nil
        let select = oldIsParent ? true : !isSelected(rows[old])
        func apply(_ index: Int) {
            guard rows.indices.contains(index), let entry = rows[index].entry else { return }
            if select { names.insert(entry.name) } else { names.remove(entry.name) }
        }
        if !oldIsParent { apply(old) }
        let step = new > old ? 1 : (new < old ? -1 : 0)
        guard step != 0 else { return }
        let last = overflow ? new : new - step
        var index = old + step
        while step > 0 ? index <= last : index >= last {
            apply(index)
            index += step
        }
    }

    // MARK: - Mouse

    /// ⇧-click: the range from the anchor (the cursor at the first ⇧-click) to `index`, inclusive;
    /// deselects when the anchor was selected; shrinks back when the pointer returns (select mode).
    public mutating func extendRange(to index: Int, cursor: Int, rows: [Row]) {
        if anchor == nil {
            anchor = cursor
            deselecting = rows.indices.contains(cursor) && isSelected(rows[cursor])
        }
        guard let anchor else { return }
        let newRange = index == anchor ? [] : Self.indices(from: anchor, to: index, rows: rows)
        for i in newRange {
            guard let name = rows[i].entry?.name else { continue }
            if deselecting { names.remove(name) } else { names.insert(name) }
        }
        if let rangeEnd, !deselecting {
            let oldRange = rangeEnd == anchor ? [] : Self.indices(from: anchor, to: rangeEnd, rows: rows)
            let kept = Set(newRange)
            for i in oldRange where !kept.contains(i) {
                if let name = rows[i].entry?.name { names.remove(name) }
            }
        }
        rangeEnd = index
        lastCommandClicked = nil
    }

    /// ⌘-click: toggles the clicked row. With nothing selected the cursor row is selected first
    /// (Finder), unless it is the clicked row, `..`, or the row the previous ⌘-click changed.
    public mutating func commandClick(at index: Int, cursor: Int, rows: [Row]) {
        if names.isEmpty, cursor != index, rows.indices.contains(cursor), let entry = rows[cursor].entry,
           entry.name != lastCommandClicked {
            names.insert(entry.name)
        }
        toggle(at: index, rows: rows)
        endRange()
        lastCommandClicked = rows.indices.contains(index) ? rows[index].entry?.name : nil
    }

    /// A plain click, a ⌘-click, or releasing ⇧ ends the ⇧-click range.
    public mutating func endRange() {
        anchor = nil
        rangeEnd = nil
        deselecting = false
    }

    /// A plain click: the range ends and the ⌘-click memory is cleared.
    public mutating func plainClick() {
        endRange()
        lastCommandClicked = nil
    }

    // MARK: - Bulk

    public mutating func selectAll(rows: [Row]) {
        names = Set(rows.compactMap { $0.entry?.name })
        endRange()
    }

    public mutating func deselectAll() {
        names = []
        endRange()
    }

    public mutating func invert(rows: [Row]) {
        let all = Set(rows.compactMap { $0.entry?.name })
        names = all.subtracting(names)
        endRange()
    }

    /// Adds names (patterns, same kind); the range is kept (FileManager's `applyIndices`).
    public mutating func add<S: Sequence>(_ more: S) where S.Element == String {
        names.formUnion(more)
    }

    public mutating func remove<S: Sequence>(_ fewer: S) where S.Element == String {
        names.subtract(fewer)
    }

    /// Keeps only names still among the rows (a re-read, or hidden entries hidden).
    public mutating func retain(rows: [Row]) {
        guard !names.isEmpty else { return }
        let present = Set(rows.compactMap { $0.entry?.name })
        names.formIntersection(present)
        if let anchor, !rows.indices.contains(anchor) { endRange() }
    }

    /// Everything off (a new folder is shown).
    public mutating func clear() {
        self = Selection()
    }

    /// Rows `a...b` (either order) without `..`.
    static func indices(from a: Int, to b: Int, rows: [Row]) -> [Int] {
        guard !rows.isEmpty else { return [] }
        let low = max(min(a, b), 0)
        let high = min(max(a, b), rows.count - 1)
        guard low <= high else { return [] }
        return (low...high).filter { rows[$0].entry != nil }
    }
}

/// A movement key and where it lands (FileManager `cursor-nav-keys.ts`, `keyboard-shortcuts.ts`).
public enum CursorMove: Sendable, Equatable {
    case up, down
    case pageUp(Int), pageDown(Int)
    case home, end

    /// The landing row and whether the move overflowed: arrows when they can't move, pages when
    /// clamped, Home and End always (their intended distance is unbounded).
    public func resolve(cursor: Int, count: Int) -> (index: Int, overflow: Bool) {
        guard count > 0 else { return (0, false) }
        let last = count - 1
        switch self {
        case .up:
            let index = max(cursor - 1, 0)
            return (index, index == cursor)
        case .down:
            let index = min(cursor + 1, last)
            return (index, index == cursor)
        case .pageUp(let size):
            let raw = cursor - max(size, 1)
            return (max(raw, 0), raw < 0)
        case .pageDown(let size):
            let raw = cursor + max(size, 1)
            return (min(raw, last), raw > last)
        case .home:
            return (0, true)
        case .end:
            return (last, true)
        }
    }
}

/// "Select all of the same kind" (⌥⇧=): what the cursor row says to add (FileManager
/// `select-same-kind.ts`). Folders and files never mix.
public enum SameKind: Sendable, Equatable {
    case folders
    /// Lowercased, without the dot, as the Ext column shows it.
    case fileExtension(String)
    case noExtension

    /// `nil` on `..` or no row.
    public static func of(_ row: Row?) -> SameKind? {
        guard let entry = row?.entry else { return nil }
        if entry.kind.isFolderLike { return .folders }
        let ext = entry.ext.lowercased()
        return ext.isEmpty ? .noExtension : .fileExtension(ext)
    }

    public func matches(_ entry: Entry) -> Bool {
        switch self {
        case .folders: return entry.kind.isFolderLike
        case .fileExtension(let ext): return !entry.kind.isFolderLike && entry.ext.lowercased() == ext
        case .noExtension: return !entry.kind.isFolderLike && entry.ext.isEmpty
        }
    }
}

/// The Select files / Deselect files pattern (FileManager's glob mode): `*` any run of characters,
/// `?` one character, anything else literal; the whole name; letter case ignored.
public enum SelectionPattern {
    public static func matches(_ name: String, pattern: String) -> Bool {
        guard !pattern.isEmpty else { return false }
        let n = Array(name.lowercased())
        let p = Array(pattern.lowercased())
        var i = 0, j = 0
        var star = -1, mark = 0
        while i < n.count {
            if j < p.count, p[j] == "?" || (p[j] != "*" && p[j] == n[i]) {
                i += 1
                j += 1
            } else if j < p.count, p[j] == "*" {
                star = j
                mark = i
                j += 1
            } else if star >= 0 {
                j = star + 1
                mark += 1
                i = mark
            } else {
                return false
            }
        }
        while j < p.count, p[j] == "*" { j += 1 }
        return j == p.count
    }

    /// The names among `rows` the pattern matches (never `..`).
    public static func matchingNames(in rows: [Row], pattern: String) -> [String] {
        rows.compactMap { row in
            guard let entry = row.entry, matches(entry.name, pattern: pattern) else { return nil }
            return entry.name
        }
    }
}
