import Foundation

// 050 FR-090–FR-092, FR-125: the archive formats, how a file is recognised as one, what each can do, and the one
// capability table every key, menu item, function key cell, drop and sheet control asks.

/// An archive format (FR-090). `sevenZipSplit` is a 7z cut into `.7z.001`, `.7z.002`… parts.
public enum ArchiveFormat: String, CaseIterable, Sendable, Codable {
    case zip
    case sevenZip
    case sevenZipSplit
    case tar
    case tarGz, tarXz, tarZst
    case tarBz2, tarLz4, tarLzma, tarZ
    case cpio
    case rar, rar5
    case iso, cab, lzh
    case gz, xz, zst, bz2

    /// The badge's short name ("ZIP", "tar.gz").
    public var displayName: String {
        switch self {
        case .zip: "ZIP"
        case .sevenZip: "7z"
        case .sevenZipSplit: L10n.tr("arc.format.split7z")
        case .tar: "tar"
        case .tarGz: "tar.gz"
        case .tarXz: "tar.xz"
        case .tarZst: "tar.zst"
        case .tarBz2: "tar.bz2"
        case .tarLz4: "tar.lz4"
        case .tarLzma: "tar.lzma"
        case .tarZ: "tar.Z"
        case .cpio: "cpio"
        case .rar: "RAR"
        case .rar5: "RAR5"
        case .iso: "ISO"
        case .cab: "CAB"
        case .lzh: "LZH"
        case .gz: "gzip"
        case .xz: "xz"
        case .zst: "zstd"
        case .bz2: "bzip2"
        }
    }

    /// The extension a new archive of this format gets.
    public var fileExtension: String {
        switch self {
        case .zip: "zip"
        case .sevenZip, .sevenZipSplit: "7z"
        case .tar: "tar"
        case .tarGz: "tar.gz"
        case .tarXz: "tar.xz"
        case .tarZst: "tar.zst"
        case .tarBz2: "tar.bz2"
        case .tarLz4: "tar.lz4"
        case .tarLzma: "tar.lzma"
        case .tarZ: "tar.Z"
        case .cpio: "cpio"
        case .rar, .rar5: "rar"
        case .iso: "iso"
        case .cab: "cab"
        case .lzh: "lzh"
        case .gz: "gz"
        case .xz: "xz"
        case .zst: "zst"
        case .bz2: "bz2"
        }
    }

    /// Which in-process library reads and writes it (plan "BrowserCore": both linked into the binary).
    public var engine: ArchiveEngineKind {
        switch self {
        case .sevenZip, .sevenZipSplit: .sevenZip
        default: .libarchive
        }
    }

    public var isRAR: Bool { self == .rar || self == .rar5 }
    public var isCompressedTar: Bool { [.tarGz, .tarXz, .tarZst, .tarBz2, .tarLz4, .tarLzma, .tarZ].contains(self) }
    /// One compressed file, shown as one entry.
    public var isSingleFile: Bool { [.gz, .xz, .zst, .bz2].contains(self) }
}

/// The library that handles a format.
public enum ArchiveEngineKind: Sendable, Equatable {
    case libarchive
    case sevenZip
}

/// The password kinds a format offers (FR-080, FR-090).
public enum ArchiveEncryption: String, CaseIterable, Sendable, Codable {
    /// AES-256 (7z always; ZIP's default).
    case aes256
    /// ZIP's old scheme: "opens everywhere, easy to break".
    case zipCrypto
}

/// What a format can do, from the FR-090 table (tested on this Mac 2026-12-14, plan R1).
public struct ArchiveFormatFacts: Sendable, Equatable {
    public let create: Bool
    public let open: Bool
    public let change: Bool
    public let encryptions: [ArchiveEncryption]
    public let hidesNames: Bool
    public let splits: Bool
    /// Records compressed sizes (the Compressed column, FR-002).
    public let recordsCompressedSize: Bool
}

extension ArchiveFormat {
    public var facts: ArchiveFormatFacts {
        switch self {
        case .zip:
            ArchiveFormatFacts(create: true, open: true, change: true, encryptions: [.aes256, .zipCrypto],
                               hidesNames: false, splits: false, recordsCompressedSize: true)
        case .sevenZip:
            ArchiveFormatFacts(create: true, open: true, change: true, encryptions: [.aes256], hidesNames: true,
                               splits: true, recordsCompressedSize: true)
        case .sevenZipSplit:
            ArchiveFormatFacts(create: true, open: true, change: false, encryptions: [.aes256], hidesNames: true,
                               splits: true, recordsCompressedSize: true)
        case .tar:
            ArchiveFormatFacts(create: true, open: true, change: true, encryptions: [], hidesNames: false,
                               splits: false, recordsCompressedSize: false)
        case .tarGz, .tarXz, .tarZst:
            ArchiveFormatFacts(create: true, open: true, change: false, encryptions: [], hidesNames: false,
                               splits: false, recordsCompressedSize: false)
        case .rar, .rar5:
            ArchiveFormatFacts(create: false, open: true, change: false, encryptions: [], hidesNames: false,
                               splits: false, recordsCompressedSize: true)
        case .cab, .lzh:
            ArchiveFormatFacts(create: false, open: true, change: false, encryptions: [], hidesNames: false,
                               splits: false, recordsCompressedSize: false)
        case .tarBz2, .tarLz4, .tarLzma, .tarZ, .cpio, .iso, .gz, .xz, .zst, .bz2:
            ArchiveFormatFacts(create: false, open: true, change: false, encryptions: [], hidesNames: false,
                               splits: false, recordsCompressedSize: false)
        }
    }

    /// The formats the Archive sheet lists, in its order (FR-040).
    public static let creatable: [ArchiveFormat] = [.zip, .sevenZip, .tarGz, .tarXz, .tarZst, .tar]
}

// MARK: - Levels (FR-091)

/// The Archive sheet's Compression choice.
public enum ArchiveLevel: String, CaseIterable, Sendable, Codable {
    case store, fast, normal, best

    public var label: String { L10n.tr("arc.level.\(rawValue)") }

    /// The library's level for `format`: ZIP Deflate 0/1/6/9, 7z LZMA2 0/1/5/9, gzip 1/1/6/9 (store = plain tar),
    /// xz 0/1/6/9, zstd 1/1/3/19.
    public func value(for format: ArchiveFormat) -> Int {
        switch format {
        case .zip: [0, 1, 6, 9][index]
        case .sevenZip, .sevenZipSplit: [0, 1, 5, 9][index]
        case .tarGz: [1, 1, 6, 9][index]
        case .tarXz: [0, 1, 6, 9][index]
        case .tarZst: [1, 1, 3, 19][index]
        default: 0
        }
    }

    /// "Store only" for a compressed tar writes plain tar (FR-091).
    public func effectiveFormat(_ format: ArchiveFormat) -> ArchiveFormat {
        self == .store && format.isCompressedTar ? .tar : format
    }

    private var index: Int { Self.allCases.firstIndex(of: self)! }
}

// MARK: - Recognising archives (FR-092)

public enum ArchiveDetection {
    /// How many leading bytes the signatures need (ISO's `CD001` sits at 32 769).
    public static let headerLength = 32_774

    /// Document formats that are ZIP inside: Return opens them in their app; ⌘↓ still opens them in the pane.
    public static let documentExtensions: Set<String> = [
        "docx", "xlsx", "pptx", "odt", "ods", "odp", "pages", "numbers", "key", "epub", "jar", "apk", "ipa", "xpi",
        "aar", "war", "vsix", "nupkg", "whl", "xps", "kmz", "sketch",
    ]

    /// The format of a file by its contents, helped by its name only where the bytes can't tell (a gzip stream
    /// holding a tar). `bytes` are the file's first bytes (up to `headerLength`).
    public static func format(header bytes: [UInt8], name: String) -> ArchiveFormat? {
        let lower = name.lowercased()
        func starts(_ sig: [UInt8], at offset: Int = 0) -> Bool {
            bytes.count >= offset + sig.count && Array(bytes[offset..<(offset + sig.count)]) == sig
        }
        let tarNamed = Self.tarNamed(lower)
        if starts([0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C]) {
            return SplitParts.isFirstPart(lower) ? .sevenZipSplit : .sevenZip
        }
        if starts([0x50, 0x4B, 0x03, 0x04]) || starts([0x50, 0x4B, 0x05, 0x06]) || starts([0x50, 0x4B, 0x07, 0x08]) {
            return .zip
        }
        if starts([0x52, 0x61, 0x72, 0x21, 0x1A, 0x07, 0x01, 0x00]) { return .rar5 }
        if starts([0x52, 0x61, 0x72, 0x21, 0x1A, 0x07, 0x00]) { return .rar }
        if starts([0x1F, 0x8B]) { return tarNamed ? .tarGz : .gz }
        if starts([0xFD, 0x37, 0x7A, 0x58, 0x5A, 0x00]) { return tarNamed ? .tarXz : .xz }
        if starts([0x28, 0xB5, 0x2F, 0xFD]) { return tarNamed ? .tarZst : .zst }
        if starts([0x42, 0x5A, 0x68]) { return tarNamed ? .tarBz2 : .bz2 }
        if starts([0x04, 0x22, 0x4D, 0x18]) { return tarNamed ? .tarLz4 : nil }
        if starts([0x1F, 0x9D]) { return tarNamed ? .tarZ : nil }
        if starts([0x5D, 0x00, 0x00]), tarNamed { return .tarLzma }
        if starts(Array("ustar".utf8), at: 257) { return .tar }
        if starts(Array("MSCF".utf8)) { return .cab }
        if starts(Array("070707".utf8)) || starts(Array("070701".utf8)) || starts(Array("070702".utf8))
            || starts([0xC7, 0x71]) || starts([0x71, 0xC7]) { return .cpio }
        if bytes.count >= 7, bytes[2] == 0x2D, bytes[3] == 0x6C, bytes[4] == 0x68, bytes[6] == 0x2D { return .lzh }
        if starts(Array("CD001".utf8), at: 32_769) { return .iso }
        return nil
    }

    static func tarNamed(_ lower: String) -> Bool {
        [".tar.gz", ".tgz", ".tar.xz", ".txz", ".tar.zst", ".tzst", ".tar.bz2", ".tbz2", ".tbz", ".tar.lz4",
         ".tar.lzma", ".tlz", ".tar.z", ".taz"].contains { lower.hasSuffix($0) }
    }

    /// Reads the file's first bytes and recognises it. Nil for folders, unreadable files and non-archives.
    public static func format(of url: URL) -> ArchiveFormat? {
        guard url.isFileURL, let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: headerLength) else { return nil }
        return format(header: [UInt8](data), name: url.lastPathComponent)
    }

    /// FR-001 / FR-008: whether Return opens this file in the pane (a known format, not a ZIP-based document).
    public static func opensOnReturn(_ url: URL) -> Bool {
        guard !documentExtensions.contains(url.pathExtension.lowercased()) else { return false }
        return format(of: url) != nil
    }
}

/// Split 7z parts: `name.7z.001`, `name.7z.002`…
public enum SplitParts {
    public static func isFirstPart(_ lowerName: String) -> Bool { lowerName.hasSuffix(".7z.001") }

    /// All parts of the split archive whose first part is `first`, in order (stops at the first missing number).
    public static func parts(first: URL) -> [URL] {
        let base = first.deletingPathExtension()
        var result: [URL] = []
        var number = 1
        while true {
            let part = base.appendingPathExtension(String(format: "%03d", number))
            guard FileManager.default.fileExists(atPath: part.path) else { break }
            result.append(part)
            number += 1
        }
        return result.isEmpty ? [first] : result
    }
}

// MARK: - The capability table (FR-125)

/// Everything one can ask to do with archives (FR-120–FR-122, FR-125).
public enum ArchiveCommand: String, CaseIterable, Sendable {
    case open, extract, test, view, edit
    /// Extract, then remove from the archive (F6 in an open archive).
    case moveOut
    case create, add, rename, delete, makeFolder
    case setPassword, changePassword, removePassword
    case hideNames, split
}

/// The facts of one archive beyond its format (FR-125: protected, split, read-only volume, inside another archive,
/// on a server tab).
public struct ArchiveState: Sendable, Equatable {
    public var isProtected: Bool
    public var namesHidden: Bool
    public var isSplit: Bool
    public var onReadOnlyVolume: Bool
    public var insideArchive: Bool
    public var onServer: Bool

    public init(isProtected: Bool = false, namesHidden: Bool = false, isSplit: Bool = false,
                onReadOnlyVolume: Bool = false, insideArchive: Bool = false, onServer: Bool = false) {
        self.isProtected = isProtected
        self.namesHidden = namesHidden
        self.isSplit = isSplit
        self.onReadOnlyVolume = onReadOnlyVolume
        self.insideArchive = insideArchive
        self.onServer = onServer
    }
}

/// The table's answer: allowed, or refused with the reason shown as the dimmed element's tooltip and VoiceOver hint.
public enum ArchiveVerdict: Sendable, Equatable {
    case allowed
    case refused(String)

    public var isAllowed: Bool { self == .allowed }
    public var reason: String? {
        if case .refused(let reason) = self { return reason }
        return nil
    }
}

public enum ArchiveCapabilities {
    /// The one rule (FR-125): what `command` does with an archive of `format` in `state`.
    public static func verdict(_ command: ArchiveCommand, format: ArchiveFormat,
                               state: ArchiveState = ArchiveState()) -> ArchiveVerdict {
        let facts = format.facts
        switch command {
        case .open, .extract, .test, .view:
            if format.isRAR, state.isProtected { return .refused(ArchiveText.protectedRAR) }
            return .allowed
        case .create:
            return facts.create ? .allowed : .refused(ArchiveText.cantCreate(format))
        case .edit, .moveOut, .add, .rename, .delete, .makeFolder:
            if let reason = changeRefusal(format: format, state: state) { return .refused(reason) }
            if format.isRAR, state.isProtected { return .refused(ArchiveText.protectedRAR) }
            return .allowed
        case .setPassword, .changePassword, .removePassword:
            if facts.encryptions.isEmpty {
                return format.isCompressedTar || format == .tar ? .refused(ArchiveText.tarNoPassword)
                    : .refused(changeRefusal(format: format, state: state) ?? ArchiveText.noPasswordFormat(format))
            }
            if let reason = changeRefusal(format: format, state: state) { return .refused(reason) }
            switch command {
            case .setPassword: return state.isProtected ? .refused(ArchiveText.alreadyProtected) : .allowed
            default: return state.isProtected ? .allowed : .refused(ArchiveText.notProtected)
            }
        case .hideNames:
            return facts.hidesNames ? .allowed
                : .refused(format == .zip ? ArchiveText.zipCantHide : ArchiveText.onlySevenZipHides)
        case .split:
            return facts.splits ? .allowed : .refused(ArchiveText.onlySevenZipSplits)
        }
    }

    /// Why an archive can't be changed, or nil when it can (FR-063).
    static func changeRefusal(format: ArchiveFormat, state: ArchiveState) -> String? {
        if state.onServer { return ArchiveText.onServer }
        if state.insideArchive { return ArchiveText.insideArchive }
        if format.isRAR { return ArchiveText.rarReadOnly }
        if format.isCompressedTar, format.facts.create { return ArchiveText.compressedTar }
        if format == .sevenZipSplit || state.isSplit { return ArchiveText.splitReadOnly }
        if format.isSingleFile { return ArchiveText.singleFileReadOnly }
        if !format.facts.change { return ArchiveText.readOnlyFormat(format) }
        if state.onReadOnlyVolume { return ArchiveText.readOnlyVolume }
        return nil
    }

    /// FR-003: "ZIP · read and write", "RAR · read only".
    public static func badge(format: ArchiveFormat, state: ArchiveState) -> String {
        let writable = verdict(.add, format: format, state: state).isAllowed
        return ArchiveText.badge(format.displayName, writable: writable)
    }

    /// FR-063: F5 into a compressed tar offers "Archive again as tar.gz with the new items…".
    public static func offersArchiveAgain(format: ArchiveFormat, state: ArchiveState) -> Bool {
        format.isCompressedTar && format.facts.create && !state.onServer && !state.insideArchive
            && !state.onReadOnlyVolume
    }
}
