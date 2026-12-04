import Foundation
import Testing
@testable import BrowserCore

/// 030 T009: `ls -lnaf` lines as OpenSSH's client formats them (research R4).
@Suite struct SFTPListingTests {
    static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    static func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 0, _ min: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
    }

    let folder = RemoteRef(connection: ConnectionID(), path: "/home/deploy")
    let now = date(2026, 12, 3, 12, 0)

    func parse(_ lines: [String], now: Date? = nil) -> SFTPListing {
        SFTPListingParser.parse(lines: lines, folder: folder, now: now ?? self.now, calendar: Self.calendar)
    }

    @Test func bothDateForms() throws {
        let listing = parse([
            "drwxr-xr-x    ? 1000     1000         4096 Dec  1 14:03 releases",
            "-rw-r--r--    ? 1000     1000          412 Mar  1  2024 notes.txt",
        ])
        #expect(listing.unreadableLines == 0)
        let releases = try #require(listing.entries.first)
        #expect(releases.name == "releases")
        #expect(releases.kind == .folder)
        #expect(releases.size == nil)
        #expect(releases.modified == Self.date(2026, 12, 1, 14, 3))
        #expect(releases.modifiedPrecision == .minute)
        #expect(releases.remoteRights == "rwxr-xr-x")
        #expect(releases.permissions == 0o755)
        #expect(RemoteURL.ref(of: releases.url) == RemoteRef(connection: folder.connection, path: "/home/deploy/releases"))
        let notes = listing.entries[1]
        #expect(notes.kind == .file)
        #expect(notes.size == 412)
        #expect(notes.modified == Self.date(2024, 3, 1))
        #expect(notes.modifiedPrecision == .day)
        #expect(notes.ext == "txt")
    }

    @Test func yearRollover() throws {
        // Read on January 1st: "Dec 31 23:59" is last year's, "Jan  1 00:00" this year's.
        let newYear = Self.date(2027, 1, 1, 0, 30)
        let listing = parse([
            "-rw-r--r--    ? 0        0               1 Dec 31 23:59 old.txt",
            "-rw-r--r--    ? 0        0               1 Jan  1 00:00 new.txt",
        ], now: newYear)
        #expect(listing.entries[0].modified == Self.date(2026, 12, 31, 23, 59))
        #expect(listing.entries[1].modified == Self.date(2027, 1, 1, 0, 0))
    }

    @Test func awkwardNames() {
        let listing = parse([
            "-rw-r--r--    ? 1000     1000            5 Dec  1 14:03 my file.txt",
            "-rw-r--r--    ? 1000     1000            5 Dec  1 14:03   leading spaces",
            "-rw-r--r--    ? 1000     1000            5 Dec  1 14:03 Ünïcödé 文件.md",
            "-rw-r--r--    ? 1000     1000            5 Dec  1 14:03 a -> b",
            "-rw-r--r--    ? 1000     1000            5 Dec  1 14:03 bad\\001name",
            "-rw-r--r--    ? 1000     1000            5 Dec  1 14:03 .hidden",
        ])
        #expect(listing.entries.map(\.name) == ["my file.txt", "  leading spaces", "Ünïcödé 文件.md", "a -> b",
                                                "bad\\001name", ".hidden"])
        #expect(listing.entries.map(\.isUnusableName) == [false, false, false, false, true, false])
        #expect(listing.entries[5].isHidden)
        #expect(!listing.entries[0].isHidden)
    }

    @Test func kindsDotsAndMalformedLines() {
        let listing = parse([
            "drwxr-xr-x    ? 1000     1000         4096 Dec  1 14:03 .",
            "drwxr-xr-x    ? 0        0            4096 Dec  1 14:03 ..",
            "lrwxrwxrwx    ? 0        0              11 Nov 30 09:12 current",
            "crw-rw-rw-    ? 0        0               0 Nov 30 09:12 null",
            "srwxr-xr-x    ? 0        0               0 Nov 30 09:12 sock",
            "prw-r--r--    ? 0        0               0 Nov 30 09:12 fifo",
            "this is not a listing line",
            "-rw-r--r--    ? 0        0              xx Nov 30 09:12 badsize",
            "-rw-r--r--    ? 0        0               1 Foo 30 09:12 badmonth",
            "",
        ])
        #expect(listing.entries.map(\.name) == ["current", "null", "sock", "fifo"])
        #expect(listing.entries.map(\.kind) == [.linkToFile, .file, .file, .file])
        #expect(listing.entries[0].size == nil)
        #expect(listing.unreadableLines == 3)
    }

    @Test func rightsToPermissions() {
        #expect(SFTPListingParser.rights("drwxr-xr-x")?.1 == 0o755)
        #expect(SFTPListingParser.rights("-rw-------")?.1 == 0o600)
        #expect(SFTPListingParser.rights("-rwsr-xr-x")?.1 == 0o4755)
        #expect(SFTPListingParser.rights("-rwxr-Sr--")?.1 == 0o2744)
        #expect(SFTPListingParser.rights("drwxrwxrwt")?.1 == 0o1777)
        #expect(SFTPListingParser.rights("drwxrwxrwT")?.0 == "rwxrwxrwT")
        #expect(SFTPListingParser.rights("d") == nil)
    }

    @Test func parseItemForChecks() throws {
        let stamp = try #require(SFTPListingParser.parseItem(
            "-rw-r--r--    ? 1000     1000       123456 Dec  1 14:03 /srv/site/a.css", now: now, calendar: Self.calendar))
        #expect(stamp == RemoteFileStamp(size: 123_456, modified: Self.date(2026, 12, 1, 14, 3), precision: .minute))
        #expect(SFTPListingParser.parseItem("garbage", now: now, calendar: Self.calendar) == nil)
        let day = RemoteFileStamp(size: 5, modified: Self.date(2024, 3, 1), precision: .day)
        let minute = RemoteFileStamp(size: 5, modified: Self.date(2024, 3, 1, 10, 4), precision: .minute)
        #expect(day.matches(minute, calendar: Self.calendar))
        #expect(!minute.matches(RemoteFileStamp(size: 5, modified: Self.date(2024, 3, 1, 10, 5), precision: .minute),
                                calendar: Self.calendar))
        #expect(!day.matches(RemoteFileStamp(size: 6, modified: Self.date(2024, 3, 1), precision: .day), calendar: Self.calendar))
    }

    @Test func dayPrecisionDateText() {
        let date = Self.date(2024, 3, 1, 10, 4)
        let utc = TimeZone(identifier: "UTC")!
        #expect(DateText.string(date, precision: .day, timeZone: utc) == "2024-03-01")
        #expect(DateText.string(date, precision: .minute, timeZone: utc) == "2024-03-01 10:04")
        #expect(DateText.string(nil, precision: .day) == "")
    }
}
