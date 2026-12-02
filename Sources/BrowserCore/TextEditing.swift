import Darwin
import Foundation

/// The editor's limit (010 spec Clarifications): larger files open read-only.
public enum EditLimits {
    public static let maxBytes = 4_000_000
}

/// Why a file opens read-only in the editor (010 FR-002).
public enum EditRefusal: Error, Sendable, Equatable {
    case binary
    case tooLarge(limit: Int)
    case notUnicode
    case wouldChange
    case notWritable

    /// The top line's text.
    public var reason: String {
        switch self {
        case .binary: L10n.tr("edit.ro.binary")
        case .tooLarge(let limit): L10n.tr("edit.ro.tooLarge", SizeText.string(bytes: Int64(limit)))
        case .notUnicode: L10n.tr("edit.ro.notUnicode")
        case .wouldChange: L10n.tr("edit.ro.wouldChange")
        case .notWritable: L10n.tr("edit.ro.notWritable")
        }
    }
}

/// What may be edited, and how the text goes back to bytes (010 research R2, R3).
public enum EditableText {
    /// The decoded text when the file can be edited and saved back byte-for-byte; else the reason
    /// it is read-only.
    public static func check(data: Data, totalSize: Int64, writable: Bool) -> Result<DecodedText, EditRefusal> {
        if ContentSniffer.looksBinary(head: [UInt8](data.prefix(ViewerLimits.sniffBytes))) { return .failure(.binary) }
        if totalSize > Int64(EditLimits.maxBytes) || data.count > EditLimits.maxBytes {
            return .failure(.tooLarge(limit: EditLimits.maxBytes))
        }
        let decoded = TextDecoding.decode(data)
        if decoded.encoding == .latin1 { return .failure(.notUnicode) }
        if encode(decoded.text, encoding: decoded.encoding, lineEnding: decoded.lineEnding) != data {
            return .failure(.wouldChange)
        }
        if !writable { return .failure(.notWritable) }
        return .success(decoded)
    }

    /// `text` in the file's encoding (with its byte-order mark), new lines adapted to the file's
    /// line ending.
    public static func encode(_ text: String, encoding: TextEncoding, lineEnding: LineEnding) -> Data {
        let adapted = adaptNewLines(text, to: lineEnding)
        switch encoding {
        case .utf8:
            return Data(adapted.utf8)
        case .utf8BOM:
            return Data([0xEF, 0xBB, 0xBF]) + Data(adapted.utf8)
        case .utf16LE, .utf16BE:
            let little = encoding == .utf16LE
            var bytes: [UInt8] = little ? [0xFF, 0xFE] : [0xFE, 0xFF]
            bytes.reserveCapacity(2 + adapted.utf16.count * 2)
            for unit in adapted.utf16 {
                let high = UInt8(unit >> 8), low = UInt8(unit & 0xFF)
                bytes.append(contentsOf: little ? [low, high] : [high, low])
            }
            return Data(bytes)
        case .latin1:
            return adapted.data(using: .isoLatin1) ?? Data(adapted.utf8)
        }
    }

    /// A bare LF (a typed Return) becomes CRLF in a CRLF file and CR in a CR file; existing
    /// breaks are never changed; LF, mixed and no-break files keep LF.
    public static func adaptNewLines(_ text: String, to ending: LineEnding) -> String {
        guard ending == .crlf || ending == .cr else { return text }
        var out: [UInt16] = []
        out.reserveCapacity(text.utf16.count + 16)
        var previous: UInt16 = 0
        for unit in text.utf16 {
            if unit == 0x0A, previous != 0x0D {
                if ending == .crlf { out.append(0x0D); out.append(0x0A) } else { out.append(0x0D) }
            } else {
                out.append(unit)
            }
            previous = unit
        }
        return String(decoding: out, as: UTF16.self)
    }
}

/// A file's identity and content stamp as last seen (010 FR-004).
public struct FileStamp: Sendable, Equatable {
    public let device: Int64
    public let inode: UInt64
    public let size: Int64
    /// Modification time in nanoseconds.
    public let modified: Int64

    /// The stamp of `url`'s target (links followed); nil if it isn't there.
    public static func read(_ url: URL) -> FileStamp? {
        var info = stat()
        guard stat(url.path, &info) == 0 else { return nil }
        let time = Int64(info.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(info.st_mtimespec.tv_nsec)
        return FileStamp(device: Int64(info.st_dev), inode: UInt64(info.st_ino), size: Int64(info.st_size), modified: time)
    }
}

public enum SaveError: Error, Sendable, Equatable {
    /// The file changed on disk since it was read or last saved.
    case changedOnDisk
    /// The file is no longer there.
    case missing
    /// The file exists but the user can't write it.
    case notWritable
    /// Writing failed; the original is untouched.
    case failed(message: String, code: Int32)

    public var message: String {
        switch self {
        case .changedOnDisk: L10n.tr("edit.changedOnDisk")
        case .missing: L10n.tr("edit.missing")
        case .notWritable: L10n.tr("edit.notWritable")
        case .failed(let message, _): message
        }
    }
}

/// The editor's save (010 FR-003, constitution 1.3.0 editing rules): a temp file in the same
/// folder, flushed, given the original's mode, owner, ACL and extended attributes, then renamed
/// over the original in one step. Any failure removes the temp file and leaves the original as it
/// was.
public enum AtomicSave {
    /// Saves `data` to `url` (a link's target). Unless `force`, the file on disk must still match
    /// `expected`. Returns the new stamp.
    @discardableResult
    public static func save(_ data: Data, to url: URL, expected: FileStamp?, force: Bool = false) throws -> FileStamp {
        let target = url.resolvingSymlinksInPath()
        let current = FileStamp.read(target)
        if !force {
            guard let current else { throw SaveError.missing }
            guard current == expected else { throw SaveError.changedOnDisk }
        }
        if current != nil, access(target.path, W_OK) != 0 { throw SaveError.notWritable }

        let folder = target.deletingLastPathComponent()
        let temp = folder.appending(path: ".\(target.lastPathComponent).fm-save-\(UUID().uuidString.prefix(8))",
                                    directoryHint: .notDirectory)
        let fd = open(temp.path, O_CREAT | O_EXCL | O_WRONLY, 0o600)
        guard fd >= 0 else { throw failure(L10n.tr("edit.save.cantWriteIn", folder.lastPathComponent)) }
        var removeTemp = true
        defer {
            if removeTemp { unlink(temp.path) }
        }
        do {
            try data.withUnsafeBytes { raw in
                var offset = 0
                while offset < raw.count {
                    let written = write(fd, raw.baseAddress! + offset, raw.count - offset)
                    if written < 0 {
                        if errno == EINTR { continue }
                        throw failure(L10n.tr("edit.save.notWritten"))
                    }
                    offset += written
                }
            }
            guard fsync(fd) == 0 else { throw failure(L10n.tr("edit.save.notFlushed")) }
            if current != nil {
                var info = stat()
                if stat(target.path, &info) == 0 {
                    _ = fchmod(fd, info.st_mode & 0o7777)
                    _ = fchown(fd, info.st_uid, info.st_gid) // only allowed for one's own files; ignore
                }
            } else {
                // A file saved again after it vanished gets the usual new-file mode.
                let mask = umask(0)
                umask(mask)
                _ = fchmod(fd, 0o666 & ~mask)
            }
            close(fd)
        } catch {
            close(fd)
            throw error
        }
        if current != nil {
            // ACL and extended attributes (tags, quarantine, resource fork).
            guard copyfile(target.path, temp.path, nil, copyfile_flags_t(COPYFILE_ACL | COPYFILE_XATTR)) == 0 else {
                throw failure(L10n.tr("edit.save.attributes"))
            }
        }
        guard rename(temp.path, target.path) == 0 else { throw failure(L10n.tr("edit.save.notReplaced")) }
        removeTemp = false
        guard let stamp = FileStamp.read(target) else { throw failure(L10n.tr("edit.save.notFound")) }
        return stamp
    }

    private static func failure(_ text: String) -> SaveError {
        let code = errno
        let reason = String(cString: strerror(code))
        return .failed(message: L10n.tr("edit.save.failedReason", text, reason.prefix(1).lowercased() + reason.dropFirst()), code: code)
    }
}
