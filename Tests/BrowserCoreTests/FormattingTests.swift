import Foundation
import Testing
@testable import BrowserCore

@Suite struct FormattingTests {
    @Test(arguments: [
        (Int64(0), "0 bytes"),
        (1, "1 byte"),
        (999, "999 bytes"),
        (1000, "1.00 kB"),
        (1234, "1.23 kB"),
        (12_345_678, "12.35 MB"),
        (999_999, "1000.00 kB"),
        (1_000_000, "1.00 MB"),
        (1_240_000, "1.24 MB"),
        (5_000_000_000, "5.00 GB"),
        (2_000_000_000_000, "2.00 TB"),
        (3_000_000_000_000_000, "3.00 PB"),
        (Int64.max, "9223.37 PB"),
    ])
    func sizes(bytes: Int64, text: String) {
        #expect(SizeText.string(bytes: bytes) == text)
    }

    @Test func folderLikeEntriesShowDir() {
        #expect(SizeText.string(for: entry("Docs", .folder)) == "<dir>")
        #expect(SizeText.string(for: entry("X.app", .package)) == "<dir>")
        #expect(SizeText.string(for: entry("ln", .linkToFolder)) == "<dir>")
        #expect(SizeText.string(for: entry("broken", .brokenLink, size: 10)) == "")
        #expect(SizeText.string(for: entry("unknown.txt", .file, size: nil)) == "")
    }

    @Test func dates() throws {
        let utc = try #require(TimeZone(identifier: "UTC"))
        let date = Date(timeIntervalSince1970: 1_796_047_500) // 2026-11-30 14:05 UTC
        #expect(DateText.string(date, timeZone: utc) == "2026-11-30 14:05")
        #expect(DateText.string(Date(timeIntervalSince1970: 0), timeZone: utc) == "1970-01-01 00:00")
        let tokyo = try #require(TimeZone(identifier: "Asia/Tokyo"))
        #expect(DateText.string(date, timeZone: tokyo) == "2026-11-30 23:05")
        #expect(DateText.string(nil) == "")
    }

    @Test func accessibilityLabels() throws {
        let utc = try #require(TimeZone(identifier: "UTC"))
        let date = Date(timeIntervalSince1970: 1_796_047_500)
        #expect(AccessibilityText.row(.entry(entry("report.pdf", size: 1_240_000, modified: date)), timeZone: utc)
            == "report.pdf, file, 1.24 MB, modified 2026-11-30 14:05")
        #expect(AccessibilityText.row(.entry(entry("Docs", .folder, modified: date)), timeZone: utc)
            == "Docs, folder, modified 2026-11-30 14:05")
        #expect(AccessibilityText.row(.entry(entry(".zshrc", size: 3)), timeZone: utc)
            == ".zshrc, file, 3 bytes, hidden")
        #expect(AccessibilityText.row(.entry(entry("gone", .brokenLink)), timeZone: utc) == "gone, broken link")
        #expect(AccessibilityText.row(.parent(URL(filePath: "/Users/me/Documents/"))) == "Back to Documents")
    }

    /// 030 T025: a server date known only to the day shows without a time.
    @Test func dayPrecisionDates() {
        let utc = TimeZone(identifier: "UTC")!
        let date = Date(timeIntervalSince1970: 1_709_251_200) // 2024-03-01 00:00 UTC
        #expect(DateText.string(date, precision: .day, timeZone: utc) == "2024-03-01")
        #expect(DateText.string(date, precision: .minute, timeZone: utc) == "2024-03-01 00:00")
        #expect(DateText.string(date, precision: .exact, timeZone: utc) == "2024-03-01 00:00")
    }
}
