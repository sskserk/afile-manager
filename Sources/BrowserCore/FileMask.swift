import Foundation

/// Far's file masks, parsed once (029 FR-005, research R4): `;` separates masks, masks after `|`
/// exclude, `*` / `?` wildcards, `*.*` = every name, `*.` = names without an extension, a mask without a
/// wildcard matches names containing it, empty = everything. Case and Unicode normalization are ignored.
public struct FileMask: Sendable, Equatable {
    enum Piece: Sendable, Equatable {
        /// Lowercased, NFC.
        case glob([Character])
        /// `*.`: no `.` after the first character.
        case noExtension
    }

    let includes: [Piece]
    let excludes: [Piece]
    /// The include part as typed, trimmed (the Found tab's title).
    public let displayText: String

    public init(parsing text: String) {
        let parts = text.split(separator: "|", omittingEmptySubsequences: false)
        let includePart = parts.first.map(String.init) ?? ""
        includes = Self.pieces(includePart)
        excludes = parts.dropFirst().flatMap { Self.pieces(String($0)) }
        let shown = includePart.trimmingCharacters(in: .whitespaces)
        displayText = Self.pieces(includePart).isEmpty ? "*" : shown
    }

    /// True when every name passes the include part (no include mask, or a bare `*`).
    public var matchesAll: Bool {
        includes.isEmpty || includes.contains(.glob(["*"]))
    }

    /// Whether `name` (an item's own name) is listed: some include matches and no exclude does.
    public func matches(_ name: String) -> Bool {
        let folded = Array(Self.fold(name))
        if !includes.isEmpty, !includes.contains(where: { Self.match(folded, $0) }) { return false }
        return !excludes.contains { Self.match(folded, $0) }
    }

    // MARK: - Private

    static func fold(_ text: String) -> String {
        text.precomposedStringWithCanonicalMapping.lowercased()
    }

    private static func pieces(_ part: String) -> [Piece] {
        part.split(separator: ";").compactMap { raw in
            let piece = raw.trimmingCharacters(in: .whitespaces)
            guard !piece.isEmpty else { return nil }
            if piece == "*.*" { return .glob(["*"]) }
            if piece == "*." { return .noExtension }
            let folded = fold(piece)
            if !folded.contains("*"), !folded.contains("?") { return .glob(Array("*" + folded + "*")) }
            return .glob(Array(folded))
        }
    }

    private static func match(_ name: [Character], _ piece: Piece) -> Bool {
        switch piece {
        case .glob(let pattern): Glob.match(name: name, pattern: pattern)
        case .noExtension: !name.dropFirst().contains(".")
        }
    }
}
