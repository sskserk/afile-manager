import AppKit
import BrowserCore

/// Column identifiers, in display order (FR-008).
enum ColumnID: String, CaseIterable {
    case name, ext, size, modified
    /// 029: a found item's folder, relative to the search root; shown only on Found tabs, not sortable.
    case folder
    /// 030: a server item's rights (`rwxr-xr-x`); shown only on remote tabs, not sortable.
    case rights

    var identifier: NSUserInterfaceItemIdentifier { NSUserInterfaceItemIdentifier(rawValue) }

    var title: String {
        switch self {
        case .name: L10n.tr("panel.row.name")
        case .ext: L10n.tr("cells.ext")
        case .size: L10n.tr("panel.row.size")
        case .modified: L10n.tr("panel.row.modified")
        case .folder: FindText.folderColumn
        case .rights: RemoteText.rightsColumn
        }
    }

    /// The four columns every folder listing has (the Folder column is added on its own).
    static let listColumns: [ColumnID] = [.name, .ext, .size, .modified]

    var sortColumn: SortColumn {
        switch self {
        case .name, .folder, .rights: .name
        case .ext: .ext
        case .size: .size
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
                     in table: NSTableView) -> NSTableCellView {
        let cell = (table.makeView(withIdentifier: column.identifier, owner: nil) as? EntryCellView)
            ?? make(column)
        fill(cell, column: column, row: row, marked: marked, showingExtensions: showingExtensions)
        return cell
    }

    private static func make(_ column: ColumnID) -> EntryCellView {
        let cell = EntryCellView()
        cell.isNameColumn = column == .name
        cell.isAttributeColumn = column == .size || column == .modified || column == .folder || column == .rights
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
        case .ext, .size, .modified, .folder, .rights:
            if column == .folder { text.lineBreakMode = .byTruncatingHead }
            if column == .rights { text.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular) }
            if column == .size || column == .modified {
                text.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
            }
            text.alignment = column == .size ? .right : .left
            NSLayoutConstraint.activate([
                text.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
                text.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2),
                text.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
        }
        return cell
    }

    private static func fill(_ cell: EntryCellView, column: ColumnID, row: Row, marked: Bool,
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
        case (.ext, .entry(let entry)):
            text.stringValue = entry.ext
        case (.size, .entry(let entry)):
            text.stringValue = SizeText.string(for: entry)
        case (.modified, .entry(let entry)):
            // 030: an older server date is known only to the day and shows without a time.
            text.stringValue = DateText.string(entry.modified, precision: entry.modifiedPrecision)
        case (.rights, .entry(let entry)):
            text.stringValue = entry.remoteRights ?? ""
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
    /// Size and Modified: drawn in a quieter colour so names stand out (user request, 2026-12-02).
    var isAttributeColumn = false
    var marked = false
    var dimmed = false
    var broken = false

    /// The light blue used on the cursor row's accent highlight.
    private static let markedOnHighlight = NSColor(srgbRed: 0.80, green: 0.90, blue: 1, alpha: 1)

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { applyStyle() }
    }

    func applyStyle() {
        guard let text = textField else { return }
        let onHighlight = backgroundStyle == .emphasized
        if marked {
            text.textColor = onHighlight ? Self.markedOnHighlight : .systemBlue
        } else if broken {
            text.textColor = .systemRed
        } else {
            if isAttributeColumn {
                text.textColor = onHighlight
                    ? NSColor.alternateSelectedControlTextColor.withAlphaComponent(0.75)
                    : (dimmed ? .tertiaryLabelColor : .secondaryLabelColor)
            } else {
                text.textColor = dimmed ? .secondaryLabelColor : .labelColor
            }
        }
        if isNameColumn {
            text.font = .systemFont(ofSize: NSFont.systemFontSize, weight: marked ? .semibold : .regular)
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

    override func drawBackground(in dirtyRect: NSRect) {
        super.drawBackground(in: dirtyRect)
        guard marked, !isSelected else { return }
        // Light blue tint for selected rows.
        NSColor.systemBlue.withAlphaComponent(0.16).setFill()
        bounds.fill()
    }
}
