import CArchive
import Foundation
import Testing
@testable import BrowserCore

/// 050 T-LIST: a 100,000-entry archive is listed within the folder-listing budget (10,000 entries < 1 s there, so
/// 100,000 < 10 s), and its top folder becomes pane rows. `FM_ARCHIVE_MILLION=1` also measures 1,000,000 entries
/// (plan risk; prints the time, no budget).
@Suite(.serialized) struct ArchivePerformanceTests {
    /// A tar of `count` empty files, 1,000 per folder (written straight through libarchive, quick to make).
    func bigTar(_ count: Int, in tree: TempTree) throws -> URL {
        let url = tree.root.appending(path: "big-\(count).tar")
        let w = try #require(archive_write_new())
        defer { archive_write_free(w) }
        archive_write_set_format_pax_restricted(w)
        #expect(archive_write_open_filename(w, url.path) == ARCHIVE_OK)
        let e = try #require(archive_entry_new())
        defer { archive_entry_free(e) }
        for i in 0..<count {
            archive_entry_clear(e)
            archive_entry_set_pathname(e, "folder\(i / 1000)/file\(i).txt")
            archive_entry_set_filetype(e, 0o100000)
            archive_entry_set_perm(e, 0o644)
            archive_entry_set_size(e, 0)
            archive_entry_set_mtime(e, 1_700_000_000, 0)
            archive_write_header(w, e)
        }
        archive_write_close(w)
        return url
    }

    func measure(_ count: Int) throws -> (Duration, ArchiveListing) {
        let tree = try TempTree()
        let tar = try bigTar(count, in: tree)
        var listing: ArchiveListing?
        let elapsed = try ContinuousClock().measure {
            let read = try ArchiveReader.list(tar)
            let ref = ArchiveRef(archive: tar, inner: "folder3")
            _ = try #require(ArchiveFolder.listing(read, ref: ref))
            listing = read
        }
        return (elapsed, try #require(listing))
    }

    @Test func hundredThousandEntries() throws {
        let (elapsed, listing) = try measure(100_000)
        #expect(listing.items.count(where: { !$0.isFolder }) == 100_000)
        #expect(elapsed < .seconds(10), "100k entries took \(elapsed)")
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["FM_ARCHIVE_MILLION"] == "1"))
    func millionEntries() throws {
        let before = Self.footprint()
        let (elapsed, listing) = try measure(1_000_000)
        let after = Self.footprint()
        let rebuild = ContinuousClock().measure { _ = ArchiveListing(archive: listing.archive, format: listing.format, items: listing.items) }
        print("050 plan risk: 1,000,000 entries listed in \(elapsed) (folders made in \(rebuild)); footprint +\((after &- before) >> 20) MB")
        #expect(listing.items.count(where: { !$0.isFolder }) == 1_000_000)
    }

    static func footprint() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return result == KERN_SUCCESS ? info.phys_footprint : 0
    }
}
