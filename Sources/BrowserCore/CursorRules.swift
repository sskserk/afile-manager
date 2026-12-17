import Foundation

/// Where the cursor goes after the rows change (data-model.md cursor rules).
public enum CursorRules {
    /// Same entry if it still exists, else the same index clamped to the last row (US5 #2–3).
    public static func afterReread(oldRows: [Row], oldCursor: Int, newRows: [Row]) -> Int {
        guard !newRows.isEmpty else { return 0 }
        if oldRows.indices.contains(oldCursor),
           let index = newRows.firstIndex(where: { $0.key == oldRows[oldCursor].key }) {
            return index
        }
        return min(max(oldCursor, 0), newRows.count - 1)
    }

    /// The row of the folder just left, else 0 (FR-018).
    public static func afterGoingUp(from child: URL, newRows: [Row]) -> Int {
        // 050: a folder inside an archive is named by its inner path; the archive's top by the archive.
        let name = ArchiveURL.ref(of: child).map { $0.inner.isEmpty ? $0.archiveName : ArchivePath.lastComponent($0.inner) }
            ?? child.standardizedFileURL.lastPathComponent
        // 035: in a tree a nested row can share the name; the root-level one (identity == name) comes first.
        return newRows.firstIndex { $0.entry?.identity == name } ?? newRows.firstIndex { $0.entry?.name == name } ?? 0
    }

    /// The row holding the same entry (FR-027).
    public static func afterSort(entryAt oldCursor: Int, oldRows: [Row], newRows: [Row]) -> Int {
        afterReread(oldRows: oldRows, oldCursor: oldCursor, newRows: newRows)
    }

    /// When hidden entries disappear: the same row if still shown, else the next row of the
    /// old order that is still shown, else the previous one (US4 #3).
    public static func afterHidingHidden(oldRows: [Row], oldCursor: Int, newRows: [Row]) -> Int {
        guard !newRows.isEmpty, oldRows.indices.contains(oldCursor) else { return 0 }
        let positions = Dictionary(newRows.enumerated().map { ($1.key, $0) }, uniquingKeysWith: { a, _ in a })
        if let index = positions[oldRows[oldCursor].key] { return index }
        for row in oldRows[(oldCursor + 1)...] {
            if let index = positions[row.key] { return index }
        }
        for row in oldRows[..<oldCursor].reversed() {
            if let index = positions[row.key] { return index }
        }
        return 0
    }
}
