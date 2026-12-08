import AppKit
@testable import FileManagerApp

/// 038 (SC-001): walks a view tree and lists what the user can point at without getting a tooltip: every control
/// (buttons of every kind, pop-ups, segmented controls, steppers, sliders, date pickers, editable fields) and the
/// app's custom clickable views. Hidden views are skipped (nothing to point at), and so are list rows and cells
/// (spec FR-005: a table's subtree) and scroll bars.
@MainActor
enum TooltipAudit {
    /// The app's own clickable views and meaningful marks that are not `NSControl`s (some are private classes).
    static let customClickable: Set<String> = [
        "TabItemView", "FavoriteChipView", "StarButtonView", "FavoriteToggleView", "FolderFieldView", "TerminalDivider",
        "GitBadgeView",
        // 039: the ribbon's picture and its row of tiles.
        "RibbonCanvas", "RibbonStripView",
    ]

    /// "NSButton “Copy”"-style descriptions of the views without a tooltip; a tooltip that is a raw `tip.*` key counts
    /// as none.
    static func missing(in root: NSView?) -> [String] {
        guard let root else { return [] }
        var found: [String] = []
        var stack = [root]
        while let view = stack.popLast() {
            if view.isHidden || view is NSTableView || view is NSScroller { continue }
            if needsTip(view), !hasTip(view) { found.append(describe(view)) }
            stack.append(contentsOf: view.subviews)
        }
        return found
    }

    /// How many views the walk checked (so a test can tell it looked at something).
    static func checked(in root: NSView?) -> Int {
        guard let root else { return 0 }
        var count = 0
        var stack = [root]
        while let view = stack.popLast() {
            if view.isHidden || view is NSTableView || view is NSScroller { continue }
            if needsTip(view) { count += 1 }
            stack.append(contentsOf: view.subviews)
        }
        return count
    }

    static func needsTip(_ view: NSView) -> Bool {
        if customClickable.contains(String(describing: type(of: view))) { return true }
        switch view {
        case let field as NSTextField: return field.isEditable
        case let image as NSImageView: return image.isEditable
        case is NSButton, is NSSegmentedControl, is NSSlider, is NSStepper, is NSDatePicker, is NSColorWell, is NSSwitch:
            return true
        default: return false
        }
    }

    static func hasTip(_ view: NSView) -> Bool {
        guard let tip = view.toolTip?.trimmingCharacters(in: .whitespacesAndNewlines), !tip.isEmpty else { return false }
        return !tip.hasPrefix("tip.")
    }

    static func describe(_ view: NSView) -> String {
        var text = String(describing: type(of: view))
        if let button = view as? NSButton, !button.title.isEmpty { text += " “\(button.title)”" }
        if let label = view.accessibilityLabel(), !label.isEmpty { text += " [\(label)]" }
        return text
    }
}
