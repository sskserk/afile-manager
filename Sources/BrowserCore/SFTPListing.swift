import Foundation

// 030: reading `ls -lnaf` / `ls -lna <file>` lines (research R4). With `-n` the client formats each line itself:
// `<mode> <links> <uid> <gid> <size> <Mon> <day> <HH:MM | YYYY> <name>`, months in English under the pinned
// locale. Pure; `now` and the calendar are injected.

/// How exact a modification date is.
public enum DatePrecision: Sendable, Equatable, Hashable {
    /// Read from the disk (local entries).
    case exact
    /// `HH:MM` lines: the last six months.
    case minute
    /// `YYYY` lines: only the day.
    case day
}

/// A server item's size and date as listed (the editor's change check, moves).
public struct RemoteFileStamp: Sendable, Equatable {
    public let size: Int64
    public let modified: Date
    public let precision: DatePrecision

    public init(size: Int64, modified: Date, precision: DatePrecision) {
        self.size = size
        self.modified = modified
        self.precision = precision
    }

    /// Same size and the same date at the coarser of the two precisions.
    public func matches(_ other: RemoteFileStamp, calendar: Calendar = .current) -> Bool {
        guard size == other.size else { return false }
        let coarse: Calendar.Component = (precision == .day || other.precision == .day) ? .day : .minute
        return calendar.isDate(modified, equalTo: other.modified, toGranularity: coarse)
    }
}

/// One listing's entries.
public struct SFTPListing: Sendable, Equatable {
    public let entries: [Entry]
    /// Lines that could not be read (a name with a line break splits a line, R4).
    public let unreadableLines: Int

    public init(entries: [Entry], unreadableLines: Int) {
        self.entries = entries
        self.unreadableLines = unreadableLines
    }
}

public enum SFTPListingParser {
    static let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]

    /// One line split into its eight fields and the name; nil when malformed.
    struct Line {
        let mode: String
        let size: Int64
        let month: Int
        let day: Int
        let timeOrYear: String
        let name: String
    }

    static func split(_ text: String) -> Line? {
        var scalars = Substring(text)
        var fields: [Substring] = []
        for _ in 0..<8 {
            scalars = scalars.drop(while: { $0 == " " })
            guard let end = scalars.firstIndex(of: " ") else { return nil }
            fields.append(scalars[..<end])
            scalars = scalars[end...]
        }
        // Exactly one space after the eighth field; the rest, leading spaces included, is the name.
        guard scalars.hasPrefix(" ") else { return nil }
        var name = String(scalars.dropFirst())
        // `ls` of a path prints each item with that path in front (`/srv/site/a.txt`, `/srv/site/.`); a name never
        // holds a `/`, so only what follows the last one is the name (found against a real server).
        if let slash = name.lastIndex(of: "/") { name = String(name[name.index(after: slash)...]) }
        guard !name.isEmpty, fields[0].count >= 10,
              let size = Int64(fields[4]),
              let month = months.firstIndex(of: String(fields[5])),
              let day = Int(fields[6]), (1...31).contains(day) else { return nil }
        return Line(mode: String(fields[0]), size: size, month: month + 1, day: day, timeOrYear: String(fields[7]),
                    name: name)
    }

    /// The date of a line: `HH:MM` lines get the year that doesn't put them in the future (the client
    /// prints `HH:MM` only for the past six months).
    static func date(_ line: Line, now: Date, calendar: Calendar) -> (Date, DatePrecision)? {
        var components = DateComponents(month: line.month, day: line.day)
        if line.timeOrYear.contains(":") {
            let parts = line.timeOrYear.split(separator: ":")
            guard parts.count == 2, let hour = Int(parts[0]), let minute = Int(parts[1]),
                  (0...23).contains(hour), (0...59).contains(minute) else { return nil }
            components.hour = hour
            components.minute = minute
            let year = calendar.component(.year, from: now)
            components.year = year
            guard var date = calendar.date(from: components) else { return nil }
            if date > now {
                components.year = year - 1
                guard let earlier = calendar.date(from: components) else { return nil }
                date = earlier
            }
            return (date, .minute)
        }
        guard let year = Int(line.timeOrYear) else { return nil }
        components.year = year
        guard let date = calendar.date(from: components) else { return nil }
        return (date, .day)
    }

    /// `rwxr-xr-x` from the mode text (the nine characters after the type), and its bits.
    static func rights(_ mode: String) -> (String, UInt16)? {
        let characters = Array(mode.dropFirst().prefix(9))
        guard characters.count == 9 else { return nil }
        var bits: UInt16 = 0
        let specials: [UInt16] = [0o4000, 0o2000, 0o1000]
        for group in 0..<3 {
            let r = characters[group * 3], w = characters[group * 3 + 1], x = characters[group * 3 + 2]
            let shift = UInt16(6 - group * 3)
            if r == "r" { bits |= 0o4 << shift }
            if w == "w" { bits |= 0o2 << shift }
            switch x {
            case "x": bits |= 0o1 << shift
            case "s", "t": bits |= (0o1 << shift) | specials[group]
            case "S", "T": bits |= specials[group]
            default: break
            }
        }
        return (String(characters), bits)
    }

    /// A name the client printed with `\ooo` escapes (control bytes, invalid UTF-8) can't be sent back.
    static func isEscaped(_ name: String) -> Bool {
        name.range(of: #"\\[0-3][0-7]{2}"#, options: .regularExpression) != nil || !SFTPQuote.isUsable(name)
    }

    /// The entries of a folder listing; `.` and `..` dropped, malformed lines counted.
    public static func parse(lines: [String], folder: RemoteRef, now: Date, calendar: Calendar) -> SFTPListing {
        var entries: [Entry] = []
        var unreadable = 0
        for text in lines {
            if text.isEmpty { continue }
            guard let line = split(text), let (modified, precision) = date(line, now: now, calendar: calendar) else {
                unreadable += 1
                continue
            }
            if line.name == "." || line.name == ".." { continue }
            let kind: EntryKind = switch line.mode.first {
            case "d": .folder
            case "l": .linkToFile
            default: .file
            }
            let rights = rights(line.mode)
            let url = RemoteURL.make(folder.with(path: RemotePath.appending(line.name, to: folder.path)))
            var entry = Entry(url: url, name: line.name, kind: kind, size: kind == .file ? line.size : nil,
                              modified: modified, isHidden: line.name.hasPrefix("."), permissions: rights?.1)
            entry.modifiedPrecision = precision
            entry.remoteRights = rights?.0
            entry.isUnusableName = isEscaped(line.name)
            entries.append(entry)
        }
        return SFTPListing(entries: entries, unreadableLines: unreadable)
    }

    /// One `ls -lna <file>` line: the item's size and date.
    public static func parseItem(_ text: String, now: Date, calendar: Calendar) -> RemoteFileStamp? {
        guard let line = split(text), let (date, precision) = date(line, now: now, calendar: calendar) else { return nil }
        return RemoteFileStamp(size: line.size, modified: date, precision: precision)
    }
}
