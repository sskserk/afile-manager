import Foundation

/// Every sentence the copy shows (contracts/copy-dialogs.md), in FileManager's English.
public enum CopyText {
    // MARK: - Counting words

    /// `1,234` (grouped in the app's language, 026).
    public static func number(_ value: Int) -> String { L10n.number(value) }

    /// The counted nouns: each is a `count.<noun>` entry in every Localizable.stringsdict. A closed
    /// list on purpose: a translated word passed as the noun built a key that doesn't exist
    /// (`count.bestand` in Dutch) and showed the raw key in the status bar (fixed 2026-12-02).
    public enum CountNoun: String, CaseIterable, Sendable {
        case file, folder, dir, item
        /// 030: saved SFTP connections, connection groups, and SSH terminal sessions.
        case connection, group, sshSession
        /// 031: the count inside a menu title ("Download 3 Items to …"): English title-cases it.
        case menuItem
        /// The stringsdict key.
        public var key: String { "count.\(rawValue)" }
    }

    /// `1 file`, `2 files`, in the app's language.
    public static func count(_ value: Int, _ noun: CountNoun) -> String {
        L10n.plural(noun.key, value)
    }

    /// What a counted title does with its phrase (026: each verb is one sentence to translate).
    public enum TitleVerb: String, Sendable {
        case copy, move, rename, moveOrCopy, trash, delete
    }

    // MARK: - Dialog

    public static func dialogTitle(isFolder: Bool) -> String {
        dialogTitle(files: isFolder ? 0 : 1, folders: isFolder ? 1 : 0)
    }

    /// `3 files`, `2 folders`, `2 files and 1 folder`; nil when both are zero.
    public static func phrase(files: Int, folders: Int) -> String? {
        switch (files > 0, folders > 0) {
        case (true, true): L10n.tr("count.filesAndFolders", count(files, .file), count(folders, .folder))
        case (true, false): count(files, .file)
        case (false, true): count(folders, .folder)
        case (false, false): nil
        }
    }

    /// FileManager's `generateTitle` (006): `Copy 3 files`, `Copy 2 folders`, `Copy 2 files and 1
    /// folder`; a link counts as a file.
    public static func dialogTitle(files: Int, folders: Int, verb: TitleVerb = .copy) -> String {
        guard let phrase = phrase(files: files, folders: folders) else { return L10n.tr("title.\(verb.rawValue).bare") }
        return L10n.tr("title.\(verb.rawValue)", phrase)
    }

    /// The clash card's lines for several items (FileManager's plural wording).
    public static func clashLines(_ counts: ClashCounts) -> [String] {
        var lines: [String] = []
        if counts.sameKind > 0 { lines.append(L10n.plural("copy.clash.files", counts.sameKind)) }
        if counts.merge > 0 {
            lines.append(L10n.plural("copy.clash.merge", counts.merge))
            if counts.sameKind == 0 { lines.append(L10n.plural("copy.clash.mergeQuestion", counts.merge)) }
        }
        if counts.crossKind > 0 {
            lines.append(L10n.plural("copy.clash.crossKind", counts.crossKind))
            lines.append(L10n.tr("copy.clash.crossKindAsk"))
        }
        return lines
    }

    /// `1.20 MB / 3 files / 1 folder`.
    public static func scanLine(_ totals: ScanTotals) -> String {
        "\(SizeText.string(bytes: totals.bytes)) / \(count(totals.files, .file)) / \(count(totals.folders, .folder))"
    }

    public static let scanStopped = L10n.tr("copy.scanStopped")

    /// `120.50 GB free of 500.00 GB`.
    public static func spaceLine(free: Int64, total: Int64) -> String {
        L10n.tr("copy.spaceLine", SizeText.string(bytes: free), SizeText.string(bytes: total))
    }

    /// The clash card's lines for a target that exists (FR-009).
    public static func clashLines(_ preview: ClashPreview, name: String) -> [String] {
        switch preview {
        case .none: []
        case .sameKind: [L10n.plural("copy.clash.files", 1)]
        case .merge: [L10n.plural("copy.clash.merge", 1), L10n.plural("copy.clash.mergeQuestion", 1)]
        case .crossKind(let existingIsFolder):
            [L10n.tr(existingIsFolder ? "copy.clash.crossKindFolder" : "copy.clash.crossKindFile", name),
             L10n.tr("copy.clash.crossKindAsk")]
        }
    }

    /// The radio choices, in order, for a same-kind clash or a merge.
    public static let dialogPolicies: [ConflictPolicy] = [.skip, .overwrite, .overwriteSmaller, .overwriteOlder, .ask]

    public static func policyLabel(_ policy: ConflictPolicy, merge: Bool) -> String {
        switch policy {
        case .skip: L10n.tr("copy.policy.skip")
        case .overwrite: L10n.tr("copy.policy.overwrite")
        case .overwriteSmaller: L10n.tr("copy.policy.overwriteSmaller")
        case .overwriteOlder: L10n.tr("copy.policy.overwriteOlder")
        case .ask: L10n.tr(merge ? "copy.policy.askEach" : "copy.policy.askLater")
        case .rename: L10n.tr("copy.policy.rename")
        }
    }

    // MARK: - Progress

    public static func progressTitle(_ phase: CopyProgress.Phase, moving: Bool = false) -> String {
        switch phase {
        case .scanning: L10n.tr(moving ? "copy.progress.verifyingMove" : "copy.progress.verifyingCopy")
        case .copying: L10n.tr(moving ? "copy.progress.moving" : "copy.progress.copying")
        case .removingOriginals: L10n.tr("copy.progress.removingOriginals")
        case .cancelling: L10n.tr("copy.progress.canceling")
        }
    }

    /// `1.20 MB of 5.00 MB`.
    public static func bytesOf(done: Int64, total: Int64) -> String {
        L10n.tr("copy.progress.bytesOf", SizeText.string(bytes: done), SizeText.string(bytes: total))
    }

    /// `3 of 10 files`.
    public static func filesOf(done: Int, total: Int) -> String {
        L10n.plural("copy.progress.filesOf", total, number(done))
    }

    /// `7 files left · 12.30 MB/s · 5 s left`, with the parts that are known.
    public static func detailLine(_ progress: CopyProgress) -> String {
        var parts: [String] = []
        let left = max(progress.filesTotal - progress.filesDone, 0)
        if progress.phase == .copying, progress.filesTotal > 0 { parts.append(L10n.plural("copy.progress.filesLeft", left)) }
        if progress.phase == .removingOriginals { return "" }
        let seconds = Double(progress.elapsed.components.seconds) + Double(progress.elapsed.components.attoseconds) / 1e18
        if progress.phase == .copying, seconds >= 1, progress.bytesWritten > 0 {
            let rate = Double(progress.bytesWritten) / seconds
            parts.append(L10n.tr("copy.progress.rate", SizeText.string(bytes: Int64(rate))))
            let remaining = Double(max(progress.bytesTotal - progress.bytesDone, 0))
            if rate > 0, remaining > 0 { parts.append(L10n.tr("copy.progress.timeLeft", duration(seconds: remaining / rate))) }
        }
        return parts.joined(separator: " · ")
    }

    /// `less than a second`, `12 s`, `3 min 4 s`, `1 h 5 min`.
    public static func duration(seconds: Double) -> String {
        let total = Int(seconds.rounded(.up))
        if total < 1 { return L10n.tr("duration.lessThanSecond") }
        if total < 60 { return L10n.tr("duration.s", String(total)) }
        if total < 3600 {
            return total % 60 == 0 ? L10n.tr("duration.min", String(total / 60))
                : L10n.tr("duration.minS", String(total / 60), String(total % 60))
        }
        let minutes = (total % 3600) / 60
        return minutes == 0 ? L10n.tr("duration.h", String(total / 3600))
            : L10n.tr("duration.hMin", String(total / 3600), String(minutes))
    }

    // MARK: - Clash prompt

    public static let promptTitle = L10n.tr("copy.prompt.title")

    public static func existingLabel(_ facts: ItemFacts) -> String {
        switch facts.kind {
        case .folder: L10n.tr("copy.prompt.existingFolder")
        case .file, .link: L10n.tr("copy.prompt.existingFile")
        }
    }

    public static let incomingLabel = L10n.tr("copy.prompt.incoming")

    /// `12.30 kB · 2026-11-30 14:05 (larger) (newer)` for one side, compared with the other.
    public static func factsLine(_ facts: ItemFacts, comparedWith other: ItemFacts, timeZone: TimeZone = .current) -> String {
        var parts: [String] = []
        if facts.kind == .folder {
            parts.append(L10n.tr("copy.prompt.folder"))
        } else if let size = facts.size {
            var text = SizeText.string(bytes: size)
            if let otherSize = other.size, other.kind != .folder, size > otherSize { text += " " + L10n.tr("copy.prompt.larger") }
            parts.append(text)
        } else {
            parts.append(L10n.tr("copy.prompt.unknown"))
        }
        if let modified = facts.modified {
            var text = DateText.string(modified, timeZone: timeZone)
            if let otherDate = other.modified, modified > otherDate { text += " " + L10n.tr("copy.prompt.newer") }
            parts.append(text)
        }
        return parts.joined(separator: " · ")
    }

    /// The cross-kind line under the facts (this app's wording; FR-026).
    public static func crossKindNote(existingIsFolder: Bool) -> String {
        L10n.tr(existingIsFolder ? "copy.prompt.crossKindFolder" : "copy.prompt.crossKindFile")
    }

    /// `Skip (S)`.
    public static func buttonTitle(_ answer: ConflictAnswer) -> String {
        answer.letter.map { L10n.tr("copy.prompt.buttonWithKey", answer.label, $0) } ?? answer.label
    }

    // MARK: - Alerts

    public static let lowSpaceTitle = L10n.tr("copy.lowSpace.title")

    public static func lowSpaceMessage(needed: Int64, available: Int64) -> String {
        L10n.tr("copy.lowSpace.message", SizeText.string(bytes: needed), SizeText.string(bytes: available))
    }

    public static let lowSpaceSuggestion = L10n.tr("copy.lowSpace.suggestion")

    public static let cancelledTitle = L10n.tr("copy.cancelled.title")
    public static let cancelledMessage = L10n.tr("copy.cancelled.message")

    // MARK: - Result

    /// The destination pane's notice after a completed copy (FR-043) or move (007: "Moved …").
    public static func summary(_ summary: CopySummary, moving: Bool = false) -> String {
        let files = summary.filesCopied
        let folders = summary.foldersCopied
        let skipped = summary.skipped
        let mode = moving ? "move" : "copy"
        guard let phrase = phrase(files: files, folders: folders) else {
            return skipped <= 1 ? L10n.tr("summary.\(mode).allSkippedOne") : L10n.plural("summary.\(mode).allSkipped", skipped)
        }
        if skipped > 0 { return L10n.plural("summary.\(mode).doneSkipped", skipped, phrase) }
        return L10n.tr("summary.\(mode).done", phrase)
    }
}
