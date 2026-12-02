import Foundation
import Synchronization
import Testing
@testable import BrowserCore

/// Every test copies inside its own `TempTree` under the temp directory (Constitution VII).
@Suite struct CopyOperationTests {
    /// Answers clashes from a script and records what was asked.
    final class Script: Sendable {
        let answers: Mutex<[ConflictAnswer]>
        let asked = Mutex<[Clash]>([])
        let progress = Mutex<[CopyProgress]>([])
        let lowSpace = Mutex<[(Int64, Int64)]>([])

        init(_ answers: [ConflictAnswer] = []) {
            self.answers = Mutex(answers)
        }

        var clashes: [Clash] { asked.withLock { $0 } }
        var last: CopyProgress? { progress.withLock { $0.last } }
    }

    @discardableResult
    func copy(_ source: URL, to target: URL, policy: ConflictPolicy = .ask, script: Script = Script(),
              plan: CopyPlan? = nil, allowClone: Bool = true, free: Int64? = nil, acceptLowSpace: Bool = false,
              operation: CopyOperation? = nil, onProgress: (@Sendable (CopyProgress) -> Void)? = nil) -> CopyOutcome {
        let op = operation ?? CopyOperation(CopyRequest(source: source, target: target, policy: policy, plan: plan,
                                                        allowClone: allowClone))
        return op.run(CopyCallbacks(
            progress: { p in script.progress.withLock { $0.append(p) }; onProgress?(p) },
            resolve: { clash in
                script.asked.withLock { $0.append(clash) }
                return script.answers.withLock { $0.isEmpty ? .cancel : $0.removeFirst() }
            },
            confirmLowSpace: { need, have in script.lowSpace.withLock { $0.append((need, have)) }; return acceptLowSpace },
            availableSpace: { _ in free }))
    }

    func text(_ url: URL) -> String? { try? String(contentsOf: url, encoding: .utf8) }

    func write(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    func names(in folder: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
    }

    func noTemps(in folder: URL) -> Bool {
        guard let items = FileManager.default.enumerator(atPath: folder.path) else { return true }
        for case let path as String in items where (path as NSString).lastPathComponent.hasPrefix(FileCopier.tempPrefix) {
            return false
        }
        return true
    }

    func summary(_ outcome: CopyOutcome) -> CopySummary? {
        if case .completed(let summary) = outcome { return summary }
        return nil
    }

    func setDates(_ url: URL, modified: Date, created: Date) throws {
        var values = URLResourceValues()
        values.creationDate = created
        values.contentModificationDate = modified
        var u = url
        try u.setResourceValues(values)
    }

    func dates(_ url: URL) throws -> (Date?, Date?) {
        let v = try url.resourceValues(forKeys: [.contentModificationDateKey, .creationDateKey])
        return (v.contentModificationDate, v.creationDate)
    }

    func mode(_ url: URL) -> mode_t {
        var st = stat()
        lstat(url.path, &st)
        return st.st_mode & 0o7777
    }

    func flags(_ url: URL) -> UInt32 {
        var st = stat()
        lstat(url.path, &st)
        return st.st_flags
    }

    let modified = Date(timeIntervalSince1970: 1_500_000_000)
    let created = Date(timeIntervalSince1970: 1_200_000_000)

    // MARK: - Plain copies

    @Test func copiesAFileWithItsMetadata() throws {
        let tree = try TempTree()
        let src = tree.root.appending(path: "L/a.txt")
        try write("hello", to: src)
        chmod(src.path, 0o640)
        #expect(setxattr(src.path, "org.example.test", "tag", 3, 0, XATTR_NOFOLLOW) == 0)
        try setDates(src, modified: modified, created: created)
        let target = tree.root.appending(path: "R/a.txt")
        try tree.folder("R")

        let outcome = copy(src, to: target)
        let s = try #require(summary(outcome))
        #expect(s.filesCopied == 1 && s.foldersCopied == 0 && s.skipped == 0 && s.landedName == "a.txt")
        #expect(text(target) == "hello")
        let (m, c) = try dates(target)
        #expect(m == modified)
        #expect(c == created)
        #expect(mode(target) == 0o640)
        var buffer = [UInt8](repeating: 0, count: 8)
        #expect(getxattr(target.path, "org.example.test", &buffer, 8, 0, XATTR_NOFOLLOW) == 3)
        #expect(text(src) == "hello")
        #expect(noTemps(in: tree.root))
    }

    @Test func copiesWithoutCloneToo() throws {
        let tree = try TempTree()
        let src = try tree.file("big.bin", bytes: 3_000_000)
        try tree.folder("R")
        let script = Script()
        let target = tree.root.appending(path: "R/big.bin")
        let s = try #require(summary(copy(src, to: target, script: script, allowClone: false)))
        #expect(s.bytesWritten == 3_000_000)
        #expect(try Data(contentsOf: target).count == 3_000_000)
        let last = try #require(script.last)
        #expect(last.bytesDone == 3_000_000 && last.bytesTotal == 3_000_000)
        #expect(last.filesDone == 1 && last.filesTotal == 1)
    }

    @Test func lockedFileStaysLocked() throws {
        let tree = try TempTree()
        let src = tree.root.appending(path: "locked.txt")
        try write("keep", to: src)
        #expect(chflags(src.path, UInt32(UF_IMMUTABLE)) == 0)
        try tree.folder("R")
        let target = tree.root.appending(path: "R/locked.txt")
        #expect(summary(copy(src, to: target))?.filesCopied == 1)
        #expect(text(target) == "keep")
        #expect(flags(target) & UInt32(UF_IMMUTABLE) != 0)
        #expect(noTemps(in: tree.root))
    }

    @Test func copiesAFolderTreeWithFolderMetadata() throws {
        let tree = try TempTree()
        let f = tree.root.appending(path: "L/F")
        try write("one", to: f.appending(path: "x.txt"))
        try write("two", to: f.appending(path: "Sub/y.txt"))
        try FileManager.default.createDirectory(at: f.appending(path: "Empty"), withIntermediateDirectories: true)
        let sub = f.appending(path: "Sub")
        try setDates(sub, modified: modified, created: created)
        chmod(sub.path, 0o500) // read-only folder: still filled by the copy
        try setDates(f, modified: modified, created: created)
        chmod(f.path, 0o750)
        try tree.folder("R")
        let target = tree.root.appending(path: "R/F")

        let s = try #require(summary(copy(f, to: target)))
        #expect(s.filesCopied == 2 && s.foldersCopied == 3 && s.landedName == "F")
        #expect(text(target.appending(path: "x.txt")) == "one")
        #expect(text(target.appending(path: "Sub/y.txt")) == "two")
        #expect(names(in: target) == ["Empty", "Sub", "x.txt"])
        #expect(mode(target.appending(path: "Sub")) == 0o500)
        #expect(mode(target) == 0o750)
        #expect(try dates(target.appending(path: "Sub")).0 == modified)
        #expect(try dates(target).0 == modified)
        #expect(try dates(target).1 == created)
        #expect(CopyText.summary(s) == "Copied 2 files and 3 folders.")
    }

    @Test func linksAreCopiedAsLinks() throws {
        let tree = try TempTree()
        let f = try tree.folder("F")
        try tree.folder("Target")
        try write("t", to: tree.root.appending(path: "file.txt"))
        try FileManager.default.createSymbolicLink(atPath: f.appending(path: "toFile").path, withDestinationPath: "../file.txt")
        try FileManager.default.createSymbolicLink(atPath: f.appending(path: "toFolder").path, withDestinationPath: "../Target")
        try FileManager.default.createSymbolicLink(atPath: f.appending(path: "broken").path, withDestinationPath: "nowhere")
        try tree.folder("R")
        let target = tree.root.appending(path: "R/F")
        let s = try #require(summary(copy(f, to: target)))
        #expect(s.filesCopied == 3)
        for (name, dest) in [("toFile", "../file.txt"), ("toFolder", "../Target"), ("broken", "nowhere")] {
            let link = target.appending(path: name)
            #expect(FileCopier.facts(at: link)?.kind == .link)
            #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)) == dest)
        }
        // A link as the copied item itself.
        let single = tree.root.appending(path: "R/single")
        #expect(summary(copy(f.appending(path: "toFolder"), to: single))?.filesCopied == 1)
        #expect(FileCopier.facts(at: single)?.kind == .link)
    }

    @Test func createsMissingParentsOfTheTarget() throws {
        let tree = try TempTree()
        let src = try tree.file("a.txt", bytes: 3)
        let target = tree.root.appending(path: "R/new/deeper/b.txt")
        #expect(summary(copy(src, to: target))?.landedName == "b.txt")
        #expect(FileManager.default.fileExists(atPath: target.path))
    }

    // MARK: - Clashes

    @Test func mergeWithSkipKeepsExistingFiles() throws {
        let tree = try TempTree()
        let f = tree.root.appending(path: "L/F")
        try write("new", to: f.appending(path: "x.txt"))
        try write("fresh", to: f.appending(path: "y.txt"))
        let existing = tree.root.appending(path: "R/F")
        try write("keep", to: existing.appending(path: "x.txt"))
        try write("other", to: existing.appending(path: "z.txt"))
        chmod(existing.path, 0o751)
        let s = try #require(summary(copy(f, to: existing, policy: .skip)))
        #expect(s.filesCopied == 1 && s.skipped == 1 && s.foldersCopied == 1)
        #expect(text(existing.appending(path: "x.txt")) == "keep")
        #expect(text(existing.appending(path: "y.txt")) == "fresh")
        #expect(text(existing.appending(path: "z.txt")) == "other")
        #expect(mode(existing) == 0o751) // a merged folder keeps its own
        #expect(CopyText.summary(s) == "Copied 1 file and 1 folder, skipped 1 file (already at the target).")
    }

    @Test func overwriteReplacesSameKind() throws {
        let tree = try TempTree()
        let src = tree.root.appending(path: "L/a.txt")
        try write("new", to: src)
        let target = tree.root.appending(path: "R/a.txt")
        try write("old", to: target)
        #expect(summary(copy(src, to: target, policy: .overwrite))?.filesCopied == 1)
        #expect(text(target) == "new")
        #expect(noTemps(in: tree.root))
    }

    @Test func askThenRenameUsesTheNextFreeName() throws {
        let tree = try TempTree()
        let src = tree.root.appending(path: "L/a.txt")
        try write("new", to: src)
        let target = tree.root.appending(path: "R/a.txt")
        try write("old", to: target)
        try write("taken", to: tree.root.appending(path: "R/a (1).txt"))
        let script = Script([.rename])
        let s = try #require(summary(copy(src, to: target, script: script)))
        #expect(s.landedName == "a (2).txt")
        #expect(text(target) == "old")
        #expect(text(tree.root.appending(path: "R/a (2).txt")) == "new")
        let clash = try #require(script.clashes.first)
        #expect(clash.shape == .sameKind && clash.name == "a.txt")
        #expect(clash.existing.size == 3 && clash.incoming.size == 3)
    }

    @Test func allAnswersApplyToLaterClashes() throws {
        let tree = try TempTree()
        let f = tree.root.appending(path: "L/F")
        let r = tree.root.appending(path: "R/F")
        for name in ["a", "b", "c"] {
            try write("new", to: f.appending(path: name))
            try write("old", to: r.appending(path: name))
        }
        let skipAll = Script([.skipAll])
        #expect(summary(copy(f, to: r, script: skipAll))?.skipped == 3)
        #expect(skipAll.clashes.count == 1)

        let mixed = Script([.overwrite, .renameAll])
        let s = try #require(summary(copy(f, to: r, script: mixed)))
        #expect(mixed.clashes.count == 2)
        #expect(text(r.appending(path: "a")) == "new")
        #expect(names(in: r) == ["a", "b", "b (1)", "c", "c (1)"])
        #expect(s.filesCopied == 3)
    }

    @Test func cancelOnThePromptCancelsTheCopyAndKeepsWhatLanded() throws {
        let tree = try TempTree()
        let f = tree.root.appending(path: "L/F")
        try write("1", to: f.appending(path: "a"))
        try write("2", to: f.appending(path: "b"))
        try write("3", to: f.appending(path: "c"))
        let r = tree.root.appending(path: "R/F")
        try write("old", to: r.appending(path: "b"))
        let outcome = copy(f, to: r, script: Script([.cancel]))
        guard case .cancelled(let s) = outcome else { Issue.record("expected cancel, got \(outcome)"); return }
        #expect(s.filesCopied == 1)
        #expect(names(in: r) == ["a", "b"])
        #expect(text(r.appending(path: "b")) == "old")
    }

    @Test func conditionalPolicies() throws {
        let tree = try TempTree()
        let src = tree.root.appending(path: "L/a.txt")
        try write("12345", to: src)
        let target = tree.root.appending(path: "R/a.txt")
        try write("1234567", to: target) // bigger than incoming
        #expect(summary(copy(src, to: target, policy: .overwriteSmaller))?.skipped == 1)
        #expect(text(target) == "1234567")
        try write("1", to: target)
        #expect(summary(copy(src, to: target, policy: .overwriteSmaller))?.filesCopied == 1)
        #expect(text(target) == "12345")

        try setDates(src, modified: modified, created: created)
        try write("newer", to: target) // modified now: newer than the source
        #expect(summary(copy(src, to: target, policy: .overwriteOlder))?.skipped == 1)
        #expect(text(target) == "newer")
        try setDates(target, modified: Date(timeIntervalSince1970: 1_000), created: created)
        #expect(summary(copy(src, to: target, policy: .overwriteOlder))?.filesCopied == 1)
        #expect(text(target) == "12345")
    }

    @Test func aFileNeverReplacesAFolder() throws {
        let tree = try TempTree()
        let src = tree.root.appending(path: "L/a.txt")
        try write("file", to: src)
        let target = tree.root.appending(path: "R/a.txt")
        try write("inside", to: target.appending(path: "keep"))
        #expect(summary(copy(src, to: target, policy: .overwrite))?.skipped == 1)
        #expect(text(target.appending(path: "keep")) == "inside")

        let script = Script([.rename])
        let s = try #require(summary(copy(src, to: target, script: script)))
        #expect(script.clashes.first?.shape == .crossKind)
        #expect(s.landedName == "a (1).txt")
        #expect(text(tree.root.appending(path: "R/a (1).txt")) == "file")
    }

    @Test func aFolderNeverReplacesAFile() throws {
        let tree = try TempTree()
        let f = tree.root.appending(path: "L/F")
        try write("1", to: f.appending(path: "a"))
        try write("2", to: f.appending(path: "Sub/b"))
        let target = tree.root.appending(path: "R/F")
        try write("a file", to: target)
        let skipped = try #require(summary(copy(f, to: target, policy: .overwrite)))
        #expect(skipped.skipped == 2 && skipped.filesCopied == 0)
        #expect(text(target) == "a file")
        #expect(CopyText.summary(skipped) == "Copy complete: skipped all 2 files (already at the target), nothing was copied.")

        let renamed = try #require(summary(copy(f, to: target, script: Script([.rename]))))
        #expect(renamed.landedName == "F (1)")
        #expect(text(tree.root.appending(path: "R/F (1)/Sub/b")) == "2")
    }

    @Test func anItemIsNeverWrittenOntoItself() throws {
        let tree = try TempTree()
        let a = try tree.folder("A")
        try write("precious", to: a.appending(path: "x"))
        try tree.link("B", to: "A")
        let target = tree.root.appending(path: "B/x")
        let s = try #require(summary(copy(a.appending(path: "x"), to: target, policy: .overwrite)))
        #expect(s.skipped == 1 && s.filesCopied == 0)
        #expect(text(a.appending(path: "x")) == "precious")
        #expect(noTemps(in: a))
    }

    @Test func aFileThatAppearsBeforeLandingIsNotReplaced() throws {
        let tree = try TempTree()
        // A large sparse file: long enough to copy that a throttled byte report arrives mid-file.
        let src = try tree.file("big.bin")
        #expect(truncate(src.path, 1_000_000_000) == 0)
        try tree.folder("R")
        let target = tree.root.appending(path: "R/big.bin")
        let done = Atomic<Bool>(false)
        let op = CopyOperation(CopyRequest(source: src, target: target, policy: .skip, allowClone: false))
        // Wait for a byte-progress report, then drop a file at the name before the copy lands.
        let outcome = op.run(CopyCallbacks(
            progress: { p in
                if p.phase == .copying, p.filesDone == 0, p.bytesDone > 0, p.bytesDone < p.bytesTotal,
                   !done.exchange(true, ordering: .relaxed) {
                    try? Data("intruder".utf8).write(to: target)
                }
            },
            availableSpace: { _ in nil }))
        let triggered = done.load(ordering: .relaxed)
        #expect(triggered)
        #expect(summary(outcome)?.skipped == 1)
        #expect(text(target) == "intruder")
        #expect(noTemps(in: tree.root))
    }

    // MARK: - Refusals, cancel, failures

    @Test func aFolderIsNeverCopiedIntoItself() throws {
        let tree = try TempTree()
        let f = tree.root.appending(path: "F")
        try write("x", to: f.appending(path: "Sub/x"))
        let outcome = copy(f, to: f.appending(path: "Sub/F"))
        guard case .failed(let failure, _) = outcome else { Issue.record("expected failure"); return }
        #expect(failure.kind == .intoItself)
        #expect(names(in: f.appending(path: "Sub")) == ["x"])
        // Through a link to the folder as well.
        try tree.link("alias", to: "F")
        guard case .failed(let viaLink, _) = copy(f, to: tree.root.appending(path: "alias/Sub/F")) else {
            Issue.record("expected failure"); return
        }
        #expect(viaLink.kind == .intoItself)
    }

    @Test func cancelBeforeStartWritesNothing() throws {
        let tree = try TempTree()
        let src = try tree.file("a", bytes: 10)
        try tree.folder("R")
        let op = CopyOperation(CopyRequest(source: src, target: tree.root.appending(path: "R/a")))
        op.cancel()
        let outcome = copy(src, to: tree.root.appending(path: "R/a"), operation: op)
        guard case .cancelled = outcome else { Issue.record("expected cancel"); return }
        #expect(names(in: tree.root.appending(path: "R")).isEmpty)
    }

    @Test func cancelInsideALargeFileRemovesTheTemp() throws {
        let tree = try TempTree()
        let src = try tree.file("big.bin", bytes: 32_000_000)
        try tree.folder("R")
        var calls = 0
        #expect(throws: FileCopier.Cancelled.self) {
            _ = try FileCopier.stage(src, in: tree.root.appending(path: "R"), finalName: "big.bin", allowClone: false) { _ in
                calls += 1
                return false
            }
        }
        #expect(calls == 1)
        #expect(names(in: tree.root.appending(path: "R")).isEmpty)
    }

    @Test func cancelDuringAFolderKeepsFinishedFilesAndNoTemps() throws {
        let tree = try TempTree()
        let f = tree.root.appending(path: "L/F")
        try write("1", to: f.appending(path: "a"))
        try Data(count: 16_000_000).write(to: f.appending(path: "b"))
        try write("3", to: f.appending(path: "c"))
        let r = tree.root.appending(path: "R/F")
        try write("old", to: r.appending(path: "c"))
        let op = CopyOperation(CopyRequest(source: f, target: r, allowClone: false))
        // The user cancels while the copy waits on the clash for `c` (after `a` and `b` landed).
        let outcome = op.run(CopyCallbacks(
            resolve: { _ in op.cancel(); return .overwrite },
            availableSpace: { _ in nil }))
        guard case .cancelled(let s) = outcome else { Issue.record("expected cancel, got \(outcome)"); return }
        #expect(s.filesCopied == 2)
        #expect(text(r.appending(path: "a")) == "1")
        #expect(try Data(contentsOf: r.appending(path: "b")).count == 16_000_000)
        #expect(text(r.appending(path: "c")) == "old")
        #expect(noTemps(in: tree.root))
    }

    @Test func unreadableFileStopsTheCopyAndKeepsWhatLanded() throws {
        let tree = try TempTree()
        let f = tree.root.appending(path: "L/F")
        try write("1", to: f.appending(path: "a"))
        try write("2", to: f.appending(path: "b"))
        try write("3", to: f.appending(path: "c"))
        chmod(f.appending(path: "b").path, 0o000)
        let r = tree.root.appending(path: "R/F")
        guard case .failed(let failure, let s) = copy(f, to: r) else { Issue.record("expected failure"); return }
        #expect(failure.kind == .sourceUnreadable)
        #expect(failure.path.hasSuffix("/b"))
        #expect(failure.title == "Couldn’t access this location")
        #expect(s.filesCopied == 1)
        #expect(names(in: r) == ["a"])
        #expect(noTemps(in: tree.root))
    }

    @Test func vanishedSourceIsReported() throws {
        let tree = try TempTree()
        let f = tree.root.appending(path: "L/F")
        try write("1", to: f.appending(path: "a"))
        try write("2", to: f.appending(path: "b"))
        let plan = try CopyScanner.scan(f)
        try FileManager.default.removeItem(at: f.appending(path: "b"))
        guard case .failed(let failure, _) = copy(f, to: tree.root.appending(path: "R/F"), plan: plan) else {
            Issue.record("expected failure"); return
        }
        #expect(failure.kind == .sourceGone)
        #expect(failure.message == "The file or folder you tried to copy no longer exists.")
    }

    @Test func unwritableDestinationIsReported() throws {
        let tree = try TempTree()
        let src = try tree.file("a", bytes: 1)
        let r = try tree.folder("R")
        chmod(r.path, 0o555)
        guard case .failed(let failure, _) = copy(src, to: r.appending(path: "a")) else { Issue.record("expected failure"); return }
        #expect(failure.kind == .destinationNotWritable)
        #expect(names(in: r).isEmpty)
    }

    @Test func aFileInTheWayOfTheTargetFolder() throws {
        let tree = try TempTree()
        let src = try tree.file("a", bytes: 1)
        try tree.file("R", bytes: 1)
        guard case .failed(let failure, _) = copy(src, to: tree.root.appending(path: "R/sub/a")) else {
            Issue.record("expected failure"); return
        }
        #expect(failure.kind == .fileInTheWay)
        #expect(failure.path.hasSuffix("/R"))
    }

    @Test func lowSpaceAsksFirst() throws {
        let tree = try TempTree()
        let src = try tree.file("a", bytes: 1_000)
        try tree.folder("R")
        let target = tree.root.appending(path: "R/a")
        let script = Script()
        #expect(copy(src, to: target, script: script, free: 10) == .declined)
        #expect(script.lowSpace.withLock { $0.map(\.0) } == [1_000])
        #expect(!FileManager.default.fileExists(atPath: target.path))
        #expect(summary(copy(src, to: target, free: 10, acceptLowSpace: true))?.filesCopied == 1)
        #expect(summary(copy(src, to: tree.root.appending(path: "R/b"), free: 1_000_000))?.filesCopied == 1)
    }

    @Test func progressEndsAtTheTotals() throws {
        let tree = try TempTree()
        let f = tree.root.appending(path: "F")
        try write("12345", to: f.appending(path: "a"))
        try write("123", to: f.appending(path: "b"))
        let script = Script()
        #expect(summary(copy(f, to: tree.root.appending(path: "R/F"), script: script)) != nil)
        let phases = script.progress.withLock { $0.map(\.phase) }
        #expect(phases.first == .scanning)
        #expect(phases.contains(.copying))
        let last = try #require(script.last)
        #expect(last.bytesDone == 8 && last.bytesTotal == 8 && last.filesDone == 2 && last.filesTotal == 2)
    }
}
