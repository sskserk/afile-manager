import AppKit
@testable import BrowserCore
@testable import FileManagerApp
import Testing

/// 050 T-APP: archives in a whole window (offscreen, temporary folders; no screenshots, no keystrokes to the app).
@MainActor
@Suite(.serialized) struct ArchiveAppTests {
    init() { TestApp.start() }

    /// A window whose left pane shows `start` with `docs.zip` (hello.txt, folder/inner.txt) and `a.txt`, and whose
    /// right pane shows `start/out`.
    func rig() async throws -> AppRig {
        let rig = try AppRig(files: ["a.txt"])
        try "some text".write(to: rig.start.appending(path: "a.txt"), atomically: true, encoding: .utf8)
        let source = rig.folder.appending(path: "source", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: source.appending(path: "folder"), withIntermediateDirectories: true)
        try "hello\n".write(to: source.appending(path: "hello.txt"), atomically: true, encoding: .utf8)
        try "inside\n".write(to: source.appending(path: "folder/inner.txt"), atomically: true, encoding: .utf8)
        let items = [source.appending(path: "hello.txt"), source.appending(path: "folder")]
        _ = try ArchiveWriter.create(rig.start.appending(path: "docs.zip"), sources: try ArchiveScanner.sources(items),
                                     options: ArchiveWriteOptions(format: .zip), password: nil)
        let out = rig.start.appending(path: "out", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let (left, right) = (rig.controller.left, rig.controller.right)
        left.model.refresh()
        await rig.wait(20) { left.model.rows.contains { $0.entry?.name == "docs.zip" } }
        await right.model.open(folder: out).value
        left.activate()
        return rig
    }

    @Test("Return opens a ZIP in the pane: badge and totals in the status line; .. goes back to the archive")
    func returnOpensAndBackOut() async throws {
        let rig = try await rig()
        defer { rig.close(); ScreenGuard.expectNothingOnScreen() }
        let pane = rig.controller.left
        try rig.cursor(on: "docs.zip", in: pane)
        pane.model.openCursorRow()
        try await rig.until("the archive listing") { pane.model.archiveListing != nil }
        try await rig.until("its rows") { pane.model.rows.contains { $0.entry?.name == "hello.txt" } }
        #expect(pane.model.rows.contains { $0.entry?.name == "folder" })
        pane.renderStatusTotals()
        #expect(pane.statusBar.totalsText.contains("ZIP"))
        // F5 here is Extract; F7 is New Folder in the archive.
        let cells = FunctionKeyBar.cells(shift: false, context: pane.functionKeyContext)
        #expect(cells.first { $0.number == 5 }?.label == ArchiveText.keyExtract)
        pane.model.goToParent()
        try await rig.until("back in the folder") { pane.model.archiveRef == nil && pane.model.rows.contains { $0.entry?.name == "a.txt" } }
        #expect(pane.model.cursorRow?.entry?.name == "docs.zip")
    }

    @Test("F5 inside the archive extracts the marked items into the other pane's folder")
    func extractWithF5() async throws {
        let rig = try await rig()
        defer { rig.close(); ScreenGuard.expectNothingOnScreen() }
        let (pane, other) = (rig.controller.left, rig.controller.right)
        try rig.cursor(on: "docs.zip", in: pane)
        pane.model.openCursorRow()
        try await rig.until("its rows") { pane.model.rows.contains { $0.entry?.name == "hello.txt" } }
        try rig.select(["hello.txt", "folder"], in: pane)
        _ = rig.perform(#selector(ItemCommands.copyCommand(_:)))
        let out = rig.start.appending(path: "out")
        try await rig.until("the extracted files") {
            AppRig.text(out.appending(path: "folder/inner.txt").path) == "inside\n"
        }
        #expect(AppRig.text(out.appending(path: "hello.txt").path) == "hello\n")
        try await rig.until("the other pane to show them") { other.model.rows.contains { $0.entry?.name == "hello.txt" } }
        try await rig.until("the work to end") { !rig.controller.archives.isBusy }
    }

    @Test("Quick archive (⌥⇧F5) makes a ZIP in the other pane and puts the cursor on it")
    func quickArchive() async throws {
        let rig = try await rig()
        defer { rig.close(); ScreenGuard.expectNothingOnScreen() }
        guard rig.controller.archives.settings.quickWithoutSheet else { return } // a developer's own setting
        let (pane, other) = (rig.controller.left, rig.controller.right)
        try rig.cursor(on: "a.txt", in: pane)
        _ = rig.perform(#selector(ArchiveCommands.quickArchiveCommand(_:)))
        let format = rig.controller.archives.settings.format
        let name = "a." + format.fileExtension
        try await rig.until("the new archive") { FileManager.default.fileExists(atPath: rig.start.appending(path: "out/" + name).path) }
        try await rig.until("the cursor on it") { other.model.cursorRow?.entry?.name == name }
        try await rig.until("the work to end") { !rig.controller.archives.isBusy }
        let listing = try ArchiveReader.list(rig.start.appending(path: "out/" + name))
        #expect(listing.items.map(\.path).contains("a.txt"))
    }

    @Test("A protected ZIP asks for its password in a sheet; wrong ones ask again; the right one opens it")
    func passwordSheet() async throws {
        let rig = try await rig()
        defer { rig.close(); ScreenGuard.expectNothingOnScreen() }
        let pane = rig.controller.left
        let source = rig.folder.appending(path: "secret.txt")
        try "top secret\n".write(to: source, atomically: true, encoding: .utf8)
        _ = try ArchiveWriter.create(rig.start.appending(path: "locked.zip"), sources: try ArchiveScanner.sources([source]),
                                     options: ArchiveWriteOptions(format: .zip), password: ArchiveSecret("app-test-pw"))
        pane.model.refresh()
        await rig.wait(20) { pane.model.rows.contains { $0.entry?.name == "locked.zip" } }
        try rig.cursor(on: "locked.zip", in: pane)
        pane.model.openCursorRow()
        try await rig.until("the archive listing") { pane.model.archiveListing != nil }
        try await rig.until("its rows") { pane.model.rows.contains { $0.entry?.name == "secret.txt" } }
        // Names are not hidden in a ZIP: the listing opens, the lock is on the entry; F3 asks for the password.
        let entry = try rig.entry("secret.txt", in: pane)
        #expect(entry.isProtected)
        func answer(_ password: String) async throws {
            let sheet = try await rig.sheet()
            let field = try #require(SheetDriver.views(NSSecureTextField.self, in: sheet.contentView).first)
            field.stringValue = password
            rig.sheets.click(ArchiveText.openButton)
            try await rig.noSheet()
        }
        try rig.cursor(on: "secret.txt", in: pane)
        var shown: URL?
        rig.controller.archives.viewFile(entry.url, edit: false, from: pane) { shown = $0 }
        // FR-082: three wrong tries keep asking; nothing is written before one works.
        for wrong in ["wrong", "wrong again", "still wrong"] {
            try await answer(wrong)
            #expect(shown == nil)
        }
        try await answer("app-test-pw")
        try await rig.until("the copy to view") { shown != nil }
        #expect(AppRig.text(try #require(shown).path) == "top secret\n")
        try await rig.until("the work to end") { !rig.controller.archives.isBusy }
        // FR-084: nothing of it in the defaults or the keychain (the rig's secret store stands for it).
        let defaults = UserDefaults.standard.dictionaryRepresentation().description
        #expect(!defaults.contains("app-test-pw"))
        #expect(rig.secrets.writes == 0)
        #expect(!rig.secrets.items.values.contains { String(decoding: $0, as: UTF8.self).contains("app-test-pw") })
    }

    @Test("The row menu offers Archive and Extract; the File › Archive submenu validates")
    func menus() async throws {
        let rig = try await rig()
        defer { rig.close(); ScreenGuard.expectNothingOnScreen() }
        let pane = rig.controller.left
        let file = try rig.entry("docs.zip", in: pane)
        let rows = ContextMenus.rowMenu(for: file)
        #expect(rows.contains(.item(.archive)) && rows.contains(.item(.extractArchive)))
        try rig.cursor(on: "docs.zip", in: pane)
        let extract = NSMenuItem(title: "", action: #selector(ArchiveCommands.extractCommand(_:)), keyEquivalent: "")
        #expect(rig.controller.validateMenuItem(extract))
        let encoding = NSMenuItem(title: "", action: #selector(ArchiveCommands.nameEncodingCommand(_:)), keyEquivalent: "")
        #expect(!rig.controller.validateMenuItem(encoding), "Name Encoding only inside a ZIP")
    }

    @Test("Closing the archive's tab releases its listing")
    func closingReleases() async throws {
        let rig = try await rig()
        defer { rig.close(); ScreenGuard.expectNothingOnScreen() }
        let pane = rig.controller.left
        try rig.cursor(on: "docs.zip", in: pane)
        pane.model.openCursorRow()
        try await rig.until("its rows") { pane.model.rows.contains { $0.entry?.name == "hello.txt" } }
        pane.model.goToParent()
        try await rig.until("back in the folder") { pane.model.archiveRef == nil }
        rig.controller.relieveMemory()
        let archive = rig.start.appending(path: "docs.zip").standardizedFileURL
        #expect(ArchiveSessions.shared.kept(archive) == nil)
    }
}

/// FR-125: the Archive sheet says why a format takes no password, in the sheet (not only as a tooltip), and warns to
/// keep the password only when one is on.
@MainActor
@Suite struct ArchiveSheetPasswordNoteTests {
    init() { TestApp.start() }

    @Test("tar.gz: the password rows are off and the sheet says why; ZIP with a password: keep it safe")
    func noteFollowsTheFormat() throws {
        let folder = try TempFolder()
        let sheet = ArchiveSheet(items: [folder.url.appending(path: "a.txt")], settings: ArchiveSettings(),
                                 target: folder.url.appending(path: "a.zip"), hint: false)
        let root = sheet.panel.contentView
        let labels = { SheetDriver.views(NSTextField.self, in: root).filter { !$0.isEditable }.map(\.stringValue) }
        let popup = try #require(SheetDriver.views(NSPopUpButton.self, in: root)
            .first { $0.itemTitles.contains(ArchiveFormat.tarGz.displayName) })
        let protect = try #require(SheetDriver.views(NSButton.self, in: root).first { $0.title == ArchiveText.protect })
        let secure = SheetDriver.views(NSSecureTextField.self, in: root)

        #expect(!labels().contains(ArchiveText.keepSafe), "no password yet: no warning")
        popup.selectItem(withTitle: ArchiveFormat.tarGz.displayName)
        _ = popup.target?.perform(popup.action, with: popup)
        #expect(!protect.isEnabled)
        #expect(secure.allSatisfy { !$0.isEnabled })
        #expect(labels().contains(ArchiveText.tarNoPassword), "the reason is in the sheet")
        #expect(!labels().contains(ArchiveText.keepSafe))

        popup.selectItem(withTitle: ArchiveFormat.zip.displayName)
        _ = popup.target?.perform(popup.action, with: popup)
        SheetDriver.press(protect)
        #expect(secure.allSatisfy { $0.isEnabled })
        #expect(labels().contains(ArchiveText.keepSafe))
        #expect(!labels().contains(ArchiveText.tarNoPassword))
    }
}
