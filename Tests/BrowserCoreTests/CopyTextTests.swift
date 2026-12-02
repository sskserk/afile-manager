import Foundation
import Testing
@testable import BrowserCore

@Suite struct CopyTextTests {
    func summary(files: Int = 0, folders: Int = 0, skipped: Int = 0) -> CopySummary {
        var s = CopySummary()
        s.filesCopied = files
        s.foldersCopied = folders
        s.skipped = skipped
        return s
    }

    @Test func titlesAndScanLine() {
        #expect(CopyText.dialogTitle(isFolder: false) == "Copy 1 file")
        #expect(CopyText.dialogTitle(isFolder: true) == "Copy 1 folder")
        #expect(CopyText.scanLine(ScanTotals(bytes: 1_200_000, files: 3, folders: 1)) == "1.20 MB / 3 files / 1 folder")
        #expect(CopyText.scanLine(ScanTotals(bytes: 1, files: 1, folders: 0)) == "1 byte / 1 file / 0 folders")
        #expect(CopyText.spaceLine(free: 120_500_000_000, total: 500_000_000_000) == "120.50 GB free of 500.00 GB")
        #expect(CopyText.count(1_234, .file) == "1,234 files")
    }

    @Test func summaries() {
        #expect(CopyText.summary(summary(files: 1)) == "Copied 1 file.")
        #expect(CopyText.summary(summary(files: 3, folders: 2)) == "Copied 3 files and 2 folders.")
        #expect(CopyText.summary(summary(folders: 2)) == "Copied 2 folders.")
        #expect(CopyText.summary(summary(files: 1, skipped: 2)) == "Copied 1 file, skipped 2 files (already at the target).")
        #expect(CopyText.summary(summary(skipped: 1)) == "Copy complete: file already at the target, not copied.")
        #expect(CopyText.summary(summary(skipped: 4))
            == "Copy complete: skipped all 4 files (already at the target), nothing was copied.")
    }

    @Test func clashCard() {
        #expect(CopyText.clashLines(.sameKind, name: "a") == ["1 file already exists. What do you want to do with it?"])
        #expect(CopyText.clashLines(.merge, name: "F")
            == ["1 folder already exists there, so its contents will merge.", "If a file inside it already exists:"])
        #expect(CopyText.clashLines(.crossKind(existingIsFolder: true), name: "a")
            == ["“a” is already there as a folder.", "You’ll be asked: skip it or copy it under a new name."])
        #expect(CopyText.dialogPolicies.map { CopyText.policyLabel($0, merge: false) }
            == ["Skip", "Overwrite", "Overwrite if smaller", "Overwrite if older", "Ask later"])
        #expect(CopyText.policyLabel(.ask, merge: true) == "Ask for each")
    }

    @Test func progressLines() {
        #expect(CopyText.progressTitle(.scanning) == "Verifying before copy…")
        #expect(CopyText.progressTitle(.copying) == "Copying…")
        #expect(CopyText.progressTitle(.cancelling) == "Canceling…")
        #expect(CopyText.bytesOf(done: 1_200_000, total: 5_000_000) == "1.20 MB of 5.00 MB")
        #expect(CopyText.filesOf(done: 3, total: 10) == "3 of 10 files")
        #expect(CopyText.filesOf(done: 0, total: 1) == "0 of 1 file")

        var p = CopyProgress(phase: .copying)
        p.filesTotal = 10
        p.filesDone = 3
        p.bytesTotal = 30_000_000
        p.bytesDone = 10_000_000
        p.bytesWritten = 10_000_000
        p.elapsed = .seconds(2)
        #expect(CopyText.detailLine(p) == "7 files left · 5.00 MB/s · 4 s left")
        p.elapsed = .milliseconds(500)
        #expect(CopyText.detailLine(p) == "7 files left")
    }

    @Test func durations() {
        #expect(CopyText.duration(seconds: 0) == "less than a second")
        #expect(CopyText.duration(seconds: 12) == "12 s")
        #expect(CopyText.duration(seconds: 184) == "3 min 4 s")
        #expect(CopyText.duration(seconds: 120) == "2 min")
        #expect(CopyText.duration(seconds: 3_900) == "1 h 5 min")
    }

    @Test func promptFacts() {
        let utc = TimeZone(identifier: "UTC")!
        let big = ItemFacts(kind: .file, size: 2_000, modified: Date(timeIntervalSince1970: 0))
        let small = ItemFacts(kind: .file, size: 1_000, modified: Date(timeIntervalSince1970: 60))
        #expect(CopyText.factsLine(big, comparedWith: small, timeZone: utc) == "2.00 kB (larger) · 1970-01-01 00:00")
        #expect(CopyText.factsLine(small, comparedWith: big, timeZone: utc) == "1.00 kB · 1970-01-01 00:01 (newer)")
        #expect(CopyText.existingLabel(ItemFacts(kind: .folder, size: nil, modified: nil)) == "Existing folder:")
        #expect(CopyText.crossKindNote(existingIsFolder: true)
            == "The target exists and is a folder. This app doesn’t replace one with the other; skip it or copy it under a new name.")
    }

    @Test func failureTextsAndClassification() throws {
        let tree = try TempTree()
        let src = try tree.file("a", bytes: 1)
        let dst = tree.root.appending(path: "R/a")
        #expect(CopyFailure.classify(errno: ENOSPC, source: src, destination: dst).kind == .destinationFull)
        #expect(CopyFailure.classify(errno: EROFS, source: src, destination: dst).kind == .destinationReadOnly)
        #expect(CopyFailure.classify(errno: ENOENT, source: src, destination: dst).kind == .destinationGone)
        #expect(CopyFailure.classify(errno: ENOENT, source: tree.root.appending(path: "gone"), destination: dst).kind == .sourceGone)
        #expect(CopyFailure.classify(errno: EACCES, source: src, destination: dst).kind == .destinationNotWritable)
        chmod(src.path, 0o000)
        #expect(CopyFailure.classify(errno: EACCES, source: src, destination: dst).kind == .sourceUnreadable)
        #expect(CopyFailure.classify(errno: EIO, source: src, destination: dst).kind == .other)
        let full = CopyFailure(.destinationFull, path: "/x")
        #expect(full.title == "Destination is full")
        #expect(full.message == "The destination ran out of space before everything was written.")
        #expect(CopyFailure(.intoItself, path: "/x").title == "Can’t copy a folder into itself")
        #expect(CopyFailure(.other, path: "/x", reason: "boom").details == "/x — boom")
    }
}
