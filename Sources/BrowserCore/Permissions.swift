import Foundation

// 031 US3: Permissions and Info (⌘I). The rwx grid, the octal field and what Apply does to each item. Pure.

/// One permission bit across the items: all have it, none has it, or they differ.
public enum Tri: Sendable, Equatable {
    case on, off, mixed
}

/// The twelve mode bits as the dialog edits them (data-model.md `PermissionEdit`).
public struct PermissionEdit: Sendable, Equatable {
    /// The bits in display order: setuid, setgid, sticky, then owner r w x, group r w x, others r w x.
    public static let masks: [UInt16] = [0o4000, 0o2000, 0o1000, 0o400, 0o200, 0o100, 0o40, 0o20, 0o10, 0o4, 0o2, 0o1]
    public static let executeMasks: UInt16 = 0o111

    public var bits: [Tri]

    public init(bits: [Tri]) {
        precondition(bits.count == 12)
        self.bits = bits
    }

    /// From the items' modes: on where every mode has the bit, off where none, mixed otherwise. No modes: all off.
    public init(modes: [UInt16]) {
        bits = Self.masks.map { mask in
            let set = modes.filter { $0 & mask != 0 }.count
            if modes.isEmpty || set == 0 { return .off }
            return set == modes.count ? .on : .mixed
        }
    }

    /// The bit of `who` (0 owner, 1 group, 2 others) and `what` (0 read, 1 write, 2 execute).
    public func grid(_ who: Int, _ what: Int) -> Tri { bits[3 + who * 3 + what] }

    public mutating func set(_ who: Int, _ what: Int, _ value: Tri) { bits[3 + who * 3 + what] = value }

    /// Four characters: specials, owner, group, others; a digit with any mixed bit is `?`.
    public var octalText: String {
        (0..<4).map { digit in
            let slice = bits[digit * 3..<digit * 3 + 3]
            if slice.contains(.mixed) { return "?" }
            let value = slice.enumerated().reduce(0) { $0 + ($1.element == .on ? (4 >> $1.offset) : 0) }
            return String(value)
        }.joined()
    }

    /// `rw-r--r--` (with `s`/`t` for specials), or nil when a bit differs between the items.
    public var rwxText: String? {
        guard !bits.contains(.mixed) else { return nil }
        var out = ""
        for who in 0..<3 {
            out += grid(who, 0) == .on ? "r" : "-"
            out += grid(who, 1) == .on ? "w" : "-"
            let x = grid(who, 2) == .on
            let special = bits[who] == .on
            switch (who, special, x) {
            case (2, true, true): out += "t"
            case (2, true, false): out += "T"
            case (_, true, true): out += "s"
            case (_, true, false): out += "S"
            default: out += x ? "x" : "-"
            }
        }
        return out
    }

    /// The octal field's text read against `base` (what the grid showed): 3 or 4 characters of `0-7`, `?`, `-` or
    /// `–`. Three characters leave the special bits as in `base`; `?` or a dash leaves that digit's bits as in
    /// `base`. Nil when the text isn't that.
    public init?(octal text: String, base: PermissionEdit) {
        let characters = Array(text.trimmingCharacters(in: .whitespaces))
        guard characters.count == 3 || characters.count == 4 else { return nil }
        var bits = base.bits
        let offset = characters.count == 3 ? 1 : 0
        for (index, character) in characters.enumerated() {
            let digit = index + offset
            if character == "?" || character == "-" || character == "–" { continue }
            guard let value = character.wholeNumberValue, (0...7).contains(value), character.isASCII else { return nil }
            for bit in 0..<3 { bits[digit * 3 + bit] = value & (4 >> bit) != 0 ? .on : .off }
        }
        self.bits = bits
    }

    /// `mode` after Apply: on sets, off clears, mixed keeps. With `onlyFoldersX` an execute bit being set reaches a
    /// file only when it already has an execute bit (chmod's `X`, research R5).
    public func applied(to mode: UInt16, isFolder: Bool, onlyFoldersX: Bool) -> UInt16 {
        var out = mode
        let fileWithoutX = !isFolder && mode & Self.executeMasks == 0
        for (mask, tri) in zip(Self.masks, bits) {
            switch tri {
            case .on:
                if onlyFoldersX, mask & Self.executeMasks != 0, fileWithoutX { continue }
                out |= mask
            case .off: out &= ~mask
            case .mixed: break
            }
        }
        return out
    }

    /// Whether the edit differs from `base` (Apply is dimmed until it does).
    public func differs(from base: PermissionEdit) -> Bool { bits != base.bits }
}

/// An item's owner and group as the server lists them (research R6).
public struct OwnerFacts: Sendable, Equatable, Hashable {
    public let user: String
    public let uid: String
    public let group: String
    public let gid: String

    public init(user: String, uid: String, group: String, gid: String) {
        self.user = user
        self.uid = uid
        self.group = group
        self.gid = gid
    }

    /// "deploy (1001) · group www (33)"; a name that is its own id is shown once.
    public var display: String {
        L10n.tr("srv.perm.ownerValue", Self.part(user, uid), Self.part(group, gid))
    }

    static func part(_ name: String, _ id: String) -> String {
        name == id || name.isEmpty ? id : "\(name) (\(id))"
    }

    /// The listing's owner and group columns by item name: `numeric` from `ls -lna`, `named` from `ls -la`.
    public static func pair(numeric: [String], named: [String]) -> [String: OwnerFacts] {
        let ids = columns(numeric)
        let names = columns(named)
        var out: [String: OwnerFacts] = [:]
        for (name, id) in ids {
            let named = names[name] ?? id
            out[name] = OwnerFacts(user: named.0, uid: id.0, group: named.1, gid: id.1)
        }
        return out
    }

    /// Name → (owner, group) of `ls -l` lines; `.` is kept (the folder itself), `..` dropped.
    static func columns(_ lines: [String]) -> [String: (String, String)] {
        var out: [String: (String, String)] = [:]
        for line in lines {
            let parts = line.split(separator: " ", maxSplits: 8, omittingEmptySubsequences: true)
            guard parts.count == 9, parts[0].count >= 10, let split = SFTPListingParser.split(line) else { continue }
            if split.name == ".." { continue }
            out[split.name] = (String(parts[2]), String(parts[3]))
        }
        return out
    }
}
