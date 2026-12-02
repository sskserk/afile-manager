import Foundation

/// What VoiceOver says for a row (FR-035, contracts/accessibility.md).
public enum AccessibilityText {
    /// `selected` (006 FR-011) adds ", selected" to an entry's phrase.
    public static func row(_ row: Row, selected: Bool = false, timeZone: TimeZone = .current) -> String {
        switch row {
        case .parent(let parent):
            return L10n.tr("ax.backTo", PathRules.displayName(of: parent))
        case .entry(let entry):
            var parts = [entry.name, kindWord(entry.kind)]
            if !entry.kind.isFolderLike, let size = entry.size {
                parts.append(SizeText.string(bytes: size))
            }
            if entry.kind != .brokenLink, entry.modified != nil {
                parts.append(L10n.tr("ax.modified", DateText.string(entry.modified, timeZone: timeZone)))
            }
            if entry.isOnlineOnly { parts.append(CloudText.onlineOnly) }
            if entry.isHidden { parts.append(L10n.tr("ax.hidden")) }
            if selected { parts.append(L10n.tr("ax.selected")) }
            return parts.joined(separator: L10n.tr("list.separator"))
        }
    }

    static func kindWord(_ kind: EntryKind) -> String {
        switch kind {
        case .folder: L10n.tr("status.kind.folder")
        case .package: L10n.tr("status.kind.package")
        case .linkToFolder: L10n.tr("ax.linkToFolder")
        case .file: L10n.tr("status.kind.file")
        case .linkToFile: L10n.tr("ax.linkToFile")
        case .brokenLink: L10n.tr("status.kind.brokenLink")
        }
    }

    /// The pane's name for VoiceOver, for example "Left pane, Documents".
    public static func pane(_ side: Side, folder: URL?) -> String {
        guard let folder else { return L10n.tr(side == .left ? "ax.leftPane" : "ax.rightPane") }
        return L10n.tr(side == .left ? "ax.leftPaneFolder" : "ax.rightPaneFolder", PathRules.displayName(of: folder))
    }
}

/// Which side of the window a pane is on.
public enum Side: Sendable {
    case left, right
}
