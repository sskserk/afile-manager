import Foundation

/// One piece of the status bar's details (023). `rank` says when it is dropped on a narrow pane:
/// 0 is always kept, 1 (the date) goes after 2 (the permissions).
public struct StatusDetail: Sendable, Equatable {
    public let text: String
    public let rank: Int

    public init(_ text: String, rank: Int) {
        self.text = text
        self.rank = rank
    }
}

/// The left part of the status bar: the item under the cursor (023 FR-003, FR-004).
public struct StatusItem: Sendable, Equatable {
    public let name: String
    public let details: [StatusDetail]
    public let isParent: Bool

    public init(name: String, details: [StatusDetail], isParent: Bool = false) {
        self.name = name
        self.details = details
        self.isParent = isParent
    }

    /// The highest rank that can be dropped; `detail(maxRank:)` from this down to 0 are the tiers.
    public static let richestRank = 2

    /// The details up to `maxRank`, joined by ` · `.
    public func detail(maxRank: Int) -> String {
        details.filter { $0.rank <= maxRank }.map(\.text).joined(separator: StatusLine.separator)
    }

    /// Richest first: every rank, without permissions, without the date.
    public var detailTiers: [String] {
        stride(from: Self.richestRank, through: 0, by: -1).map { detail(maxRank: $0) }
    }
}

/// The right part of the status bar (023 FR-007, FR-008).
public struct StatusTotals: Sendable, Equatable {
    public let text: String
    /// Drawn in the mark colour when it describes marked items.
    public let isSelection: Bool

    public init(text: String, isSelection: Bool) {
        self.text = text
        self.isSelection = isSelection
    }
}

/// 030: the connection item at the start of a server tab's status bar (FR-028).
public struct ConnectionStatus: Sendable, Equatable {
    public let text: String
    /// "Not connected · Connect" and "Disconnected · Reconnect" are buttons.
    public let isAction: Bool

    public init(text: String, isAction: Bool) {
        self.text = text
        self.isAction = isAction
    }
}

/// How the left part is laid out at a given width (023 FR-006).
public struct StatusFit: Sendable, Equatable {
    /// Index into `StatusItem.detailTiers`.
    public let tier: Int
    public let nameWidth: Double
    public let detailWidth: Double
}

/// Every string and rule of the pane's status bar (023), in the app's English.
public enum StatusLine {
    public static let separator = " · "
    public static let parentName = ".."
    public static let parentDetail = L10n.tr("status.parentDetail")
    public static let noItems = L10n.tr("status.noItems")
    public static let accessibilityLabel = L10n.tr("status.label")
    /// The name keeps at least this width before details are dropped.
    public static let minNameWidth = 80.0

    // MARK: - Left part

    /// The cursor row's item; nil with no row.
    public static func item(for row: Row?, now: Date = Date(), timeZone: TimeZone = .current) -> StatusItem? {
        item(for: row, folder: nil, now: now, timeZone: timeZone)
    }

    /// 029 FR-030: on a Found tab, the item's folder (relative to the search root) is its first detail,
    /// kept when space is short.
    public static func item(for row: Row?, folder: String?, now: Date = Date(),
                            timeZone: TimeZone = .current) -> StatusItem? {
        switch row {
        case nil: return nil
        case .parent: return StatusItem(name: parentName, details: [StatusDetail(parentDetail, rank: 0)], isParent: true)
        case .entry(let entry):
            let plain = item(for: entry, now: now, timeZone: timeZone)
            guard let folder, !folder.isEmpty else { return plain }
            return StatusItem(name: plain.name,
                              details: [StatusDetail(FindText.statusFolderDetail(folder), rank: 0)] + plain.details)
        }
    }

    public static func item(for entry: Entry, now: Date = Date(), timeZone: TimeZone = .current) -> StatusItem {
        var details = [StatusDetail(sizeOrKind(entry), rank: 0)]
        if let date = entry.modified {
            details.append(StatusDetail(compactDate(date, now: now, timeZone: timeZone), rank: 1))
        }
        if let mode = entry.permissions, entry.kind != .brokenLink {
            details.append(StatusDetail(permissions(mode), rank: 2))
        }
        if entry.isOnlineOnly { details.append(StatusDetail(CloudText.onlineOnly, rank: 0)) }
        return StatusItem(name: entry.name, details: details)
    }

    /// `22.19 kB`, `22.19 kB (link)`, `folder`, `package`, `folder link`, `broken link`.
    public static func sizeOrKind(_ entry: Entry) -> String {
        switch entry.kind {
        case .folder: L10n.tr("status.kind.folder")
        case .package: L10n.tr("status.kind.package")
        case .linkToFolder: L10n.tr("status.kind.folderLink")
        case .brokenLink: L10n.tr("status.kind.brokenLink")
        case .file: entry.size.map { SizeText.string(bytes: $0) } ?? L10n.tr("status.kind.file")
        case .linkToFile: L10n.tr("status.kind.linkSuffix", entry.size.map { SizeText.string(bytes: $0) } ?? L10n.tr("status.kind.file"))
        }
    }

    /// `rwxr-xr-x`, with `s`/`S` for setuid/setgid and `t`/`T` for sticky, as `ls -l`.
    public static func permissions(_ mode: UInt16) -> String {
        let special: [(UInt16, Character, Character)] = [(0o4000, "s", "S"), (0o2000, "s", "S"), (0o1000, "t", "T")]
        var out = ""
        for (index, shift) in [6, 3, 0].enumerated() {
            let bits = (mode >> UInt16(shift)) & 0o7
            out.append(bits & 0o4 != 0 ? "r" : "-")
            out.append(bits & 0o2 != 0 ? "w" : "-")
            let executable = bits & 0o1 != 0
            let (flag, on, off) = special[index]
            if mode & flag != 0 {
                out.append(executable ? on : off)
            } else {
                out.append(executable ? "x" : "-")
            }
        }
        return out
    }

    /// The short month names of the app's language (`Nov`, `нояб.`, `11月`; 026).
    private static let months: [String] = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = L10n.locale
        return calendar.shortMonthSymbols
    }()

    /// `27 Nov 22:57` this year, `27 Nov 2024` another year (FR-005).
    public static func compactDate(_ date: Date, now: Date = Date(), timeZone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        guard let year = c.year, let month = c.month, let day = c.day, let hour = c.hour, let minute = c.minute,
              months.indices.contains(month - 1) else { return "" }
        if calendar.component(.year, from: now) != year {
            return L10n.tr("status.date.dayMonthYear", String(day), months[month - 1], String(year))
        }
        return L10n.tr("status.date.dayMonth", String(day), months[month - 1]) + " " + two(hour) + ":" + two(minute)
    }

    private static func two(_ value: Int) -> String { value < 10 ? "0\(value)" : "\(value)" }

    // MARK: - Connection (030)

    /// The connection item for a server tab; nil for local folders.
    public static func connection(_ state: ConnectionState?, isRemote: Bool, isStale: Bool) -> ConnectionStatus? {
        guard isRemote else { return nil }
        if isStale { return ConnectionStatus(text: RemoteText.disconnected, isAction: true) }
        switch state {
        case .connected: return ConnectionStatus(text: RemoteText.connected, isAction: false)
        case .connecting: return ConnectionStatus(text: RemoteText.connecting, isAction: false)
        case .disconnected: return ConnectionStatus(text: RemoteText.disconnected, isAction: true)
        case .notConnected, .failed, nil: return ConnectionStatus(text: RemoteText.notConnected, isAction: true)
        }
    }

    // MARK: - Right part

    /// Totals, or the marked items. `knownFolderBytes` answers a folder's size only when an explicit
    /// calculation already found it (FR-009); it is never asked to compute one.
    public static func totals(rows: [Row], selection: Selection,
                              knownFolderBytes: (URL) -> Int64? = { _ in nil }) -> StatusTotals {
        var files = 0, folders = 0
        var selected = 0, bytes: Int64 = 0, unknownFolders = 0, sized = 0
        for row in rows {
            guard let entry = row.entry else { continue }
            let isFolder = entry.kind.isFolderLike
            if isFolder { folders += 1 } else { files += 1 }
            guard selection.isSelected(name: entry.identity) else { continue }
            selected += 1
            if isFolder {
                if let known = knownFolderBytes(entry.url) {
                    bytes += known
                    sized += 1
                } else {
                    unknownFolders += 1
                }
            } else {
                bytes += entry.size ?? 0
                sized += 1
            }
        }
        if selected > 0 {
            var text = L10n.plural("status.selected", selected) + separator
            if sized == 0 {
                text += CopyText.count(unknownFolders, .folder)
            } else {
                text += SizeText.string(bytes: bytes)
                if unknownFolders > 0 { text += " + " + CopyText.count(unknownFolders, .folder) }
            }
            return StatusTotals(text: text, isSelection: true)
        }
        var parts: [String] = []
        if files > 0 { parts.append(CopyText.count(files, .file)) }
        if folders > 0 { parts.append(CopyText.count(folders, .folder)) }
        return StatusTotals(text: parts.isEmpty ? noItems : parts.joined(separator: L10n.tr("list.separator")), isSelection: false)
    }

    // MARK: - Fitting

    /// Picks the richest detail tier that leaves the name at least `minName` (or its full width when
    /// shorter) within `available`; the name then takes what is left, truncated in the middle. When
    /// nothing fits, the poorest tier, the name at its minimum and the details shortened.
    public static func fit(nameWidth: Double, detailWidths: [Double], gap: Double, available: Double,
                           minName: Double = minNameWidth) -> StatusFit {
        let available = max(0, available)
        let floor = min(nameWidth, minName)
        for (tier, detail) in detailWidths.enumerated() {
            let spacing = detail > 0 ? gap : 0
            if floor + spacing + detail <= available {
                return StatusFit(tier: tier, nameWidth: min(nameWidth, available - spacing - detail), detailWidth: detail)
            }
        }
        let last = max(0, detailWidths.count - 1)
        let name = min(floor, available)
        let detail = detailWidths.isEmpty ? 0 : max(0, available - name - gap)
        return StatusFit(tier: last, nameWidth: name, detailWidth: min(detail, detailWidths.last ?? 0))
    }

    // MARK: - VoiceOver

    /// The bar's value: the item with every detail, then the totals (FR-012).
    public static func accessibilityValue(item: StatusItem?, totals: StatusTotals) -> String {
        guard let item else { return totals.text }
        let parts = [item.name] + item.details.map(\.text)
        return L10n.tr("status.spoken", parts.joined(separator: L10n.tr("list.separator")), totals.text)
    }
}
