import AppKit
import BrowserCore

/// 028: one pane's cache of its tabs' working copies. Checks run on a detached utility task
/// (`GitRepo.locate`: a few `stat`s and one HEAD read) and only when asked: a tab strip render (unknown
/// folders), a re-read of the shown folder, the window becoming key, or a terminal command ending. No timer,
/// no watching.
@MainActor
final class GitBranches {
    /// Folder path → its working copy (nil value: checked, none).
    private var known: [String: GitLocation?] = [:]
    private var running: Set<String> = []
    /// Forced while a check of the same folder ran: run once more after it.
    private var again: Set<String> = []
    /// A folder's result changed (the strip redraws).
    var onChange: (() -> Void)?

    private static func key(_ folder: URL) -> String { PathText.fullPath(folder) }

    /// The cached working copy of `folder`; nil when none or not checked yet.
    func location(for folder: URL) -> GitLocation? {
        known[Self.key(folder)] ?? nil
    }

    /// Checks `folders`: only those not known yet, or all of them when `force` (HEAD may have changed).
    func check(_ folders: [URL], force: Bool) {
        for folder in folders {
            let key = Self.key(folder)
            if running.contains(key) {
                if force { again.insert(key) }
                continue
            }
            guard force || known[key] == nil else { continue }
            start(folder, key: key)
        }
    }

    /// Forgets folders no tab shows any more.
    func retain(_ folders: [URL]) {
        let keep = Set(folders.map(Self.key))
        known = known.filter { keep.contains($0.key) }
        again.formIntersection(keep)
    }

    private func start(_ folder: URL, key: String) {
        running.insert(key)
        Task { [weak self] in
            let location = await Task.detached(priority: .utility) { GitRepo.locate(folder) }.value
            self?.finished(folder, key: key, location: location)
        }
    }

    private func finished(_ folder: URL, key: String, location: GitLocation?) {
        running.remove(key)
        let changed = known[key].map { $0 != location } ?? true
        known[key] = location
        if again.remove(key) != nil { start(folder, key: key) }
        if changed { onChange?() }
    }
}

/// 028: the grey branch label after a tab's name (contracts/tab-git-badge.md): a rounded light-grey fill,
/// a branch glyph and the branch in monospaced 10 pt, cut with "…" when short of room.
@MainActor
final class GitBadgeView: NSView {
    private static let font = NSFont.monospacedSystemFont(ofSize: 10, weight: .regular)

    var text = "" {
        didSet { if text != oldValue { needsDisplay = true } }
    }
    /// On the active tab the badge is a little stronger.
    var strong = false {
        didSet { if strong != oldValue { needsDisplay = true } }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    /// The width the whole text needs.
    var naturalWidth: CGFloat {
        let textWidth = (text as NSString).size(withAttributes: [.font: Self.font]).width
        return CGFloat(GitBadgeLayout.naturalWidth(textWidth: Double(ceil(textWidth))))
    }

    override func draw(_ dirtyRect: NSRect) {
        let fill: NSColor = strong ? .tertiarySystemFill : .quaternarySystemFill
        let ink: NSColor = strong ? .secondaryLabelColor : .tertiaryLabelColor
        fill.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 4, yRadius: 4).fill()

        let padding = CGFloat(GitBadgeLayout.sidePadding)
        let glyphWidth = CGFloat(GitBadgeLayout.glyphWidth)
        if let glyph = NSImage(systemSymbolName: "arrow.triangle.branch", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 8, weight: .medium).applying(.init(paletteColors: [ink]))) {
            let size = glyph.size
            glyph.draw(in: NSRect(x: padding + (glyphWidth - size.width) / 2, y: (bounds.height - size.height) / 2,
                                  width: size.width, height: size.height))
        }
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let attributes: [NSAttributedString.Key: Any] = [.font: Self.font, .foregroundColor: ink, .paragraphStyle: style]
        let x = padding + glyphWidth + CGFloat(GitBadgeLayout.glyphGap)
        let lineHeight = ceil(Self.font.ascender - Self.font.descender)
        let rect = NSRect(x: x, y: ((bounds.height - lineHeight) / 2).rounded(), width: max(bounds.width - x - padding + 1, 0),
                          height: lineHeight)
        (text as NSString).draw(with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                                attributes: attributes)
    }
}
