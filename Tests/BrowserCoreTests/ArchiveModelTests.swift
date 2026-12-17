import Foundation
import Testing
@testable import BrowserCore

/// 050 T010–T012, T017: formats and the capability table, listings, inner paths, archive URLs, navigation in the
/// pane, passwords in memory.
@Suite("Archive model")
struct ArchiveModelTests {
    // MARK: T010 formats (FR-090–FR-092)

    @Test("Signatures, not names, decide the format")
    func detection() {
        #expect(ArchiveDetection.format(header: [0x50, 0x4B, 3, 4], name: "photo.jpg") == .zip)
        #expect(ArchiveDetection.format(header: [0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C], name: "x") == .sevenZip)
        #expect(ArchiveDetection.format(header: [0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C], name: "x.7z.001") == .sevenZipSplit)
        #expect(ArchiveDetection.format(header: [0x1F, 0x8B, 8], name: "a.tar.gz") == .tarGz)
        #expect(ArchiveDetection.format(header: [0x1F, 0x8B, 8], name: "a.txt.gz") == .gz)
        #expect(ArchiveDetection.format(header: Array("Rar!".utf8) + [0x1A, 0x07, 0x01, 0x00], name: "a") == .rar5)
        #expect(ArchiveDetection.format(header: Array("hello world".utf8), name: "a.zip") == nil)
    }

    @Test("A renamed archive opens by contents; a ZIP document doesn't open on Return")
    func renamed() throws {
        let f = try ArchiveFixtures()
        let zip = try f.make(.zip)
        let renamed = f.out.appending(path: "no-extension")
        try FileManager.default.copyItem(at: zip, to: renamed)
        #expect(ArchiveDetection.format(of: renamed) == .zip)
        #expect(!ArchiveFolder.opensOnReturnByName("report.docx"))
        #expect(ArchiveFolder.opensOnReturnByName("photos.ZIP"))
        #expect(ArchiveFolder.opensOnReturnByName("big.7z.001"))
        #expect(!ArchiveFolder.opensOnReturnByName("notes.txt"))
    }

    @Test("Levels map per format; Store only for a compressed tar writes plain tar")
    func levels() {
        #expect(ArchiveLevel.store.value(for: .zip) == 0)
        #expect(ArchiveLevel.best.value(for: .sevenZip) == 9)
        #expect(ArchiveLevel.best.value(for: .tarZst) == 19)
        #expect(ArchiveLevel.store.effectiveFormat(.tarGz) == .tar)
        #expect(ArchiveLevel.normal.effectiveFormat(.tarGz) == .tarGz)
        #expect(ArchiveFormat.creatable == [.zip, .sevenZip, .tarGz, .tarXz, .tarZst, .tar])
    }

    /// T-KEYS core half (FR-125): every command against every format and state, with a reason whenever refused.
    @Test("The capability table answers every command, with a reason when refused")
    func capabilityTable() {
        let states = [ArchiveState(), ArchiveState(isProtected: true), ArchiveState(isProtected: true, namesHidden: true),
                      ArchiveState(isSplit: true), ArchiveState(onReadOnlyVolume: true), ArchiveState(insideArchive: true),
                      ArchiveState(onServer: true)]
        for format in ArchiveFormat.allCases {
            for state in states {
                for command in ArchiveCommand.allCases {
                    if case .refused(let reason) = ArchiveCapabilities.verdict(command, format: format, state: state) {
                        #expect(!reason.isEmpty && !reason.hasPrefix("arc."), "\(format) \(command)")
                    }
                }
                let badge = ArchiveCapabilities.badge(format: format, state: state)
                #expect(badge.contains("·"))
            }
        }
        let plain = ArchiveState()
        #expect(ArchiveCapabilities.verdict(.add, format: .zip, state: plain) == .allowed)
        #expect(ArchiveCapabilities.verdict(.add, format: .rar, state: plain) == .refused(ArchiveText.rarReadOnly))
        #expect(ArchiveCapabilities.verdict(.delete, format: .tarGz, state: plain) == .refused(ArchiveText.compressedTar))
        #expect(ArchiveCapabilities.verdict(.extract, format: .rar, state: plain) == .allowed)
        #expect(ArchiveCapabilities.verdict(.hideNames, format: .zip, state: plain) != .allowed)
        #expect(ArchiveCapabilities.verdict(.split, format: .sevenZip, state: plain) == .allowed)
        #expect(ArchiveCapabilities.verdict(.add, format: .zip, state: ArchiveState(onReadOnlyVolume: true)) != .allowed)
        #expect(ArchiveCapabilities.verdict(.add, format: .zip, state: ArchiveState(insideArchive: true)) != .allowed)
        #expect(ArchiveCapabilities.verdict(.removePassword, format: .zip, state: plain) != .allowed)
        #expect(ArchiveCapabilities.verdict(.changePassword, format: .sevenZip, state: ArchiveState(isProtected: true)) == .allowed)
        #expect(ArchiveCapabilities.badge(format: .zip, state: plain) == ArchiveText.badge("ZIP", writable: true))
    }

    // MARK: T011 listings (FR-001–FR-006)

    @Test("Folders are made from paths; Mac extras are hidden; totals")
    func virtualFolders() {
        let items = [
            ArchiveItem(path: "a/b/c.txt", isFolder: false, size: 10, packed: 4, index: 0),
            ArchiveItem(path: "__MACOSX/a/._c.txt", isFolder: false, size: 1, packed: 1, index: 1),
            ArchiveItem(path: "top.txt", isFolder: false, size: 5, packed: 5, index: 2),
        ]
        let listing = ArchiveListing(archive: URL(filePath: "/x/t.zip"), format: .zip, items: items)
        #expect(listing.isFolder("a") && listing.isFolder("a/b"))
        #expect(listing.children(of: "")?.map(\.name) == ["__MACOSX", "a", "top.txt"])
        #expect(listing.totalSize == 16 && listing.totalPacked == 10)
        let folder = ArchiveFolder.listing(listing, ref: ArchiveRef(archive: listing.archive))!
        #expect(folder.entries.first { $0.name == "__MACOSX" }?.isHidden == true)
        #expect(folder.rows(showHidden: false, sort: .default).names == ["..", "a", "top.txt"])
        #expect(folder.parent == URL(filePath: "/x/"))
        #expect(ArchiveText.whole(items: 3, size: 16, packed: 10).contains("3"))
    }

    @Test("Legacy names: guessed code page", arguments: [
        ("Привет.txt", NameEncoding.cp866), ("Größe.txt", .cp437), ("日本語.txt", .shiftJIS),
    ])
    func guess(_ text: String, _ expected: NameEncoding) throws {
        let encodings: [NameEncoding: CFStringEncodings] = [.cp866: .dosRussian, .cp437: .dosLatinUS, .shiftJIS: .dosJapanese]
        let ns = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(encodings[expected]!.rawValue))
        let bytes = try #require(text.data(using: String.Encoding(rawValue: ns)))
        #expect(NameEncoding.guess([Array(bytes)]) == expected)
        #expect(expected.decode(Array(bytes)) == text)
    }

    // MARK: T012 inner paths and URLs

    @Test("Inner paths stay inside")
    func paths() {
        #expect(ArchivePath.clean("/etc/passwd") == ("etc/passwd", true))
        #expect(ArchivePath.clean("a/../../b") == ("a/b", true))
        #expect(ArchivePath.clean("./a//b/") == ("a/b", false))
        #expect(ArchivePath.parent("a/b/c") == "a/b")
        #expect(ArchivePath.isInside("a/b", folder: "a"))
        #expect(!ArchivePath.isInside("ab", folder: "a"))
    }

    @Test("Archive URLs round trip, nest, and show their path")
    func urls() {
        let ref = ArchiveRef(archive: URL(filePath: "/Users/me/Downloads/photos.zip"), inner: "2024/may")
        let url = ArchiveURL.make(ref)
        #expect(!url.isFileURL)
        #expect(ArchiveURL.ref(of: url) == ref)
        #expect(ArchiveURL.displayParts(ref) == ["Users", "me", "Downloads", "photos.zip", "2024", "may"])
        #expect(ArchiveURL.ref(of: ref.parent)?.inner == "2024")
        #expect(ArchiveRef(archive: ref.archive).parent == URL(filePath: "/Users/me/Downloads/"))
        let inner = ArchiveRef(archive: URL(filePath: "/tmp/afm/x/inner.7z"), outer: url)
        #expect(inner.parent == url)
        #expect(ArchiveURL.ref(of: ArchiveURL.make(inner)) == inner)
    }

    // MARK: T017 passwords

    @Test("Passwords: in memory, per archive, overwritten when forgotten")
    func passwords() {
        let store = ArchivePasswords()
        let a = URL(filePath: "/x/a.7z")
        let secret = ArchiveSecret("pw-a")
        store.remember(secret, for: a)
        #expect(store.password(for: a)?.matches("pw-a") == true)
        store.keepOnly([])
        #expect(store.password(for: a) == nil)
        #expect(secret.allZero)
        let b = ArchiveSecret("pw-b")
        store.remember(b, for: a)
        store.forgetAll()
        #expect(b.allZero && store.count == 0)
        #expect(PasswordRules.suggest().count == 20)
        #expect(PasswordRules.strength("abc") == .weak)
        #expect(PasswordRules.strength(PasswordRules.suggest()) == .strong)
    }

    @Test("Sessions are bounded and emptied on memory pressure")
    func sessions() throws {
        let f = try ArchiveFixtures()
        let sessions = ArchiveSessions(limit: 2, passwords: ArchivePasswords())
        let urls = try (0..<3).map { try f.make(.zip, name: "s\($0).zip") }
        for url in urls { _ = try sessions.listing(for: url) }
        #expect(sessions.keptCount == 2)
        #expect(sessions.kept(urls[0]) == nil)
        sessions.emptyCaches()
        #expect(sessions.keptCount == 0)
    }
}

/// T012 / T-NAV: the pane inside archives.
@MainActor
@Suite("Archive navigation")
struct ArchiveNavigationTests {
    @Test("Return opens an archive, folders inside, .. goes back out with the cursor on the archive")
    func openAndLeave() async throws {
        let f = try ArchiveFixtures()
        _ = try f.make(.zip, name: "photos.zip")
        let model = PaneModel(side: .left, startFolder: f.out, watchFolders: false)
        model.archiveSessions = ArchiveSessions(passwords: ArchivePasswords())
        await model.start().value
        model.moveCursor(to: try #require(model.rows.names.firstIndex(of: "photos.zip")))
        await model.openCursorRow()?.value
        #expect(model.archiveRef?.inner == "")
        #expect(model.rows.names == ["..", "empty", "photos", "hello.txt", "link"])
        #expect(model.archiveListing?.format == .zip)
        model.moveCursor(to: 2)
        await model.openCursorRow()?.value
        #expect(model.archiveRef?.inner == "photos")
        #expect(model.rows.names == ["..", "deep", "IMG_0412.jpg"])
        #expect(model.rows[2].entry?.packed != nil)
        await model.goToParent()?.value
        #expect(model.archiveRef?.inner == "")
        #expect(model.rows.names[model.cursor] == "photos")
        await model.goToParent()?.value
        #expect(model.archiveRef == nil)
        #expect(model.rows.names[model.cursor] == "photos.zip")
    }

    /// T060: the sessions' limit dropped the listing of an archive a pane showed (another pane or window opened more
    /// archives), and F5, drags and the status line lost it; the pane now holds what it shows.
    @Test("A shown archive keeps its listing when the sessions' limit drops it from the cache")
    func shownListingOutlivesTheLimit() async throws {
        let f = try ArchiveFixtures()
        let shown = try f.make(.zip, name: "shown.zip")
        let other = try f.make(.zip, name: "other.zip")
        let sessions = ArchiveSessions(limit: 1, passwords: ArchivePasswords())
        let model = PaneModel(side: .left, startFolder: f.out, watchFolders: false)
        model.archiveSessions = sessions
        await model.start().value
        await model.openArchive(shown).value
        #expect(model.archiveListing?.format == .zip)
        _ = try sessions.listing(for: other)
        #expect(sessions.kept(shown) == nil, "the limit dropped it from the cache")
        #expect(model.archiveListing?.format == .zip, "the pane still has what it shows")
        await model.goToParent()?.value
        #expect(model.archiveListing == nil, "leaving the archive lets it go")
    }

    @Test("A file that only looks like an archive opens as a file")
    func lookAlike() async throws {
        let tree = try TempTree()
        try tree.file("fake.zip", bytes: 100)
        let model = PaneModel(side: .left, startFolder: tree.root, watchFolders: false)
        await model.start().value
        var opened: URL?
        model.onOpenFile = { opened = $0 }
        model.moveCursor(to: try #require(model.rows.names.firstIndex(of: "fake.zip")))
        await model.openCursorRow()?.value
        #expect(opened?.lastPathComponent == "fake.zip")
        #expect(model.archiveRef == nil)
    }

    @Test("Hidden names ask for the password; the right one opens")
    func password() async throws {
        let f = try ArchiveFixtures()
        let archive = try f.make(.sevenZip, name: "secret.7z", password: "pw", hideNames: true)
        let passwords = ArchivePasswords()
        let model = PaneModel(side: .left, startFolder: f.out, watchFolders: false)
        model.archiveSessions = ArchiveSessions(passwords: passwords)
        await model.start().value
        var asked: [Bool] = []
        model.onArchivePassword = { _, wrong in asked.append(wrong) }
        await model.openArchive(archive).value
        #expect(asked == [false])
        #expect(model.archiveRef == nil)
        passwords.remember(ArchiveSecret("nope"), for: archive)
        await model.openArchive(archive).value
        #expect(asked == [false, true])
        passwords.remember(ArchiveSecret("pw"), for: archive)
        await model.openArchive(archive).value
        #expect(model.archiveRef != nil)
        #expect(model.rows.names.contains("hello.txt"))
    }

    @Test("A protected RAR says why and opens nothing")
    func protectedRAR() async throws {
        let tree = try TempTree()
        let model = PaneModel(side: .left, startFolder: tree.root, watchFolders: false)
        await model.start().value
        await model.openArchive(ArchiveFixtures.keptFixture("test_read_format_rar5_encrypted.rar")).value
        #expect(model.archiveRef == nil)
        #expect(model.notice?.contains(ArchiveText.protectedRAR) == true)
    }

    @Test("An archive changed on disk is read again on refresh")
    func refreshAfterChange() async throws {
        let f = try ArchiveFixtures()
        let archive = try f.make(.zip, name: "c.zip")
        let model = PaneModel(side: .left, startFolder: f.out, watchFolders: false)
        model.archiveSessions = ArchiveSessions(passwords: ArchivePasswords())
        await model.start().value
        await model.openArchive(archive).value
        let listing = try ArchiveReader.list(archive)
        _ = try ArchiveWriter.rewrite(listing, items: ArchiveChanges.delete(listing, paths: ["hello.txt"]),
                                      oldPassword: nil, newPassword: nil)
        await model.refresh()?.value
        #expect(!model.rows.names.contains("hello.txt"))
    }
}

/// T018 / T-KEYS: the function key bar inside and towards archives follows the capability table.
@Suite("Archive keys")
struct ArchiveKeyTests {
    func context(_ format: ArchiveFormat, state: ArchiveState = ArchiveState(), towards: Bool = false) -> FunctionKeyContext {
        var c = FunctionKeyContext(hasFolder: true, cursorOnItem: true, cursorOnFile: true, hasCommandItems: true,
                                   canStartTransfer: true)
        let facts = ArchiveKeyFacts(format: format, state: state)
        if towards { c.otherArchive = facts } else { c.archive = facts }
        return c
    }

    func cell(_ key: Int, shift: Bool = false, _ c: FunctionKeyContext) -> FunctionKeyCell {
        FunctionKeyBar.cells(shift: shift, context: c).first { $0.number == key }!
    }

    @Test("Inside a ZIP: Extract, Move out, view, edit, new folder, rename, delete")
    func zip() {
        let c = context(.zip)
        #expect(cell(5, c).label == ArchiveText.keyExtract && cell(5, c).enabled)
        #expect(cell(6, c).label == ArchiveText.keyMoveOut && cell(6, c).enabled)
        for key in [3, 4, 7, 8] { #expect(cell(key, c).enabled, "F\(key)") }
        #expect(cell(6, shift: true, c).enabled)
        #expect(!cell(9, c).enabled)
        #expect(!cell(4, shift: true, c).enabled)
    }

    @Test("Inside a RAR: extract only, the others dimmed with the reason")
    func rar() {
        let c = context(.rar)
        #expect(cell(5, c).enabled)
        for key in [6, 7, 8] {
            #expect(!cell(key, c).enabled)
            #expect(cell(key, c).note == ArchiveText.rarReadOnly)
        }
        #expect(!cell(6, shift: true, c).enabled)
    }

    @Test("Towards an archive: Add / Move in; a compressed tar offers Archive again; RAR refuses")
    func towards() {
        let zip = context(.zip, towards: true)
        #expect(cell(5, zip).label == ArchiveText.keyAdd && cell(5, zip).enabled)
        #expect(cell(6, zip).label == ArchiveText.keyMoveIn && cell(6, zip).enabled)
        let tgz = context(.tarGz, towards: true)
        #expect(cell(5, tgz).label == ArchiveText.keyArchive && cell(5, tgz).enabled)
        #expect(!cell(6, tgz).enabled)
        let rar = context(.rar, towards: true)
        #expect(!cell(5, rar).enabled && cell(5, rar).note == ArchiveText.rarReadOnly)
        // F7 / F8 in the local pane are not the archive's.
        #expect(cell(7, rar).enabled)
    }

    @Test("Busy: changing keys wait; viewing doesn't")
    func busy() {
        var c = context(.zip)
        c.canStartTransfer = false
        #expect(cell(3, c).enabled)
        #expect(!cell(5, c).enabled && cell(5, c).note == ArchiveText.busyArchive)
    }

    @Test("Shortcuts don't collide")
    func shortcuts() {
        let all = Shortcut.all.map(\.shortcut)
        #expect(Set(all).count == all.count)
    }
}
