import Foundation

/// What an item is to a copy (003 data-model.md `ItemKind`). A link is never followed.
public enum ItemKind: Sendable, Equatable, Hashable {
    case file
    case folder
    case link

    /// Whether the item is a real folder (a link to a folder is not).
    public var isFolder: Bool { self == .folder }
}

/// The facts a clash compares (data-model.md `ItemFacts`).
public struct ItemFacts: Sendable, Equatable {
    public let kind: ItemKind
    public let size: Int64?
    public let modified: Date?

    public init(kind: ItemKind, size: Int64?, modified: Date?) {
        self.kind = kind
        self.size = size
        self.modified = modified
    }
}

/// A clash between two leaves (file or link) or between a folder and a non-folder.
/// Folder meeting folder is a merge, never a clash (spec FR-010).
public enum ClashShape: Sendable, Equatable, Hashable {
    case sameKind
    case crossKind

    public static func of(incoming: ItemKind, existing: ItemKind) -> ClashShape? {
        switch (incoming.isFolder, existing.isFolder) {
        case (true, true): nil
        case (false, false): .sameKind
        default: .crossKind
        }
    }
}

/// What to do with clashes, chosen in the dialog or latched by a "… all" answer (FR-020–FR-025).
public enum ConflictPolicy: Sendable, Equatable, Hashable, CaseIterable {
    case ask
    case skip
    case overwrite
    case overwriteSmaller
    case overwriteOlder
    case rename
}

/// One clash's outcome.
public enum Resolution: Sendable, Equatable {
    case skip
    case overwrite
    case rename
}

/// One answer on the clash prompt (FR-023, FR-024), with FileManager's fixed letters.
public enum ConflictAnswer: Sendable, Equatable, Hashable, CaseIterable {
    case skip, skipAll
    case rename, renameAll
    case overwrite, overwriteAll
    case overwriteAllSmaller, overwriteAllOlder
    case cancel

    public var label: String {
        switch self {
        case .skip: L10n.tr("conflict.skip")
        case .skipAll: L10n.tr("conflict.skipAll")
        case .rename: L10n.tr("conflict.rename")
        case .renameAll: L10n.tr("conflict.renameAll")
        case .overwrite: L10n.tr("conflict.overwrite")
        case .overwriteAll: L10n.tr("conflict.overwriteAll")
        case .overwriteAllSmaller: L10n.tr("conflict.overwriteAllSmaller")
        case .overwriteAllOlder: L10n.tr("conflict.overwriteAllOlder")
        case .cancel: L10n.tr("conflict.cancel")
        }
    }

    /// The bare key that answers it (Total Commander's letters, as in FileManager); Cancel is
    /// Escape, so `nil` here.
    public var letter: String? {
        switch self {
        case .skip: "S"
        case .skipAll: "K"
        case .rename: "R"
        case .renameAll: "N"
        case .overwrite: "O"
        case .overwriteAll: "A"
        case .overwriteAllSmaller: "M"
        case .overwriteAllOlder: "L"
        case .cancel: nil
        }
    }

    /// A file and a folder never replace each other here (spec Clarifications, FR-026).
    public func isOffered(for shape: ClashShape) -> Bool {
        switch self {
        case .overwrite, .overwriteAll, .overwriteAllSmaller, .overwriteAllOlder: shape == .sameKind
        case .skip, .skipAll, .rename, .renameAll, .cancel: true
        }
    }

    /// The answers in prompt order for a shape.
    public static func offered(for shape: ClashShape) -> [ConflictAnswer] {
        allCases.filter { $0.isOffered(for: shape) }
    }

    /// The policy this answer stands for, and whether it applies to later clashes too.
    var meaning: (policy: ConflictPolicy, all: Bool)? {
        switch self {
        case .skip: (.skip, false)
        case .skipAll: (.skip, true)
        case .rename: (.rename, false)
        case .renameAll: (.rename, true)
        case .overwrite: (.overwrite, false)
        case .overwriteAll: (.overwrite, true)
        case .overwriteAllSmaller: (.overwriteSmaller, true)
        case .overwriteAllOlder: (.overwriteOlder, true)
        case .cancel: nil
        }
    }
}

/// The clash rules of one copy (research R8): the dialog's policy plus the "… all" answers given
/// so far, one per shape.
public struct ConflictRules: Sendable, Equatable {
    public enum Decision: Sendable, Equatable {
        case resolved(Resolution)
        case ask
    }

    public let policy: ConflictPolicy
    public private(set) var latch: [ClashShape: ConflictPolicy] = [:]

    public init(policy: ConflictPolicy) {
        self.policy = policy
    }

    /// The policy that answers a clash of `shape`: its own latch, else (for a cross-kind clash)
    /// the same-kind latch, else the dialog's policy.
    func effectivePolicy(for shape: ClashShape) -> ConflictPolicy {
        if let own = latch[shape] { return own }
        if shape == .crossKind, let carried = latch[.sameKind] { return carried }
        return policy
    }

    /// What happens to a clash without asking, or `.ask`.
    public func decide(shape: ClashShape, existing: ItemFacts, incoming: ItemFacts) -> Decision {
        let policy = effectivePolicy(for: shape)
        if policy == .ask { return .ask }
        return .resolved(Self.reduce(policy, shape: shape, existing: existing, incoming: incoming))
    }

    /// Applies a prompt answer: latches "… all" answers and returns this clash's outcome, or
    /// `nil` for Cancel. An answer not offered for the shape is treated as Skip.
    public mutating func apply(_ answer: ConflictAnswer, shape: ClashShape,
                               existing: ItemFacts, incoming: ItemFacts) -> Resolution? {
        guard let meaning = answer.meaning else { return nil }
        guard answer.isOffered(for: shape) else { return .skip }
        if meaning.all {
            latch[shape] = meaning.policy
            // A cross-kind "… all" (only Skip / Rename are offered there) spreads to same-kind
            // clashes not yet answered, as FileManager's does.
            if shape == .crossKind, latch[.sameKind] == nil { latch[.sameKind] = meaning.policy }
        }
        return Self.reduce(meaning.policy, shape: shape, existing: existing, incoming: incoming)
    }

    /// One policy against one clash. Overwrite forms never cross kinds (they reduce to Skip);
    /// the conditional forms compare strictly and skip on equal or unknown values.
    static func reduce(_ policy: ConflictPolicy, shape: ClashShape,
                       existing: ItemFacts, incoming: ItemFacts) -> Resolution {
        switch policy {
        case .ask, .skip:
            return .skip
        case .rename:
            return .rename
        case .overwrite:
            return shape == .sameKind ? .overwrite : .skip
        case .overwriteSmaller:
            guard shape == .sameKind, let old = existing.size, let new = incoming.size else { return .skip }
            return old < new ? .overwrite : .skip
        case .overwriteOlder:
            guard shape == .sameKind, let old = existing.modified, let new = incoming.modified else { return .skip }
            return old < new ? .overwrite : .skip
        }
    }
}
