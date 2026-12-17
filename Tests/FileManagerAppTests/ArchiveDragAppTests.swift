import AppKit
@testable import BrowserCore
@testable import FileManagerApp
import Testing

/// 050 T027 (FR-026, FR-060, FR-125): drag and drop with archives in a whole window (offscreen, temporary folders,
/// no drag session, no events: only the panes' pasteboard writers and drop handlers run).
extension ArchiveAppTests {
    /// The left pane inside docs.zip.
    func openZip(_ rig: AppRig) async throws -> PaneViewController {
        let pane = rig.controller.left
        try rig.cursor(on: "docs.zip", in: pane)
        pane.model.openCursorRow()
        try await rig.until("its rows") { pane.model.rows.contains { $0.entry?.name == "hello.txt" } }
        return pane
    }

    /// The `arc-*` private folders the archive work made so far.
    static func tempFolders(_ rig: AppRig) -> Set<String> {
        let root = rig.controller.archives.tempRoot ?? ArchiveTemp.base ?? URL(filePath: NSTemporaryDirectory())
        return Set(((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []).filter { $0.hasPrefix("arc-") })
    }

    @Test("Drag out to the other pane extracts there, as F5 does")
    func dragOutToPane() async throws {
        let rig = try await rig()
        defer { rig.close(); ScreenGuard.expectNothingOnScreen() }
        let pane = try await openZip(rig)
        let other = rig.controller.right
        let drag = FakeDrag(rows: [try rig.row("hello.txt", in: pane), try rig.row("folder", in: pane)], of: pane)
        defer { drag.release() }
        // Other apps see a file promise, never a file URL of the archive.
        #expect((drag.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) ?? []).isEmpty)
        #expect(rig.drop(drag, on: other))
        let out = rig.start.appending(path: "out")
        try await rig.until("the extracted files") { AppRig.text(out.appending(path: "folder/inner.txt").path) == "inside\n" }
        #expect(AppRig.text(out.appending(path: "hello.txt").path) == "hello\n")
        try await rig.until("the work to end") { !rig.controller.archives.isBusy }
        // A copy: the archive keeps its items.
        let listing = try ArchiveReader.list(rig.start.appending(path: "docs.zip"))
        #expect(listing.items.contains { $0.path == "hello.txt" })
    }

    @Test("A drop on Finder fulfils the promise: the item is extracted into the folder it names")
    func promiseFulfilment() async throws {
        let rig = try await rig()
        defer { rig.close(); ScreenGuard.expectNothingOnScreen() }
        let pane = try await openZip(rig)
        let desktop = rig.folder.appending(path: "Desktop", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: desktop, withIntermediateDirectories: true)
        let providers = try ["hello.txt", "folder"].map { name in
            try #require(pane.tableView(pane.table, pasteboardWriterForRow: try rig.row(name, in: pane)) as? NSFilePromiseProvider)
        }
        nonisolated(unsafe) var errors: [Error?] = []
        for provider in providers {
            let delegate = try #require(provider.delegate)
            let name = delegate.filePromiseProvider(provider, fileNameForType: provider.fileType)
            delegate.filePromiseProvider(provider, writePromiseTo: desktop.appending(path: name)) { errors.append($0) }
        }
        try await rig.until("both promises", 60) { errors.count == 2 }
        #expect(errors.allSatisfy { $0 == nil }, "\(errors)")
        #expect(AppRig.text(desktop.appending(path: "hello.txt").path) == "hello\n")
        #expect(AppRig.text(desktop.appending(path: "folder/inner.txt").path) == "inside\n")
        try await rig.noSheet()
    }

    @Test("A cancelled drag extracts nothing")
    func cancelledDrag() async throws {
        let rig = try await rig()
        defer { rig.close(); ScreenGuard.expectNothingOnScreen() }
        let pane = try await openZip(rig)
        let before = Self.tempFolders(rig)
        // The drag starts (its writers go on the pasteboard) and ends nowhere: no destination asks for anything.
        let drag = FakeDrag(rows: [try rig.row("hello.txt", in: pane), try rig.row("folder", in: pane)], of: pane)
        drag.release()
        _ = await rig.wait(0.3) { false }
        #expect(Self.tempFolders(rig) == before)
        #expect(!rig.controller.archives.isBusy)
        #expect(rig.controller.activities.isEmpty)
        let out = rig.start.appending(path: "out")
        #expect(((try? FileManager.default.contentsOfDirectory(atPath: out.path)) ?? []).isEmpty)
    }

    @Test("A protected entry whose password isn't in memory doesn't start a drag; the reason is shown")
    func dragNeedsPassword() async throws {
        let rig = try await rig()
        defer { rig.close(); ScreenGuard.expectNothingOnScreen() }
        let pane = rig.controller.left
        let source = rig.folder.appending(path: "secret.txt")
        try "top secret\n".write(to: source, atomically: true, encoding: .utf8)
        _ = try ArchiveWriter.create(rig.start.appending(path: "drag-locked.zip"), sources: try ArchiveScanner.sources([source]),
                                     options: ArchiveWriteOptions(format: .zip), password: ArchiveSecret("drag-pw"))
        pane.model.refresh()
        await rig.wait(20) { pane.model.rows.contains { $0.entry?.name == "drag-locked.zip" } }
        try rig.cursor(on: "drag-locked.zip", in: pane)
        pane.model.openCursorRow()
        try await rig.until("its rows") { pane.model.rows.contains { $0.entry?.name == "secret.txt" } }
        #expect(pane.tableView(pane.table, pasteboardWriterForRow: try rig.row("secret.txt", in: pane)) == nil)
        #expect(pane.model.notice == ArchiveText.dragNeedsPassword("drag-locked.zip"))
        #expect(rig.sheets.sheet == nil)
    }

    @Test("A drop onto an open ZIP pane adds the files after the Add sheet")
    func dropOntoOpenZip() async throws {
        let rig = try await rig()
        defer { rig.close(); ScreenGuard.expectNothingOnScreen() }
        let (left, right) = (rig.controller.left, rig.controller.right)
        await right.model.openArchive(rig.start.appending(path: "docs.zip")).value
        try await rig.until("the archive on the right") { right.model.rows.contains { $0.entry?.name == "hello.txt" } }
        let drag = FakeDrag(files: [rig.start.appending(path: "a.txt")], from: left)
        defer { drag.release() }
        #expect(rig.drop(drag, on: right))
        try await rig.sheet()
        rig.sheets.click(ArchiveText.keyAdd)
        try await rig.noSheet()
        try await rig.until("a.txt in the archive") { right.model.rows.contains { $0.entry?.name == "a.txt" } }
        try await rig.until("the work to end") { !rig.controller.archives.isBusy }
        let listing = try ArchiveReader.list(rig.start.appending(path: "docs.zip"))
        #expect(listing.items.map(\.path).contains("a.txt"))
        // A copy: the original stays.
        #expect(AppRig.text(rig.start.appending(path: "a.txt").path) == "some text")
    }

    @Test("A drop onto a ZIP file row adds the files after the Add sheet")
    func dropOntoZipRow() async throws {
        let rig = try await rig()
        defer { rig.close(); ScreenGuard.expectNothingOnScreen() }
        let (left, right) = (rig.controller.left, rig.controller.right)
        let dropped = rig.start.appending(path: "out/new.txt")
        try "new\n".write(to: dropped, atomically: true, encoding: .utf8)
        right.model.refresh()
        try await rig.until("new.txt on the right") { right.model.rows.contains { $0.entry?.name == "new.txt" } }
        let drag = FakeDrag(files: [dropped], from: right)
        defer { drag.release() }
        #expect(rig.drop(drag, on: left, row: try rig.row("docs.zip", in: left)))
        try await rig.sheet()
        rig.sheets.click(ArchiveText.keyAdd)
        try await rig.noSheet()
        try await rig.until("the rewrite") {
            (try? ArchiveReader.list(rig.start.appending(path: "docs.zip")))?.items.contains { $0.path == "new.txt" } == true
        }
        try await rig.until("the work to end") { !rig.controller.archives.isBusy }
        #expect(left.model.archiveRef == nil, "the pane still shows the folder")
    }

    @Test("A drop onto a RAR is refused with the reason and writes nothing")
    func dropOntoRARRefused() async throws {
        let rig = try await rig()
        defer { rig.close(); ScreenGuard.expectNothingOnScreen() }
        let left = rig.controller.left
        let rar = rig.start.appending(path: "old.rar")
        let fixture = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Fixtures/Archives/test_read_format_rar.rar")
        try FileManager.default.copyItem(at: fixture, to: rar)
        let bytes = try Data(contentsOf: rar)
        left.model.refresh()
        try await rig.until("the RAR row") { left.model.rows.contains { $0.entry?.name == "old.rar" } }
        let drag = FakeDrag(files: [rig.start.appending(path: "a.txt")], from: left)
        defer { drag.release() }
        #expect(!rig.drop(drag, on: left, row: try rig.row("old.rar", in: left)))
        #expect(left.model.notice == ArchiveText.rarReadOnly)
        _ = await rig.wait(0.3) { false }
        #expect(rig.sheets.sheet == nil)
        #expect(!rig.controller.archives.isBusy)
        #expect(try Data(contentsOf: rar) == bytes)
    }

    @Test("Archive items dropped into another archive are refused with the reason, as F5 is")
    func archiveToArchiveRefused() async throws {
        let rig = try await rig()
        defer { rig.close(); ScreenGuard.expectNothingOnScreen() }
        let pane = try await openZip(rig)
        let right = rig.controller.right
        try FileManager.default.copyItem(at: rig.start.appending(path: "docs.zip"), to: rig.start.appending(path: "out/copy.zip"))
        right.model.refresh()
        try await rig.until("copy.zip on the right") { right.model.rows.contains { $0.entry?.name == "copy.zip" } }
        let drag = FakeDrag(rows: [try rig.row("hello.txt", in: pane)], of: pane)
        defer { drag.release() }
        #expect(!rig.drop(drag, on: right, row: try rig.row("copy.zip", in: right)))
        #expect(right.model.notice == L10n.tr("arc.error.otherPane"))
        #expect(!rig.controller.archives.isBusy)
    }
}
