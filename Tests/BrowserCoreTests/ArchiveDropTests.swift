import Foundation
import Testing
@testable import BrowserCore

/// 050 T027 (FR-026, FR-060, FR-063, FR-125): drag and drop with archives. The drop rules ask the capability table;
/// a drag out needs the password in memory; a promised drop extracts each item under its own name.
@Suite("Archive drops")
struct ArchiveDropTests {
    let copyMove = DragOffer(copy: true, move: true)
    let plain = DragModifiers()
    let command = DragModifiers(command: true)

    func facts(_ format: ArchiveFormat, _ state: ArchiveState = ArchiveState()) -> ArchiveKeyFacts {
        ArchiveKeyFacts(format: format, state: state)
    }

    /// A temporary folder with a file to drop and a folder to drop into.
    func place() throws -> (tree: TempTree, file: URL, folder: URL) {
        let tree = try TempTree()
        let folder = try tree.folder("into")
        let file = folder.deletingLastPathComponent().appending(path: "note.txt")
        try "note".write(to: file, atomically: true, encoding: .utf8)
        return (tree, file, folder)
    }

    func intoZip(_ folder: URL) -> URL {
        ArchiveURL.make(ArchiveRef(archive: folder.appending(path: "docs.zip"), inner: "sub"))
    }

    // MARK: Drop in (FR-060)

    @Test("Files onto a ZIP: the Add sheet's copy; ⌘ / ⇧ move in; another app's copy-only offer refuses a move")
    func dropIntoZip() throws {
        let (tree, file, folder) = try place()
        defer { _ = tree }
        let target = intoZip(folder)
        let ref = try #require(ArchiveURL.ref(of: target))
        let zip: (ArchiveRef) -> ArchiveKeyFacts? = { _ in self.facts(.zip) }
        #expect(ArchiveDropRules.verdict(source: .files([file]), target: target, modifiers: plain, offer: copyMove,
                                         canStart: true, targetFacts: zip)
            == .add(move: false, sources: [DropRules.normalized(file)], into: ref, again: false))
        #expect(ArchiveDropRules.verdict(source: .files([file]), target: target, modifiers: command, offer: copyMove,
                                         canStart: true, targetFacts: zip)?.operation == .move)
        #expect(ArchiveDropRules.verdict(source: .files([file]), target: target, modifiers: command,
                                         offer: DragOffer(copy: true, move: false), canStart: true, targetFacts: zip)
            == .refused(nil))
        // Busy, nothing dragged, a source that went away: refused without words.
        #expect(ArchiveDropRules.verdict(source: .files([file]), target: target, modifiers: plain, offer: copyMove,
                                         canStart: false, targetFacts: zip) == .refused(nil))
        #expect(ArchiveDropRules.verdict(source: .files([]), target: target, modifiers: plain, offer: copyMove,
                                         canStart: true, targetFacts: zip) == .refused(nil))
        #expect(ArchiveDropRules.verdict(source: .files([folder.appending(path: "gone.txt")]), target: target,
                                         modifiers: plain, offer: copyMove, canStart: true, targetFacts: zip) == .refused(nil))
        // An unknown format (unreadable header) is refused.
        #expect(ArchiveDropRules.verdict(source: .files([file]), target: target, modifiers: plain, offer: copyMove,
                                         canStart: true, targetFacts: { _ in nil }) == .refused(nil))
    }

    @Test("Archives that can't be changed refuse the drop before it starts, with the table's reason")
    func refusals() throws {
        let (tree, file, folder) = try place()
        defer { _ = tree }
        let target = intoZip(folder)
        func verdict(_ f: ArchiveKeyFacts, _ modifiers: DragModifiers = DragModifiers(), into: URL? = nil) -> ArchiveDropVerdict? {
            ArchiveDropRules.verdict(source: .files([file]), target: into ?? target, modifiers: modifiers, offer: copyMove,
                                     canStart: true, targetFacts: { _ in f })
        }
        #expect(verdict(facts(.rar)) == .refused(ArchiveText.rarReadOnly))
        #expect(verdict(facts(.rar5)) == .refused(ArchiveText.rarReadOnly))
        #expect(verdict(facts(.sevenZipSplit)) == .refused(ArchiveText.splitReadOnly))
        #expect(verdict(facts(.zip, ArchiveState(onReadOnlyVolume: true))) == .refused(ArchiveText.readOnlyVolume))
        #expect(verdict(facts(.zip, ArchiveState(onServer: true))) == .refused(ArchiveText.onServer))
        #expect(verdict(facts(.zip, ArchiveState(insideArchive: true))) == .refused(ArchiveText.insideArchive))
        // An archive inside an archive (its URL has an outer place) counts as inside even if the facts don't say so.
        let nested = ArchiveURL.make(ArchiveRef(archive: folder.appending(path: "inner.zip"), outer: target))
        #expect(verdict(facts(.zip), into: nested) == .refused(ArchiveText.insideArchive))
        // FR-063: a compressed tar archives again (copy only; a move in is refused like F6).
        let tgz = verdict(facts(.tarGz))
        if case .add(false, _, _, true) = tgz {} else { Issue.record("tar.gz: \(String(describing: tgz))") }
        #expect(verdict(facts(.tarGz), command) == .refused(ArchiveText.compressedTar))
        #expect(verdict(facts(.sevenZip)).map(\.isAccepted) == true)
        #expect(verdict(facts(.tar)).map(\.isAccepted) == true)
    }

    @Test("An archive never goes into itself; server items onto an archive are refused; no archive: the folder rules")
    func itselfAndOthers() throws {
        let (tree, file, folder) = try place()
        defer { _ = tree }
        let archive = folder.appending(path: "docs.zip")
        try Data("PK".utf8).write(to: archive)
        let top = ArchiveURL.top(of: archive)
        let zip: (ArchiveRef) -> ArchiveKeyFacts? = { _ in self.facts(.zip) }
        #expect(ArchiveDropRules.verdict(source: .files([archive]), target: top, modifiers: plain, offer: copyMove,
                                         canStart: true, targetFacts: zip) == .refused(nil))
        #expect(ArchiveDropRules.verdict(source: .files([folder]), target: top, modifiers: plain, offer: copyMove,
                                         canStart: true, targetFacts: zip) == .refused(nil))
        #expect(ArchiveDropRules.verdict(source: .serverItems, target: top, modifiers: plain, offer: copyMove,
                                         canStart: true, targetFacts: zip) == .refused(nil))
        #expect(ArchiveDropRules.verdict(source: .files([file]), target: folder, modifiers: plain, offer: copyMove,
                                         canStart: true, targetFacts: zip) == nil)
        #expect(ArchiveDropRules.verdict(source: .serverItems, target: folder, modifiers: plain, offer: copyMove,
                                         canStart: true, targetFacts: zip) == nil)
    }

    // MARK: Drag out (FR-026)

    @Test("Archive items onto a folder extract; ⌘ moves out only when the archive can be changed")
    func dragOut() throws {
        let (tree, _, folder) = try place()
        defer { _ = tree }
        let archive = folder.deletingLastPathComponent().appending(path: "docs.zip")
        let item = ArchiveURL.make(ArchiveRef(archive: archive, inner: "hello.txt"))
        let ref = try #require(ArchiveURL.ref(of: item))
        func verdict(_ modifiers: DragModifiers, _ f: ArchiveKeyFacts?, into: URL? = nil, canStart: Bool = true,
                     offer: DragOffer? = nil) -> ArchiveDropVerdict? {
            ArchiveDropRules.verdict(source: .archiveItems([item]), target: into ?? folder, modifiers: modifiers,
                                     offer: offer ?? copyMove, canStart: canStart, sourceFacts: f, targetFacts: { _ in nil })
        }
        #expect(verdict(plain, facts(.zip)) == .extract(move: false, items: [ref], into: DropRules.normalized(folder)))
        #expect(verdict(command, facts(.zip)) == .extract(move: true, items: [ref], into: DropRules.normalized(folder)))
        #expect(verdict(DragModifiers(shift: true), facts(.zip))?.operation == .move)
        #expect(verdict(DragModifiers(option: true), facts(.zip))?.operation == .copy)
        // A RAR can't be changed: ⌘ still extracts (a copy).
        #expect(verdict(command, facts(.rar))?.operation == .copy)
        #expect(verdict(command, facts(.zip, ArchiveState(onReadOnlyVolume: true)))?.operation == .copy)
        #expect(verdict(plain, facts(.zip), canStart: false) == .refused(nil))
        // Into an archive: the same refusal as F5 from one archive into another.
        let other = ArchiveURL.top(of: folder.appending(path: "other.zip"))
        #expect(verdict(plain, facts(.zip), into: other) == .refused(L10n.tr("arc.error.otherPane")))
        // Into its own archive: nothing to do.
        #expect(verdict(plain, facts(.zip), into: ArchiveURL.top(of: archive)) == .refused(nil))
        // A server folder: refused with the reason.
        #expect(verdict(plain, facts(.zip), into: URL(string: "x-afm-sftp://c1/home")!) == .refused(L10n.tr("arc.error.otherPane")))
        // A folder that isn't there.
        #expect(verdict(plain, facts(.zip), into: folder.appending(path: "gone")) == .refused(nil))
    }

    @Test("A drag out needs the password in memory for protected entries; a protected RAR can't be dragged")
    func dragNeedsPassword() {
        let archive = URL(filePath: "/tmp/locked.zip")
        let listing = ArchiveListing(archive: archive, format: .zip, items: [
            ArchiveItem(path: "open.txt", isFolder: false, size: 1, index: 0),
            ArchiveItem(path: "box", isFolder: true, size: 0, index: 1),
            ArchiveItem(path: "box/secret.txt", isFolder: false, size: 1, encrypted: true, index: 2),
        ])
        #expect(ArchiveDropRules.dragVerdict(listing, paths: ["open.txt"], passwordKnown: false) == .allowed)
        #expect(ArchiveDropRules.dragVerdict(listing, paths: ["box/secret.txt"], passwordKnown: false)
            == .refused(ArchiveText.dragNeedsPassword("locked.zip")))
        #expect(ArchiveDropRules.dragVerdict(listing, paths: ["box"], passwordKnown: false)
            == .refused(ArchiveText.dragNeedsPassword("locked.zip")))
        #expect(ArchiveDropRules.dragVerdict(listing, paths: ["box"], passwordKnown: true) == .allowed)
        let rar = ArchiveListing(archive: URL(filePath: "/tmp/locked.rar"), format: .rar, items: [
            ArchiveItem(path: "secret.txt", isFolder: false, size: 1, encrypted: true, index: 0),
        ])
        #expect(ArchiveDropRules.dragVerdict(rar, paths: ["secret.txt"], passwordKnown: true) == .refused(ArchiveText.protectedRAR))
        #expect(!ArchiveText.dragNeedsPassword("x.zip").hasPrefix("arc."))
    }

    @Test("A promised drop: each item under its own name with what is under a folder; names that exist are kept")
    func promisedPlan() throws {
        let fixtures = try ArchiveFixtures()
        let zip = try fixtures.make(.zip)
        let listing = try ArchiveReader.list(zip)
        let desktop = try fixtures.tree.folder("Desktop")
        let plan = ExtractPlan.promised(listing, paths: ["photos/deep", "hello.txt"], destination: desktop)
        let relatives = Set(plan.picks.map(\.relative))
        #expect(relatives.contains("deep") && relatives.contains("deep/notes.md") && relatives.contains("hello.txt"))
        #expect(!relatives.contains { $0.hasPrefix("photos") })
        #expect(plan.existing == .keepBoth)
        // Extracted at the drop, twice: the second keeps the first and numbers the new one.
        _ = try ArchiveExtractor.run(plan, password: nil)
        _ = try ArchiveExtractor.run(plan, password: nil)
        let names = try FileManager.default.contentsOfDirectory(atPath: desktop.path).sorted()
        #expect(names.contains("hello.txt") && names.count >= 3, "\(names)")
        #expect(try String(contentsOf: desktop.appending(path: "hello.txt"), encoding: .utf8) == ArchiveFixtures.helloText)
        #expect(try String(contentsOf: desktop.appending(path: "deep/notes.md"), encoding: .utf8).hasPrefix("notes line"))
    }

    @Test("Emptying caches keeps the listing of an archive a pane shows (drags and F5 read it)")
    func shownListingSurvives() throws {
        let fixtures = try ArchiveFixtures()
        let shown = try fixtures.make(.zip, name: "shown.zip")
        let other = try fixtures.make(.zip, name: "other.zip")
        let sessions = ArchiveSessions(limit: 4, passwords: ArchivePasswords())
        _ = try sessions.listing(for: shown)
        _ = try sessions.listing(for: other)
        sessions.emptyCaches(keeping: [shown.standardizedFileURL.path])
        #expect(sessions.kept(shown) != nil)
        #expect(sessions.kept(other) == nil)
        sessions.emptyCaches()
        #expect(sessions.keptCount == 0)
    }

    @Test("A move in sends to the Trash only the items that went in whole")
    func fullyAdded() {
        let a = URL(filePath: "/s/a.txt"), b = URL(filePath: "/s/b"), c = URL(filePath: "/s/c.txt")
        let sources = [ArchiveSource(path: "a.txt", kind: .file(a), disk: a),
                       ArchiveSource(path: "b", kind: .folder, disk: b),
                       ArchiveSource(path: "b/x.txt", kind: .file(b.appending(path: "x.txt")), disk: b.appending(path: "x.txt")),
                       ArchiveSource(path: "c.txt", kind: .file(c), disk: c)]
        // c.txt was skipped (a name that exists), b/x.txt went in.
        let rewrite: [RewriteItem] = [.keep(item: 0, path: "c.txt"), .add(sources[0]), .add(sources[1]), .add(sources[2])]
        #expect(ArchiveDropRules.fullyAdded([a, b, c], sources: sources, rewrite: rewrite) == [a, b])
        #expect(ArchiveDropRules.fullyAdded([b], sources: sources, rewrite: [.add(sources[1])]).isEmpty)
    }

    @Test("An archive file row is a drop target of its own; other files mean the pane")
    func archiveRowTarget() {
        let pane = URL(filePath: "/x", directoryHint: .isDirectory)
        func row(_ name: String) -> Row {
            .entry(Entry(url: URL(filePath: "/x/\(name)"), name: name, kind: .file, size: nil, modified: nil, isHidden: false))
        }
        let rows = [row("docs.zip"), row("notes.docx"), row("a.txt"), row("old.rar")]
        #expect(DropRules.listTarget(rows: rows, row: 0, paneFolder: pane)
            == DropTarget(folder: ArchiveURL.top(of: URL(filePath: "/x/docs.zip")), place: .row(0)))
        #expect(DropRules.listTarget(rows: rows, row: 1, paneFolder: pane) == DropTarget(folder: pane, place: .pane))
        #expect(DropRules.listTarget(rows: rows, row: 2, paneFolder: pane) == DropTarget(folder: pane, place: .pane))
        #expect(DropRules.listTarget(rows: rows, row: 3, paneFolder: pane)?.place == .row(3))
    }

    /// T-KEYS (FR-125): a drop into an archive takes its answer from the capability table for every format and state,
    /// exactly like F5 / F6 towards it.
    @Test("T-KEYS: drops follow the capability table for every format and state")
    func walk() throws {
        let (tree, file, folder) = try place()
        defer { _ = tree }
        let target = intoZip(folder)
        let states = [ArchiveState(), ArchiveState(isProtected: true), ArchiveState(isSplit: true),
                      ArchiveState(onReadOnlyVolume: true), ArchiveState(insideArchive: true), ArchiveState(onServer: true)]
        let context = FunctionKeyContext(hasFolder: true, cursorOnItem: true, cursorOnFile: true, hasCommandItems: true,
                                         canStartTransfer: true)
        for format in ArchiveFormat.allCases {
            for state in states {
                let f = facts(format, state)
                for (modifiers, action) in [(plain, FunctionKeyAction.copy), (command, .move)] {
                    let drop = ArchiveDropRules.verdict(source: .files([file]), target: target, modifiers: modifiers,
                                                        offer: copyMove, canStart: true, targetFacts: { _ in f })
                    let key = FunctionKeyBar.archiveVerdict(action, f, towards: true, in: context)
                    #expect(drop?.isAccepted == key.isAllowed, "\(format) \(state) \(action)")
                    if let reason = drop?.reason { #expect(!reason.hasPrefix("arc."), "\(format) \(state)") }
                    if case .refused(let reason) = key, !reason.isEmpty, drop?.isAccepted == false {
                        #expect(drop?.reason == reason, "\(format) \(state) \(action)")
                    }
                }
                // Out of it: ⌘ moves out exactly when F6 (Move out) is allowed.
                let item = ArchiveURL.make(ArchiveRef(archive: folder.appending(path: "a.\(format.fileExtension)"), inner: "x"))
                let out = ArchiveDropRules.verdict(source: .archiveItems([item]), target: folder, modifiers: command,
                                                   offer: copyMove, canStart: true, sourceFacts: f, targetFacts: { _ in nil })
                let f6 = ArchiveCapabilities.verdict(.moveOut, format: format, state: state).isAllowed
                #expect(out?.operation == (f6 ? .move : .copy), "\(format) \(state)")
            }
        }
    }
}
