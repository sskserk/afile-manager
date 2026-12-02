import AppKit
import Quartz

/// Quick Look for the active pane's cursor row (research R7). The panel finds its controller
/// through the responder chain; the pane answers with the URL `currentItem` gives.
@MainActor
final class QuickLookSource: NSObject, @preconcurrency QLPreviewPanelDataSource {
    /// The item to preview now, or `nil` (the `..` row, a broken link).
    var currentItem: () -> URL? = { nil }

    static var isVisible: Bool {
        QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared().isVisible
    }

    /// Shows the panel, or hides it if it is showing (FR-018). The table stays key.
    func toggle() {
        if Self.isVisible {
            QLPreviewPanel.shared().orderOut(nil)
        } else if currentItem() != nil {
            QLPreviewPanel.shared().orderFront(nil)
        }
    }

    func close() {
        if Self.isVisible { QLPreviewPanel.shared().orderOut(nil) }
    }

    /// Follows the cursor while the panel is ours and showing.
    func cursorMoved() {
        guard Self.isVisible, QLPreviewPanel.shared().dataSource === self else { return }
        QLPreviewPanel.shared().reloadData()
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        currentItem() == nil ? 0 : 1
    }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        currentItem().map { $0 as NSURL }
    }
}
