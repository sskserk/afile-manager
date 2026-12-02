import Foundation
import Synchronization
import Testing
@testable import BrowserCore

/// 022: Delete. Every write happens in a temporary folder; the trash step is a move into a temporary
/// "Trash" folder, so nothing reaches the user's real Trash. Cloud paths are made up under a fake home
/// with a placeholder account.
@Suite struct DeleteTests {
    let home = URL(filePath: "/Users/test", directoryHint: .isDirectory)
    var drive: String { "/Users/test/Library/CloudStorage/GoogleDrive-user@example.com" }

    func file(_ path: String) -> DeleteItem { DeleteItem(url: URL(filePath: path), kind: .file) }
    func folder(_ path: String) -> DeleteItem { DeleteItem(url: URL(filePath: path, directoryHint: .isDirectory), kind: .folder) }

    // MARK: Items

    @Test func itemsFromEntriesTreatLinksAsLinksAndPackagesAsFolders() {
        #expect(DeleteItem(entry: entry("a.txt", .file, size: 5)).kind == .file)
        #expect(DeleteItem(entry: entry("a.txt", .file, size: 5)).size == 5)
        #expect(DeleteItem(entry: entry("App.app", .package)).kind == .folder)
        #expect(DeleteItem(entry: entry("d", .folder)).kind == .folder)
        for kind in [EntryKind.linkToFolder, .linkToFile, .brokenLink] {
            #expect(DeleteItem(entry: entry("l", kind, size: 9)).kind == .link)
            #expect(DeleteItem(entry: entry("l", kind, size: 9)).size == nil)
        }
    }

    @Test func commandEntriesNeverIncludeTheParentRow() {
        // The targets are PaneModel.commandEntries: `..` has no entry, so it can never be a target.
        let rows: [Row] = [.parent(URL(filePath: "/x")), .entry(entry("a"))]
        #expect(rows.compactMap(\.entry).map(\.name) == ["a"])
        #expect(rows[0].entry == nil)
    }

    // MARK: Cloud routing (cmdr cloud_trash.rs)

    @Test func ordinaryFilesGoToTheTrash() {
        let routing = DeleteRouting.forTrash([file("/Users/test/Documents/a.txt")], home: home, isOnlineOnly: { _ in true })
        #expect(routing.route == .trash)
        #expect(!routing.isChecking)
    }

    @Test func onlineOnlyFilesInAKnownDriveAreDeletedInPlaceAllOrNothing() {
        let all = DeleteRouting.forTrash([file(drive + "/My Drive/a.pdf"), file(drive + "/My Drive/b.pdf")],
                                         home: home, isOnlineOnly: { _ in true })
        #expect(all.route == .deleteInDrive(.googleDrive, everything: true))
        #expect(all.route.mode == .permanent)
        let mixed = DeleteRouting.forTrash([file(drive + "/My Drive/a.pdf"), file(drive + "/My Drive/b.pdf")],
                                           home: home, isOnlineOnly: { $0.lastPathComponent == "a.pdf" })
        #expect(mixed.route == .deleteInDrive(.googleDrive, everything: false))
        // A folder beside an online-only file: the file decides, and the folder makes it "mixed".
        let withFolder = DeleteRouting.forTrash([file(drive + "/My Drive/a.pdf"), folder(drive + "/My Drive/F")],
                                                home: home, isOnlineOnly: { _ in true })
        #expect(withFolder.route == .deleteInDrive(.googleDrive, everything: false))
        #expect(!withFolder.isChecking)
    }

    @Test func downloadedFilesInADriveStillGoToTheTrash() {
        let routing = DeleteRouting.forTrash([file(drive + "/My Drive/a.pdf")], home: home, isOnlineOnly: { _ in false })
        #expect(routing.route == .trash)
    }

    @Test func iCloudUnknownProvidersAndDriveRootsKeepTheTrash() {
        let iCloud = "/Users/test/Library/Mobile Documents/com~apple~CloudDocs/a.txt"
        let phone = "/Users/test/Library/CloudStorage/MacDroid-Pixel/DCIM/a.jpg"
        for path in [iCloud, phone] {
            #expect(DeleteRouting.forTrash([file(path)], home: home, isOnlineOnly: { _ in true }).route == .trash)
        }
        #expect(DeleteRouting.forTrash([folder(drive)], home: home, isOnlineOnly: { _ in true }).route == .trash)
        #expect(!DeleteRouting.forTrash([folder(drive)], home: home, isOnlineOnly: { _ in true }).isChecking)
    }

    @Test func aFolderInADriveIsCheckedAndAHitIsAlwaysMixed() {
        let routing = DeleteRouting.forTrash([folder(drive + "/My Drive/Photos")], home: home, isOnlineOnly: { _ in false })
        #expect(routing.route == .trash)
        #expect(routing.isChecking)
        #expect(routing.foldersToCheck.map(\.lastPathComponent) == ["Photos"])
        #expect(routing.afterFolderCheck(found: true).route == .deleteInDrive(.googleDrive, everything: false))
        #expect(!routing.afterFolderCheck(found: true).isChecking)
        #expect(routing.afterFolderCheck(found: false).route == .trash)
        #expect(!routing.afterFolderCheck(found: false).isChecking)
        // A folder outside any drive is never walked.
        #expect(!DeleteRouting.forTrash([folder("/Users/test/Photos")], home: home).isChecking)
    }

    @Test func permanentRoutingNeverChecks() {
        #expect(DeleteRouting.permanent.route == .permanent)
        #expect(!DeleteRouting.permanent.isChecking)
    }

    @Test func onlineOnlyScanStopsAtTheFirstHitAndDoesNotFollowLinks() throws {
        let tree = try TempTree()
        try tree.folder("A/B")
        try tree.file("x.txt", in: "A")
        try tree.file("y.txt", in: "A/B")
        let outside = try TempTree()
        try outside.file("evicted.bin")
        try tree.link("A/out", to: outside.root.path)
        var seen: [String] = []
        let found = OnlineOnlyScan.contains(in: tree.root, isOnlineOnly: { path in
            seen.append((path as NSString).lastPathComponent)
            return path.hasSuffix("y.txt")
        })
        #expect(found)
        #expect(!seen.contains("evicted.bin"))
        #expect(!OnlineOnlyScan.contains(in: tree.root, isOnlineOnly: { $0.hasSuffix("evicted.bin") }))
        #expect(!OnlineOnlyScan.contains(in: tree.root, isOnlineOnly: { _ in true }, isCancelled: { true }))
        // Real flags: a plain temp tree has no online-only file.
        #expect(!OnlineOnlyScan.contains(in: tree.root))
    }

    // MARK: Refusals

    @Test func theHomeFolderAndItsParentsAreRefused() {
        for path in ["/Users/test", "/Users/test/", "/Users", "/"] {
            #expect(DeleteRules.refusal(for: [URL(filePath: path)], home: home) == .homeFolder(URL(filePath: path)))
        }
        #expect(DeleteRules.refusal(for: [URL(filePath: "/Users/test/Documents")], home: home) == nil)
        #expect(DeleteRules.refusal(for: [URL(filePath: "/Users/testing")], home: home) == nil)
        #expect(DeleteRules.refusal(for: [URL(filePath: "/Users/other")], home: home) == nil)
    }

    // MARK: Cursor after delete

    @Test func cursorGoesToTheNearestRemainingRow() {
        let rows: [Row] = [.parent(URL(filePath: "/x"))] + ["a", "b", "c", "d", "e"].map { .entry(entry($0)) }
        // The cursor's own row stays.
        #expect(DeleteRules.cursorName(rows: rows, cursor: 2, removing: ["a", "c"]) == "b")
        // Gone: the next row below that stays (not the same index after several marked rows go).
        #expect(DeleteRules.cursorName(rows: rows, cursor: 3, removing: ["a", "b", "c"]) == "d")
        #expect(DeleteRules.cursorName(rows: rows, cursor: 3, removing: ["c", "d"]) == "e")
        // At the end: the nearest above.
        #expect(DeleteRules.cursorName(rows: rows, cursor: 5, removing: ["d", "e"]) == "c")
        // Only `..` left.
        #expect(DeleteRules.cursorName(rows: rows, cursor: 1, removing: ["a", "b", "c", "d", "e"]) == nil)
        #expect(DeleteRules.cursorName(rows: rows, cursor: 9, removing: []) == nil)
    }

    // MARK: Text

    @Test func titlesUseTheCopyCountWording() {
        #expect(DeleteText.title([file("/a/x")], route: .trash) == "Move 1 file to Trash")
        #expect(DeleteText.title([folder("/a/d")], route: .trash) == "Move 1 folder to Trash")
        let mix = [file("/a/x"), file("/a/y"), file("/a/z"), folder("/a/d")]
        #expect(DeleteText.title(mix, route: .trash) == "Move 3 files and 1 folder to Trash")
        #expect(DeleteText.title([folder("/a/d")], route: .permanent) == "Delete 1 folder permanently")
        #expect(DeleteText.title([DeleteItem(url: URL(filePath: "/a/l"), kind: .link)], route: .permanent)
            == "Delete 1 file permanently")
        #expect(DeleteText.title(mix, route: .deleteInDrive(.dropbox, everything: false))
            == "Delete 3 files and 1 folder permanently")
        #expect(DeleteText.confirmButton(.trash) == "Move to Trash")
        #expect(DeleteText.confirmButton(.permanent) == "Delete")
        #expect(DeleteText.confirmButton(.deleteInDrive(.googleDrive, everything: true)) == "Delete")
    }

    @Test func permanentWarningSaysItCantBeUndone() {
        #expect(DeleteText.permanentWarning([file("/a/x.txt")]) == "“x.txt” will be deleted immediately. This can’t be undone.")
        #expect(DeleteText.permanentWarning([file("/a/x"), file("/a/y")])
            == "These 2 items will be deleted immediately. This can’t be undone.")
    }

    @Test func cloudNotesFollowCmdrAndNameTheProvider() {
        let all = DeleteText.cloudNote(provider: .googleDrive, everything: true)
        #expect(all.hasPrefix("Everything you selected is online-only. Moving it to the Trash would download it first."))
        #expect(all.contains("Google Drive usually keeps deleted files in its own trash for about 30 days."))
        #expect(all.contains("Click “Delete” if deletion is OK"))
        #expect(!all.contains("deselect"))
        let mixed = DeleteText.cloudNote(provider: .dropbox, everything: false)
        #expect(mixed.hasPrefix("Some of your selection is online-only."))
        #expect(mixed.contains("Dropbox usually keeps"))
        #expect(mixed.hasSuffix("or deselect all online-only files."))
        #expect(!all.contains("@"))
    }

    @Test func listShowsTenLinesAtMost() {
        let items = (1...12).map { DeleteItem(url: URL(filePath: "/a/f\($0)"), kind: .file, size: 1200) }
        let lines = DeleteText.listLines(items)
        #expect(lines.count == 10)
        #expect(lines.first == "f1 — 1.20 kB")
        #expect(lines.last == "… and 3 more items")
        #expect(DeleteText.listLines(Array(items.prefix(10))).count == 10)
        #expect(DeleteText.listLines(Array(items.prefix(10))).last == "f10 — 1.20 kB")
        #expect(DeleteText.itemLine(folder("/a/build")) == "build — folder")
        #expect(DeleteText.itemLine(DeleteItem(url: URL(filePath: "/a/l"), kind: .link)) == "l — link")
    }

    @Test func progressAndResultTexts() {
        #expect(DeleteText.progressTitle(.trash) == "Moving to Trash…")
        #expect(DeleteText.progressTitle(.permanent) == "Deleting…")
        #expect(DeleteText.progressTitle(.permanent, cancelling: true) == "Canceling…")
        #expect(DeleteText.progressCount(done: 3, total: 10) == "3 of 10 items")
        let urls = [URL(filePath: "/a/x"), URL(filePath: "/a/y"), URL(filePath: "/a/z")]
        let clean = DeleteSummary(mode: .trash, items: urls, outcomes: [.removed, .removed, .removed], cancelled: false)
        #expect(clean.isCleanSuccess)
        #expect(DeleteText.notice(clean) == "Moved 3 items to the Trash.")
        let one = DeleteSummary(mode: .permanent, items: [urls[0]], outcomes: [.removed], cancelled: false)
        #expect(DeleteText.notice(one) == "Deleted 1 item.")

        let noTrash = DeleteFailure(.noTrash, path: "/a/y", reason: "x")
        let partial = DeleteSummary(mode: .trash, items: urls, outcomes: [.removed, .failed(noTrash), .notStarted],
                                    cancelled: true)
        #expect(!partial.isCleanSuccess)
        #expect(DeleteText.reportTitle(partial) == "Move to Trash canceled")
        #expect(DeleteText.report(partial) == """
            1 item was moved to the Trash.
            “y” couldn’t be moved to the Trash: this volume has no Trash.
            1 item wasn’t touched.
            To remove items from a volume without a Trash, use Delete Permanently (⇧F8).
            """)

        let denied = DeleteFailure(.permission, path: "/a/z/inner/locked.txt", reason: "Operation not permitted")
        let failed = DeleteSummary(mode: .permanent, items: urls, outcomes: [.failed(.posix(EACCES, path: "/a/x")),
                                                                            .partlyDeleted(nil), .partlyDeleted(denied)],
                                   cancelled: false)
        #expect(DeleteText.reportTitle(failed) == "Some items couldn’t be deleted")
        let report = DeleteText.report(failed)
        #expect(report.hasPrefix("Nothing was deleted.\n“x” couldn’t be deleted: it’s locked or you don’t have permission"))
        #expect(report.contains("“y” was partly deleted; some of its contents are still there."))
        #expect(report.contains("“z” was partly deleted; some of its contents are still there: it’s locked or you don’t have permission (Operation not permitted), at “inner/locked.txt”."))
        #expect(DeleteText.reportTitle(DeleteSummary(mode: .permanent, items: [], outcomes: [], cancelled: true))
            == "Delete canceled")
    }

    @Test func trashFailuresAreClassifiedByCode() {
        let noTrash = DeleteFailure.trash(NSError(domain: NSCocoaErrorDomain, code: NSFeatureUnsupportedError), path: "/a")
        #expect(noTrash.kind == .noTrash)
        let posix = DeleteFailure.trash(NSError(domain: NSPOSIXErrorDomain, code: Int(EPERM)), path: "/a")
        #expect(posix.kind == .permission)
        let wrapped = DeleteFailure.trash(NSError(domain: NSCocoaErrorDomain, code: NSFileWriteUnknownError,
                                                  userInfo: [NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(EBUSY))]),
                                          path: "/a")
        #expect(wrapped.kind == .other)
        #expect(wrapped.reason == String(cString: strerror(EBUSY)))
        #expect(DeleteFailure.trash(NSError(domain: NSCocoaErrorDomain, code: NSFileWriteNoPermissionError), path: "/a").kind
            == .permission)
    }

    // MARK: Engine

    /// A trash step that moves into a temporary "Trash" folder (never the user's Trash).
    func fakeTrash(_ bin: URL) -> DeleteOperation.Trash {
        { url in
            try FileManager.default.moveItem(at: url, to: bin.appending(path: UUID().uuidString + "-" + url.lastPathComponent))
        }
    }

    func exists(_ url: URL) -> Bool { DeleteOperation.exists(url.path(percentEncoded: false)) }

    @Test func trashMovesEachItemThroughTheTrashStep() throws {
        let tree = try TempTree()
        let bin = try tree.folder("bin")
        let a = try tree.file("a.txt", bytes: 3)
        let d = try tree.folder("d")
        try tree.file("inner.txt", in: "d")
        let gone = tree.root.appending(path: "gone.txt")
        let recorded = Mutex<[DeleteProgress]>([])
        let summary = DeleteOperation(items: [a, d, gone], mode: .trash, trash: fakeTrash(bin)).run { progress in
            recorded.withLock { $0.append(progress) }
        }
        let steps = recorded.withLock { $0 }
        #expect(summary.outcomes == [.removed, .removed, .removed]) // already gone counts as done
        #expect(summary.isCleanSuccess)
        #expect(!exists(a) && !exists(d))
        #expect(try FileManager.default.contentsOfDirectory(atPath: bin.path).count == 2)
        #expect(steps.first == DeleteProgress(phase: .trashing, done: 0, total: 3, currentName: "a.txt"))
        #expect(steps.last?.done == 3)
    }

    @Test func aRefusedTrashItemIsReportedAndTheRestContinue() throws {
        let tree = try TempTree()
        let a = try tree.file("a.txt")
        let b = try tree.file("b.txt")
        let bin = try tree.folder("bin")
        let refuse: DeleteOperation.Trash = { url in
            if url.lastPathComponent == "a.txt" {
                throw NSError(domain: NSCocoaErrorDomain, code: NSFeatureUnsupportedError)
            }
            try FileManager.default.moveItem(at: url, to: bin.appending(path: url.lastPathComponent))
        }
        let summary = DeleteOperation(items: [a, b], mode: .trash, trash: refuse).run()
        #expect(summary.outcomes[0] == .failed(DeleteFailure(.noTrash, path: a.path(percentEncoded: false), reason: "this volume has no Trash")))
        #expect(summary.outcomes[1] == .removed)
        #expect(summary.removed == [b])
        #expect(exists(a) && !exists(b))
    }

    @Test func permanentDeleteRemovesTreesAndOnlyLinksNotTheirTargets() throws {
        let tree = try TempTree()
        let keep = try TempTree()
        let target = try keep.file("precious.txt", bytes: 10)
        let keptFolder = try keep.folder("kept")
        try keep.file("k.txt", in: "kept")
        let top = try tree.folder("top/a/b/c")
        try tree.file("1.txt", in: "top")
        try tree.file("2.txt", in: "top/a/b")
        try tree.file("3.txt", in: "top/a/b/c")
        try tree.file(".hidden", in: "top/a")
        try tree.link("top/a/linkToFile", to: target.path)
        try tree.link("top/linkToFolder", to: keptFolder.path)
        try tree.link("loose-link", to: keptFolder.path)
        let topURL = tree.root.appending(path: "top")
        let looseURL = tree.root.appending(path: "loose-link")
        let file = try tree.file("plain.bin", bytes: 100)
        #expect(exists(top))
        let summary = DeleteOperation(items: [topURL, looseURL, file], mode: .permanent,
                                      trash: { _ in Issue.record("permanent never trashes") }).run()
        #expect(summary.outcomes == [.removed, .removed, .removed])
        #expect(!exists(topURL) && !exists(looseURL) && !exists(file))
        #expect(exists(target) && exists(keptFolder) && exists(keptFolder.appending(path: "k.txt")))
    }

    @Test func aFailureInsideAFolderIsPartlyDeletedAndTheNextItemStillRuns() throws {
        let tree = try TempTree()
        try tree.folder("first/locked")
        try tree.file("x.txt", in: "first")
        try tree.file("y.txt", in: "first/locked")
        let second = try tree.file("second.txt")
        let locked = tree.root.appending(path: "first/locked")
        chmod(locked.path, 0o555) // can't remove y.txt
        defer { chmod(locked.path, 0o755) }
        let first = tree.root.appending(path: "first")
        let summary = DeleteOperation(items: [first, second], mode: .permanent).run()
        guard case .partlyDeleted(let failure?) = summary.outcomes[0] else {
            Issue.record("expected a partly deleted folder, got \(summary.outcomes[0])")
            return
        }
        #expect(failure.kind == .permission)
        #expect(failure.path.hasSuffix("first/locked/y.txt"))
        #expect(summary.outcomes[1] == .removed)
        #expect(!exists(second))
        #expect(exists(locked.appending(path: "y.txt")))
    }

    @Test func anItemThatCantBeTouchedAtAllFailsWithoutPartlyDeleted() throws {
        let tree = try TempTree()
        let folder = try tree.folder("ro")
        let item = try tree.file("f.txt", in: "ro")
        chmod(folder.path, 0o555)
        defer { chmod(folder.path, 0o755) }
        let summary = DeleteOperation(items: [item], mode: .permanent).run()
        guard case .failed(let failure) = summary.outcomes[0] else {
            Issue.record("expected failed, got \(summary.outcomes[0])")
            return
        }
        #expect(failure.kind == .permission)
        #expect(exists(item))
    }

    @Test func cancelStopsBeforeTheNextEntryAndNothingIsLost() throws {
        let tree = try TempTree()
        try tree.folder("big")
        for i in 0..<20 { try tree.file("f\(i).txt", in: "big") }
        let after = try tree.file("after.txt")
        let big = tree.root.appending(path: "big")
        let operation = DeleteOperation(items: [big, after], mode: .permanent)
        let count = Mutex(0)
        let summary = operation.run { _ in
            // Cancel after a few files have gone.
            if count.withLock({ $0 += 1; return $0 }) == 5 { operation.cancel() }
        }
        #expect(summary.cancelled)
        #expect(summary.outcomes[0] == .partlyDeleted(nil))
        #expect(summary.outcomes[1] == .notStarted)
        #expect(exists(after) && exists(big))
        let left = try FileManager.default.contentsOfDirectory(atPath: big.path).count
        #expect(left > 0 && left < 20)
        #expect(DeleteText.report(summary).contains("1 item wasn’t touched."))
    }

    @Test func cancelBeforeStartTouchesNothing() throws {
        let tree = try TempTree()
        let a = try tree.file("a.txt")
        let operation = DeleteOperation(items: [a], mode: .trash, trash: { _ in Issue.record("must not trash") })
        operation.cancel()
        let summary = operation.run()
        #expect(summary.outcomes == [.notStarted])
        #expect(summary.cancelled && exists(a))
    }

    @Test func aMountInsideRefusesTheWholeItemBeforeDeletingAnything() throws {
        let tree = try TempTree()
        try tree.folder("vol/mounted")
        try tree.file("a.txt", in: "vol")
        try tree.file("m.txt", in: "vol/mounted")
        let vol = tree.root.appending(path: "vol")
        // Pretend `vol/mounted` is another volume.
        let device: @Sendable (String) -> Int32? = { path in path.hasSuffix("/mounted") ? 99 : 1 }
        let summary = DeleteOperation(items: [vol], mode: .permanent, trash: { _ in }, device: device).run()
        guard case .failed(let failure) = summary.outcomes[0] else {
            Issue.record("expected a refusal, got \(summary.outcomes[0])")
            return
        }
        #expect(failure.kind == .mountInside)
        #expect(exists(vol.appending(path: "a.txt")) && exists(vol.appending(path: "mounted/m.txt")))
        // A mount point itself (its device differs from its parent's) is refused too.
        let point: @Sendable (String) -> Int32? = { path in path.hasSuffix("/vol") ? 7 : 1 }
        let own = DeleteOperation(items: [vol], mode: .permanent, trash: { _ in }, device: point).run()
        #expect(own.outcomes[0] == .failed(DeleteFailure(.mountInside, path: vol.path(percentEncoded: false),
                                                         reason: "another disk is mounted there")))
        #expect(exists(vol.appending(path: "a.txt")))
    }
}
