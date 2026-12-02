import Foundation

/// Why a copy stopped (spec FR-041), with FileManager's wording.
public struct CopyFailure: Error, Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        case sourceGone
        case sourceUnreadable
        case destinationNotWritable
        case destinationReadOnly
        case destinationFull
        case destinationGone
        case fileInTheWay
        case intoItself
        /// A move's copy couldn't be confirmed as written to the drive (007); originals kept.
        case notDurable
        case other
    }

    public let kind: Kind
    /// The path the failure is about.
    public let path: String
    /// The system's reason, for the technical details.
    public let reason: String

    public init(_ kind: Kind, path: String, reason: String = "") {
        self.kind = kind
        self.path = path
        self.reason = reason
    }

    public var title: String { title(moving: false) }
    public var message: String { message(moving: false) }
    public var suggestion: String { suggestion(moving: false) }

    /// The title, in Move wording for a move (007).
    public func title(moving: Bool) -> String {
        if moving {
            switch kind {
            case .intoItself: return L10n.tr("failure.intoItself.title.move")
            case .other: return L10n.tr("failure.other.title.move")
            case .notDurable: return L10n.tr("failure.notDurable.title")
            default: break
            }
        }
        return switch kind {
        case .sourceGone: L10n.tr("failure.sourceGone.title")
        case .sourceUnreadable, .destinationNotWritable: L10n.tr("failure.access.title")
        case .destinationReadOnly: L10n.tr("failure.readOnly.title")
        case .destinationFull: L10n.tr("failure.full.title")
        case .destinationGone: L10n.tr("failure.destinationGone.title")
        case .fileInTheWay: L10n.tr("failure.fileInTheWay.title")
        case .intoItself: L10n.tr("failure.intoItself.title")
        case .notDurable: L10n.tr("failure.notDurable.title")
        case .other: L10n.tr("failure.other.title")
        }
    }

    public func message(moving: Bool) -> String {
        if moving {
            switch kind {
            case .sourceGone: return L10n.tr("failure.sourceGone.message.move")
            case .sourceUnreadable: return L10n.tr("failure.sourceUnreadable.message.move")
            case .destinationNotWritable: return L10n.tr("failure.notWritable.message.move")
            case .destinationReadOnly: return L10n.tr("failure.readOnly.message.move")
            case .destinationGone:
                return L10n.tr("failure.destinationGone.message.move")
            case .intoItself: return L10n.tr("failure.intoItself.message.move")
            case .other: return L10n.tr("failure.other.message.move")
            default: break
            }
        }
        return switch kind {
        case .sourceGone: L10n.tr("failure.sourceGone.message")
        case .sourceUnreadable: L10n.tr("failure.sourceUnreadable.message")
        case .destinationNotWritable: L10n.tr("failure.notWritable.message")
        case .destinationReadOnly: L10n.tr("failure.readOnly.message")
        case .destinationFull: L10n.tr("failure.full.message")
        case .destinationGone:
            L10n.tr("failure.destinationGone.message")
        case .fileInTheWay:
            L10n.tr("failure.fileInTheWay.message", path)
        case .intoItself: L10n.tr("failure.intoItself.message")
        case .notDurable:
            L10n.tr("failure.notDurable.message")
        case .other: L10n.tr("failure.other.message")
        }
    }

    public func suggestion(moving: Bool) -> String {
        if moving, kind == .intoItself { return L10n.tr("failure.intoItself.suggestion.move") }
        return switch kind {
        case .sourceGone: L10n.tr("failure.sourceGone.suggestion")
        case .sourceUnreadable: L10n.tr("failure.sourceUnreadable.suggestion")
        case .destinationNotWritable:
            L10n.tr("failure.notWritable.suggestion")
        case .destinationReadOnly: L10n.tr("failure.readOnly.suggestion")
        case .destinationFull:
            L10n.tr("failure.full.suggestion")
        case .destinationGone:
            L10n.tr("failure.destinationGone.suggestion")
        case .fileInTheWay: L10n.tr("failure.fileInTheWay.suggestion")
        case .intoItself: L10n.tr("failure.intoItself.suggestion")
        case .notDurable: L10n.tr("failure.notDurable.suggestion")
        case .other: L10n.tr("failure.other.suggestion")
        }
    }

    /// The technical details line.
    public var details: String {
        reason.isEmpty ? path : "\(path) — \(reason)"
    }

    /// Classifies a failed step by its `errno`, deciding which side was at fault by looking at
    /// the disk: a missing or unreadable source is the source's fault, else the destination's.
    public static func classify(errno code: Int32, source: URL, destination: URL) -> CopyFailure {
        let reason = String(cString: strerror(code))
        switch code {
        case ENOSPC, EDQUOT:
            return CopyFailure(.destinationFull, path: destination.path, reason: reason)
        case EROFS:
            return CopyFailure(.destinationReadOnly, path: destination.path, reason: reason)
        case ENOENT:
            if !FileCopier.exists(source) { return CopyFailure(.sourceGone, path: source.path, reason: reason) }
            return CopyFailure(.destinationGone, path: destination.deletingLastPathComponent().path, reason: reason)
        case EACCES, EPERM:
            if access(source.path, R_OK) != 0, FileCopier.exists(source) {
                return CopyFailure(.sourceUnreadable, path: source.path, reason: reason)
            }
            return CopyFailure(.destinationNotWritable, path: destination.deletingLastPathComponent().path, reason: reason)
        case ENOTDIR:
            return CopyFailure(.fileInTheWay, path: destination.deletingLastPathComponent().path, reason: reason)
        default:
            return CopyFailure(.other, path: source.path, reason: reason)
        }
    }
}
