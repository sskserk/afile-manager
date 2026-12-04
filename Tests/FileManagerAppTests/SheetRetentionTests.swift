import AppKit
@testable import BrowserCore
import Testing
@testable import FileManagerApp

// 031 follow-up FT-003 (T030): every sheet, dialog and prompt stays alive while it is up, with no owner but the code
// that presented it (a local, as in ServerActions), so its controls' weak targets and delegates still work; and
// ending it the user's way calls its done callback. The Permissions dialog was the bug (T027).

private let cancel = L10n.tr("common.cancel")

@Suite("Sheets stay alive while shown", .serialized) @MainActor
struct SheetRetentionTests {
    init() { TestApp.start() }

    /// The shared checks once a sheet object was presented and dropped.
    private func expectAlive<T: AnyObject>(_ weak: Weak<T>, _ driver: SheetDriver, delegates: Bool = true,
                                            sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(weak.value != nil, "\(T.self) went away while its sheet is up", sourceLocation: sourceLocation)
        #expect(driver.sheet != nil, "\(T.self) put no sheet on the window", sourceLocation: sourceLocation)
        #expect(driver.deadTargets() == [], sourceLocation: sourceLocation)
        if delegates { #expect(driver.fieldsWithoutDelegate() == [], sourceLocation: sourceLocation) }
        ScreenGuard.expectNothingOnScreen(sourceLocation: sourceLocation)
    }

    // MARK: Server sheets (031)

    @Test func permissionsSheet() {
        let driver = SheetDriver()
        var answers: [PermissionsSheet.Answer?] = []
        let weak = driver.presentDropping({ PermissionsSheet(facts: PermissionsSheetTests.facts(), modes: [0o644]) }) {
            $0.present(on: $1) { answers.append($0) }
        }
        expectAlive(weak, driver)
        driver.click(cancel)
        #expect(answers.count == 1 && answers[0] == nil)
        #expect(driver.sheet == nil)
    }

    @Test func namePrompt() {
        let driver = SheetDriver()
        var answers: [String?] = []
        let weak = driver.presentDropping({
            NamePrompt(title: "New Folder", detail: "in /srv", name: "", button: "Create") { $0.isEmpty ? .empty : nil }
        }) { $0.present(on: $1) { answers.append($0) } }
        expectAlive(weak, driver)
        let field = driver.fields().first
        #expect(field != nil)
        #expect(driver.button("Create")?.isEnabled == false)
        if let field { SheetDriver.type("docs", into: field) }
        #expect(driver.button("Create")?.isEnabled == true, "the field's delegate (the prompt) re-checks the name")
        driver.click("Create")
        #expect(answers == ["docs"])
        #expect(driver.sheet == nil)
    }

    @Test func namePromptCancel() {
        let driver = SheetDriver()
        var answers: [String?] = []
        _ = driver.presentDropping({ NamePrompt(title: "Rename", detail: "", name: "a", button: "Rename") { _ in nil } }) {
            $0.present(on: $1) { answers.append($0) }
        }
        driver.pressEscape()
        #expect(answers == [nil])
        #expect(driver.sheet == nil)
    }

    @Test func linkPrompt() {
        let driver = SheetDriver()
        var answers: [LinkPrompt.Answer?] = []
        let weak = driver.presentDropping({
            LinkPrompt(shownTarget: "a.txt", folder: "/srv", name: "a.txt", relativeTarget: "../a.txt", existing: ["a.txt": true])
        }) { $0.present(on: $1) { answers.append($0) } }
        expectAlive(weak, driver)
        let create = L10n.tr("srv.link.button")
        #expect(driver.button(create)?.isEnabled == false, "a.txt exists")
        driver.click(L10n.tr("srv.link.replace"))
        #expect(driver.button(create)?.isEnabled == true, "Replace (target: the prompt) allows the existing link")
        driver.click(create)
        #expect(answers.count == 1)
        #expect(answers.first??.replace == true)
        #expect(answers.first??.relative == true)
    }

    @Test func downloadToSheet() throws {
        let place = try TempFolder(folders: ["dl"])
        let driver = SheetDriver()
        var answers: [URL?] = []
        let weak = driver.presentDropping({
            DownloadToSheet(what: "“a.txt”", places: [place("dl").path], start: nil, home: place.path)
        }) { $0.present(on: $1) { answers.append($0) } }
        expectAlive(weak, driver)
        let button = L10n.tr("srv.downloadTo.button")
        #expect(driver.button(button)?.isEnabled == false)
        // The place buttons and Choose… target the sheet object.
        driver.click(DisplayHome.abbreviate(place("dl").path))
        #expect(driver.button(button)?.isEnabled == true)
        driver.click(button)
        #expect(answers.count == 1)
        #expect(answers.first??.standardizedFileURL.path == place("dl").standardizedFileURL.path)
    }

    @Test func operationProgressSheet() {
        let driver = SheetDriver()
        var stops = 0
        let weak = driver.presentDropping({ () -> OperationProgressSheet in
            let sheet = OperationProgressSheet(title: "Deleting")
            sheet.onStop = { stops += 1 }
            return sheet
        }) { $0.present(on: $1) }
        expectAlive(weak, driver)
        driver.click(L10n.tr("common.stop"))
        #expect(stops == 1)
        weak.value?.close()
        #expect(driver.sheet == nil)
    }

    // MARK: Transfers (030)

    @Test func transferDialog() {
        let driver = SheetDriver()
        var answers: [TransferOptions?] = []
        let weak = driver.presentDropping({
            TransferDialog(title: "Upload", from: "/tmp/a", fromIsRemote: false, to: "u@h:/srv", toIsRemote: true,
                           button: "Upload")
        }) { $0.present(on: $1) { answers.append($0) } }
        expectAlive(weak, driver)
        driver.click("Upload")
        #expect(answers.count == 1 && answers[0] != nil)
        #expect(answers.first??.keepDates == true)
    }

    @Test func transferProgressSheet() {
        let driver = SheetDriver()
        var stops = 0, backgrounds = 0
        let weak = driver.presentDropping({ () -> TransferProgressSheet in
            let sheet = TransferProgressSheet(title: "Uploading")
            sheet.onStop = { stops += 1 }
            sheet.onBackground = { backgrounds += 1 }
            return sheet
        }) { $0.present(on: $1) }
        expectAlive(weak, driver)
        driver.click(RemoteText.inBackground)
        driver.click(L10n.tr("common.stop"))
        #expect((stops, backgrounds) == (1, 1))
        weak.value?.close()
        #expect(driver.sheet == nil)
    }

    @Test func transferClashPrompt() {
        let driver = SheetDriver()
        var answers: [(ClashChoice?, Bool)] = []
        let clash = TransferClash(index: 0, target: "/srv/a.txt",
                                  existing: ExistingFacts(isFolder: false, size: 3, modified: Date(timeIntervalSince1970: 0)),
                                  incoming: WalkedItem(source: "/tmp/a.txt", relative: ["a.txt"], isFolder: false, size: 4,
                                                       modified: Date(timeIntervalSince1970: 100)),
                                  keepBothName: "a 2.txt")
        let weak = driver.presentDropping({
            TransferClashPrompt(clash, direction: .upload, connection: "Test", localFolder: "/tmp", others: 2)
        }) { $0.present(on: $1) { answers.append(($0, $1)) } }
        expectAlive(weak, driver)
        driver.click(RemoteText.forOthers(2))
        driver.click(L10n.tr("sftp.transfer.skip"))
        #expect(answers.count == 1)
        #expect(answers.first?.0 == .skip && answers.first?.1 == true)
    }

    @Test func downloadSheet() throws {
        let folder = try TempFolder()
        let driver = SheetDriver()
        var stops = 0
        let weak = driver.presentDropping({ () -> DownloadSheet in
            let sheet = DownloadSheet(title: "Opening a.log", total: 10_000_000, file: folder("a.log"))
            sheet.onStop = { stops += 1 }
            return sheet
        }) { $0.present(on: $1) }
        expectAlive(weak, driver)
        driver.click(L10n.tr("common.stop"))
        #expect(stops == 1)
        weak.value?.close()
        #expect(driver.sheet == nil)
    }

    // MARK: Connections (030)

    @Test func connectionSheet() {
        let driver = SheetDriver()
        var outcomes: [ConnectionSheet.Outcome?] = []
        let weak = driver.presentDropping({ ConnectionSheet(editing: nil, list: ConnectionList(), prefill: ConnectionDraft()) }) {
            $0.present(on: $1) { outcomes.append($0) }
        }
        expectAlive(weak, driver, delegates: false)
        driver.click(cancel)
        #expect(outcomes.count == 1 && outcomes[0] == nil)
        #expect(driver.sheet == nil)
    }

    @Test func connectionNameSheet() {
        let driver = SheetDriver()
        var names: [String] = []
        let weak = driver.presentDropping({
            ConnectionNameSheet(title: "New Group", name: "", okTitle: "OK") { $0.isEmpty ? "empty" : nil }
        }) { $0.present(on: $1) { name, _ in names.append(name) } }
        expectAlive(weak, driver)
        #expect(driver.button("OK")?.isEnabled == false)
        if let field = driver.fields().first { SheetDriver.type("Work", into: field) }
        #expect(driver.button("OK")?.isEnabled == true)
        driver.click("OK")
        #expect(names == ["Work"])
    }

    @Test func hostKeyPrompt() {
        let driver = SheetDriver()
        var answers: [(Bool, Bool)] = []
        let prompts = ConnectionPrompts(window: driver.host)
        prompts.askHostKey(HostKeyQuestion(host: "h", port: nil, keyType: "ED25519", fingerprint: "SHA256:x")) {
            answers.append(($0, $1))
        }
        #expect(driver.sheet != nil)
        #expect(driver.deadTargets() == [])
        driver.click(L10n.tr("sftp.hostKey.remember"))
        driver.click(L10n.tr("sftp.hostKey.trust"))
        #expect(answers.count == 1 && answers[0] == (true, false))
    }

    @Test func secretPrompt() throws {
        let driver = SheetDriver()
        var answers: [(String?, Bool)] = []
        let prompts = ConnectionPrompts(window: driver.host)
        let prompt = SecretPrompt(kind: .password, title: "Password for h")
        prompts.askSecret(prompt) { answers.append(($0, $1)) }
        let secure = SheetDriver.views(NSSecureTextField.self, in: driver.sheet?.contentView)
        let field = try #require(secure.first)
        SheetDriver.type("pw", into: field)
        driver.click(prompt.okTitle)
        #expect(answers.count == 1 && answers[0].0 == "pw")
        #expect(field.stringValue == "", "the field forgets the secret")
    }

    @Test func promptsCancelAll() {
        let driver = SheetDriver()
        var answers: [(Bool, Bool)] = []
        let prompts = ConnectionPrompts(window: driver.host)
        prompts.askHostKey(HostKeyQuestion(host: "h", port: 22, keyType: "ED25519", fingerprint: "SHA256:x")) {
            answers.append(($0, $1))
        }
        prompts.cancelAll()
        #expect(answers.count == 1 && answers[0] == (false, false))
        driver.endAll()
        #expect(answers.count == 1, "answered once")
    }

    @Test func hostKeyChanged() {
        let driver = SheetDriver()
        let prompts = ConnectionPrompts(window: driver.host)
        prompts.showHostKeyChanged(HostKeyChange(host: "h", keyType: "ED25519", fingerprint: "SHA256:y", file: nil, line: nil),
                                   connection: Connection(name: "S", host: "h"))
        #expect(driver.sheet != nil)
        driver.click(L10n.tr("common.ok"))
        #expect(driver.sheet == nil)
    }

    // MARK: Local file operations

    @Test func copyDialog() throws {
        let folder = try TempFolder(files: ["a.txt"], folders: ["to"])
        let driver = SheetDriver()
        var choices: [CopyDialog.Choice?] = []
        let weak = driver.presentDropping({
            CopyDialog(sources: [(url: folder("a.txt"), kind: .file)], sourceFolder: folder.url, destinationFolder: folder("to")) {
                choices.append($0)
            }
        }) { $0.present(on: $1) }
        expectAlive(weak, driver)
        driver.click(cancel)
        #expect(choices.count == 1 && choices[0] == nil)
        #expect(driver.sheet == nil)
    }

    @Test func copyProgressSheet() {
        let driver = SheetDriver()
        var cancels = 0
        // As CopyCoordinator shows it.
        let weak = driver.presentDropping({ () -> CopyProgressSheet in
            let sheet = CopyProgressSheet(route: "/a → /b")
            sheet.onCancel = { cancels += 1 }
            return sheet
        }) { $1.beginSheet($0.panel, keeping: $0) }
        expectAlive(weak, driver)
        driver.click(cancel)
        #expect(cancels == 1)
        if let panel = weak.value?.panel { driver.host.endSheet(panel) }
        #expect(driver.sheet == nil)
    }

    @Test func clashPrompt() {
        let driver = SheetDriver()
        var answers: [ConflictAnswer] = []
        let facts = ItemFacts(kind: .file, size: 1, modified: Date(timeIntervalSince1970: 0))
        let clash = Clash(name: "a.txt", destination: URL(filePath: "/tmp/a.txt"), shape: .sameKind, existing: facts, incoming: facts)
        let weak = driver.presentDropping({ ClashPrompt(clash) { answers.append($0) } }) { $0.present(on: $1) }
        expectAlive(weak, driver)
        let skip = ConflictAnswer.offered(for: .sameKind).first { $0 != .cancel }!
        driver.click(CopyText.buttonTitle(skip))
        #expect(answers == [skip])
        #expect(driver.sheet == nil)
    }

    @Test func deleteDialog() throws {
        let folder = try TempFolder(files: ["a.txt"])
        let driver = SheetDriver()
        var routes: [DeleteRoute?] = []
        let weak = driver.presentDropping({
            DeleteDialog(items: [DeleteItem(url: folder("a.txt"), kind: .file, size: 1)], routing: .permanent, folder: folder.url) {
                routes.append($0)
            }
        }) { $0.present(on: $1) }
        expectAlive(weak, driver)
        driver.click(cancel)
        #expect(routes.count == 1 && routes[0] == nil)
        #expect(driver.sheet == nil)
    }

    @Test func deleteProgressSheet() {
        let driver = SheetDriver()
        var cancels = 0
        let weak = driver.presentDropping({ () -> DeleteProgressSheet in
            let sheet = DeleteProgressSheet(mode: .permanent)
            sheet.onCancel = { cancels += 1 }
            return sheet
        }) { $1.beginSheet($0.panel, keeping: $0) }
        expectAlive(weak, driver)
        driver.click(cancel)
        #expect(cancels == 1)
        if let panel = weak.value?.panel { driver.host.endSheet(panel) }
    }

    @Test func selectPatternDialog() {
        let driver = SheetDriver()
        var patterns: [String?] = []
        let weak = driver.presentDropping({
            SelectPatternDialog(adding: true, countMatches: { $0 == "*.txt" ? 2 : 0 }) { patterns.append($0) }
        }) { $0.present(on: $1) }
        expectAlive(weak, driver)
        let apply = SelectionText.patternAction(adding: true)
        if let field = driver.fields().first { SheetDriver.type("*.none", into: field) }
        #expect(driver.button(apply)?.isEnabled == false)
        if let field = driver.fields().first { SheetDriver.type("*.txt", into: field) }
        #expect(driver.button(apply)?.isEnabled == true)
        driver.click(apply)
        #expect(patterns == ["*.txt"])
        #expect(driver.sheet == nil)
    }

    @Test func findFileSheet() throws {
        let folder = try TempFolder()
        let driver = SheetDriver()
        var cancels = 0
        // As FindCoordinator shows it (the coordinator also holds it).
        let weak = driver.presentDropping({ () -> FindFileSheet in
            let sheet = FindFileSheet()
            sheet.onCancelForm = { cancels += 1 }
            sheet.showForm(query: FindQuery(), context: FindScopeContext(currentFolder: folder.url, home: folder.url))
            return sheet
        }) { $1.beginSheet($0.panel, keeping: $0) }
        expectAlive(weak, driver)
        driver.click(cancel)
        #expect(cancels == 1)
        if let panel = weak.value?.panel { driver.host.endSheet(panel) }
    }
}
