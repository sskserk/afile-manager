import Foundation

/// What a move tells the user about where everything is (007 research R5, contracts/move-ui.md).
public enum MoveText {
    public static let cancelledTitle = L10n.tr("move.cancelled.title")
    public static let keptTitle = L10n.tr("move.kept.title")
    public static let nothingLost = L10n.tr("move.nothingLost")

    /// Every line, in order: moved, each split item with where its parts are, skipped, not touched,
    /// originals kept and why, then "Nothing was lost." `source` and `destination` are folders.
    public static func report(_ summary: CopySummary, source: URL, destination: URL) -> String {
        let src = source.standardizedFileURL.path
        let dst = destination.standardizedFileURL.path
        var lines: [String] = []
        var moved = 0, skipped = 0, untouched = 0
        var split: [String] = []
        for outcome in summary.moveOutcomes {
            switch outcome {
            case .moved: moved += 1
            case .skipped: skipped += 1
            case .notStarted: untouched += 1
            case .partlyMoved(let url):
                split.append(L10n.tr("move.partlyMoved", url.lastPathComponent, dst, src))
            case .partlyCopied(let url):
                split.append(L10n.tr("move.partlyCopied", url.lastPathComponent, dst, src))
            case .originalsLeft(let url, let left):
                split.append(L10n.plural("move.originalsLeft", left, url.lastPathComponent, dst, src))
            }
        }
        if moved > 0 {
            lines.append(L10n.plural("move.moved", moved, dst))
        } else if split.isEmpty {
            lines.append(L10n.tr("move.nothingMoved"))
        }
        lines += split
        if skipped > 0 { lines.append(L10n.plural("move.skipped", skipped, src)) }
        if untouched > 0 { lines.append(L10n.plural("move.untouched", untouched, src)) }
        lines += keptLines(summary.keptOriginals, source: src)
        lines.append(nothingLost)
        return lines.joined(separator: "\n")
    }

    /// Why copied originals stayed, grouped by reason.
    static func keptLines(_ kept: [KeptOriginal], source: String) -> [String] {
        var lines: [String] = []
        let changed = kept.count(where: { $0.reason == .changed })
        if changed > 0 { lines.append(L10n.plural("move.kept.changed", changed, source)) }
        let missing = kept.count(where: { $0.reason == .copyMissing })
        if missing > 0 { lines.append(L10n.plural("move.kept.copyMissing", missing, source)) }
        var refused: [String: Int] = [:]
        for item in kept {
            if case .notRemovable(let reason) = item.reason { refused[reason, default: 0] += 1 }
        }
        for (reason, n) in refused.sorted(by: { $0.key < $1.key }) {
            lines.append(L10n.plural("move.kept.notRemovable", n, reason, source))
        }
        return lines
    }
}
