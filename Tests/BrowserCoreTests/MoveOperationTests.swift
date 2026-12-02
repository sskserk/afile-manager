import Darwin
import Foundation
import Synchronization
import Testing
@testable import BrowserCore

/// 007: moves on one volume (renames) and across volumes (copy-then-remove, forced here because a
/// temp folder has no second volume). Every scenario ends with a check that no data was lost.
/// Temp folders only (Constitution VII).
@Suite struct MoveOperationTests {
    // MARK: - Harness

    final class Box: Sendable {
        let operation = Mutex<CopyOperation?>(nil)
        let calls = Mutex(0)
        let asked = Mutex<[String]>([])
        let answers: Mutex<[ConflictAnswer]>
        init(_ answers: [ConflictAnswer] = []) { self.answers = Mutex(answers) }
        func cancel() { operation.withLock { $0?.cancel() } }
    }

    /// The tree: `A` (source) and `B` (destination) under a temp root.
    struct Fixture {
        let tree: TempTree
        let a: URL
        let b: URL
        init() throws {
            tree = try TempTree()
            a = try tree.folder("A")
            b = try tree.folder("B")
        }

        @discardableResult
        func write(_ path: String, _ text: String, in base: URL? = nil) throws -> URL {
            let url = (base ?? a).appending(path: path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
            return url
        }
    }

    func items(_ sources: [URL], into folder: URL) -> [CopyItem] {
        sources.map { CopyItem(source: $0, target: folder.appending(path: $0.lastPathComponent)) }
    }

    func move(_ items: [CopyItem], policy: ConflictPolicy = .ask, crossVolume: Bool = false, box: Box = Box(),
              faults: MoveFaults = MoveFaults(), cancelFirst: Bool = false) -> CopyOutcome {
        var request = CopyRequest(items: items, policy: policy, allowClone: false, kind: .move)
        request.forceCopyThenRemove = crossVolume
        let op = CopyOperation(request, faults: faults)
        box.operation.withLock { $0 = op }
        if cancelFirst { op.cancel() }
        return op.run(CopyCallbacks(
            resolve: { clash in
                box.asked.withLock { $0.append(clash.name) }
                return box.answers.withLock { $0.isEmpty ? .cancel : $0.removeFirst() }
            },
            availableSpace: { _ in nil }))
    }

    /// Every file and link under `urls`, by path relative to `base`, with its content (a link: its
    /// text). Taken before a move.
    func snapshot(_ urls: [URL], base: URL) -> [String: Data] {
        var out: [String: Data] = [:]
        func visit(_ url: URL) {
            var st = stat()
            guard lstat(url.path, &st) == 0 else { return }
            let rel = String(url.standardizedFileURL.path.dropFirst(base.standardizedFileURL.path.count + 1))
            switch st.st_mode & S_IFMT {
            case S_IFDIR:
                for name in (try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? [] {
                    visit(url.appending(path: name))
                }
            case S_IFLNK:
                out[rel] = Data((FileMover.linkText(url) ?? "").utf8)
            default:
                out[rel] = (try? Data(contentsOf: url)) ?? Data()
            }
        }
        urls.forEach(visit)
        return out
    }

    func content(_ url: URL) -> Data? {
        var st = stat()
        guard lstat(url.path, &st) == 0 else { return nil }
        if st.st_mode & S_IFMT == S_IFLNK { return Data((FileMover.linkText(url) ?? "").utf8) }
        guard st.st_mode & S_IFMT == S_IFREG else { return nil }
        return try? Data(contentsOf: url)
    }

    /// The data-loss check (SC-002): every original is, with its content, in the source or at the
    /// destination (both is allowed).
    func expectNothingLost(_ before: [String: Data], source: URL, destination: URL,
                           sourceLocation: SourceLocation = #_sourceLocation) {
        for (rel, data) in before {
            let here = content(source.appending(path: rel)) == data
            let there = content(destination.appending(path: rel)) == data
            #expect(here || there, "lost: \(rel)", sourceLocation: sourceLocation)
        }
    }

    func exists(_ url: URL) -> Bool { FileCopier.exists(url) }

    func identity(_ url: URL) -> FileCopier.Identity? { FileCopier.identity(url) }

    func summary(_ outcome: CopyOutcome) -> CopySummary? {
        switch outcome {
        case .completed(let s), .cancelled(let s), .failed(_, let s): s
        case .declined: nil
        }
    }

    // MARK: - Same volume (rename)

    @Test func severalItemsAreRenamedNotCopied() throws {
        let f = try Fixture()
        let file = try f.write("a.txt", "a")
        try f.write("F/sub/d.txt", "deep")
        try f.tree.link("A/L", to: "a.txt")
        let folder = f.a.appending(path: "F")
        let link = f.a.appending(path: "L")
        let before = snapshot([file, folder, link], base: f.a)
        let inode = identity(file)
        let outcome = move(items([file, folder, link], into: f.b))
        guard case .completed(let s) = outcome else { Issue.record("\(outcome)"); return }
        #expect(s.moveOutcomes == [.moved(file), .moved(folder), .moved(link)])
        #expect(identity(f.b.appending(path: "a.txt")) == inode) // the same file: renamed
        #expect(!exists(file) && !exists(folder) && !exists(link))
        #expect(FileMover.linkText(f.b.appending(path: "L")) == "a.txt")
        #expect(s.filesCopied == 3 && s.landedName == "a.txt")
        #expect(CopyText.summary(s, moving: true) == "Moved 3 files and 1 folder.")
        expectNothingLost(before, source: f.a, destination: f.b)
    }

    @Test func clashAnswersOnOneVolume() throws {
        for policy: ConflictPolicy in [.skip, .overwrite, .rename] {
            let f = try Fixture()
            let file = try f.write("a.txt", "new")
            try f.write("a.txt", "old", in: f.b)
            let outcome = move(items([file], into: f.b), policy: policy)
            guard case .completed(let s) = outcome else { Issue.record("\(outcome)"); continue }
            switch policy {
            case .skip:
                #expect(s.moveOutcomes == [.skipped(file)])
                #expect(content(file) == Data("new".utf8))
                #expect(content(f.b.appending(path: "a.txt")) == Data("old".utf8))
            case .overwrite:
                #expect(!exists(file))
                #expect(content(f.b.appending(path: "a.txt")) == Data("new".utf8))
            default:
                #expect(!exists(file))
                #expect(content(f.b.appending(path: "a.txt")) == Data("old".utf8))
                #expect(content(f.b.appending(path: "a (1).txt")) == Data("new".utf8))
            }
        }
    }

    @Test func anAllAnswerCoversLaterItems() throws {
        let f = try Fixture()
        let x = try f.write("x.txt", "x1")
        let y = try f.write("y.txt", "y1")
        try f.write("x.txt", "x0", in: f.b)
        try f.write("y.txt", "y0", in: f.b)
        let box = Box([.overwriteAll])
        #expect(move(items([x, y], into: f.b), box: box).completedSummary != nil)
        #expect(box.asked.withLock { $0 } == ["x.txt"])
        #expect(content(f.b.appending(path: "y.txt")) == Data("y1".utf8))
    }

    @Test func folderMergesWithANestedClash() throws {
        let f = try Fixture()
        try f.write("F/x.txt", "x")
        try f.write("F/sub/y.txt", "y")
        try f.write("F/keep.txt", "new")
        try f.write("F/keep.txt", "old", in: f.b)
        let folder = f.a.appending(path: "F")
        let before = snapshot([folder], base: f.a)
        let outcome = move(items([folder], into: f.b), box: Box([.skip]))
        guard case .completed(let s) = outcome else { Issue.record("\(outcome)"); return }
        #expect(s.moveOutcomes == [.partlyMoved(folder)]) // keep.txt was skipped by choice
        #expect(content(f.b.appending(path: "F/x.txt")) == Data("x".utf8))
        #expect(content(f.b.appending(path: "F/sub/y.txt")) == Data("y".utf8))
        #expect(content(f.a.appending(path: "F/keep.txt")) == Data("new".utf8))
        expectNothingLost(before, source: f.a, destination: f.b)
    }

    @Test func emptiedFolderIsRemovedAfterAMerge() throws {
        let f = try Fixture()
        try f.write("F/x.txt", "x")
        try f.write("F/z.txt", "z", in: f.b)
        let folder = f.a.appending(path: "F")
        guard case .completed(let s) = move(items([folder], into: f.b)) else { Issue.record("not completed"); return }
        #expect(s.moveOutcomes == [.moved(folder)])
        #expect(!exists(folder))
        #expect(exists(f.b.appending(path: "F/x.txt")) && exists(f.b.appending(path: "F/z.txt")))
    }

    @Test func cancelAtAPromptMidMergeKeepsEverything() throws {
        let f = try Fixture()
        try f.write("F/a.txt", "a")
        try f.write("F/b.txt", "b-new")
        try f.write("F/c.txt", "c")
        try f.write("F/b.txt", "b-old", in: f.b)
        let folder = f.a.appending(path: "F")
        let before = snapshot([folder], base: f.a)
        let outcome = move(items([folder], into: f.b), box: Box([.cancel]))
        guard case .cancelled(let s) = outcome else { Issue.record("\(outcome)"); return }
        #expect(s.moveOutcomes == [.partlyMoved(folder)])
        #expect(exists(f.b.appending(path: "F/a.txt")))
        #expect(exists(f.a.appending(path: "F/b.txt")) && exists(f.a.appending(path: "F/c.txt")))
        expectNothingLost(before, source: f.a, destination: f.b)
        let report = MoveText.report(s, source: f.a, destination: f.b)
        #expect(report.contains("“F” was partly moved"))
        #expect(report.hasSuffix("Nothing was lost."))
    }

    @Test func renameInPlaceAndLetterCase() throws {
        let f = try Fixture()
        let file = try f.write("notes.txt", "n")
        let renamed = f.a.appending(path: "plans.txt")
        #expect(move([CopyItem(source: file, target: renamed)]).completedSummary != nil)
        #expect(!exists(file) && content(renamed) == Data("n".utf8))
        // A change of letter case only, where the volume ignores case.
        let upper = f.a.appending(path: "Plans.txt")
        if identity(upper) == identity(renamed) {
            #expect(CopyTarget.check(target: upper, source: renamed, sourceKind: .file, moving: true).refusal == nil)
            #expect(move([CopyItem(source: renamed, target: upper)]).completedSummary != nil)
            #expect((try FileManager.default.contentsOfDirectory(atPath: f.a.path)).contains("Plans.txt"))
        }
        #expect(CopyTarget.check(target: f.a.appending(path: "Plans.txt"), source: f.a.appending(path: "Plans.txt"),
                                 sourceKind: .file, moving: true).refusal?.hasSuffix("is already in this location") == true)
    }

    @Test func aReadOnlySourceFolderMovesNothing() throws {
        let f = try Fixture()
        let file = try f.write("a.txt", "a")
        chmod(f.a.path, 0o555)
        defer { chmod(f.a.path, 0o755) }
        let outcome = move(items([file], into: f.b))
        guard case .failed(let failure, let s) = outcome else { Issue.record("\(outcome)"); return }
        #expect(failure.kind == .sourceUnreadable || failure.kind == .destinationNotWritable)
        #expect(s.moveOutcomes == [.notStarted(file)])
        #expect(content(file) == Data("a".utf8))
    }

    @Test func intoItselfAndCancelBeforeStartChangeNothing() throws {
        let f = try Fixture()
        let folder = f.a.appending(path: "F")
        try f.write("F/Sub/x.txt", "x")
        let sub = folder.appending(path: "Sub")
        guard case .failed(let failure, _) = move(items([folder], into: sub)) else { Issue.record("not failed"); return }
        #expect(failure.kind == .intoItself)
        #expect(failure.title(moving: true) == "Can’t move a folder into itself")
        let file = try f.write("a.txt", "a")
        guard case .cancelled(let s) = move(items([file, folder], into: f.b), cancelFirst: true) else {
            Issue.record("not cancelled"); return
        }
        #expect(s.moveOutcomes == [.notStarted(file), .notStarted(folder)])
        #expect(exists(file) && exists(sub.appending(path: "x.txt")))
    }

    @Test func aVanishedItemStopsTheRunAfterTheOnesBefore() throws {
        let f = try Fixture()
        let a = try f.write("a.txt", "a")
        let gone = f.a.appending(path: "gone.txt")
        let c = try f.write("c.txt", "c")
        let plans = [try CopyScanner.scan(a), CopyPlan(source: gone, items: [
            PlanItem(relativePath: "", name: "gone.txt", kind: .file, size: 1, modified: nil),
        ]), try CopyScanner.scan(c)]
        let request = zip([a, gone, c], plans).map { CopyItem(source: $0, target: f.b.appending(path: $0.lastPathComponent), plan: $1) }
        guard case .failed(let failure, let s) = move(request) else { Issue.record("not failed"); return }
        #expect(failure.kind == .sourceGone)
        #expect(s.moveOutcomes == [.moved(a), .notStarted(gone), .notStarted(c)])
        #expect(exists(c))
    }

    // MARK: - Across volumes (copy, flush, check, remove), forced

    @Test func copyThenRemoveMovesEverything() throws {
        let f = try Fixture()
        let file = try f.write("a.txt", "a")
        try f.write("F/sub/d.txt", "deep")
        try f.write("F/e.txt", "e")
        try FileManager.default.createDirectory(at: f.a.appending(path: "F/empty"), withIntermediateDirectories: true)
        try f.tree.link("A/L", to: "a.txt")
        let folder = f.a.appending(path: "F")
        let link = f.a.appending(path: "L")
        let before = snapshot([file, folder, link], base: f.a)
        let inode = identity(file)
        let outcome = move(items([file, folder, link], into: f.b), crossVolume: true)
        guard case .completed(let s) = outcome else { Issue.record("\(outcome)"); return }
        #expect(s.moveOutcomes == [.moved(file), .moved(folder), .moved(link)])
        #expect(s.originalsRemoved == 4)
        #expect(s.keptOriginals.isEmpty)
        #expect(identity(f.b.appending(path: "a.txt")) != inode) // copied, not renamed
        #expect(!exists(file) && !exists(folder) && !exists(link))
        #expect(exists(f.b.appending(path: "F/empty")))
        expectNothingLost(before, source: f.a, destination: f.b)
    }

    @Test func cancelWhileCopyingTheSecondItem() throws {
        let f = try Fixture()
        let x = try f.write("x.txt", "x")
        try f.write("F/f1.txt", "1")
        try f.write("F/f2.txt", "2")
        try f.write("F/f3.txt", "3")
        let y = try f.write("y.txt", "y")
        try f.write("F/f2.txt", "old", in: f.b)
        let folder = f.a.appending(path: "F")
        let before = snapshot([x, folder, y], base: f.a)
        let outcome = move(items([x, folder, y], into: f.b), crossVolume: true, box: Box([.cancel]))
        guard case .cancelled(let s) = outcome else { Issue.record("\(outcome)"); return }
        #expect(s.moveOutcomes == [.moved(x), .partlyCopied(folder), .notStarted(y)])
        #expect(!exists(x))
        #expect(exists(f.b.appending(path: "F/f1.txt")))
        for name in ["f1.txt", "f2.txt", "f3.txt"] { #expect(exists(folder.appending(path: name))) }
        #expect(exists(y) && !exists(f.b.appending(path: "y.txt")))
        expectNothingLost(before, source: f.a, destination: f.b)
        let report = MoveText.report(s, source: f.a, destination: f.b)
        #expect(report == """
            1 item was moved to \(f.b.path).
            “F” was partly copied to \(f.b.path). All of its originals are still in \(f.a.path).
            1 item wasn’t moved and is still in \(f.a.path).
            Nothing was lost.
            """)
    }

    @Test func cancelWhileRemovingOriginals() throws {
        for cancelAt in [1, 2] {
            let f = try Fixture()
            try f.write("F/a.txt", "a")
            try f.write("F/b.txt", "b")
            try f.write("F/c.txt", "c")
            let folder = f.a.appending(path: "F")
            let before = snapshot([folder], base: f.a)
            let box = Box()
            let faults = MoveFaults(beforeRemoving: { _, _ in
                let n = box.calls.withLock { $0 += 1; return $0 }
                if n == cancelAt { box.cancel() }
            })
            let outcome = move(items([folder], into: f.b), crossVolume: true, box: box, faults: faults)
            guard case .cancelled(let s) = outcome else { Issue.record("\(outcome)"); continue }
            #expect(s.moveOutcomes == [.originalsLeft(folder, 3 - (cancelAt - 1))])
            #expect(s.originalsRemoved == cancelAt - 1)
            for name in ["a.txt", "b.txt", "c.txt"] { #expect(exists(f.b.appending(path: "F/\(name)"))) }
            expectNothingLost(before, source: f.a, destination: f.b)
            #expect(MoveText.report(s, source: f.a, destination: f.b).contains(
                "“F” is complete in \(f.b.path), and \(3 - (cancelAt - 1)) originals are still in \(f.a.path) too."))
        }
    }

    @Test func aCopyErrorKeepsEveryOriginalOfThatItem() throws {
        let f = try Fixture()
        let first = try f.write("first.txt", "1")
        try f.write("F/ok.txt", "ok")
        let bad = try f.write("F/zz-bad.txt", "secret")
        chmod(bad.path, 0o000)
        defer { chmod(bad.path, 0o644) }
        let folder = f.a.appending(path: "F")
        let outcome = move(items([first, folder], into: f.b), crossVolume: true)
        chmod(bad.path, 0o644)
        guard case .failed(let failure, let s) = outcome else { Issue.record("\(outcome)"); return }
        #expect(failure.kind == .sourceUnreadable)
        #expect(failure.message(moving: true) == "You don’t have permission to read this item, so it can’t be moved.")
        #expect(s.moveOutcomes == [.moved(first), .partlyCopied(folder)])
        #expect(content(folder.appending(path: "ok.txt")) == Data("ok".utf8))
        #expect(content(bad) == Data("secret".utf8))
        #expect(!exists(f.b.appending(path: "F/zz-bad.txt")))
        #expect(noTemps(in: f.b))
    }

    @Test func anUnwritableDestinationMovesNothing() throws {
        let f = try Fixture()
        try f.write("F/x.txt", "x")
        let folder = f.a.appending(path: "F")
        let before = snapshot([folder], base: f.a)
        chmod(f.b.path, 0o555)
        defer { chmod(f.b.path, 0o755) }
        guard case .failed(let failure, let s) = move(items([folder], into: f.b), crossVolume: true) else {
            Issue.record("not failed"); return
        }
        #expect(failure.kind == .destinationNotWritable)
        #expect(s.moveOutcomes == [.notStarted(folder)])
        expectNothingLost(before, source: f.a, destination: f.b)
        #expect(exists(folder.appending(path: "x.txt")))
    }

    @Test func aFailedFlushRemovesNothing() throws {
        let f = try Fixture()
        try f.write("F/x.txt", "x")
        try f.write("F/y.txt", "y")
        let folder = f.a.appending(path: "F")
        let before = snapshot([folder], base: f.a)
        let outcome = move(items([folder], into: f.b), crossVolume: true, faults: MoveFaults(failFlush: true))
        guard case .failed(let failure, let s) = outcome else { Issue.record("\(outcome)"); return }
        #expect(failure.kind == .notDurable)
        #expect(s.moveOutcomes == [.originalsLeft(folder, 2)])
        #expect(s.originalsRemoved == 0)
        #expect(exists(folder.appending(path: "x.txt")) && exists(folder.appending(path: "y.txt")))
        expectNothingLost(before, source: f.a, destination: f.b)
    }

    @Test func aMissingOrDamagedCopyKeepsItsOriginal() throws {
        let f = try Fixture()
        try f.write("F/a.txt", "a")
        try f.write("F/b.txt", "bbbb")
        let folder = f.a.appending(path: "F")
        let before = snapshot([folder], base: f.a)
        let faults = MoveFaults(beforeRemoving: { _, copy in
            if copy.lastPathComponent == "a.txt" { try? FileManager.default.removeItem(at: copy) }
            if copy.lastPathComponent == "b.txt" { try? Data("b".utf8).write(to: copy) } // shorter: damaged
        })
        guard case .completed(let s) = move(items([folder], into: f.b), crossVolume: true, faults: faults) else {
            Issue.record("not completed"); return
        }
        #expect(s.keptOriginals.map(\.reason) == [.copyMissing, .copyMissing])
        #expect(s.moveOutcomes == [.originalsLeft(folder, 2)])
        expectNothingLost(before, source: f.a, destination: f.b)
    }

    @Test func anOriginalChangedAfterItsCopyStays() throws {
        let f = try Fixture()
        let file = try f.write("a.txt", "first")
        let faults = MoveFaults(beforeRemoving: { original, _ in
            try? Data("second, longer".utf8).write(to: original)
        })
        guard case .completed(let s) = move(items([file], into: f.b), crossVolume: true, faults: faults) else {
            Issue.record("not completed"); return
        }
        #expect(s.keptOriginals == [KeptOriginal(url: file, reason: .changed)])
        #expect(content(file) == Data("second, longer".utf8)) // the new content is not lost
        #expect(content(f.b.appending(path: "a.txt")) == Data("first".utf8))
        #expect(MoveText.report(s, source: f.a, destination: f.b).contains("1 original changed after it was copied"))
    }

    @Test func refusedRemovalsKeepOriginals() throws {
        let f = try Fixture()
        let locked = try f.write("locked.txt", "l")
        lchflags(locked.path, UInt32(UF_IMMUTABLE))
        defer { lchflags(locked.path, 0) }
        try f.write("F/x.txt", "x")
        let folder = f.a.appending(path: "F")
        let before = snapshot([locked, folder], base: f.a)
        let faults = MoveFaults(beforeRemoving: { original, _ in
            if original.lastPathComponent == "x.txt" { chmod(folder.path, 0o555) }
        })
        let outcome = move(items([locked, folder], into: f.b), crossVolume: true, faults: faults)
        chmod(folder.path, 0o755)
        lchflags(locked.path, 0)
        guard case .completed(let s) = outcome else { Issue.record("\(outcome)"); return }
        #expect(s.moveOutcomes == [.originalsLeft(locked, 1), .originalsLeft(folder, 1)])
        #expect(s.keptOriginals.count == 2)
        #expect(s.keptOriginals.allSatisfy { if case .notRemovable = $0.reason { true } else { false } })
        expectNothingLost(before, source: f.a, destination: f.b)
        #expect(exists(f.b.appending(path: "locked.txt")) && exists(f.b.appending(path: "F/x.txt")))
    }

    @Test func overwriteAndSkipAcrossVolumes() throws {
        let f = try Fixture()
        let a = try f.write("a.txt", "new")
        try f.write("a.txt", "old", in: f.b)
        guard case .completed(let s) = move(items([a], into: f.b), policy: .overwrite, crossVolume: true) else {
            Issue.record("not completed"); return
        }
        #expect(s.moveOutcomes == [.moved(a)])
        #expect(!exists(a) && content(f.b.appending(path: "a.txt")) == Data("new".utf8))
        let b = try f.write("b.txt", "mine")
        try f.write("b.txt", "theirs", in: f.b)
        guard case .completed(let t) = move(items([b], into: f.b), policy: .skip, crossVolume: true) else {
            Issue.record("not completed"); return
        }
        #expect(t.moveOutcomes == [.skipped(b)])
        #expect(content(b) == Data("mine".utf8))
    }

    @Test func aFileAppearingInASourceFolderStays() throws {
        let f = try Fixture()
        try f.write("F/x.txt", "x")
        let folder = f.a.appending(path: "F")
        let newcomer = folder.appending(path: "new.txt")
        let faults = MoveFaults(beforeRemoving: { _, _ in try? Data("n".utf8).write(to: newcomer) })
        guard case .completed(let s) = move(items([folder], into: f.b), crossVolume: true, faults: faults) else {
            Issue.record("not completed"); return
        }
        #expect(s.moveOutcomes == [.moved(folder)])
        #expect(content(newcomer) == Data("n".utf8))
        #expect(!exists(folder.appending(path: "x.txt")))
    }

    @Test func dialogChecksSpeakMove() throws {
        let f = try Fixture()
        let folder = f.a.appending(path: "F")
        try f.write("F/Sub/x.txt", "x")
        #expect(CopyTarget.check(target: folder.appending(path: "Sub/F"), source: folder, sourceKind: .folder,
                                 moving: true).refusal == "Can’t move “F” into its own subfolder")
        #expect(CopyTarget.check(folder: folder.appending(path: "Sub"), sources: [folder], moving: true).refusal
                == "Can’t move “F” into its own subfolder")
        #expect(CopyTarget.check(folder: f.b.appending(path: "new"), sources: [folder], moving: true).warning
                == "This folder doesn’t exist yet. AFile Manager will create it during the move.")
        #expect(CopyText.dialogTitle(files: 2, folders: 1, verb: .move) == "Move 2 files and 1 folder")
        #expect(CopyText.progressTitle(.removingOriginals, moving: true) == "Removing the originals…")
        #expect(CopyText.progressTitle(.scanning, moving: true) == "Verifying before move…")
    }

    @Test func reportWording() {
        let src = URL(filePath: "/src")
        let dst = URL(filePath: "/dst")
        var s = CopySummary()
        #expect(MoveText.report(s, source: src, destination: dst) == "Nothing was moved.\nNothing was lost.")
        s.moveOutcomes = [.moved(URL(filePath: "/src/a")), .moved(URL(filePath: "/src/b")),
                          .skipped(URL(filePath: "/src/c")), .notStarted(URL(filePath: "/src/d")),
                          .notStarted(URL(filePath: "/src/e"))]
        s.keptOriginals = [KeptOriginal(url: URL(filePath: "/src/x"), reason: .notRemovable("Operation not permitted"))]
        #expect(MoveText.report(s, source: src, destination: dst) == """
            2 items were moved to /dst.
            1 item was skipped and is still in /src.
            2 items weren’t moved and are still in /src.
            1 original couldn’t be removed (Operation not permitted) and is still in /src.
            Nothing was lost.
            """)
    }

    func noTemps(in folder: URL) -> Bool {
        guard let items = FileManager.default.enumerator(atPath: folder.path) else { return true }
        for case let path as String in items where (path as NSString).lastPathComponent.hasPrefix(FileCopier.tempPrefix) {
            return false
        }
        return true
    }
}

extension CopyOutcome {
    var completedSummary: CopySummary? {
        if case .completed(let s) = self { return s }
        return nil
    }
}

/// 007: a real cross-volume move, run only when `FM_MOVE_TEST_VOLUME` names a writable throwaway
/// volume (for example a disk image attached for the test). Never the user's data.
@Suite struct RealVolumeMoveTests {
    static let volume = ProcessInfo.processInfo.environment["FM_MOVE_TEST_VOLUME"]

    @Test(.enabled(if: volume != nil)) func movesAcrossVolumesForReal() throws {
        let tree = try TempTree()
        let source = try tree.folder("A")
        try Data("x".utf8).write(to: source.appending(path: "x.txt"))
        try FileManager.default.createDirectory(at: source.appending(path: "F/sub"), withIntermediateDirectories: true)
        try Data("deep".utf8).write(to: source.appending(path: "F/sub/d.txt"))
        let dest = URL(filePath: Self.volume!).appending(path: "move-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dest) }
        let x = source.appending(path: "x.txt")
        let f = source.appending(path: "F")
        #expect(!FileMover.sameDevice(x, dest))
        #expect(!DropRules.sameVolume(x, dest))
        let request = CopyRequest(items: [x, f].map { CopyItem(source: $0, target: dest.appending(path: $0.lastPathComponent)) },
                                  kind: .move)
        let outcome = CopyOperation(request).run(CopyCallbacks(availableSpace: { _ in nil }))
        guard case .completed(let s) = outcome else { Issue.record("\(outcome)"); return }
        #expect(s.moveOutcomes == [.moved(x), .moved(f)])
        #expect(s.originalsRemoved == 2)
        #expect(!FileCopier.exists(x) && !FileCopier.exists(f))
        #expect((try? String(contentsOf: dest.appending(path: "F/sub/d.txt"), encoding: .utf8)) == "deep")
    }
}
