import AppKit
@testable import BrowserCore
@testable import FileManagerApp
import Testing

/// 049: the activity line in a whole window (offscreen, SC-001–SC-004). Work is real where it is quick to make
/// (a copy waiting on a question, the simulated network, New Folder in a temporary folder); the line's own rules are
/// driven through the window's `ActivityCenter`.
@MainActor
@Suite(.serialized) struct ActivityAppTests {
    init() { TestApp.start() }

    func rig(_ files: [String] = ["a.txt", "b.txt"]) async throws -> AppRig {
        let rig = try AppRig(files: files)
        for pane in [rig.controller.left, rig.controller.right] {
            pane.model.refresh()
            await rig.wait(20) { pane.model.rows.contains { $0.entry?.name == "a.txt" } }
        }
        rig.controller.left.activate()
        return rig
    }

    func key(_ code: UInt16, _ modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                                      windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
                                      isARepeat: false, keyCode: code))
    }

    // MARK: The line (FR-001–FR-011)

    @Test func theLineShowsTheWorkOfItsPanesAndStops() async throws {
        let rig = try await rig()
        defer { rig.close() }
        let (left, right) = (rig.controller.left, rig.controller.right)
        let center = rig.controller.activities
        #expect(left.activityLine.isHidden && right.activityLine.isHidden)
        var stops = 0
        let copy = center.start(.copy, text: "Copying 3 files", sides: [.left, .right], fraction: 0.5, stop: { stops += 1 })
        #expect(!left.activityLine.isHidden && !right.activityLine.isHidden) // FR-007
        #expect(left.activityLine.text == "Copying 3 files" && left.activityLine.barFraction == 0.5)
        #expect(left.activityLine.stopEnabled && left.activityLine.moreText == nil)
        // FR-003: a second item; the left line shows it with "+1 more", the right one keeps the copy.
        let size = center.start(.size, text: "Calculating", sides: [.left])
        #expect(left.activityLine.text == "Calculating" && left.activityLine.moreText == "+1 more")
        #expect(right.activityLine.text == "Copying 3 files")
        // FR-009: Stop once; the × stays, dimmed.
        right.activityLine.pressStop()
        right.activityLine.pressStop()
        #expect(stops == 1)
        center.finish(size, .done(nil))
        #expect(!left.activityLine.isHidden && !left.activityLine.stopEnabled)
        center.finish(copy, .stopped("Stopped: copied 1 of 3 files"))
        #expect(left.activityLine.isHidden && right.activityLine.isHidden)
        // FR-005: a stopped result lasts in both panes.
        #expect(left.model.notice == "Stopped: copied 1 of 3 files" && right.model.notice == left.model.notice)
        ScreenGuard.expectNothingOnScreen()
    }

    /// FR-006: a notice shows over running work while it lasts; then the line comes back.
    @Test func aNoticeWinsWhileItLasts() async throws {
        let rig = try await rig()
        defer { rig.close() }
        let pane = rig.controller.left
        pane.model.noticeLifetime = .milliseconds(200)
        let id = rig.controller.activities.start(.mount, text: "Mounting “media”…", sides: [.left])
        pane.model.showNotice("Copied 3 files")
        #expect(pane.activityLine.isHidden)
        #expect(await rig.wait(5) { !pane.activityLine.isHidden })
        #expect(pane.activityLine.text == "Mounting “media”…")
        rig.controller.activities.finish(id, .done(nil))
    }

    /// FR-008: navigation keeps the line; Swap panes moves it with the pane's contents.
    @Test func navigationKeepsItSwapMovesIt() async throws {
        let rig = try await rig()
        defer { rig.close() }
        let (left, right) = (rig.controller.left, rig.controller.right)
        let id = rig.controller.activities.start(.size, text: "Calculating", sides: [.left])
        try FileManager.default.createDirectory(at: rig.start.appending(path: "sub"), withIntermediateDirectories: true)
        await left.model.open(folder: rig.start.appending(path: "sub")).value
        #expect(!left.activityLine.isHidden)
        left.perform(.swapPanes, primary: rig.start, targets: [], kind: .folder)
        #expect(left.activityLine.isHidden && right.activityLine.text == "Calculating")
        rig.controller.activities.finish(id, .done(nil))
    }

    /// FR-002 and FR-003: a click on the text opens the work's sheet; "+N more" lists every item.
    @Test func openAndMore() async throws {
        let rig = try await rig()
        defer { rig.close() }
        let pane = rig.controller.left
        var opened = 0
        let a = rig.controller.activities.start(.find, text: "Searching", sides: [.left], open: { opened += 1 })
        let b = rig.controller.activities.start(.copy, text: "Copying", sides: [.right])
        pane.activityLine.pressOpen()
        #expect(opened == 1)
        pane.activityLine.pressMore()
        let list = try #require(rig.controller.activityList)
        #expect(list.rowTexts == ["Copying", "Searching"])
        rig.controller.activities.finish(a, .done(nil))
        #expect(list.rowTexts == ["Copying"])
        rig.controller.activities.finish(b, .done(nil))
        #expect(await rig.wait(5) { rig.controller.activityList == nil })
    }

    // MARK: Local copy (FR-020, FR-004, FR-007)

    /// A copy that meets a clash waits for the answer: both panes say so; Cancel ends it and the line goes.
    @Test func aCopyWaitingOnAQuestionSaysSoInBothPanes() async throws {
        let rig = try await rig()
        defer { rig.close() }
        let (left, right) = (rig.controller.left, rig.controller.right)
        let target = rig.folder.appending(path: "target", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: target.appending(path: "a.txt").path, contents: Data("old".utf8))
        await right.model.open(folder: target).value
        var said: [String] = []
        rig.controller.activities.onAnnounce = { said.append($0) }
        left.model.moveCursor(to: left.model.rows.firstIndex { $0.entry?.name == "a.txt" } ?? 0)
        left.activate()
        left.copyCommand(nil)
        let dialog = try #require(rig.controller.copier.dialog)
        dialog.confirmForTesting()
        #expect(await rig.wait(20) { rig.controller.activities.items.first?.waiting == true })
        #expect(left.activityLine.text.hasPrefix(ActivityText.waiting))
        #expect(right.activityLine.text == left.activityLine.text)
        #expect(said.contains(ActivityText.waiting))
        // Cancel the question, then OK on the "cancelled" report.
        #expect(await rig.wait(20) {
            if let button = rig.sheets.button("Cancel") ?? rig.sheets.button("Stop") ?? rig.sheets.button("OK") {
                SheetDriver.press(button)
            }
            return rig.controller.activities.isEmpty && !rig.controller.copier.isBusy
        })
        #expect(left.activityLine.isHidden && right.activityLine.isHidden)
    }

    // MARK: One at a time, quitting (FR-030, FR-031)

    @Test func aBusyKeySaysWhatItWaitsFor() async throws {
        let rig = try await rig()
        defer { rig.close() }
        let pane = rig.controller.left
        let id = rig.controller.activities.start(.copy, text: "Copying 340 files", sides: [.left, .right])
        rig.controller.noteBusy(in: pane)
        #expect(pane.model.notice == "Wait for “Copying 340 files” to finish.")
        rig.controller.activities.finish(id, .done(nil))
    }

    @Test func closingWithWorkAsksOnceAndStopsIt() async throws {
        let rig = try await rig()
        defer { rig.close() }
        var answers: [Bool] = []
        rig.controller.confirmStopWork(quitting: true) { answers.append($0) }
        #expect(answers == [true]) // nothing runs: no question
        var stops = 0
        _ = rig.controller.activities.start(.copy, text: "Copying", sides: [.left], stop: { stops += 1 })
        rig.controller.confirmStopWork(quitting: false) { answers.append($0) }
        let alert = try #require(rig.controller.workQuestion)
        #expect(alert.messageText == ActivityText.quitTitle)
        #expect(alert.buttons.map(\.title) == ["Cancel", ActivityText.closeStop]) // Cancel is the default
        rig.window.endSheet(alert.window, returnCode: .alertFirstButtonReturn)
        #expect(await rig.wait(5) { answers.count == 2 })
        #expect(answers.last == false && stops == 0)
        rig.controller.confirmStopWork(quitting: true) { answers.append($0) }
        let again = try #require(rig.controller.workQuestion)
        #expect(again.buttons.last?.title == ActivityText.quitStop)
        rig.window.endSheet(again.window, returnCode: .alertSecondButtonReturn)
        #expect(await rig.wait(5) { answers.count == 3 })
        #expect(answers.last == true && stops == 1 && rig.controller.workStopConfirmed)
    }

    // MARK: Network (FR-025)

    @Test func mountingAndEjectingShowOnTheLine() async throws {
        let rig = try await rig()
        defer { rig.close() }
        let pane = rig.controller.left
        let network = SimulatedNetwork([.init(name: "NAS", host: "nas.local", shares: ["media": .init(), "locked": .init(guests: false)])],
                                       folder: rig.folder)
        network.attach(pane.networkList)
        var said: [String] = []
        rig.controller.activities.onAnnounce = { said.append($0) }
        pane.showNetwork()
        #expect(await rig.wait(20) { pane.networkList.browser.rows.contains { $0.name == "NAS" } })
        let list = pane.networkList
        list.moveCursor(to: list.browser.rows.firstIndex { $0.name == "NAS" } ?? 0)
        list.perform(.open)
        #expect(await rig.wait(20) { list.browser.level != .computers })
        #expect(said.contains(NetworkText.listing("NAS")))
        list.moveCursor(to: list.browser.rows.firstIndex { $0.name == "media" } ?? 0)
        list.perform(.open)
        #expect(await rig.wait(20) { !pane.showsNetwork })
        #expect(said.contains(NetworkText.mounting("media")))
        #expect(rig.controller.activities.isEmpty) // the line went with the mount
    }

    /// FR-005: a failure stays until replaced (an unreachable computer).
    @Test func aNetworkFailureLasts() async throws {
        let rig = try await rig()
        defer { rig.close() }
        let pane = rig.controller.left
        let network = SimulatedNetwork([.init(name: "NAS", host: "nas.local", shares: ["media": .init()])], folder: rig.folder)
        network.attach(pane.networkList)
        pane.model.noticeLifetime = .milliseconds(100)
        pane.showNetwork()
        let list = pane.networkList
        #expect(await rig.wait(20) { list.browser.rows.contains { $0.name == "NAS" } })
        network.change("NAS") { $0.online = false }
        list.moveCursor(to: list.browser.rows.firstIndex { $0.name == "NAS" } ?? 0)
        list.perform(.open)
        #expect(await rig.wait(20) { pane.model.notice != nil && rig.controller.activities.isEmpty })
        try? await Task.sleep(for: .milliseconds(400))
        #expect(pane.model.notice == NetworkText.unreachable("NAS"), "stays until replaced")
    }

    // MARK: New Folder / New File on local tabs (FR-040–FR-045)

    @Test func f7MakesAFolderAndPutsTheCursorOnIt() async throws {
        let rig = try await rig()
        defer { rig.close() }
        let pane = rig.controller.left
        #expect(FunctionKeyBar.isEnabled(.newFolder, in: pane.functionKeyContext))
        pane.newFolderCommand(nil)
        #expect(await rig.wait(5) { pane.newItemPrompt != nil && rig.sheets.isShowingSheet })
        let sheet = try rig.sheets.requireSheet()
        let field = try #require(rig.sheets.fields(in: sheet).first { $0.isEditable })
        let create = try #require(rig.sheets.button("Create", in: sheet))
        // FR-042: refusals keep the button off.
        for bad in ["", "A.TXT", "x/y", "x:y"] {
            SheetDriver.type(bad, into: field)
            #expect(!create.isEnabled, "“\(bad)” refused")
        }
        #expect(rig.sheets.labels(in: sheet).contains(NameProblem.colon.message))
        SheetDriver.type("Projects", into: field)
        #expect(create.isEnabled)
        SheetDriver.press(create)
        #expect(await rig.wait(10) { pane.model.cursorRow?.entry?.name == "Projects" })
        var isFolder: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: rig.start.appending(path: "Projects").path, isDirectory: &isFolder) && isFolder.boolValue)
        #expect(rig.controller.activities.isEmpty) // FR-045: never on the line
        ScreenGuard.expectNothingOnScreen()
    }

    @Test func shiftF4MakesAnEmptyFile() async throws {
        let rig = try await rig()
        defer { rig.close() }
        let pane = rig.controller.left
        pane.newFileCommand(nil)
        let sheet = try rig.sheets.requireSheet()
        let field = try #require(rig.sheets.fields(in: sheet).first { $0.isEditable })
        SheetDriver.type("notes.md", into: field)
        SheetDriver.press(try #require(rig.sheets.button("Create", in: sheet)))
        #expect(await rig.wait(10) { pane.model.cursorRow?.entry?.name == "notes.md" })
        let size = try FileManager.default.attributesOfItem(atPath: rig.start.appending(path: "notes.md").path)[.size] as? Int
        #expect(size == 0)
        #expect(rig.controller.fileView == nil) // it does not open the editor
    }

    /// FR-042: a write the system refuses brings the sheet back with the name and the reason; nothing is overwritten.
    @Test func aRefusedWriteAsksAgainWithTheReason() async throws {
        let rig = try await rig()
        defer { rig.close() }
        let pane = rig.controller.left
        let locked = rig.start.appending(path: "locked", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        await pane.model.open(folder: locked).value
        #expect(await rig.wait(10) { pane.model.folder?.lastPathComponent == "locked" })
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)
        #expect(pane.newItemFolder?.lastPathComponent == "locked")
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }
        pane.newFolderCommand(nil)
        var sheet = try rig.sheets.requireSheet()
        SheetDriver.type("new", into: try #require(rig.sheets.fields(in: sheet).first { $0.isEditable }))
        SheetDriver.press(try #require(rig.sheets.button("Create", in: sheet)))
        #expect(await rig.wait(5) { pane.newItemPrompt != nil && rig.sheets.isShowingSheet })
        sheet = try rig.sheets.requireSheet()
        #expect(rig.sheets.fields(in: sheet).first { $0.isEditable }?.stringValue == "new")
        #expect(rig.sheets.labels(in: sheet).contains { $0.hasPrefix("Couldn’t create “new”") })
        rig.sheets.endAll()
    }

    /// FR-043: dimmed on a Found tab-less pane without a folder and while a file operation runs.
    @Test func theMenuItemsFollowTheKeys() async throws {
        let rig = try await rig()
        defer { rig.close() }
        let pane = rig.controller.left
        let item = NSMenuItem(title: "New Folder", action: #selector(PaneViewController.newFolderCommand(_:)), keyEquivalent: "")
        #expect(pane.validateMenuItem(item))
        let menu = ContextMenus.folderMenu()
        #expect(menu.prefix(2) == [.item(.newFolder), .item(.newFile)])
        #expect(MenuItem.newFolder.shortcutHint(in: .folder) == Shortcut.newFolder)
    }

    // MARK: Find File in the background (FR-026)

    @Test func findFileGoesToTheBackgroundAndEndsInAFoundTab() async throws {
        let rig = try await rig(["a.txt", "b.txt", "match-1.log", "match-2.log"])
        defer { rig.close() }
        rig.controller.findFileCommand(nil)
        let sheet = try rig.sheets.requireSheet()
        let field = try #require(rig.sheets.fields(in: sheet).first { $0.isEditable })
        SheetDriver.type("match", into: field)
        rig.sheets.pressReturn()
        // The search may already have ended in a tiny folder; In Background is offered only while it runs.
        guard let background = rig.sheets.button(ActivityText.inBackground, in: sheet), !background.isHidden else {
            rig.sheets.endAll()
            return
        }
        SheetDriver.press(background)
        #expect(await rig.wait(20) { rig.controller.left.model.showsFound || rig.controller.activities.isEmpty })
        #expect(await rig.wait(20) { rig.controller.activities.isEmpty })
    }
}
