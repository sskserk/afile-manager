import AppKit
import BrowserCore

/// AppKit side of drag and drop (005 research R3, R4): what a dragged row puts on the pasteboard,
/// what a drag over the window carries, and which keys are held. The decisions are in
/// `BrowserCore.DropRules`.
@MainActor
enum DragSupport {
    /// The pasteboard content for a dragged item: its file URL, set as a string (FileManager:
    /// a property-list value is unreadable to AppKit), and no path text (FileManager issue #28:
    /// browser upload fields read a text item as text, not as a file).
    static func pasteboardItem(for url: URL) -> NSPasteboardItem {
        let item = NSPasteboardItem()
        item.setString(url.absoluteString, forType: .fileURL)
        return item
    }

    /// The keys held right now; AppKit sends a new drag update when they change (FR-010).
    static var currentModifiers: DragModifiers {
        let flags = NSEvent.modifierFlags
        return DragModifiers(option: flags.contains(.option), command: flags.contains(.command),
                             shift: flags.contains(.shift))
    }
}

/// What a drag over the window carries (data-model.md app side).
@MainActor
struct DragPayload {
    /// File URLs only: text, web links and file promises read as none (FR-018).
    let items: [URL]
    /// What the dragging source allows (007): Copy, and Move (`.move`, or `.generic`, which is
    /// what macOS leaves of a mask while ⌘ is held).
    let offer: DragOffer
    /// The list the drag started in, when it is one of this app's panes.
    let sourceTable: PaneTableView?

    init(_ info: NSDraggingInfo) {
        let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                                                       options: [.urlReadingFileURLsOnly: true]) as? [URL]
        items = urls ?? []
        // Our own lists ask AppKit not to narrow their Copy + Move mask by the held keys
        // (`PaneTableView.ignoreModifierKeys`); the keys are judged by `DropRules` instead.
        let mask = info.draggingSourceOperationMask
        offer = DragOffer(copy: mask.contains(.copy), move: mask.contains(.move) || mask.contains(.generic))
        sourceTable = info.draggingSource as? PaneTableView
    }
}
