import Foundation

/// One label / value line of a side panel.
public struct PanelRow: Sendable, Equatable {
    public var label: String
    public var value: String

    public init(_ label: String, _ value: String) {
        self.label = label
        self.value = value
    }
}

/// A titled group of rows (Far's Info panel sections).
public struct PanelSection: Sendable, Equatable {
    public var title: String
    public var rows: [PanelRow]

    public init(_ title: String, _ rows: [PanelRow]) {
        self.title = title
        self.rows = rows
    }
}

/// The words of the Info and Quick View panels (013 contracts/panels-ui.md).
public enum PanelText {
    static let number = CopyText.number

    // MARK: Titles, labels, announcements

    public static func title(_ kind: PanelKind) -> String {
        L10n.tr(kind == .info ? "panel.info" : "panel.quickView")
    }

    public static func menuTitle(_ kind: PanelKind) -> String {
        L10n.tr(kind == .info ? "panel.menu.info" : "panel.menu.quickView")
    }

    public static let calculateSize = L10n.tr("panel.calculateSize")
    public static let stopCalculating = L10n.tr("panel.stopCalculating")

    /// "Info panel, right".
    public static func groupLabel(_ kind: PanelKind, side: Side) -> String {
        L10n.tr("panel.group.\(kind == .info ? "info" : "quickView").\(side == .left ? "left" : "right")")
    }

    /// "Info panel on the right" / "File list on the left".
    public static func announcement(_ change: PanelChange) -> String {
        switch change {
        case .shown(let side, let kind), .switched(let side, let kind):
            return L10n.tr("panel.announce.\(kind == .info ? "info" : "quickView").\(side == .left ? "left" : "right")")
        case .closed(let side):
            return L10n.tr("panel.announce.files.\(side == .left ? "left" : "right")")
        }
    }

    public static let noFolder = L10n.tr("panel.noFolder")
    public static let emptyFolder = L10n.tr("panel.emptyFolder")
    public static let noDescription = L10n.tr("panel.noDescription")
    public static let loading = L10n.tr("panel.loading")

    // MARK: Values

    /// "12.35 MB (12,345,678 bytes)"; small sizes once: "999 bytes".
    public static func bytes(_ value: Int64) -> String {
        let short = SizeText.string(bytes: value)
        return value < 1000 ? short : L10n.plural("panel.bytesExact", Int(clamping: value), short)
    }

    /// "3 files, 1 folder (2 hidden)".
    public static func counts(_ counts: FolderCounts) -> String {
        let text = filesAndFolders(counts.files, counts.folders)
        return counts.hidden > 0 ? L10n.plural("panel.withHidden", counts.hidden, text) : text
    }

    /// `3 files, 1 folder` (always both).
    static func filesAndFolders(_ files: Int, _ folders: Int) -> String {
        L10n.tr("panel.filesFolders", CopyText.count(files, .file), CopyText.count(folders, .folder))
    }

    static func percent(_ share: Double) -> String {
        (share).formatted(.percent.precision(.fractionLength(0)).locale(L10n.locale))
    }

    /// The size line of a folder or a selection.
    public static func sizeLine(_ state: SizeState, timeZone: TimeZone = .current) -> String {
        switch state {
        case .notCalculated:
            return L10n.tr("panel.size.notCalculated")
        case .calculating(let size):
            return L10n.plural("panel.size.calculating", size.items)
        case .cancelled:
            return L10n.tr("panel.size.stopped")
        case .done(let size, let date):
            var text = L10n.tr("panel.size.done", bytes(size.bytes), SizeText.string(bytes: size.allocated),
                               filesAndFolders(size.files, size.folders))
            if size.unreadable > 0 { text += L10n.plural("panel.size.unreadable", size.unreadable) }
            let time = DateText.string(date, timeZone: timeZone).split(separator: " ").last.map(String.init) ?? ""
            return text + " " + L10n.tr("panel.size.at", time)
        }
    }

    /// Spoken when a calculation ends.
    public static func sizeAnnouncement(_ state: SizeState) -> String? {
        switch state {
        case .done(let size, _): L10n.tr("panel.size.announceDone", SizeText.string(bytes: size.bytes))
        case .cancelled: L10n.tr("panel.size.announceStopped")
        default: nil
        }
    }

    // MARK: Info sections

    /// Far's computer and user names, plus the system and memory.
    public static func system(_ facts: SystemFacts) -> PanelSection {
        var rows: [PanelRow] = []
        if let name = facts.computerName, !name.isEmpty { rows.append(PanelRow(L10n.tr("panel.row.computer"), name)) }
        let user = facts.userFullName.isEmpty || facts.userFullName == facts.userName
            ? facts.userName : "\(facts.userFullName) (\(facts.userName))"
        rows.append(PanelRow(L10n.tr("panel.row.user"), user))
        rows.append(PanelRow(L10n.tr("panel.row.system"), facts.osVersion))
        var memory = SizeText.string(bytes: Int64(clamping: facts.memoryTotal))
        if let used = facts.memoryUsed, facts.memoryTotal > 0 {
            let share = Double(used) / Double(facts.memoryTotal)
            memory += L10n.tr("panel.memoryUsed", SizeText.string(bytes: Int64(clamping: used)), percent(share))
        }
        rows.append(PanelRow(L10n.tr("panel.row.memory"), memory))
        return PanelSection(L10n.tr("panel.section.thisMac"), rows)
    }

    /// Far's disk section: label, file system, sizes; the UUID stands for the serial number.
    public static func disk(_ facts: VolumeFacts?) -> PanelSection {
        guard let facts else { return PanelSection(L10n.tr("panel.section.disk"), [PanelRow(L10n.tr("panel.section.disk"), L10n.tr("panel.unknown"))]) }
        var rows: [PanelRow] = []
        if let name = facts.name { rows.append(PanelRow(L10n.tr("panel.row.name"), name)) }
        if let format = facts.format { rows.append(PanelRow(L10n.tr("panel.row.format"), format)) }
        if let total = facts.total { rows.append(PanelRow(L10n.tr("panel.row.total"), SizeText.string(bytes: total))) }
        if let free = facts.free { rows.append(PanelRow(L10n.tr("panel.row.free"), SizeText.string(bytes: free))) }
        if let available = facts.available, available != facts.free {
            rows.append(PanelRow(L10n.tr("panel.row.available"), L10n.tr("panel.withPurgeable", SizeText.string(bytes: available))))
        }
        if let share = facts.usedShare { rows.append(PanelRow(L10n.tr("panel.row.used"), percent(share))) }
        if let mount = facts.mountPoint { rows.append(PanelRow(L10n.tr("panel.row.mountedAt"), mount)) }
        var kind: [String] = []
        if let isInternal = facts.isInternal { kind.append(L10n.tr(isInternal ? "panel.disk.internal" : "panel.disk.external")) }
        if facts.isRemovable { kind.append(L10n.tr("panel.disk.removable")) }
        if facts.isEjectable, !facts.isRemovable { kind.append(L10n.tr("panel.disk.ejectable")) }
        if facts.isReadOnly { kind.append(L10n.tr("panel.disk.readOnly")) }
        if !kind.isEmpty { rows.append(PanelRow(L10n.tr("panel.row.type"), kind.joined(separator: L10n.tr("list.separator")))) }
        if let uuid = facts.uuid { rows.append(PanelRow("UUID", uuid)) }
        return PanelSection(L10n.tr("panel.section.disk"), rows)
    }

    /// The file pane's folder as listed (006's counts).
    public static func folder(path: String?, summary: SelectionSummary) -> PanelSection {
        guard let path else { return PanelSection(L10n.tr("panel.section.folder"), [PanelRow(L10n.tr("panel.section.folder"), noFolder)]) }
        var rows = [PanelRow(L10n.tr("panel.row.path"), path)]
        if summary.totalFiles == 0, summary.totalDirs == 0 {
            rows.append(PanelRow(L10n.tr("panel.row.contents"), emptyFolder))
        } else {
            rows.append(PanelRow(L10n.tr("panel.row.contents"), filesAndFolders(summary.totalFiles, summary.totalDirs)))
            if summary.totalFiles > 0 { rows.append(PanelRow(L10n.tr("panel.row.files"), SizeText.string(bytes: summary.totalBytes))) }
        }
        return PanelSection(L10n.tr("panel.section.folder"), rows)
    }

    /// The selected items, when there are any (Far's selected-files summary).
    public static func selection(_ summary: SelectionSummary, size: SizeState?) -> PanelSection? {
        guard summary.selectedCount > 0 else { return nil }
        var rows = [PanelRow(L10n.tr("panel.row.selected"), filesAndFolders(summary.selectedFiles, summary.selectedDirs))]
        if summary.selectedFiles > 0 { rows.append(PanelRow(L10n.tr("panel.row.files"), bytes(summary.selectedBytes))) }
        if let size { rows.append(PanelRow(L10n.tr("panel.row.totalSize"), sizeLine(size))) }
        return PanelSection(L10n.tr("panel.section.selection"), rows)
    }

    /// The cursor item's facts (Info's Item section; Quick View's folder body).
    public static func item(_ facts: ItemDetails, size: SizeState?, timeZone: TimeZone = .current) -> PanelSection {
        var rows = [PanelRow(L10n.tr("panel.row.name"), facts.name)]
        if !facts.exists {
            rows.append(PanelRow(L10n.tr("panel.row.state"), facts.error ?? L10n.tr("panel.cantRead")))
            return PanelSection(L10n.tr("panel.section.item"), rows)
        }
        var kind = facts.kindDescription ?? L10n.tr(facts.isFolderLike ? "panel.kind.folder" : "panel.kind.document")
        if facts.isSymlink {
            // A dangling link has no target kind (the system calls it an alias).
            kind = facts.linkTargetExists == false ? L10n.tr("panel.kind.brokenLink") : L10n.tr("panel.kind.linkTo", kind.lowercasedFirst)
        }
        rows.append(PanelRow(L10n.tr("panel.row.kind"), kind))
        if let type = facts.contentType { rows.append(PanelRow(L10n.tr("panel.row.type"), type)) }
        if let version = facts.bundleVersion { rows.append(PanelRow(L10n.tr("panel.row.version"), version)) }
        if facts.isFolderLike {
            if let counts = facts.counts {
                rows.append(PanelRow(L10n.tr("panel.row.contents"), counts.items == 0 ? emptyFolder : self.counts(counts)))
            } else if facts.countsUnreadable {
                rows.append(PanelRow(L10n.tr("panel.row.contents"), L10n.tr("panel.cantRead")))
            }
            if let size { rows.append(PanelRow(L10n.tr("panel.row.totalSize"), sizeLine(size, timeZone: timeZone))) }
        } else if let bytes = facts.size {
            rows.append(PanelRow(L10n.tr("panel.row.size"), self.bytes(bytes)))
            if let allocated = facts.allocatedSize { rows.append(PanelRow(L10n.tr("panel.row.onDisk"), SizeText.string(bytes: allocated))) }
        }
        if let drive = facts.cloudDrive { rows.append(PanelRow(L10n.tr("panel.row.cloud"), CloudText.stateLine(drive, state: facts.cloudState))) }
        if let target = facts.linkTarget {
            rows.append(PanelRow(L10n.tr("panel.row.pointsTo"), facts.linkTargetExists == false ? L10n.tr("panel.missing", target) : target))
        }
        if facts.isAlias { rows.append(PanelRow(L10n.tr("panel.row.aliasOf"), facts.aliasPath ?? L10n.tr("panel.unknown"))) }
        if let created = facts.created { rows.append(PanelRow(L10n.tr("panel.row.created"), DateText.string(created, timeZone: timeZone))) }
        if let modified = facts.modified { rows.append(PanelRow(L10n.tr("panel.row.modified"), DateText.string(modified, timeZone: timeZone))) }
        if let opened = facts.lastOpened { rows.append(PanelRow(L10n.tr("panel.row.lastOpened"), DateText.string(opened, timeZone: timeZone))) }
        if let mode = facts.mode, let permissions = facts.permissions {
            rows.append(PanelRow(L10n.tr("panel.row.permissions"), "\(permissions) (\(PermissionText.octal(mode: mode)))"))
        }
        if facts.owner != nil || facts.group != nil {
            rows.append(PanelRow(L10n.tr("panel.row.owner"), "\(facts.owner ?? "?") : \(facts.group ?? "?")"))
        }
        if facts.locked { rows.append(PanelRow(L10n.tr("panel.row.locked"), L10n.tr("panel.yes"))) }
        if !facts.tags.isEmpty { rows.append(PanelRow(L10n.tr("panel.row.tags"), facts.tags.joined(separator: L10n.tr("list.separator")))) }
        if let quarantine = facts.quarantine {
            let date = quarantine.date.map { DateText.string($0, timeZone: timeZone) }
            let text = switch (quarantine.agent, date) {
            case let (agent?, date?): L10n.tr("panel.downloaded.byOn", agent, date)
            case let (agent?, nil): L10n.tr("panel.downloaded.by", agent)
            case let (nil, date?): L10n.tr("panel.downloaded.on", date)
            case (nil, nil): L10n.tr("panel.downloaded")
            }
            rows.append(PanelRow(L10n.tr("panel.row.quarantine"), text))
        }
        if let from = facts.whereFrom.first { rows.append(PanelRow(L10n.tr("panel.row.from"), from)) }
        if !facts.attributes.isEmpty {
            let list = facts.attributes.map { "\($0.name) (\(SizeText.string(bytes: Int64($0.size))))" }
            rows.append(PanelRow(L10n.tr("panel.row.attributes"), list.joined(separator: L10n.tr("list.separator"))))
        }
        return PanelSection(L10n.tr("panel.section.item"), rows)
    }

    // MARK: Quick View

    /// The Quick View top line: "notes.md · 12.35 kB · UTF-8 · Markdown · first 64.00 kB".
    public static func quickViewHeader(name: String, totalSize: Int64?, content: QuickViewContent?) -> String {
        var parts = [name]
        if let totalSize { parts.append(SizeText.string(bytes: totalSize)) }
        switch content {
        case .text(let decoded, let language, let truncated):
            parts.append(decoded.encoding.label)
            if language != .plain { parts.append(language.displayName) }
            if truncated, let totalSize {
                parts.append(L10n.tr("panel.quick.firstOf", SizeText.string(bytes: Int64(QuickViewLimits.textBytes)), SizeText.string(bytes: totalSize)))
            }
        case .hex(_, let shown):
            parts.append(L10n.tr("panel.quick.hex"))
            if let totalSize, Int64(shown) < totalSize { parts.append(L10n.tr("panel.quick.first", SizeText.string(bytes: Int64(shown)))) }
        case .media(let kind):
            parts.append(kind == .pdf ? "PDF" : L10n.tr("panel.quick.picture"))
        case nil:
            break
        }
        return parts.joined(separator: " · ")
    }

    /// "Broken link → /nowhere".
    public static func brokenLink(target: String?) -> String {
        L10n.tr("panel.brokenLink", target ?? "?")
    }

    /// Plain text of sections (VoiceOver value and tests).
    public static func plain(_ sections: [PanelSection]) -> String {
        sections.map { section in
            ([section.title] + section.rows.map { L10n.tr("panel.labelValue", $0.label, $0.value) }).joined(separator: "\n")
        }.joined(separator: "\n\n")
    }
}

extension String {
    var lowercasedFirst: String {
        guard let first else { return self }
        return first.lowercased() + dropFirst()
    }
}
