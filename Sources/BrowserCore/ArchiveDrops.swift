import Darwin
import Foundation

// 050 FR-026, FR-060, FR-063, FR-125 (T027): drag and drop with archives. Every decision is here, read from the
// capability table; the app only reads the pasteboard and runs what the verdict says. Nothing here writes, and
// nothing is extracted before a drop happens.

/// What a drag over a pane carries, as far as archives care.
public enum ArchiveDropSource: Sendable, Equatable {
    /// Files on this Mac (from a pane of this app or from another app).
    case files([URL])
    /// Items of an open archive in this window (their internal `x-afm-archive` URLs).
    case archiveItems([URL])
    /// Items of a server tab.
    case serverItems
}

/// What a drop with an archive on one side does.
public enum ArchiveDropVerdict: Sendable, Equatable {
    /// Items dragged out of an open archive into a local folder: F5 (or F6 when `move`) of those items (FR-026).
    case extract(move: Bool, items: [ArchiveRef], into: URL)
    /// Files dropped into an archive (an open archive's folder, or an archive file row): the Add sheet, then the
    /// rewrite (FR-060). `again`: a compressed tar is made again with the new items (FR-063).
    case add(move: Bool, sources: [URL], into: ArchiveRef, again: Bool)
    /// Refused before anything starts; `reason` is shown (nil: refused without words, as 005's silent refusals).
    case refused(String?)

    public var operation: DropOperation? {
        switch self {
        case .extract(let move, _, _), .add(let move, _, _, _): move ? .move : .copy
        case .refused: nil
        }
    }

    public var isAccepted: Bool { operation != nil }

    public var reason: String? {
        if case .refused(let reason) = self { return reason }
        return nil
    }
}

public enum ArchiveDropRules {
    /// The verdict for a drop of `source` on `target` (a local folder, a server folder's internal URL, or a place
    /// inside an archive: an open archive's folder or, for an archive file row, its top). Nil when neither side is
    /// an archive: the folder rules (005, 007, 030) decide. The same function runs on every hover update and on the
    /// release, so the highlight and the result never disagree.
    ///
    /// - `sourceFacts`: the dragged items' archive (for F6's "only if it can be changed").
    /// - `targetFacts`: the facts of the archive a drop goes into (nil: unknown, refused without words).
    public static func verdict(source: ArchiveDropSource, target: URL, modifiers: DragModifiers, offer: DragOffer,
                               canStart: Bool, sourceFacts: ArchiveKeyFacts? = nil,
                               targetFacts: (ArchiveRef) -> ArchiveKeyFacts?) -> ArchiveDropVerdict? {
        let into = ArchiveURL.ref(of: target)
        switch source {
        case .archiveItems(let urls):
            let refs = urls.compactMap(ArchiveURL.ref(of:))
            guard canStart else { return .refused(nil) }
            guard let first = refs.first, refs.count == urls.count,
                  refs.allSatisfy({ $0.archive == first.archive }) else { return .refused(nil) }
            if let into {
                // Inside the same archive: nothing to do; into another archive: extract into a folder first (as F5).
                return into.archive == first.archive ? .refused(nil) : .refused(L10n.tr("arc.error.otherPane"))
            }
            guard target.isFileURL else { return .refused(L10n.tr("arc.error.otherPane")) }
            let folder = DropRules.normalized(target)
            guard PathRules.isExistingFolder(folder) else { return .refused(nil) }
            // F6's move out only when the archive can be changed; otherwise (and by default) a copy (extract).
            var move = false
            if modifiers.forced == .move, offer.move, let facts = sourceFacts,
               ArchiveCapabilities.verdict(.moveOut, format: facts.format, state: facts.state).isAllowed {
                move = true
            }
            guard move || offer.copy else { return .refused(nil) }
            return .extract(move: move, items: refs, into: folder)
        case .files(let files):
            guard let into else { return nil }
            guard canStart else { return .refused(nil) }
            guard !files.isEmpty else { return .refused(nil) }
            let sources = files.map(DropRules.normalized)
            guard sources.allSatisfy(FileCopier.exists) else { return .refused(nil) }
            // The archive itself, or a folder holding it, can't go into it.
            let archive = DropRules.normalized(into.archive)
            if sources.contains(where: { $0.path == archive.path || FileCopier.lands(inside: $0, target: archive) }) {
                return .refused(nil)
            }
            guard let facts = targetFacts(into) else { return .refused(nil) }
            var state = facts.state
            if into.outer != nil { state.insideArchive = true }
            let again = ArchiveCapabilities.offersArchiveAgain(format: facts.format, state: state)
            // ⌘ / ⇧ move in (the originals go to the Trash after the rewrite reads back); otherwise a copy.
            let operation = modifiers.forced ?? .copy
            if !again, case .refused(let reason) = ArchiveCapabilities.verdict(.add, format: facts.format, state: state) {
                return .refused(reason)
            }
            if again, operation == .move {
                // F6 into a compressed tar is dimmed too (FR-125): only the copy archives it again.
                return .refused(ArchiveText.compressedTar)
            }
            guard offer.allows(operation) else { return .refused(nil) }
            return .add(move: operation == .move, sources: sources, into: into, again: again)
        case .serverItems:
            guard into != nil else { return nil }
            return .refused(nil)
        }
    }

    /// FR-026 at the start of a drag out of an open archive: a protected entry needs the password already in memory
    /// (a drag never stops to ask); a protected RAR can't be read at all. `paths` are inner paths.
    public static func dragVerdict(_ listing: ArchiveListing, paths: [String], passwordKnown: Bool) -> ArchiveVerdict {
        let read = ArchiveCapabilities.verdict(.extract, format: listing.format, state: listing.state)
        guard read.isAllowed else { return read }
        guard listing.isProtected, !passwordKnown else { return .allowed }
        let needs = listing.namesHidden || paths.contains { path in
            if let item = listing.item(at: path), !item.isFolder { return item.encrypted }
            return listing.items(under: path).contains { listing.items[$0].encrypted }
        }
        return needs ? .refused(ArchiveText.dragNeedsPassword(listing.archive.lastPathComponent)) : .allowed
    }

    /// FR-060 with a move: the dropped items that went into the archive whole (every file, folder and link under
    /// them is in `rewrite`); only these go to the Trash after the rewrite reads back. An item a "Skip" left out
    /// stays where it is.
    public static func fullyAdded(_ items: [URL], sources: [ArchiveSource], rewrite: [RewriteItem]) -> [URL] {
        var added = Set<String>()
        for case .add(let source) in rewrite {
            if let disk = source.disk { added.insert(disk.standardizedFileURL.path) }
        }
        return items.filter { item in
            let root = item.standardizedFileURL.path
            let under = sources.compactMap { $0.disk?.standardizedFileURL.path }
                .filter { $0 == root || $0.hasPrefix(root.hasSuffix("/") ? root : root + "/") }
            return !under.isEmpty && under.allSatisfy(added.contains)
        }
    }
}

extension ExtractPlan {
    /// FR-026: a drop on Finder, the Desktop or another app: each dragged item (`paths`, inner paths) lands in
    /// `destination` under its own name, with what is under a folder; names that exist there are kept and the new
    /// item numbered (no question while another app waits for the file).
    public static func promised(_ listing: ArchiveListing, paths: [String], destination: URL) -> ExtractPlan {
        var picks: [ExtractPick] = []
        var seen = Set<String>()
        for path in paths {
            let plan = selection(listing, folder: ArchivePath.parent(path), paths: [path], destination: destination,
                                 existing: .keepBoth)
            for pick in plan.picks where seen.insert(pick.relative).inserted { picks.append(pick) }
        }
        return ExtractPlan(listing: listing, picks: picks, root: destination, existing: .keepBoth)
    }
}
