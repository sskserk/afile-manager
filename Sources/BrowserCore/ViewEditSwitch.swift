import Darwin
import Foundation

/// The two ways the main window shows a file in place of the panes (009 viewer, 010 editor); F6
/// switches between them (011, Far Manager).
public enum FileViewMode: Sendable, Equatable {
    case viewer, editor

    /// The first word of the top line's status.
    public var label: String {
        switch self {
        case .viewer: L10n.tr("keys.view")
        case .editor: L10n.tr("keys.edit")
        }
    }

    /// What VoiceOver says once this mode is shown.
    public func announcement(name: String) -> String {
        switch self {
        case .viewer: L10n.tr("ve.viewing", name)
        case .editor: L10n.tr("ve.editing", name)
        }
    }

    /// The File menu item that leaves this mode for the other one.
    public var switchTitle: String {
        switch self {
        case .viewer: L10n.tr("ve.switchToEditor")
        case .editor: L10n.tr("ve.switchToViewer")
        }
    }
}

/// Why F6 in the viewer can't open the editor (011 FR-003): 010's rules, checked on a fresh read.
public enum SwitchRefusal: Error, Sendable, Equatable {
    case notEditable(EditRefusal)
    case missing
    case unreadable
    case notAFile

    /// The viewer's top-line notice, also announced by VoiceOver.
    public var notice: String {
        let reason: String = switch self {
        case .notEditable(let refusal):
            switch refusal {
            case .binary: L10n.tr("ve.reason.binary")
            case .tooLarge(let limit): L10n.tr("ve.reason.tooLarge", SizeText.string(bytes: Int64(limit)))
            case .notUnicode: L10n.tr("ve.reason.notUnicode")
            case .wouldChange: L10n.tr("ve.reason.wouldChange")
            case .notWritable: L10n.tr("ve.reason.notWritable")
            }
        case .missing: L10n.tr("ve.reason.missing")
        case .unreadable: L10n.tr("ve.reason.unreadable")
        case .notAFile: L10n.tr("ve.reason.notAFile")
        }
        return L10n.tr("ve.cantEdit", reason)
    }
}

/// What a successful check hands the editor: the stamp (taken before the bytes, so a write in
/// between makes the save ask rather than clobber), the bytes and the decoded text.
public struct EditorStart: Sendable, Equatable {
    public let stamp: FileStamp
    public let head: FileHead
    public let decoded: DecodedText
}

/// The switch rules (011).
public enum ViewEditSwitch {
    /// Re-reads `url` (links followed) and decides whether the editor may take it.
    public static func prepareEditor(at url: URL, readLimit: Int = ViewerLimits.textBytes) -> Result<EditorStart, SwitchRefusal> {
        let target = url.resolvingSymlinksInPath()
        var info = stat()
        guard stat(target.path, &info) == 0 else {
            return .failure(errno == EACCES ? .unreadable : .missing)
        }
        guard info.st_mode & S_IFMT == S_IFREG else { return .failure(.notAFile) }
        guard let stamp = FileStamp.read(target) else { return .failure(.missing) }
        let head: FileHead
        do {
            head = try FileHead.read(target, limit: readLimit)
        } catch {
            return .failure(FileManager.default.fileExists(atPath: target.path) ? .unreadable : .missing)
        }
        let writable = access(target.path, W_OK) == 0
        switch EditableText.check(data: head.data, totalSize: head.totalSize, writable: writable) {
        case .success(let decoded):
            return .success(EditorStart(stamp: stamp, head: head, decoded: decoded))
        case .failure(let refusal):
            return .failure(.notEditable(refusal))
        }
    }
}

/// Where the user is in the text, carried across a switch (011 FR-006). Offsets are UTF-16 units.
public struct TextPlace: Sendable, Equatable {
    /// 0-based first visible line.
    public var topLine: Int
    /// Lines on screen (at least 1).
    public var visibleLines: Int
    public var selectionStart: Int
    public var selectionLength: Int

    public init(topLine: Int, visibleLines: Int, selectionStart: Int, selectionLength: Int) {
        self.topLine = max(0, topLine)
        self.visibleLines = max(1, visibleLines)
        self.selectionStart = max(0, selectionStart)
        self.selectionLength = max(0, selectionLength)
    }

    /// The top of the file, nothing selected (Hex or Media had no place in the text).
    public static let top = TextPlace(topLine: 0, visibleLines: 1, selectionStart: 0, selectionLength: 0)

    /// This place made valid for `text` (the file as read now): the top line and the selection are
    /// clamped, never inside a surrogate pair or a CRLF. With `caretIntoView`, an empty selection
    /// outside the visible lines moves to the start of the top line (viewer → editor: typing
    /// starts where the user was looking).
    public func restored(in text: NSString, caretIntoView: Bool) -> TextPlace {
        let lines = LineMap(text)
        let top = min(topLine, lines.count - 1)
        var start = Self.boundary(min(selectionStart, text.length), in: text)
        var end = Self.boundary(min(selectionStart + selectionLength, text.length), in: text)
        if end < start { end = start }
        if caretIntoView, start == end {
            let line = lines.line(containing: start)
            if line < top || line >= top + visibleLines {
                start = lines.starts[top]
                end = start
            }
        }
        return TextPlace(topLine: top, visibleLines: visibleLines, selectionStart: start, selectionLength: end - start)
    }

    /// `offset` moved back off the second half of a surrogate pair or a CRLF.
    static func boundary(_ offset: Int, in text: NSString) -> Int {
        guard offset > 0, offset < text.length else { return offset }
        let unit = text.character(at: offset)
        let previous = text.character(at: offset - 1)
        if UTF16.isTrailSurrogate(unit), UTF16.isLeadSurrogate(previous) { return offset - 1 }
        if unit == 0x0A, previous == 0x0D { return offset - 1 }
        return offset
    }
}
