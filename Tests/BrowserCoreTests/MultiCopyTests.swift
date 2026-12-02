import Foundation
import Synchronization
import Testing
@testable import BrowserCore

/// 006: one copy run over several items, and the dialog rules for several items. Temp folders only.
@Suite struct MultiCopyTests {
    final class Asked: Sendable {
        let clashes = Mutex<[String]>([])
        let answers: Mutex<[ConflictAnswer]>
        init(_ answers: [ConflictAnswer]) { self.answers = Mutex(answers) }
    }

    func run(_ request: CopyRequest, answers: [ConflictAnswer] = [], asked: Asked? = nil) -> CopyOutcome {
        let script = asked ?? Asked(answers)
        return CopyOperation(request).run(CopyCallbacks(
            resolve: { clash in
                script.clashes.withLock { $0.append(clash.name) }
                return script.answers.withLock { $0.isEmpty ? .cancel : $0.removeFirst() }
            },
            availableSpace: { _ in nil }))
    }

    func items(_ sources: [URL], into folder: URL) -> [CopyItem] {
        sources.map { CopyItem(source: $0, target: folder.appending(path: $0.lastPathComponent)) }
    }

    func text(_ url: URL) -> String? { try? String(contentsOf: url, encoding: .utf8) }

    func write(_ s: String, _ url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(s.utf8).write(to: url)
    }

    @Test func copiesEveryItemInOneRun() throws {
        let tree = try TempTree()
        let a = tree.root.appending(path: "A/a.txt"); try write("a", a)
        let b = tree.root.appending(path: "A/b.txt"); try write("bb", b)
        let f = tree.root.appending(path: "A/F"); try write("inner", f.appending(path: "in.txt"))
        let dest = try tree.folder("B")
        let outcome = run(CopyRequest(items: items([a, b, f], into: dest)))
        guard case .completed(let summary) = outcome else { Issue.record("\(outcome)"); return }
        #expect(summary.filesCopied == 3)
        #expect(summary.foldersCopied == 1)
        #expect(summary.landedName == "a.txt")
        #expect(summary.finishedSources == [a, b, f])
        #expect(text(dest.appending(path: "b.txt")) == "bb")
        #expect(text(dest.appending(path: "F/in.txt")) == "inner")
        #expect(text(a) == "a") // sources untouched
    }

    @Test func dialogPlansAreReusedAndTotalsSum() throws {
        let tree = try TempTree()
        let a = tree.root.appending(path: "A/a.txt"); try write("aaa", a)
        let b = tree.root.appending(path: "A/b.txt"); try write("bb", b)
        let dest = try tree.folder("B")
        let plans = try [a, b].map { try CopyScanner.scan($0) }
        let request = CopyRequest(items: zip([a, b], plans).map {
            CopyItem(source: $0, target: dest.appending(path: $0.lastPathComponent), plan: $1)
        })
        let last = Mutex<CopyProgress?>(nil)
        let outcome = CopyOperation(request).run(CopyCallbacks(progress: { p in last.withLock { $0 = p } },
                                                               availableSpace: { _ in nil }))
        #expect(outcome.isCompleted)
        let final = last.withLock { $0 }
        #expect(final?.bytesTotal == 5)
        #expect(final?.filesTotal == 2)
        #expect(final?.filesDone == 2)
    }

    @Test func anAllAnswerCoversLaterItems() throws {
        let tree = try TempTree()
        let a = tree.root.appending(path: "A/a.txt"); try write("new-a", a)
        let b = tree.root.appending(path: "A/b.txt"); try write("new-b", b)
        let dest = try tree.folder("B")
        try write("old", dest.appending(path: "a.txt"))
        try write("old", dest.appending(path: "b.txt"))
        let asked = Asked([.overwriteAll])
        let outcome = run(CopyRequest(items: items([a, b], into: dest)), asked: asked)
        #expect(outcome.isCompleted)
        #expect(asked.clashes.withLock { $0 } == ["a.txt"])
        #expect(text(dest.appending(path: "b.txt")) == "new-b")
    }

    @Test func dialogPolicyAppliesToEveryItem() throws {
        let tree = try TempTree()
        let a = tree.root.appending(path: "A/a.txt"); try write("new", a)
        let b = tree.root.appending(path: "A/b.txt"); try write("new", b)
        let dest = try tree.folder("B")
        try write("old", dest.appending(path: "a.txt"))
        try write("old", dest.appending(path: "b.txt"))
        guard case .completed(let summary) = run(CopyRequest(items: items([a, b], into: dest), policy: .skip)) else {
            Issue.record("not completed"); return
        }
        #expect(summary.skipped == 2)
        #expect(summary.finishedSources == [a, b]) // skipped items are done too
        #expect(text(dest.appending(path: "a.txt")) == "old")
    }

    @Test func cancelBetweenItemsReportsTheFinishedOnes() throws {
        let tree = try TempTree()
        let a = tree.root.appending(path: "A/a.txt"); try write("a", a)
        let b = tree.root.appending(path: "A/b.txt"); try write("b", b)
        let c = tree.root.appending(path: "A/c.txt"); try write("c", c)
        let dest = try tree.folder("B")
        try write("old", dest.appending(path: "b.txt"))
        let outcome = run(CopyRequest(items: items([a, b, c], into: dest)), answers: [.cancel])
        guard case .cancelled(let summary) = outcome else { Issue.record("\(outcome)"); return }
        #expect(summary.finishedSources == [a])
        #expect(FileManager.default.fileExists(atPath: dest.appending(path: "a.txt").path))
        #expect(text(dest.appending(path: "b.txt")) == "old")
        #expect(!FileManager.default.fileExists(atPath: dest.appending(path: "c.txt").path))
    }

    @Test func aFailureStopsTheRun() throws {
        let tree = try TempTree()
        let a = tree.root.appending(path: "A/a.txt"); try write("a", a)
        let b = tree.root.appending(path: "A/b.txt"); try write("b", b)
        let c = tree.root.appending(path: "A/c.txt"); try write("c", c)
        let dest = try tree.folder("B")
        let plans = try [a, b, c].map { try CopyScanner.scan($0) }
        try FileManager.default.removeItem(at: b) // gone after the dialog counted it
        let request = CopyRequest(items: zip([a, b, c], plans).map {
            CopyItem(source: $0, target: dest.appending(path: $0.lastPathComponent), plan: $1)
        })
        guard case .failed(let failure, let summary) = run(request) else { Issue.record("not failed"); return }
        #expect(failure.kind == .sourceGone)
        #expect(summary.finishedSources == [a])
        #expect(!FileManager.default.fileExists(atPath: dest.appending(path: "c.txt").path))
    }

    @Test func anyItemIntoItselfFailsBeforeWriting() throws {
        let tree = try TempTree()
        let a = tree.root.appending(path: "a.txt"); try write("a", a)
        let f = try tree.folder("F")
        let sub = try tree.folder("F/Sub")
        let outcome = run(CopyRequest(items: items([a, f], into: sub)))
        guard case .failed(let failure, _) = outcome else { Issue.record("\(outcome)"); return }
        #expect(failure.kind == .intoItself)
        #expect(!FileManager.default.fileExists(atPath: sub.appending(path: "a.txt").path))
    }

    // MARK: - Dialog rules

    @Test func resolveFolder() {
        let home = URL(filePath: "/Users/me")
        let src = URL(filePath: "/data/src")
        func r(_ t: String) -> String? { try? CopyTarget.resolveFolder(t, sourceFolder: src, home: home).get().path }
        #expect(r("/dst") == "/dst")
        #expect(r("/dst/") == "/dst")
        #expect(r("/") == "/")
        #expect(r("~") == "/Users/me")
        #expect(r("~/x/") == "/Users/me/x")
        #expect(r("sub") == "/data/src/sub")
        #expect(r("..") == "/data")
        #expect(r("../other") == "/data/other")
        #expect((try? CopyTarget.resolveFolder("", sourceFolder: src, home: home).get()) == nil)
    }

    @Test func checksNameTheFirstOffender() throws {
        let tree = try TempTree()
        let a = try tree.file("a.txt")
        let f = try tree.folder("F")
        let sub = try tree.folder("F/Sub")
        let dest = try tree.folder("B")
        #expect(CopyTarget.check(folder: tree.root, sources: [a, f]).refusal == "“a.txt” is already in this location")
        #expect(CopyTarget.check(folder: sub, sources: [a, f]).refusal == "Can’t copy “F” into its own subfolder")
        #expect(CopyTarget.check(folder: dest, sources: [a, f]) == TargetCheck())
        #expect(CopyTarget.check(folder: dest.appending(path: "new"), sources: [a]).warning != nil)
        #expect(CopyTarget.check(folder: a.appending(path: "x"), sources: [f]).refusal?.hasPrefix("There’s a file at") == true)
    }

    @Test func previewCountsClashes() throws {
        let tree = try TempTree()
        let a = try tree.file("a.txt", in: nil)
        let b = try tree.file("b.txt")
        let f = try tree.folder("F")
        let g = try tree.folder("G")
        let dest = try tree.folder("B")
        try tree.file("a.txt", in: "B")
        try tree.file("b.txt", in: "B")
        try tree.folder("B/F")
        try tree.file("G", in: "B")
        let counts = CopyTarget.preview(folder: dest, sources: [a, b, f, g])
        #expect(counts == ClashCounts(sameKind: 2, merge: 1, crossKind: 1))
        #expect(CopyText.clashLines(counts) == [
            "2 files already exist. What do you want to do with them?",
            "1 folder already exists there, so its contents will merge.",
            "1 item is already there as a different kind.",
            "You’ll be asked: skip it or copy it under a new name.",
        ])
        #expect(CopyText.clashLines(ClashCounts(merge: 2)) == [
            "2 folders already exist there, so their contents will merge.",
            "If a file inside them already exists:",
        ])
        #expect(CopyText.clashLines(ClashCounts()).isEmpty)
    }

    @Test func titles() {
        #expect(CopyText.dialogTitle(files: 3, folders: 0) == "Copy 3 files")
        #expect(CopyText.dialogTitle(files: 0, folders: 2) == "Copy 2 folders")
        #expect(CopyText.dialogTitle(files: 2, folders: 1) == "Copy 2 files and 1 folder")
        #expect(CopyText.dialogTitle(files: 1, folders: 0) == "Copy 1 file")
    }
}

extension CopyOutcome {
    var isCompleted: Bool {
        if case .completed = self { return true }
        return false
    }
}
