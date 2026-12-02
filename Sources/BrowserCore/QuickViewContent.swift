import Foundation

/// How much Quick View reads (013 Clarifications).
public enum QuickViewLimits {
    /// Text and code: the first 64 KB.
    public static let textBytes = 65_536
    /// Other binary files: hex of the first 4 KB.
    public static let hexBytes = 4096
}

/// What Quick View does for the file pane's cursor row.
public enum QuickViewTarget: Sendable, Equatable {
    /// An empty list.
    case nothing
    /// `..`: the folder's own summary.
    case parent
    /// A folder, a package or a link to a folder: item facts with direct counts.
    case folder(URL)
    case brokenLink(URL)
    /// A file (or a link to one): its first bytes.
    case file(URL)
    /// 019: an online-only file in a cloud drive: a note, never a read (a read would download it).
    case onlineOnly(URL)

    public static func decide(row: Row?) -> QuickViewTarget {
        guard let row else { return .nothing }
        guard let entry = row.entry else { return .parent }
        switch entry.kind {
        case .folder, .package, .linkToFolder: return .folder(entry.url)
        case .brokenLink: return .brokenLink(entry.url)
        case .file where entry.isOnlineOnly: return .onlineOnly(entry.url)
        case .file, .linkToFile: return .file(entry.url)
        }
    }
}

/// What Quick View shows for a file's head (009's classifier).
public enum QuickViewContent: Sendable, Equatable {
    case text(DecodedText, language: SyntaxLanguage, truncated: Bool)
    case hex(String, shownBytes: Int)
    case media(MediaKind)

    /// `head` holds at most `QuickViewLimits.textBytes`.
    public static func make(head: FileHead, fileName: String) -> QuickViewContent {
        let sniff = [UInt8](head.data.prefix(ViewerLimits.sniffBytes))
        if let media = ContentSniffer.mediaKind(head: sniff, fileName: fileName) { return .media(media) }
        if ContentSniffer.looksBinary(head: sniff) {
            let shown = head.data.prefix(QuickViewLimits.hexBytes)
            return .hex(HexFormatter.format(shown), shownBytes: shown.count)
        }
        let decoded = TextDecoding.decode(head.data, truncated: head.isTruncated)
        let firstLine = String(decoded.text.prefix(200).split(whereSeparator: \.isNewline).first ?? "")
        return .text(decoded, language: SyntaxLanguage.detect(fileName: fileName, firstLine: firstLine),
                     truncated: head.isTruncated)
    }
}
