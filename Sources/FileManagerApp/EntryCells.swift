import AppKit
import BrowserCore

/// Column identifiers, in display order (FR-008).
enum ColumnID: String, CaseIterable {
    case name, ext, size, modified
    /// 029: a found item's folder, relative to the search root; shown only on Found tabs, not sortable.
    case folder
    /// 030: a server item's rights (`rwxr-xr-x`); shown only on remote tabs, not sortable.
    case rights
    /// 050 FR-002: an archive entry's compressed size; shown only inside archives that record it, sorts by size.
    case packed

    var identifier: NSUserInterfaceItemIdentifier { NSUserInterfaceItemIdentifier(rawValue) }

    var title: String {
        switch self {
        case .name: L10n.tr("panel.row.name")
        case .ext: L10n.tr("cells.ext")
        case .size: L10n.tr("panel.row.size")
        case .modified: L10n.tr("panel.row.modified")
        case .folder: FindText.folderColumn
        case .rights: RemoteText.rightsColumn
        case .packed: ArchiveText.compressedColumn
        }
    }

    /// The four columns every folder listing has (the Folder column is added on its own).
    static let listColumns: [ColumnID] = [.name, .ext, .size, .modified]

    var sortColumn: SortColumn {
        switch self {
        case .name, .folder, .rights: .name
        case .ext: .ext
        case .size, .packed: .size
        case .modified: .modified
        }
    }

    init(_ column: SortColumn) {
        switch column {
        case .name: self = .name
        case .ext: self = .ext
        case .size: self = .size
        case .modified: self = .modified
        }
    }
}

/// Builds and fills reusable cell views (view-based table, research.md R4).
@MainActor
enum EntryCells {
    /// `showingExtensions` (025): the Name column shows the full file name instead of the name
    /// without its extension; the Ext column is the same either way.
    static func view(for column: ColumnID, row: Row, marked: Bool, showingExtensions: Bool = false,
                     thumbnails: Bool = false, in table: NSTableView) -> NSTableCellView {
        // 033: a thumbnail row's Name cell is its own kind (40 pt square, two lines).
        if thumbnails, column == .name {
            let cell = (table.makeView(withIdentifier: thumbnailNameID, owner: nil) as? EntryCellView) ?? makeThumbnailName()
            fill(cell, column: column, row: row, marked: marked, showingExtensions: showingExtensions)
            fillThumbnail(cell, row: row, scale: table.window?.backingScaleFactor ?? 2)
            return cell
        }
        let cell = (table.makeView(withIdentifier: column.identifier, owner: nil) as? EntryCellView)
            ?? make(column)
        fill(cell, column: column, row: row, marked: marked, showingExtensions: showingExtensions)
        return cell
    }

    // MARK: 033 thumbnail rows

    static let thumbnailNameID = NSUserInterfaceItemIdentifier("name.thumbnails")

    /// The Name cell of a thumbnail row: the 40 pt square, the name, and the second line under it. The two-line
    /// layout is chosen when the cell is filled (from the file's type), so nothing moves when the details arrive.
    private static func makeThumbnailName() -> EntryCellView {
        let cell = EntryCellView()
        cell.isNameColumn = true
        cell.identifier = thumbnailNameID
        let side = CGFloat(ThumbnailRules.previewSide)
        let image = NSImageView()
        image.translatesAutoresizingMaskIntoConstraints = false
        image.imageScaling = .scaleProportionallyUpOrDown
        image.imageAlignment = .alignCenter
        let text = NSTextField(labelWithString: "")
        let detail = NSTextField(labelWithString: "")
        for field in [text, detail] {
            field.translatesAutoresizingMaskIntoConstraints = false
            field.lineBreakMode = .byTruncatingTail
            field.cell?.truncatesLastVisibleLine = true
            field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            cell.addSubview(field)
        }
        detail.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        detail.setAccessibilityElement(false)
        cell.addSubview(image)
        cell.imageView = image
        cell.textField = text
        cell.detailField = detail
        NSLayoutConstraint.activate([
            image.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
            image.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            image.widthAnchor.constraint(equalToConstant: side),
            image.heightAnchor.constraint(equalToConstant: side),
            text.leadingAnchor.constraint(equalTo: image.trailingAnchor, constant: 6),
            text.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2),
            detail.leadingAnchor.constraint(equalTo: text.leadingAnchor),
            detail.trailingAnchor.constraint(equalTo: text.trailingAnchor),
            detail.topAnchor.constraint(equalTo: text.bottomAnchor, constant: 1),
        ])
        cell.singleLine = [text.centerYAnchor.constraint(equalTo: cell.centerYAnchor)]
        cell.twoLines = [text.bottomAnchor.constraint(equalTo: cell.centerYAnchor, constant: 2)]
        NSLayoutConstraint.activate(cell.singleLine)
        return cell
    }

    /// The square and the second line: the icon (at 40 pt) at once, the preview and the details when they arrive;
    /// the request is for this row only and is cancelled when the cell shows something else (FR-005, FR-009).
    static func fillThumbnail(_ cell: EntryCellView, row: Row, scale: CGFloat) {
        let loader = ThumbnailLoader.shared
        if let ticket = cell.thumbnailTicket { loader.cancel(ticket) }
        cell.thumbnailTicket = nil
        cell.thumbnailKey = nil
        cell.detailField?.stringValue = ""
        let side = CGFloat(ThumbnailRules.previewSide)
        let baseLabel = cell.accessibilityLabel()
        guard let entry = row.entry else {
            cell.imageView?.image = IconProvider.shared.parentIcon(side: side)
            cell.setLines(two: false)
            return
        }
        cell.imageView?.image = IconProvider.shared.icon(for: entry, side: side)
        guard ThumbnailRules.content(for: row) == .preview else {
            cell.setLines(two: false)
            return
        }
        let key = ThumbnailKey(entry: entry)
        cell.thumbnailKey = key
        cell.setLines(two: ThumbnailLoader.detailKind(of: entry.url) != .none)
        if let image = loader.cachedPreview(key) { cell.imageView?.image = image }
        func show(_ detail: ThumbnailDetail) {
            let text = ThumbnailText.detail(detail)
            cell.detailField?.stringValue = text
            if let baseLabel { cell.setAccessibilityLabel(baseLabel + ", " + text) }
        }
        if case .some(.some(let detail)) = loader.cachedDetail(key) { show(detail) }
        cell.thumbnailTicket = loader.request(entry, scale: scale, onPreview: { [weak cell] image in
            guard let cell, cell.thumbnailKey == key else { return }
            cell.imageView?.image = image
        }, onDetail: { [weak cell] detail in
            guard let cell, cell.thumbnailKey == key else { return }
            let text = ThumbnailText.detail(detail)
            cell.detailField?.stringValue = text
            if let baseLabel { cell.setAccessibilityLabel(baseLabel + ", " + text) }
        })
    }

    /// 033: the row went away (scrolled past) or the list left thumbnail mode: its request stops.
    static func cancelThumbnail(in cell: NSView?) {
        guard let cell = cell as? EntryCellView, let ticket = cell.thumbnailTicket else { return }
        ThumbnailLoader.shared.cancel(ticket)
        cell.thumbnailTicket = nil
    }

    private static func make(_ column: ColumnID) -> EntryCellView {
        let cell = EntryCellView()
        cell.isNameColumn = column == .name
        cell.isAttributeColumn = column == .size || column == .modified || column == .folder || column == .rights
            || column == .packed
        cell.identifier = column.identifier
        let text = NSTextField(labelWithString: "")
        text.translatesAutoresizingMaskIntoConstraints = false
        text.lineBreakMode = .byTruncatingTail
        text.cell?.truncatesLastVisibleLine = true
        text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        cell.addSubview(text)
        cell.textField = text

        switch column {
        case .name:
            let image = NSImageView()
            image.translatesAutoresizingMaskIntoConstraints = false
            image.imageScaling = .scaleProportionallyDown
            cell.addSubview(image)
            cell.imageView = image
            NSLayoutConstraint.activate([
                image.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
                image.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                image.widthAnchor.constraint(equalToConstant: 16),
                image.heightAnchor.constraint(equalToConstant: 16),
                text.leadingAnchor.constraint(equalTo: image.trailingAnchor, constant: 4),
                text.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2),
                text.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
        case .ext, .size, .modified, .folder, .rights, .packed:
            if column == .folder { text.lineBreakMode = .byTruncatingHead }
            if column == .rights { text.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular) }
            if column == .size || column == .modified || column == .packed {
                text.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
            }
            text.alignment = column == .size || column == .packed ? .right : .left
            NSLayoutConstraint.activate([
                text.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
                text.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2),
                text.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
        }
        return cell
    }

    static func fill(_ cell: EntryCellView, column: ColumnID, row: Row, marked: Bool,
                     showingExtensions: Bool) {
        guard let text = cell.textField else { return }
        let entry = row.entry
        let dimmed = entry?.isHidden ?? false
        cell.dimmed = dimmed
        cell.broken = entry?.kind == .brokenLink && column == .name
        cell.marked = marked
        cell.imageView?.alphaValue = dimmed ? 0.6 : 1
        cell.toolTip = nil
        defer { cell.applyStyle() }

        switch (column, row) {
        case (.name, .parent):
            text.stringValue = ".."
            cell.imageView?.image = IconProvider.shared.parentIcon()
            cell.setAccessibilityLabel(AccessibilityText.row(row))
        case (.name, .entry(let entry)):
            text.stringValue = NameRules.visibleName(of: entry, showingExtensions: showingExtensions)
            cell.imageView?.image = IconProvider.shared.icon(for: entry)
            cell.toolTip = entry.kind == .brokenLink ? L10n.tr("cells.brokenLinkTooltip", entry.name)
                : entry.isOnlineOnly ? CloudText.onlineOnlyTooltip(entry.name) : entry.name
            cell.setAccessibilityLabel(AccessibilityText.row(row, selected: marked))
            // 050 FR-081: a protected entry carries a lock.
            if entry.isProtected, let lock = NSImage(systemSymbolName: "lock.fill", accessibilityDescription: ArchiveText.lockLabel) {
                let attachment = NSTextAttachment()
                attachment.image = lock
                let line = NSMutableAttributedString(string: text.stringValue + " ")
                line.append(NSAttributedString(attachment: attachment))
                text.attributedStringValue = line
                cell.setAccessibilityLabel(AccessibilityText.row(row, selected: marked) + ", " + ArchiveText.lockLabel)
            }
        case (.ext, .entry(let entry)):
            text.stringValue = entry.ext
        case (.size, .entry(let entry)):
            text.stringValue = SizeText.string(for: entry)
        case (.modified, .entry(let entry)):
            // 030: an older server date is known only to the day and shows without a time.
            text.stringValue = DateText.string(entry.modified, precision: entry.modifiedPrecision)
        case (.rights, .entry(let entry)):
            text.stringValue = entry.remoteRights ?? ""
        case (.packed, .entry(let entry)):
            text.stringValue = entry.packed.map { SizeText.string(bytes: $0) } ?? ""
        case (.folder, .entry(let entry)):
            // A found entry's identity is its relative folder plus its name (029).
            text.stringValue = entry.identity == entry.name ? "" : String(entry.identity.dropLast(entry.name.count))
        case (_, .parent):
            text.stringValue = ""
        }
    }
}

/// A list cell that draws the selected (marked) look (006 FR-009, contracts/selection-ui.md): blue
/// text and a semibold name; light blue on the cursor row's highlight, so both stay visible.
@MainActor
final class EntryCellView: NSTableCellView {
    var isNameColumn = false
    /// 035: a tree row's guide lines, the icon's leading constraint (its level), the item count and its cache key.
    var guidesView: TreeGuidesView?
    var iconLeading: NSLayoutConstraint?
    var countField: NSTextField?
    var countKey: String?
    /// 035 FR-D01: the disclosure arrow, its leading constraint, and the slot a click toggles (cell coordinates;
    /// nil when the row can't open).
    var disclosureView: NSImageView?
    var disclosureLeading: NSLayoutConstraint?
    var disclosureZone: ClosedRange<CGFloat>?
    /// Size and Modified: drawn in a quieter colour so names stand out (user request, 2026-12-02).
    var isAttributeColumn = false
    var marked = false
    var dimmed = false
    var broken = false
    /// 033: a thumbnail row's second line, its pending request and the file it shows.
    var detailField: NSTextField?
    var thumbnailTicket: Int?
    var thumbnailKey: ThumbnailKey?
    var singleLine: [NSLayoutConstraint] = []
    var twoLines: [NSLayoutConstraint] = []

    /// 033: the name alone (centred), or the name over the second line.
    func setLines(two: Bool) {
        guard !singleLine.isEmpty else { return }
        if two {
            NSLayoutConstraint.deactivate(singleLine)
            NSLayoutConstraint.activate(twoLines)
        } else {
            NSLayoutConstraint.deactivate(twoLines)
            NSLayoutConstraint.activate(singleLine)
        }
        detailField?.isHidden = !two
    }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { applyStyle() }
    }

    /// 043: colours from the theme (macOS's own under System Light / Dark), font from the theme (retro: monospaced).
    func applyStyle() {
        guard let text = textField else { return }
        let onHighlight = backgroundStyle == .emphasized
        if marked {
            text.textColor = onHighlight ? Theme.markedOnCursor : Theme.marked
        } else if broken {
            text.textColor = .systemRed
        } else {
            if isAttributeColumn {
                text.textColor = onHighlight ? Theme.cursorSecondary : (dimmed ? Theme.listTertiary : Theme.listSecondary)
            } else {
                text.textColor = onHighlight ? Theme.cursorText : (dimmed ? Theme.listSecondary : Theme.listText)
            }
        }
        if isNameColumn {
            text.font = Theme.listFont(size: NSFont.systemFontSize, weight: marked ? .semibold : .regular,
                                       for: effectiveAppearance)
        }
        // 035: the item count is quiet too.
        if let count = countField {
            count.textColor = onHighlight ? Theme.cursorSecondary : (dimmed ? Theme.listTertiary : Theme.listSecondary)
        }
        // 033: the second line is quieter than the name, like the attribute columns.
        if let detail = detailField {
            detail.textColor = onHighlight ? Theme.cursorSecondary : (dimmed ? Theme.listTertiary : Theme.listSecondary)
        }
    }
}

/// Row view that gives VoiceOver one phrase per row (contracts/accessibility.md) and tints selected
/// (marked) rows (006).
@MainActor
final class EntryRowView: NSTableRowView {
    static let identifier = NSUserInterfaceItemIdentifier("row")

    var marked = false {
        didSet { if marked != oldValue { needsDisplay = true } }
    }

    /// 001 FR-C01: the list's pane has the keyboard (else no cursor bar is drawn).
    private var showsCursor: Bool { (superview as? PaneTableView)?.showsCursor ?? true }

    /// Whether this row draws the cursor bar.
    var drawsCursor: Bool { isSelected && showsCursor }

    override func drawSelection(in dirtyRect: NSRect) {
        guard showsCursor else { return }
        // 043: the theme's cursor bar; macOS's own under System Light / Dark.
        guard let cursor = Theme.cursor(for: effectiveAppearance) else { return super.drawSelection(in: dirtyRect) }
        cursor.setFill()
        bounds.fill()
    }

    override func drawBackground(in dirtyRect: NSRect) {
        if Theme.colors(for: effectiveAppearance) != nil, let table = superview as? NSTableView {
            // 043: the theme's zebra rows (036), in place of macOS's alternating colours.
            let row = table.row(for: self)
            (row >= 0 && row % 2 == 1 ? Theme.listZebra : Theme.listBackground).setFill()
            bounds.fill()
        } else {
            super.drawBackground(in: dirtyRect)
        }
        guard marked, !drawsCursor else { return }
        // A tint for selected rows.
        Theme.markedTint.setFill()
        bounds.fill()
    }
}
