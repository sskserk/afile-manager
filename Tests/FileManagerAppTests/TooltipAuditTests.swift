import AppKit
@testable import BrowserCore
import Testing
@testable import FileManagerApp

// 038 T005 (SC-001): no control or custom clickable view without a tooltip, in the main window (folder, tree, Found,
// server and Connections tabs; headers, status bars, function key bar, title bar), in every sheet the app tests open
// offscreen, in Settings and in the viewer and editor. Offscreen only; buttons are pressed in-process.

@Suite("Tooltips on every control", .serialized) @MainActor
struct TooltipAuditTests {
    init() { TestApp.start() }

    private func expectNoneMissing(_ root: NSView?, _ what: String, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(TooltipAudit.checked(in: root) > 0, "\(what): nothing checked", sourceLocation: sourceLocation)
        let missing = TooltipAudit.missing(in: root)
        #expect(missing.isEmpty, "\(what): \(missing)", sourceLocation: sourceLocation)
    }

    private func rig() async throws -> AppRig {
        let rig = try AppRig(files: ["a.txt", "b.txt"])
        for pane in [rig.controller.left, rig.controller.right] {
            pane.model.refresh()
            await rig.wait { pane.model.rows.contains { $0.entry?.name == "a.txt" } }
        }
        rig.controller.left.activate()
        return rig
    }

    /// The walk itself: a bare button and an editable field are reported; a label, a hidden button, a table's cells
    /// and a raw key are handled as the spec says.
    @Test func theAuditFindsWhatLacksATooltip() {
        let root = NSView()
        let bare = NSButton(title: "Go", target: nil, action: nil)
        let field = NSTextField(string: "")
        let label = NSTextField(labelWithString: "Label")
        let hidden = NSButton(title: "Hidden", target: nil, action: nil)
        hidden.isHidden = true
        let raw = NSButton(title: "Raw", target: nil, action: nil)
        raw.toolTip = "tip.raw"
        let fine = NSButton(title: "Fine", target: nil, action: nil)
        fine.toolTip = "Does a thing ↩"
        let table = NSTableView()
        table.addSubview(NSButton(title: "In a row", target: nil, action: nil))
        for view in [bare, field, label, hidden, raw, fine, table] as [NSView] { root.addSubview(view) }
        #expect(TooltipAudit.checked(in: root) == 4)
        #expect(TooltipAudit.missing(in: root).count == 3, "\(TooltipAudit.missing(in: root))")
    }

    // MARK: Main window

    @Test func theMainWindowOnFolderTreeAndFoundTabs() async throws {
        let rig = try await rig()
        defer { rig.close() }
        let window = rig.window
        expectNoneMissing(window.contentView, "folder tabs")
        #expect(TooltipAudit.checked(in: window.contentView) > 20, "both panes' headers, bars and keys")
        expectNoneMissing(rig.controller.settingsAccessory.view, "title bar")

        // A second tab (the strip's ✕ and marks), the tree and a Found tab.
        rig.controller.newTab(nil)
        let left = rig.controller.left
        left.toggleTreeHere()
        expectNoneMissing(window.contentView, "tree tab")
        let root = rig.start
        let roots = FindRoots(roots: [root], displayRoot: root, recursive: true, crossDevices: false)
        let item = FoundItem(node: FindNode(path: root.appending(path: "a.txt").path, name: "a.txt", kind: .file, size: 0),
                             displayRoot: root, home: URL(filePath: "/nonexistent-home"))
        _ = left.tabs.showFound(FoundList(query: FindQuery(masks: "*.txt"), roots: roots, items: [item],
                                          summary: FindSummary(state: .complete, filesFound: 1)))
        #expect(left.tabs.active.isFound)
        expectNoneMissing(window.contentView, "Found tab")

        // The function key bar's keys say what they do and their key.
        let bar = try #require(SheetDriver.views(FunctionKeyBarView.self, in: window.contentView).first)
        let keys = SheetDriver.views(FunctionKeyCellButton.self, in: bar)
        #expect(keys.count == 7)
        for key in keys { #expect(key.toolTip?.isEmpty == false) }
        ScreenGuard.expectNothingOnScreen()
    }

    /// 039 (FR-040): the ribbon pane and its full screen (an offscreen frame, never ordered in).
    @Test func ribbonPaneAndFullScreen() async throws {
        let saved = (RibbonFullScreenController.present, RibbonFullScreenController.dismiss, RibbonFullScreenController.screenFrame)
        RibbonFullScreenController.present = { _ in }
        RibbonFullScreenController.dismiss = { _ in }
        RibbonFullScreenController.screenFrame = { _ in NSRect(x: -40_000, y: -40_000, width: 1280, height: 800) }
        defer {
            RibbonFullScreenController.present = saved.0
            RibbonFullScreenController.dismiss = saved.1
            RibbonFullScreenController.screenFrame = saved.2
        }
        let rig = try await rig()
        defer { rig.close() }
        let pane = rig.controller.left
        pane.toggleRibbonHere()
        #expect(pane.showsRibbon)
        expectNoneMissing(rig.window.contentView, "ribbon tab")
        expectNoneMissing(pane.ribbon, "ribbon pane")
        pane.toggleRibbonFullScreen()
        let full = try #require(pane.ribbonFullScreen)
        expectNoneMissing(full.window.contentView, "ribbon full screen")
        full.content.perform(.toggleRibbon)
        expectNoneMissing(full.window.contentView, "ribbon full screen, ribbon hidden")
        full.close()
        ScreenGuard.expectNothingOnScreen()
    }

    @Test func serverAndConnectionsTabs() async throws {
        let rig = try await rig()
        defer { rig.close() }
        let pane = rig.controller.left
        await rig.serverTab(in: pane, entries: [AppRig.file("a.txt")])
        pane.renderCommands()
        expectNoneMissing(rig.window.contentView, "server tab, connected")
        await rig.serverTab(in: pane, entries: [AppRig.file("a.txt")], connected: false)
        expectNoneMissing(rig.window.contentView, "server tab, disconnected")
        _ = pane.tabs.showConnections()
        expectNoneMissing(rig.window.contentView, "Connections tab")
        ScreenGuard.expectNothingOnScreen()
    }

    @Test func functionKeyRowsHaveTooltipsEverywhere() {
        var contexts: [FunctionKeyContext] = []
        for remote in [false, true] {
            for items in [false, true] {
                contexts.append(FunctionKeyContext(hasFolder: true, cursorOnItem: items, cursorOnFile: items,
                                                   hasCommandItems: items, canStartTransfer: true, isRemote: remote,
                                                   remoteConnected: remote))
            }
        }
        var cells: [FunctionKeyCell] = []
        for context in contexts {
            for shift in [false, true] { cells += FunctionKeyBar.cells(shift: shift, context: context) }
        }
        for shift in [false, true] {
            cells += FunctionKeyBar.connectionCells(shift: shift, available: Set(ConnectionsKey.allCases), canAct: true)
        }
        for mode in [ViewerMode.text, .hex, .media] {
            cells += FunctionKeyBar.viewerCells(ViewerKeyState(mode: mode, wrap: false, hasMedia: true))
        }
        cells += FunctionKeyBar.editorCells(canSave: true)
        let bar = FunctionKeyBarView()
        for cell in cells {
            #expect(!cell.tooltip.isEmpty && !cell.tooltip.hasPrefix("tip."), "\(cell.keyText): \(cell.tooltip)")
            bar.update([cell])
            let button = try? #require(SheetDriver.views(FunctionKeyCellButton.self, in: bar).first)
            #expect(button?.toolTip == cell.tooltip)
        }
    }

    // MARK: Sheets

    @Test(arguments: SheetLayoutTests.Kind.allCases)
    func everySheet(kind: SheetLayoutTests.Kind) throws {
        let folder = try TempFolder(files: ["a.txt"], folders: ["to"])
        let driver = SheetDriver()
        let object = SheetLayoutTests.present(kind, on: driver.host, folder: folder)
        defer { withExtendedLifetime(object) { driver.endAll() } }
        let sheet = try driver.requireSheet()
        expectNoneMissing(sheet.contentView, "\(kind)")
        if kind == .connection, let advanced = driver.buttons().first(where: { $0.action == NSSelectorFromString("toggleAdvanced:") }) {
            SheetDriver.press(advanced)
            expectNoneMissing(sheet.contentView, "connection, Advanced open")
            let method = try #require(SheetDriver.views(NSSegmentedControl.self, in: sheet.contentView).first)
            for segment in 0..<method.segmentCount {
                method.selectedSegment = segment
                _ = method.sendAction(method.action, to: method.target)
                expectNoneMissing(sheet.contentView, "connection, method \(segment)")
            }
        }
        ScreenGuard.expectNothingOnScreen()
    }

    @Test func findResultsAndForm() throws {
        let folder = try TempFolder(files: ["a.txt"])
        let driver = SheetDriver()
        let sheet = FindFileSheet()
        sheet.showForm(query: FindQuery(), context: FindScopeContext(currentFolder: folder.url, home: folder.url))
        driver.host.beginSheet(sheet.panel, keeping: sheet)
        defer { withExtendedLifetime(sheet) { driver.endAll() } }
        let panel = try driver.requireSheet()
        expectNoneMissing(panel.contentView, "Find File form")
        sheet.showResults(header: "Files in ~")
        expectNoneMissing(panel.contentView, "Find File results")
        #expect(driver.button(FindText.view)?.toolTip == "Open the selected file in the viewer F3")
        ScreenGuard.expectNothingOnScreen()
    }

    @Test func promptsAndAlerts() throws {
        let place = try TempFolder(folders: ["dl"])
        let driver = SheetDriver()
        func check(_ what: String, sourceLocation: SourceLocation = #_sourceLocation) {
            expectNoneMissing(driver.sheet?.contentView, what, sourceLocation: sourceLocation)
            driver.endAll()
        }
        var keep: [AnyObject] = []
        defer { withExtendedLifetime(keep) {} }

        let name = NamePrompt(title: "New Folder", detail: "in /srv", name: "", button: "Create") { $0.isEmpty ? .empty : nil }
        name.present(on: driver.host) { _ in }
        keep.append(name)
        #expect(driver.button("Create")?.toolTip == "Use this name on the server ↩")
        #expect(driver.button("Cancel")?.toolTip == "Cancel Esc")
        check("name prompt")

        let link = LinkPrompt(shownTarget: "a.txt", folder: "/srv", name: "a.txt", relativeTarget: "../a.txt", existing: [:])
        link.present(on: driver.host) { _ in }
        keep.append(link)
        check("link prompt")

        let downloadTo = DownloadToSheet(what: "“a.txt”", places: [place("dl").path], start: nil, home: place.path)
        downloadTo.present(on: driver.host) { _ in }
        keep.append(downloadTo)
        check("download to")

        let transfer = TransferDialog(title: "Upload", from: "/tmp/a", fromIsRemote: false, to: "u@h:/srv", toIsRemote: true,
                                      button: "Upload")
        transfer.present(on: driver.host) { _ in }
        keep.append(transfer)
        check("transfer dialog")

        let transferClash = TransferClash(index: 0, target: "/srv/a.txt",
                                          existing: ExistingFacts(isFolder: false, size: 3, modified: Date(timeIntervalSince1970: 0)),
                                          incoming: WalkedItem(source: "/tmp/a.txt", relative: ["a.txt"], isFolder: false, size: 4,
                                                               modified: Date(timeIntervalSince1970: 100)),
                                          keepBothName: "a 2.txt")
        let clash = TransferClashPrompt(transferClash, direction: .upload, connection: "Test", localFolder: "/tmp", others: 2)
        clash.present(on: driver.host) { _, _ in }
        keep.append(clash)
        check("transfer clash")

        let group = ConnectionNameSheet(title: "Rename", name: "x", okTitle: "Rename",
                                        groups: [ConnectionGroup(name: "Work")]) { _ in nil }
        group.present(on: driver.host) { _, _ in }
        keep.append(group)
        check("connection name sheet")

        let prompts = ConnectionPrompts(window: driver.host)
        keep.append(prompts)
        prompts.askHostKey(HostKeyQuestion(host: "h", port: nil, keyType: "ED25519", fingerprint: "SHA256:x")) { _, _ in }
        check("host key")
        prompts.askSecret(SecretPrompt(kind: .password, title: "Password for h")) { _, _ in }
        check("password")
        prompts.showHostKeyChanged(HostKeyChange(host: "h", keyType: "ED25519", fingerprint: "SHA256:y", file: nil, line: nil),
                                   connection: Connection(name: "S", host: "h"))
        check("host key changed")
        ScreenGuard.expectNothingOnScreen()
    }

    @Test func theCopyDialogsButtonsNameTheirKeys() throws {
        let folder = try TempFolder(files: ["a.txt"], folders: ["to"])
        let driver = SheetDriver()
        let dialog = CopyDialog(sources: [(url: folder("a.txt"), kind: .file)], sourceFolder: folder.url,
                                destinationFolder: folder("to")) { _ in }
        dialog.present(on: driver.host)
        defer { withExtendedLifetime(dialog) { driver.endAll() } }
        #expect(driver.button(L10n.tr("keys.copy"))?.toolTip == "Copy the items there ↩")
        #expect(driver.button(L10n.tr("common.cancel"))?.toolTip == "Cancel Esc")
    }

    // MARK: Settings, viewer, editor

    @Test func settingsPanes() throws {
        let state = try TempFolder()
        let favorites = FavoritesBook(list: FavoriteList(), store: FileSessionStore(folder: state.url, fileName: "favorites.json"))
        let general = GeneralSettingsViewController(saver: SessionSaver(store: FileSessionStore(folder: state.url), enabled: false),
                                                    favorites: favorites)
        expectNoneMissing(general.view, "Settings › General")
        let terminal = TerminalSettingsViewController()
        expectNoneMissing(terminal.view, "Settings › Terminal")
        expectNoneMissing(ArchiveSettingsViewController().view, "Settings › Archives") // 050
    }

    @Test func viewerAndEditor() throws {
        let folder = try TempFolder(files: ["a.txt"])
        let viewer = ViewerViewController(url: folder("a.txt"), start: FileViewStart(wrap: false))
        let editor = EditorViewController(url: folder("a.txt"), start: FileViewStart(wrap: false))
        for (controller, what) in [(viewer, "viewer"), (editor, "editor")] as [(ViewerViewController, String)] {
            let missing = TooltipAudit.missing(in: controller.view)
            #expect(missing.isEmpty, "\(what): \(missing)")
        }
    }
}
