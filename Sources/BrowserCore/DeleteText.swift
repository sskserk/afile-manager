import Foundation

/// Every sentence the delete shows (022 contracts/delete-ui.md), in FileManager's English. Counts use
/// 003's wording (`CopyText`).
public enum DeleteText {
    // MARK: - Commands

    public static let moveToTrashMenu = L10n.tr("delete.menu.trash")
    public static let deletePermanentlyMenu = L10n.tr("delete.menu.permanent")

    // MARK: - Sheet

    /// `Move 1 file to Trash`, `Move 2 files and 1 folder to Trash`, `Delete 1 folder permanently`. A link
    /// counts as a file (only the link goes).
    public static func title(_ items: [DeleteItem], route: DeleteRoute) -> String {
        let folders = items.count(where: { $0.kind == .folder })
        let files = items.count - folders
        switch route {
        case .trash:
            return CopyText.dialogTitle(files: files, folders: folders, verb: .trash)
        case .permanent, .deleteInDrive:
            return CopyText.dialogTitle(files: files, folders: folders, verb: .delete)
        }
    }

    /// The confirm button (cmdr `confirmMoveToTrash` / `confirmDelete`).
    public static func confirmButton(_ route: DeleteRoute) -> String {
        L10n.tr(route == .trash ? "delete.button.trash" : "delete.button.delete")
    }

    /// The permanent sheet's warning (FR-005).
    public static func permanentWarning(_ items: [DeleteItem]) -> String {
        items.count == 1 ? L10n.tr("delete.warning.one", items[0].name) : L10n.plural("delete.warning.many", items.count)
    }

    /// cmdr's online-only banner (`cloudOnlineOnlyAllWarning` / `cloudOnlineOnlyMixedWarning`, macOS
    /// wording), naming the provider.
    public static func cloudNote(provider: CloudProvider, everything: Bool) -> String {
        L10n.tr(everything ? "delete.cloud.all" : "delete.cloud.some", provider.displayName)
    }

    public static let checkingCloud = L10n.tr("delete.checkingCloud")

    /// One line of the sheet's list: `notes.txt — 1.20 kB`, `build — folder`, `latest — link`.
    public static func itemLine(_ item: DeleteItem) -> String {
        switch item.kind {
        case .folder: L10n.tr("delete.line.folder", item.name)
        case .link: L10n.tr("delete.line.link", item.name)
        case .file: item.size.map { "\(item.name) — \(SizeText.string(bytes: $0))" } ?? item.name
        }
    }

    /// The list's lines: up to `DeleteRules.maxListed` items, then `… and 3 more items`.
    /// 029: `relativeFolder` puts each item's folder (from a Found tab's search root) before it.
    public static func listLines(_ items: [DeleteItem], relativeFolder: ((URL) -> String?)? = nil) -> [String] {
        let shown = items.count > DeleteRules.maxListed ? DeleteRules.maxListed - 1 : items.count
        var lines = items.prefix(shown).map { item in (relativeFolder?(item.url) ?? "") + itemLine(item) }
        let more = items.count - shown
        if more > 0 { lines.append(L10n.plural("delete.more", more)) }
        return lines
    }

    // MARK: - Progress

    public static func progressTitle(_ mode: DeleteMode, cancelling: Bool = false) -> String {
        if cancelling { return L10n.tr("copy.progress.canceling") }
        return L10n.tr(mode == .trash ? "delete.progress.trash" : "delete.progress.delete")
    }

    /// `3 of 10 items`.
    public static func progressCount(done: Int, total: Int) -> String {
        L10n.plural("delete.progress.count", total, CopyText.number(done))
    }

    // MARK: - Results

    /// The pane's notice after a clean success.
    public static func notice(_ summary: DeleteSummary) -> String {
        let n = summary.removed.count
        return L10n.plural(summary.mode == .trash ? "delete.notice.trash" : "delete.notice.delete", n)
    }

    public static func reportTitle(_ summary: DeleteSummary) -> String {
        switch (summary.mode, summary.cancelled) {
        case (.trash, true): L10n.tr("delete.report.trashCanceled")
        case (.permanent, true): L10n.tr("delete.report.deleteCanceled")
        case (.trash, false): L10n.tr("delete.report.trashFailed")
        case (.permanent, false): L10n.tr("delete.report.deleteFailed")
        }
    }

    /// What was done, each failed item and why, and what wasn't touched (FR-013).
    public static func report(_ summary: DeleteSummary) -> String {
        let trash = summary.mode == .trash
        var lines: [String] = []
        let removed = summary.removed.count
        if removed > 0 {
            lines.append(L10n.plural(trash ? "delete.report.trashed" : "delete.report.deleted", removed))
        } else {
            lines.append(L10n.tr(trash ? "delete.report.nothingTrashed" : "delete.report.nothingDeleted"))
        }
        var noTrash = false
        for (url, outcome) in zip(summary.items, summary.outcomes) {
            let name = url.lastPathComponent
            switch outcome {
            case .removed, .notStarted:
                break
            case .failed(let failure):
                if failure.kind == .noTrash { noTrash = true }
                lines.append(L10n.tr(trash ? "delete.report.itemNotTrashed" : "delete.report.itemNotDeleted",
                                     name, reason(failure, item: url)))
            case .partlyDeleted(let failure):
                lines.append(failure.map { L10n.tr("delete.report.partlyWhy", name, reason($0, item: url)) }
                    ?? L10n.tr("delete.report.partly", name))
            }
        }
        let untouched = summary.untouched
        if untouched > 0 { lines.append(L10n.plural("delete.report.untouched", untouched)) }
        if noTrash { lines.append(L10n.tr("delete.report.noTrashHint")) }
        return lines.joined(separator: "\n")
    }

    /// The reason, naming the entry inside the item when it isn't the item itself.
    static func reason(_ failure: DeleteFailure, item: URL) -> String {
        let text: String = switch failure.kind {
        case .noTrash: L10n.tr("delete.reason.noTrash")
        case .permission: L10n.tr("delete.reason.permission", failure.reason)
        case .mountInside: L10n.tr("delete.reason.mountInside")
        case .other: failure.reason
        }
        let itemPath = item.path(percentEncoded: false)
        guard failure.path != itemPath, failure.path.hasPrefix(itemPath + "/"), failure.kind != .mountInside else { return text }
        return L10n.tr("delete.reason.at", text, String(failure.path.dropFirst(itemPath.count + 1)))
    }

    // MARK: - Refusal

    public static let homeFolderTitle = L10n.tr("delete.home.title")

    public static func homeFolderMessage(_ url: URL) -> String {
        L10n.tr("delete.home.message", PathRules.displayName(of: url))
    }
}
