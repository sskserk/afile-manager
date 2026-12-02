import Foundation

/// A sortable column (data-model.md `SortColumn`).
public enum SortColumn: Sendable, CaseIterable, Equatable {
    case name, ext, size, modified

    /// Name and Ext start ascending; Size and Modified start descending (FR-023).
    public var defaultAscending: Bool {
        switch self {
        case .name, .ext: true
        case .size, .modified: false
        }
    }
}

/// A column plus a direction (data-model.md `SortOrder`).
public struct SortOrder: Sendable, Equatable {
    public var column: SortColumn
    public var ascending: Bool

    public init(column: SortColumn, ascending: Bool) {
        self.column = column
        self.ascending = ascending
    }

    public static let `default` = SortOrder(column: .name, ascending: true)

    /// The same column reverses; another column starts in its default direction.
    public func choosing(_ column: SortColumn) -> SortOrder {
        column == self.column
            ? SortOrder(column: column, ascending: !ascending)
            : SortOrder(column: column, ascending: column.defaultAscending)
    }
}

public enum Sorting {
    /// Folder-like entries first, then the rest; each group by the column in the chosen
    /// direction, ties broken by name ascending (FR-025, FR-026).
    public static func sorted(_ entries: [Entry], by order: SortOrder) -> [Entry] {
        entries.sorted { isOrderedBefore($0, $1, order) }
    }

    static func isOrderedBefore(_ a: Entry, _ b: Entry, _ order: SortOrder) -> Bool {
        let aFolder = a.kind.isFolderLike
        let bFolder = b.kind.isFolderLike
        if aFolder != bFolder { return aFolder }

        let byName = NameRules.compare(a.name, b.name)
        let primary: ComparisonResult
        switch order.column {
        case .name:
            primary = byName
        case .ext:
            primary = compareExt(a.ext, b.ext)
        case .size:
            // Folders have no size: always by name ascending (FR-025).
            if aFolder { return byName == .orderedAscending }
            primary = compareOptional(a.size, b.size)
        case .modified:
            primary = compareOptional(a.modified, b.modified)
        }
        if primary != .orderedSame {
            return order.ascending ? primary == .orderedAscending : primary == .orderedDescending
        }
        if order.column == .name {
            return false
        }
        return byName == .orderedAscending
    }

    private static func compareExt(_ a: String, _ b: String) -> ComparisonResult {
        if a.isEmpty || b.isEmpty {
            if a.isEmpty == b.isEmpty { return .orderedSame }
            return a.isEmpty ? .orderedAscending : .orderedDescending
        }
        let natural = a.localizedStandardCompare(b)
        return natural
    }

    /// `nil` is the smallest value.
    private static func compareOptional<T: Comparable>(_ a: T?, _ b: T?) -> ComparisonResult {
        switch (a, b) {
        case (nil, nil): return .orderedSame
        case (nil, _): return .orderedAscending
        case (_, nil): return .orderedDescending
        case let (x?, y?): return x < y ? .orderedAscending : (x > y ? .orderedDescending : .orderedSame)
        }
    }
}
