import Foundation

/// Every user-visible string of Find File (029, contracts/find-file-ui.md). Counts are always phrases from
/// `CopyText.count`; no key is ever built from translated text (026).
public enum FindText {
    // MARK: - Menu and sheet

    public static var menu: String { L10n.tr("find.menu") }
    public static var title: String { L10n.tr("find.title") }
    public static var kindLabel: String { L10n.tr("find.kind.label") }

    public static func kind(_ kinds: FindKinds) -> String {
        switch kinds {
        case .filesAndFolders: L10n.tr("find.kind.both")
        case .files: L10n.tr("find.kind.files")
        case .folders: L10n.tr("find.kind.folders")
        }
    }

    public static var maskLabel: String { L10n.tr("find.mask.label") }
    public static var maskPlaceholder: String { L10n.tr("find.mask.placeholder") }
    public static var textLabel: String { L10n.tr("find.text.label") }
    public static var caseSensitive: String { L10n.tr("find.text.caseSensitive") }
    public static var wholeWords: String { L10n.tr("find.text.wholeWords") }
    public static var regex: String { L10n.tr("find.text.regex") }
    public static var scopeLabel: String { L10n.tr("find.scope.label") }

    /// A "Search in" item; `current` is the pane's folder (shown with `~`).
    public static func scope(_ scope: FindScope, current: URL, home: URL = CloudDrives.userHome) -> String {
        switch scope {
        case .currentAndSubfolders: L10n.tr("find.scope.currentAndSub", abbreviate(current.standardizedFileURL.path, home: home))
        case .currentOnly: L10n.tr("find.scope.currentOnly")
        case .selectedFolders: L10n.tr("find.scope.selected")
        case .home: L10n.tr("find.scope.home")
        case .allLocalDisks: L10n.tr("find.scope.allDisks")
        }
    }

    public static var includeHidden: String { L10n.tr("find.option.hidden") }
    public static var followLinks: String { L10n.tr("find.option.followLinks") }
    public static var skipCloudOnly: String { L10n.tr("find.option.skipCloud") }
    public static var modifiedAfter: String { L10n.tr("find.option.modifiedAfter") }
    public static var largerThan: String { L10n.tr("find.option.largerThan") }

    /// Size units for Larger than: 1 KB = 1,000 bytes, as the app shows sizes (FR-009).
    public enum SizeUnit: Int, CaseIterable, Sendable {
        case kb = 1, mb, gb

        public var bytes: Int64 {
            switch self {
            case .kb: 1_000
            case .mb: 1_000_000
            case .gb: 1_000_000_000
            }
        }

        public var title: String {
            switch self {
            case .kb: L10n.tr("find.unit.kb")
            case .mb: L10n.tr("find.unit.mb")
            case .gb: L10n.tr("find.unit.gb")
            }
        }
    }

    /// The Larger than bytes from the typed number; nil when it is not a positive number.
    public static func bytes(_ text: String, unit: SizeUnit) -> Int64? {
        let trimmed = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        guard let value = Double(trimmed), value > 0, value.isFinite else { return nil }
        let bytes = (value * Double(unit.bytes)).rounded(.down)
        guard bytes >= 1, bytes < Double(Int64.max) else { return nil }
        return Int64(bytes)
    }

    public static var hint: String { L10n.tr("find.hint") }
    public static var sizeError: String { L10n.tr("find.error.size") }

    public static func issue(_ issue: FindQueryIssue) -> String {
        switch issue {
        case .invalidRegex(let reason): L10n.tr("find.error.regex", reason)
        case .invalidSize: sizeError
        }
    }

    public static var find: String { L10n.tr("find.button.find") }
    public static var newSearch: String { L10n.tr("find.button.newSearch") }
    public static var view: String { L10n.tr("find.button.view") }
    public static var edit: String { L10n.tr("find.button.edit") }
    public static var panel: String { L10n.tr("find.button.panel") }
    public static var stop: String { L10n.tr("find.button.stop") }
    public static var close: String { L10n.tr("find.button.close") }
    public static var goTo: String { L10n.tr("find.button.goTo") }

    // MARK: - Results

    /// "Files and folders matching *.json; *.yaml containing “api_key”" (no place).
    public static func summary(_ query: FindQuery) -> String {
        let kinds: String = switch query.effectiveKinds {
        case .filesAndFolders: L10n.tr("find.header.kind.both")
        case .files: L10n.tr("find.header.kind.files")
        case .folders: L10n.tr("find.header.kind.folders")
        }
        let matching = L10n.tr("find.header.matching", kinds, FileMask(parsing: query.masks).displayText)
        return query.hasText ? L10n.tr("find.header.containing", matching, query.text) : matching
    }

    /// The results title line: what is searched and where (FR-016).
    public static func header(_ query: FindQuery, roots: FindRoots, home: URL = CloudDrives.userHome) -> String {
        L10n.tr("find.header.in", summary(query), rootText(roots, home: home))
    }

    /// Where a search looks, as shown: the display root with `~`, else "all local disks".
    public static func rootText(_ roots: FindRoots, home: URL = CloudDrives.userHome) -> String {
        guard let root = roots.displayRoot else { return L10n.tr("find.header.allDisks") }
        return abbreviate(root.standardizedFileURL.path, home: home)
    }

    /// "Reading ~/dev/wheel/school/backend".
    public static func reading(_ folder: String, home: URL = CloudDrives.userHome) -> String {
        L10n.tr("find.progress.reading", abbreviate(folder, home: home))
    }

    /// "4,812 items checked · 2 folders, 5 files found".
    public static func counts(checked: Int, folders: Int, files: Int) -> String {
        L10n.tr("find.progress.counts", CopyText.count(checked, .item), CopyText.count(folders, .folder),
                CopyText.count(files, .file))
    }

    /// The end line (FR-017): how it ended, then any skip counts.
    public static func endLine(_ summary: FindSummary) -> String {
        let folders = CopyText.count(summary.foldersFound, .folder)
        let files = CopyText.count(summary.filesFound, .file)
        var parts: [String] = []
        switch summary.state {
        case .running: parts.append(counts(checked: summary.checked, folders: summary.foldersFound, files: summary.filesFound))
        case .complete: parts.append(L10n.tr("find.end.complete", folders, files))
        case .stopped: parts.append(L10n.tr("find.end.stopped", folders, files))
        case .capped: parts.append(L10n.tr("find.end.capped", L10n.number(summary.found)))
        case .failed(let message): parts.append(L10n.tr("find.end.failed", message))
        }
        if summary.unreadableFolders > 0 {
            parts.append(L10n.tr("find.end.unreadable", CopyText.count(summary.unreadableFolders, .folder)))
        }
        if summary.notSearched > 0 {
            parts.append(L10n.tr("find.end.notSearched", CopyText.count(summary.notSearched, .file)))
        }
        if summary.onlineOnlySkipped > 0 {
            parts.append(L10n.tr("find.end.onlineOnly", CopyText.count(summary.onlineOnlySkipped, .file)))
        }
        return parts.joined(separator: StatusLine.separator)
    }

    public static var nothingFound: String { L10n.tr("find.nothingFound") }
    public static var folderColumn: String { L10n.tr("find.column.folder") }

    /// VoiceOver: "name, folder, size".
    public static func rowLabel(_ item: FoundItem) -> String {
        L10n.tr("find.ax.row", item.entry.name, item.relativeFolder, StatusLine.sizeOrKind(item.entry))
    }

    public static var started: String { L10n.tr("find.ax.started") }
    public static var sheetLabel: String { L10n.tr("find.ax.sheet") }
    public static var resultsLabel: String { L10n.tr("find.ax.results") }
    public static func goToGone(_ name: String) -> String { L10n.tr("find.goTo.gone", name) }

    // MARK: - Found tab

    public static func tabTitle(_ masks: String) -> String { L10n.tr("find.tab.title", masks) }
    public static func tabLabel(_ masks: String) -> String { L10n.tr("find.tab.axLabel", masks) }

    public static func tabTooltip(_ list: FoundList, home: URL = CloudDrives.userHome) -> String {
        L10n.tr("find.tab.tooltip", summary(list.query), rootText(list.roots, home: home))
    }

    public static func infoLine(summary: FindSummary, root: String) -> String {
        let line = L10n.tr("find.info.counts", CopyText.count(summary.foldersFound, .folder),
                           CopyText.count(summary.filesFound, .file), root)
        switch summary.state {
        case .stopped: return L10n.tr("find.info.stopped", line)
        case .capped: return L10n.tr("find.info.capped", line, L10n.number(summary.found))
        default: return line
        }
    }

    public static var searchAgain: String { L10n.tr("find.info.searchAgain") }

    // MARK: - Copy, move, delete from a Found tab

    /// "5 items from 3 folders in ~/dev/wheel/school".
    public static func transferFrom(items: Int, folders: Int, root: String) -> String {
        L10n.tr("find.transfer.from", CopyText.count(items, .item), CopyText.count(folders, .folder), root)
    }

    public static func transferNested(_ count: Int) -> String {
        L10n.tr("find.transfer.nested", CopyText.count(count, .item))
    }

    public static func transferNumbered(_ count: Int, example: String) -> String {
        L10n.tr("find.transfer.numbered", CopyText.count(count, .item), example)
    }

    public static var deleteMultiDrive: String { L10n.tr("find.delete.multiDrive") }

    // MARK: - Paths

    /// `~/…` inside home, the path itself elsewhere.
    public static func abbreviate(_ path: String, home: URL = CloudDrives.userHome) -> String {
        let homePath = home.standardizedFileURL.path
        if path == homePath { return "~" }
        if FindPaths.isInside(path, homePath), homePath != "/" { return "~" + path.dropFirst(homePath.count) }
        return path
    }

    /// 023 on a Found tab: the item's relative folder, shown before its usual details.
    public static func statusFolderDetail(_ relativeFolder: String) -> String {
        relativeFolder
    }
}
