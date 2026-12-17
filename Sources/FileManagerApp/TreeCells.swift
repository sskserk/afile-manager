import AppKit
import BrowserCore

// 035: a tree row's Name cell (FR-009, FR-010): the guide lines, the icon at its level, the name and, on a folder
// row, its item count. The lines come from BrowserCore (`TreeGuideLayout`); this view only strokes them.

/// Draws one row's guide lines across the whole cell, 1 px in the separator colour (follows dark mode).
@MainActor
final class TreeGuidesView: NSView {
    var guides = TreeGuides() {
        didSet { if guides != oldValue { needsDisplay = true } }
    }
    var iconSide: CGFloat = 16 {
        didSet { if iconSide != oldValue { needsDisplay = true } }
    }

    override var isFlipped: Bool { true }

    /// The segments for the current height (tests read them).
    var lines: [GuideLine] {
        TreeGuideLayout.lines(guides, rowHeight: Double(bounds.height), iconSide: Double(iconSide))
    }

    override func draw(_ dirtyRect: NSRect) {
        let lines = self.lines
        guard !lines.isEmpty else { return }
        let path = NSBezierPath()
        path.lineWidth = 1
        // Half a point off the grid so a 1 pt line covers whole pixels; ends stay on the row's edges so the lines of
        // two rows meet.
        for line in lines {
            if line.isVertical {
                let x = CGFloat(line.x1).rounded(.down) + 0.5
                path.move(to: NSPoint(x: x, y: CGFloat(line.y1)))
                path.line(to: NSPoint(x: x, y: CGFloat(line.y2)))
            } else {
                let y = CGFloat(line.y1).rounded(.down) + 0.5
                path.move(to: NSPoint(x: CGFloat(line.x1).rounded(.down) + 0.5, y: y))
                path.line(to: NSPoint(x: CGFloat(line.x2), y: y))
            }
        }
        NSColor.separatorColor.setStroke()
        path.stroke()
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// The item counts of closed folders, read lazily for the rows on screen (FR-025, research R6): one directory listing
/// off the main thread, cached by path and the folder's modification date; requests for one key are shared.
@MainActor
final class FolderCountLoader {
    static let shared = FolderCountLoader()

    struct Counts: Sendable, Equatable {
        /// Every entry, hidden ones included.
        let all: Int
        /// The entries shown while hidden files are hidden.
        let visible: Int
    }

    private var cache = LRUCache<String, Counts?>(limit: 2_000)
    private var waiting: [String: [(Counts?) -> Void]] = [:]
    private let queue = DispatchQueue(label: "afm.folder-counts", qos: .utility)
    /// Reads started (tests).
    private(set) var readsStarted = 0

    static func key(_ entry: Entry) -> String {
        FolderTree.key(entry.url) + "|" + String(entry.modified?.timeIntervalSinceReferenceDate ?? 0)
    }

    /// A count already read (nil: not yet; `.some(nil)`: the folder can't be read).
    func cached(_ entry: Entry) -> Counts?? {
        cache.peek(Self.key(entry))
    }

    /// Reads `entry`'s count when not cached; `done` runs on the main actor.
    func request(_ entry: Entry, done: @escaping @MainActor (Counts?) -> Void) {
        let key = Self.key(entry)
        if let known = cache.value(for: key) { return done(known) }
        if waiting[key] != nil {
            waiting[key]?.append(done)
            return
        }
        waiting[key] = [done]
        readsStarted += 1
        let url = entry.url
        queue.async {
            let counts = Self.read(url)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.cache.set(counts, for: key)
                    let callbacks = self.waiting.removeValue(forKey: key) ?? []
                    for callback in callbacks { callback(counts) }
                }
            }
        }
    }

    /// One listing of the folder's names with their hidden flag; never a file's contents.
    nonisolated static func read(_ url: URL) -> Counts? {
        guard let items = try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isHiddenKey],
                                                                       options: []) else { return nil }
        let hidden = items.count { item in
            item.lastPathComponent.hasPrefix(".") || ((try? item.resourceValues(forKeys: [.isHiddenKey]))?.isHidden ?? false)
        }
        return Counts(all: items.count, visible: items.count - hidden)
    }

    func removeAll() {
        cache.removeAll()
    }

    /// 052 FR-005: drops the counts of folders whose path matches (a closed tab's tree).
    func drop(where matches: (String) -> Bool) {
        cache.removeAll { key in matches(String(key[..<(key.lastIndex(of: "|") ?? key.endIndex)])) }
    }

    /// How many folders' counts are cached (tests).
    var cachedCount: Int { cache.count }
}

extension EntryCells {
    static let treeNameID = NSUserInterfaceItemIdentifier("name.tree")
    static let treeThumbnailNameID = NSUserInterfaceItemIdentifier("name.tree.thumbnails")

    /// A tree row's Name cell (16 pt icon, or 033's 40 pt square with the second line when thumbnails are shown).
    static func treeView(row: Row, info: TreeRowInfo?, marked: Bool, showingExtensions: Bool, thumbnails: Bool,
                         showHidden: Bool, in table: NSTableView) -> NSTableCellView {
        let id = thumbnails ? treeThumbnailNameID : treeNameID
        let cell = (table.makeView(withIdentifier: id, owner: nil) as? EntryCellView) ?? makeTreeName(thumbnails: thumbnails)
        fill(cell, column: .name, row: row, marked: marked, showingExtensions: showingExtensions)
        if thumbnails { fillThumbnail(cell, row: row, scale: table.window?.backingScaleFactor ?? 2) }
        let depth = info?.depth ?? 0
        let side: CGFloat = thumbnails ? CGFloat(ThumbnailRules.previewSide) : 16
        cell.guidesView?.guides = info?.guides ?? TreeGuides()
        cell.guidesView?.iconSide = side
        cell.iconLeading?.constant = CGFloat(TreeGuideLayout.iconX(depth: depth))
        fillDisclosure(cell, info: info)
        fillCount(cell, row: row, info: info, showHidden: showHidden)
        cell.applyStyle()
        return cell
    }

    static let closedArrow = arrow("chevron.right")
    static let openArrow = arrow("chevron.down")

    private static func arrow(_ name: String) -> NSImage? {
        let config = NSImage.SymbolConfiguration(pointSize: 9, weight: .semibold)
        return NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(config)
    }

    /// FR-D01, FR-D02: › or ⌄ right of the row's line on a row that can open; the click zone is the row's own slot.
    private static func fillDisclosure(_ cell: EntryCellView, info: TreeRowInfo?) {
        guard let info, info.canOpen, info.depth >= 0 else {
            cell.disclosureView?.isHidden = true
            cell.disclosureZone = nil
            return
        }
        cell.disclosureView?.image = info.isOpen ? openArrow : closedArrow
        cell.disclosureView?.isHidden = false
        cell.disclosureLeading?.constant = CGFloat(TreeGuideLayout.disclosureX(depth: info.depth))
        let zone = TreeGuideLayout.disclosureZone(depth: info.depth)
        cell.disclosureZone = CGFloat(zone.lowerBound)...CGFloat(zone.upperBound)
    }

    /// The accessibility label of a tree row: 001's phrase, then expanded / collapsed and the count for a folder.
    static func treeLabel(_ row: Row, info: TreeRowInfo?, marked: Bool, count: String?) -> String {
        var label = AccessibilityText.row(row, selected: marked)
        guard let info, info.canOpen else { return label }
        label = info.isOpen ? TreeText.expanded(label) : TreeText.collapsed(label)
        if let count, !count.isEmpty { label += L10n.tr("list.separator") + count }
        return label
    }

    private static func fillCount(_ cell: EntryCellView, row: Row, info: TreeRowInfo?, showHidden: Bool) {
        cell.countKey = nil
        cell.countField?.stringValue = ""
        let marked = cell.marked
        func show(_ text: String) {
            cell.countField?.stringValue = text
            cell.setAccessibilityLabel(treeLabel(row, info: info, marked: marked, count: text))
        }
        cell.setAccessibilityLabel(treeLabel(row, info: info, marked: marked, count: nil))
        guard let info, info.canOpen, let entry = row.entry else { return }
        if let count = info.count { return show(TreeText.items(count)) }
        let loader = FolderCountLoader.shared
        let key = FolderCountLoader.key(entry)
        cell.countKey = key
        func text(_ counts: FolderCountLoader.Counts?) -> String {
            counts.map { TreeText.items(showHidden ? $0.all : $0.visible) } ?? ""
        }
        if case .some(let counts) = loader.cached(entry) { return show(text(counts)) }
        loader.request(entry) { [weak cell] counts in
            guard let cell, cell.countKey == key else { return }
            cell.countField?.stringValue = text(counts)
            cell.setAccessibilityLabel(treeLabel(row, info: info, marked: marked, count: text(counts)))
        }
    }

    private static func makeTreeName(thumbnails: Bool) -> EntryCellView {
        let cell = EntryCellView()
        cell.isNameColumn = true
        cell.identifier = thumbnails ? treeThumbnailNameID : treeNameID
        let guides = TreeGuidesView()
        guides.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(guides)
        cell.guidesView = guides
        let side: CGFloat = thumbnails ? CGFloat(ThumbnailRules.previewSide) : 16
        let image = NSImageView()
        image.translatesAutoresizingMaskIntoConstraints = false
        image.imageScaling = thumbnails ? .scaleProportionallyUpOrDown : .scaleProportionallyDown
        image.imageAlignment = .alignCenter
        cell.addSubview(image)
        cell.imageView = image
        let arrow = NSImageView()
        arrow.translatesAutoresizingMaskIntoConstraints = false
        arrow.imageScaling = .scaleNone
        arrow.contentTintColor = .secondaryLabelColor
        arrow.isHidden = true
        arrow.setAccessibilityElement(false)
        cell.addSubview(arrow)
        cell.disclosureView = arrow
        let arrowLeading = arrow.leadingAnchor.constraint(equalTo: cell.leadingAnchor)
        cell.disclosureLeading = arrowLeading
        let text = NSTextField(labelWithString: "")
        let count = NSTextField(labelWithString: "")
        for field in [text, count] {
            field.translatesAutoresizingMaskIntoConstraints = false
            field.lineBreakMode = .byTruncatingTail
            field.cell?.truncatesLastVisibleLine = true
            cell.addSubview(field)
        }
        text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        count.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        count.alignment = .right
        count.setContentHuggingPriority(.required, for: .horizontal)
        count.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        count.setAccessibilityElement(false)
        cell.textField = text
        cell.countField = count
        let leading = image.leadingAnchor.constraint(equalTo: cell.leadingAnchor)
        cell.iconLeading = leading
        NSLayoutConstraint.activate([
            guides.leadingAnchor.constraint(equalTo: cell.leadingAnchor),
            guides.trailingAnchor.constraint(equalTo: cell.trailingAnchor),
            guides.topAnchor.constraint(equalTo: cell.topAnchor),
            guides.bottomAnchor.constraint(equalTo: cell.bottomAnchor),
            leading,
            arrowLeading,
            arrow.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            arrow.widthAnchor.constraint(equalToConstant: CGFloat(TreeGuideLayout.disclosureSide)),
            arrow.heightAnchor.constraint(equalToConstant: CGFloat(TreeGuideLayout.disclosureSide)),
            image.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            image.widthAnchor.constraint(equalToConstant: side),
            image.heightAnchor.constraint(equalToConstant: side),
            text.leadingAnchor.constraint(equalTo: image.trailingAnchor, constant: thumbnails ? 6 : 4),
            text.trailingAnchor.constraint(lessThanOrEqualTo: count.leadingAnchor, constant: -6),
            count.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
            count.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        if thumbnails {
            let detail = NSTextField(labelWithString: "")
            detail.translatesAutoresizingMaskIntoConstraints = false
            detail.lineBreakMode = .byTruncatingTail
            detail.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            detail.setAccessibilityElement(false)
            detail.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            cell.addSubview(detail)
            cell.detailField = detail
            NSLayoutConstraint.activate([
                detail.leadingAnchor.constraint(equalTo: text.leadingAnchor),
                detail.trailingAnchor.constraint(lessThanOrEqualTo: count.leadingAnchor, constant: -6),
                detail.topAnchor.constraint(equalTo: text.bottomAnchor, constant: 1),
            ])
            cell.singleLine = [text.centerYAnchor.constraint(equalTo: cell.centerYAnchor)]
            cell.twoLines = [text.bottomAnchor.constraint(equalTo: cell.centerYAnchor, constant: 2)]
            NSLayoutConstraint.activate(cell.singleLine)
        } else {
            text.centerYAnchor.constraint(equalTo: cell.centerYAnchor).isActive = true
        }
        return cell
    }
}
