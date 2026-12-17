import AppKit
import BrowserCore
import UniformTypeIdentifiers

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

    /// 030 follow-up (FR-113): the app's own type for a server tab's dragged item: its internal `x-afm-sftp://` URL.
    /// Only this app's panes read it; it carries no `sftp://` address and no secret.
    nonisolated static let remoteItemType = NSPasteboard.PasteboardType("com.afilemanager.remote-item")

    /// 050 FR-026: the app's own type for an open archive's dragged item: its internal `x-afm-archive` URL. Only
    /// this app's panes read it (to extract as F5 does); other apps see the file promise.
    nonisolated static let archiveItemType = NSPasteboard.PasteboardType("com.afilemanager.archive-item")

    /// The types a pane's list and the tab strip accept: files, this app's server items and archive items.
    static let droppedTypes: [NSPasteboard.PasteboardType] = [.fileURL, remoteItemType, archiveItemType]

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
    /// 030 follow-up: items of a server tab of this app (their internal URLs), when the drag started there.
    let remoteItems: [URL]
    /// 050 FR-026: items of an open archive of this app (their internal URLs), when the drag started there.
    let archiveItems: [URL]

    init(_ info: NSDraggingInfo) {
        let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                                                       options: [.urlReadingFileURLsOnly: true]) as? [URL]
        items = urls ?? []
        // Our own lists ask AppKit not to narrow their Copy + Move mask by the held keys
        // (`PaneTableView.ignoreModifierKeys`); the keys are judged by `DropRules` instead.
        let mask = info.draggingSourceOperationMask
        offer = DragOffer(copy: mask.contains(.copy), move: mask.contains(.move) || mask.contains(.generic))
        // 039: a drag out of a ribbon counts as one out of its pane's list.
        sourceTable = info.draggingSource as? PaneTableView ?? (info.draggingSource as? RibbonStripView)?.sourceTable
        remoteItems = (info.draggingPasteboard.pasteboardItems ?? []).compactMap {
            $0.string(forType: DragSupport.remoteItemType).flatMap(URL.init(string:))
        }.filter(RemoteURL.isRemote)
        archiveItems = (info.draggingPasteboard.pasteboardItems ?? []).compactMap {
            $0.string(forType: DragSupport.archiveItemType).flatMap(URL.init(string:))
        }.filter(ArchiveURL.isArchive)
    }
}

/// 030 follow-up (FR-109, research R27): a server tab's dragged item. Other apps see a file promise (the file is
/// downloaded when they ask for it); this app's panes read the private type with the item's internal URL instead.
final class RemoteFilePromise: NSFilePromiseProvider {
    let remoteURL: URL

    init(entry: Entry, delegate: NSFilePromiseProviderDelegate) {
        remoteURL = entry.url
        super.init()
        let type: UTType = entry.kind.isFolderLike ? .folder
            : (UTType(filenameExtension: (entry.name as NSString).pathExtension) ?? .data)
        fileType = type.identifier
        self.delegate = delegate
        userInfo = entry
    }

    override func writableTypes(for pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType] {
        super.writableTypes(for: pasteboard) + [DragSupport.remoteItemType]
    }

    override func writingOptions(forType type: NSPasteboard.PasteboardType,
                                 pasteboard: NSPasteboard) -> NSPasteboard.WritingOptions {
        type == DragSupport.remoteItemType ? [] : super.writingOptions(forType: type, pasteboard: pasteboard)
    }

    override func pasteboardPropertyList(forType type: NSPasteboard.PasteboardType) -> Any? {
        if type == DragSupport.remoteItemType { return remoteURL.absoluteString }
        return super.pasteboardPropertyList(forType: type)
    }
}

/// 050 FR-026: an open archive's dragged item. Other apps (Finder, the Desktop, Mail…) see a file promise: nothing is
/// extracted until they ask for the file at the drop, and then straight into the folder they name. This app's panes
/// read the private type with the item's internal URL instead and extract as F5 does.
final class ArchiveFilePromise: NSFilePromiseProvider {
    let archiveURL: URL

    init(entry: Entry, delegate: NSFilePromiseProviderDelegate) {
        archiveURL = entry.url
        super.init()
        let type: UTType = entry.kind.isFolderLike ? .folder
            : (UTType(filenameExtension: (entry.name as NSString).pathExtension) ?? .data)
        fileType = type.conforms(to: .data) || type.conforms(to: .directory) ? type.identifier : UTType.data.identifier
        self.delegate = delegate
        userInfo = entry
    }

    override func writableTypes(for pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType] {
        super.writableTypes(for: pasteboard) + [DragSupport.archiveItemType]
    }

    override func writingOptions(forType type: NSPasteboard.PasteboardType,
                                 pasteboard: NSPasteboard) -> NSPasteboard.WritingOptions {
        type == DragSupport.archiveItemType ? [] : super.writingOptions(forType: type, pasteboard: pasteboard)
    }

    override func pasteboardPropertyList(forType type: NSPasteboard.PasteboardType) -> Any? {
        if type == DragSupport.archiveItemType { return archiveURL.absoluteString }
        return super.pasteboardPropertyList(forType: type)
    }
}
