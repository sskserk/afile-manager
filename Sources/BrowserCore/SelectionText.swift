import Foundation

/// What is selected in a pane, for the status line (006 data-model.md `SelectionSummary`).
/// Folder sizes are unknown (no recursive sizes), so bytes count files only.
public struct SelectionSummary: Sendable, Equatable {
    public var selectedFiles = 0
    public var totalFiles = 0
    public var selectedDirs = 0
    public var totalDirs = 0
    public var selectedBytes: Int64 = 0
    public var totalBytes: Int64 = 0

    public init(selectedFiles: Int = 0, totalFiles: Int = 0, selectedDirs: Int = 0, totalDirs: Int = 0,
                selectedBytes: Int64 = 0, totalBytes: Int64 = 0) {
        self.selectedFiles = selectedFiles
        self.totalFiles = totalFiles
        self.selectedDirs = selectedDirs
        self.totalDirs = totalDirs
        self.selectedBytes = selectedBytes
        self.totalBytes = totalBytes
    }

    /// One pass over the rows.
    public init(rows: [Row], selection: Selection) {
        for row in rows {
            guard let entry = row.entry else { continue }
            let selected = selection.isSelected(name: entry.identity)
            if entry.kind.isFolderLike {
                totalDirs += 1
                if selected { selectedDirs += 1 }
            } else {
                let size = entry.size ?? 0
                totalFiles += 1
                totalBytes += size
                if selected {
                    selectedFiles += 1
                    selectedBytes += size
                }
            }
        }
    }

    public var selectedCount: Int { selectedFiles + selectedDirs }
}

/// Every sentence about the selection (contracts/selection-ui.md), in FileManager's English.
public enum SelectionText {
    /// `Math.round(part / total * 100)`, 0 for an empty total (FileManager `calculatePercentage`).
    public static func percent(part: Int64, total: Int64) -> Int {
        guard total > 0 else { return 0 }
        return Int((Double(part) / Double(total) * 100).rounded())
    }

    /// FileManager's status sentence (`SelectionInfo`); nil for an empty folder. Since 023 it is no longer
    /// shown (the status bar uses `StatusLine`); VoiceOver still announces it after a selection change.
    public static func status(_ s: SelectionSummary) -> String? {
        if s.totalFiles == 0, s.totalDirs == 0 { return nil }
        if s.selectedCount == 0 {
            let files = CopyText.count(s.totalFiles, .file)
            return s.totalDirs > 0 ? L10n.tr("sel.status.noneDirs", files, CopyText.count(s.totalDirs, .dir))
                : L10n.tr("sel.status.none", files)
        }
        let dirs = L10n.plural("sel.dirsOf", s.totalDirs, CopyText.number(s.selectedDirs))
        if s.totalFiles == 0 {
            // Only folders: sizes are unknown, so FileManager's fallback.
            return L10n.tr("sel.status.dirsSelected", dirs)
        }
        let share = (Double(percent(part: s.selectedBytes, total: s.totalBytes)) / 100)
            .formatted(.percent.precision(.fractionLength(0)).locale(L10n.locale))
        let files = L10n.plural("sel.filesOf", s.totalFiles, CopyText.number(s.selectedFiles))
        let selected = SizeText.string(bytes: s.selectedBytes), total = SizeText.string(bytes: s.totalBytes)
        return s.totalDirs > 0 ? L10n.tr("sel.status.bytesDirs", selected, total, share, files, dirs)
            : L10n.tr("sel.status.bytes", selected, total, share, files)
    }

    /// Spoken after Space / Insert / ⌘-click.
    public static func toggled(name: String, selected: Bool) -> String {
        L10n.tr(selected ? "sel.toggled.on" : "sel.toggled.off", name)
    }

    /// The context menu header for several items (FileManager `header_label`): `3 items · 1.20 MB`,
    /// the size only when no folder is among them.
    public static func menuHeader(entries: [Entry]) -> String {
        let count = CopyText.count(entries.count, .item)
        guard !entries.contains(where: { $0.kind.isFolderLike }) else { return count }
        let bytes = entries.reduce(Int64(0)) { $0 + ($1.size ?? 0) }
        return "\(count) · \(SizeText.string(bytes: bytes))"
    }

    // MARK: - Menu and dialog labels

    public static let selectAll = L10n.tr("sel.selectAll")
    public static let deselectAll = L10n.tr("sel.deselectAll")
    public static let invert = L10n.tr("sel.invert")
    public static let toggle = L10n.tr("sel.toggle")
    public static let submenu = L10n.tr("sel.submenu")
    public static let selectFiles = L10n.tr("sel.selectFiles")
    public static let deselectFiles = L10n.tr("sel.deselectFiles")

    /// The same-kind item's live label (FileManager `menu.select.*`).
    public static func sameKindLabel(_ kind: SameKind?) -> String {
        switch kind {
        case .folders: L10n.tr("sel.sameKind.folders")
        case .fileExtension(let ext): L10n.tr("sel.sameKind.ext", ext)
        case .noExtension: L10n.tr("sel.sameKind.noExt")
        case nil: L10n.tr("sel.sameKind.any")
        }
    }

    public static func patternTitle(adding: Bool) -> String {
        L10n.tr(adding ? "sel.pattern.select" : "sel.pattern.deselect")
    }

    public static func patternAction(adding: Bool) -> String {
        L10n.tr(adding ? "sel.pattern.selectThese" : "sel.pattern.deselectThese")
    }

    public static func matchCount(_ count: Int) -> String {
        switch count {
        case 0: L10n.tr("sel.noMatches")
        default: L10n.plural("sel.matches", count)
        }
    }
}
