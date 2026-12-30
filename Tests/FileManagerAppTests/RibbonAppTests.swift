import AppKit
@testable import BrowserCore
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import FileManagerApp

// 039 T006: Ribbon Mode in the app, offscreen (spec SC-001 – SC-004): the switches (button, menus, ⌃⇧⌘P), the ribbon
// in place of the list, the keys through the pane model, the full screen (an injected offscreen frame; the window is
// never ordered in) and a folder of 1,000 pictures within a time budget. Keys are delivered in-process to the views'
// keyDown; buttons are pressed with `SheetDriver.press`.

@Suite("Ribbon mode", .serialized) @MainActor
struct RibbonAppTests {
    init() { TestApp.start() }

    func rig(pictures: Int = 4, files: [String] = ["notes.txt", ".hidden.txt"]) async throws -> AppRig {
        let rig = try AppRig(files: files)
        for index in 0..<pictures {
            try Self.writePNG(rig.start.appending(path: String(format: "pic%04d.png", index)), width: 300 + index, height: 200)
        }
        try FileManager.default.createDirectory(at: rig.start.appending(path: "docs"), withIntermediateDirectories: true)
        for pane in [rig.controller.left, rig.controller.right] {
            pane.model.refresh()
            await rig.wait { pane.model.rows.contains { $0.entry?.name == "notes.txt" } }
        }
        rig.controller.left.activate()
        return rig
    }

    static func writePNG(_ url: URL, width: Int, height: Int) throws {
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 0.9, green: 0.4, blue: 0.2, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try #require(context.makeImage())
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
    }

    func menuItem(_ action: Selector) throws -> NSMenuItem {
        try #require(allItems(MainMenu.make()).map(\.item).first { $0.action == action })
    }

    func key(_ code: UInt16, _ characters: String, _ flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                                      context: nil, characters: characters, charactersIgnoringModifiers: characters,
                                      isARepeat: false, keyCode: code))
    }

    func arrow(_ code: UInt16) throws -> NSEvent {
        let scalar: Int = switch code {
        case 123: NSLeftArrowFunctionKey
        case 124: NSRightArrowFunctionKey
        case 125: NSDownArrowFunctionKey
        default: NSUpArrowFunctionKey
        }
        return try key(code, String(Character(UnicodeScalar(scalar)!)), [.numericPad, .function])
    }

    func row(_ pane: PaneViewController, _ name: String) throws -> Int {
        try #require(pane.model.rows.firstIndex { $0.entry?.name == name })
    }

    func fire(_ item: NSMenuItem) {
        guard let action = item.action, let target = item.target as? NSObject else {
            Issue.record("“\(item.title)” has no target")
            return
        }
        _ = target.perform(action, with: item)
    }

    /// The full screen in tests: an offscreen frame, never ordered in or out, presentation options untouched.
    func offscreenFullScreen() -> () -> Void {
        let saved = (RibbonFullScreenController.present, RibbonFullScreenController.dismiss, RibbonFullScreenController.screenFrame)
        RibbonFullScreenController.present = { _ in }
        RibbonFullScreenController.dismiss = { _ in }
        RibbonFullScreenController.screenFrame = { _ in NSRect(x: -40_000, y: -40_000, width: 1280, height: 800) }
        return {
            RibbonFullScreenController.present = saved.0
            RibbonFullScreenController.dismiss = saved.1
            RibbonFullScreenController.screenFrame = saved.2
        }
    }

    // MARK: SC-001: the switches

    @Test func theMenusHaveTheModeAndItsFullScreen() throws {
        let item = try menuItem(#selector(WindowCommands.toggleRibbonCommand(_:)))
        let menu = try #require(item.menu)
        let index = menu.index(of: item)
        #expect(item.title == "Ribbon Mode")
        #expect(item.keyEquivalent == "p" && item.keyEquivalentModifierMask == [.command, .shift, .control])
        #expect(menu.items[index - 1].action == #selector(TreeCommands.collapseAllCommand(_:)), "after Show as Tree's group")
        #expect(menu.items[0..<index].contains { $0.action == #selector(WindowCommands.toggleTreeCommand(_:)) })
        let full = menu.items[index + 1]
        #expect(full.action == #selector(WindowCommands.ribbonFullScreenCommand(_:)) && full.title == "Ribbon Full Screen")
        #expect(full.keyEquivalent == "f" && full.keyEquivalentModifierMask == [.command, .option])
    }

    @Test func theButtonTheMenuAndTheTabMenuToggleTheTabAndSwapTheList() async throws {
        let rig = try await rig()
        defer { rig.close() }
        let (left, right) = (rig.controller.left, rig.controller.right)
        let bar = left.pathBar
        #expect(bar.accessibilityChildren()?.count == 6, "field, thumbnails, tree, ribbon, ⓘ, ☆")
        #expect(NSImage(systemSymbolName: PathBarView.ribbonSymbol, accessibilityDescription: nil) != nil)
        #expect(bar.ribbonButton.toolTip == "Ribbon Mode ⌃⇧⌘P" && bar.ribbonButton.isEnabled)
        #expect(bar.ribbonButton.frame.minX > bar.treeButton.frame.maxX && bar.ribbonButton.frame.maxX < bar.infoButton.frame.minX,
                "between the tree button and ⓘ")
        let item = try menuItem(#selector(WindowCommands.toggleRibbonCommand(_:)))
        let full = try menuItem(#selector(WindowCommands.ribbonFullScreenCommand(_:)))
        #expect(rig.controller.validateMenuItem(item) && item.state == .off)
        #expect(!rig.controller.validateMenuItem(full), "full screen only in ribbon mode")

        // The tree is on: the ribbon turns it off (FR-004).
        left.toggleTreeHere()
        #expect(left.model.showsTree)
        SheetDriver.press(bar.ribbonButton)
        #expect(left.tabs.active.showsRibbon && !left.tabs.active.showsTree && !left.model.showsTree)
        #expect(left.showsRibbon && !left.ribbon.isHidden && left.table.enclosingScrollView?.isHidden == true)
        #expect(rig.window.firstResponder === left.ribbon, "the keyboard moved to the ribbon")
        #expect(bar.ribbonButton.state == .on)
        // 041 FR-010, FR-012: tree and thumbnails stay usable, with their plain tooltips.
        #expect(bar.treeButton.isEnabled && bar.thumbnailsButton.isEnabled)
        #expect(bar.treeButton.toolTip == "Show as Tree ⌃⇧⌘L")
        #expect(rig.controller.validateMenuItem(item) && item.state == .on)
        #expect(rig.controller.validateMenuItem(full))
        let tree = try menuItem(#selector(WindowCommands.toggleTreeCommand(_:)))
        #expect(rig.controller.validateMenuItem(tree) && tree.state == .off)
        // The tab's mark and label.
        let tab = try #require(SheetDriver.views(TabItemView.self, in: left.tabBar).first { $0.tab.id == left.tabs.active.id })
        #expect(!tab.ribbonMark.isHidden && tab.ribbonMark.toolTip == "Shown as a ribbon" && tab.treeMark.isHidden)
        #expect(tab.accessibilityLabel()?.hasSuffix(", shown as a ribbon") == true)
        // The other pane is untouched.
        #expect(!right.showsRibbon && right.ribbon.isHidden)

        // ⌃⇧⌘P (the window command) turns it off: the list is back, flat, with the keyboard.
        rig.controller.toggleRibbonCommand(nil)
        #expect(!left.tabs.active.showsRibbon && !left.showsRibbon && left.ribbon.isHidden)
        #expect(left.table.enclosingScrollView?.isHidden == false && !left.model.showsTree)
        #expect(rig.window.firstResponder === left.table)
        #expect(bar.treeButton.isEnabled && bar.treeButton.toolTip == "Show as Tree ⌃⇧⌘L")

        // The tab context menu, after Show as Tree.
        let menu = try #require(left.tabBar.menuForTab?(left.tabs.active.id))
        let ribbonItem = try #require(menu.items.first { $0.identifier?.rawValue == "tab.ribbonMode" })
        #expect(menu.items[menu.index(of: ribbonItem) - 1].identifier?.rawValue == "tab.showTree")
        #expect(ribbonItem.isEnabled && ribbonItem.state == .off)
        fire(ribbonItem)
        #expect(left.showsRibbon)
        ScreenGuard.expectNothingOnScreen()
    }

    @Test func dimmedOnServerAndFoundTabsHiddenOnConnections() async throws {
        let rig = try await rig()
        defer { rig.close() }
        let pane = rig.controller.left
        await rig.serverTab(in: pane, entries: [AppRig.file("a.png")])
        pane.renderCommands()
        #expect(!pane.pathBar.ribbonButton.isEnabled)
        #expect(pane.pathBar.ribbonButton.toolTip == "Ribbon Mode ⌃⇧⌘P — Not on server tabs")
        let menu = try #require(pane.tabBar.menuForTab?(pane.tabs.active.id))
        let item = try #require(menu.items.first { $0.identifier?.rawValue == "tab.ribbonMode" })
        #expect(!item.isEnabled && item.toolTip == "Not on server tabs")
        pane.toggleRibbonHere()
        #expect(!pane.tabs.active.showsRibbon && !pane.showsRibbon)
        _ = pane.tabs.showConnections()
        #expect(pane.pathBar.ribbonButton.isHidden)
        ScreenGuard.expectNothingOnScreen()
    }

    // MARK: SC-002: keys and clicks through the pane model

    @Test func keysMoveMarkOpenAndCopyThroughTheModel() async throws {
        let rig = try await rig()
        defer { rig.close() }
        let pane = rig.controller.left
        pane.toggleRibbonHere()
        #expect(rig.window.firstResponder === pane.ribbon && pane.isActive)
        let ribbon = pane.ribbon
        #expect(pane.model.rows.first?.entry == nil, "`..` is a tile")
        #expect(pane.model.rows.contains { $0.entry?.name == ".hidden.txt" } == false, "the list's hidden-files setting")
        pane.model.moveCursor(to: try row(pane, "pic0001.png"))
        // → / ← one item; ↓ / ↑ also one item.
        ribbon.keyDown(with: try arrow(124))
        #expect(pane.model.cursorRow?.entry?.name == "pic0002.png")
        ribbon.keyDown(with: try arrow(125))
        #expect(pane.model.cursorRow?.entry?.name == "pic0003.png")
        ribbon.keyDown(with: try arrow(123))
        ribbon.keyDown(with: try arrow(126))
        #expect(pane.model.cursorRow?.entry?.name == "pic0001.png")
        // Home / End.
        ribbon.keyDown(with: try key(119, String(Character(UnicodeScalar(NSEndFunctionKey)!)), [.function]))
        #expect(pane.model.cursor == pane.model.rows.count - 1)
        ribbon.keyDown(with: try key(115, String(Character(UnicodeScalar(NSHomeFunctionKey)!)), [.function]))
        #expect(pane.model.cursor == 0)
        // Space marks (the list's own key path); the strip and the status bar's marked line follow.
        pane.model.moveCursor(to: try row(pane, "pic0000.png"))
        ribbon.keyDown(with: try key(49, " "))
        #expect(pane.model.selection.isSelected(pane.model.rows[try row(pane, "pic0000.png")]))
        // A click on a tile moves the cursor.
        ribbon.strip.onClick?(try row(pane, "notes.txt"), [])
        #expect(pane.model.cursorRow?.entry?.name == "notes.txt")
        // The info label: name · size · date · position.
        #expect(ribbon.infoLabel.stringValue.hasPrefix("notes.txt · "))
        #expect(ribbon.infoLabel.stringValue.hasSuffix(" / \(pane.model.rows.count)"))
        // F5 (the menu item while the ribbon has the keyboard) copies the marked picture through the pane model.
        let copy = try menuItem(#selector(ItemCommands.copyCommand(_:)))
        #expect(pane.validateMenuItem(copy))
        pane.copyCommand(nil)
        let dialog = try #require(rig.controller.copier.dialog)
        #expect(dialog.currentTargets?.map(\.lastPathComponent) == ["pic0000.png"])
        rig.sheets.endAll()
        // ⌘A through the ribbon selects every item.
        ribbon.selectAll(nil)
        #expect(pane.model.selection.count == pane.model.rows.count - 1)
        // Return on a folder enters it, staying in ribbon mode.
        pane.model.moveCursor(to: try row(pane, "docs"))
        ribbon.keyDown(with: try key(36, "\r"))
        await rig.wait { pane.model.folder?.lastPathComponent == "docs" }
        #expect(pane.model.folder?.lastPathComponent == "docs")
        #expect(pane.tabs.active.showsRibbon && pane.showsRibbon && !pane.ribbon.isHidden)
        // Tab goes to the other pane.
        ribbon.keyDown(with: try key(48, "\t"))
        #expect(rig.window.firstResponder === rig.controller.right.table)
        #expect(!pane.isActive && !ribbon.strip.accentCursor)
        ScreenGuard.expectNothingOnScreen()
    }

    @Test func picturesLoadOffTheMainThreadAndLeaveTheCacheWarm() async throws {
        let rig = try await rig()
        defer { rig.close() }
        let pane = rig.controller.left
        pane.toggleRibbonHere()
        pane.model.moveCursor(to: try row(pane, "pic0002.png"))
        let preview = pane.ribbon.preview
        await rig.wait { preview.hasImage }
        #expect(preview.hasImage)
        #expect(preview.facts?.pixelWidth == 302 && preview.facts?.pixelHeight == 200)
        #expect(pane.ribbon.infoLabel.stringValue.contains("302 × 200"))
        // Never past 100%: a 302 × 200 picture in a larger preview stays 302 × 200.
        if preview.bounds.width > 330, preview.bounds.height > 230 {
            #expect(preview.contentRect.size == NSSize(width: 302, height: 200))
        }
        // A folder is shown by its icon.
        pane.model.moveCursor(to: try row(pane, "docs"))
        #expect(!preview.hasImage && preview.contentRect.width > 0)
        let entry = try #require(pane.model.rows[try row(pane, "pic0002.png")].entry)
        #expect(RibbonImageLoader.shared.cachedPreview(entry) != nil)
        ScreenGuard.expectNothingOnScreen()
    }

    // MARK: SC-001: the session

    @Test func theRibbonSurvivesASessionRoundTrip() async throws {
        let rig = try await rig(pictures: 1)
        defer { rig.close() }
        let pane = rig.controller.left
        pane.toggleRibbonHere()
        let session = rig.controller.sessionSnapshot()
        #expect(session.left.tabs.first?.ribbon == true)
        #expect(session.right.tabs.first?.ribbon == false)
        let decoded = try #require(SessionCodec.decode(SessionCodec.encode(session), home: rig.start))
        let again = try AppRig(session: decoded)
        defer { again.close() }
        #expect(again.controller.left.tabs.active.showsRibbon)
        again.controller.left.model.refresh()
        await again.wait { !again.controller.left.model.rows.isEmpty }
        #expect(again.controller.left.showsRibbon)
        ScreenGuard.expectNothingOnScreen()
    }

    // MARK: SC-003: full screen

    /// FR-R01: only the list area changes; the tab strip, the address row and the status bar stay visible.
    @Test func theRibbonStaysInsideTheTab() async throws {
        let restore = offscreenFullScreen()
        defer { restore() }
        let rig = try await rig()
        defer { rig.close() }
        for pane in [rig.controller.right, rig.controller.left] {
            pane.toggleRibbonHere()
            func check(_ when: String) {
                rig.window.contentView?.layoutSubtreeIfNeeded()
                let ribbon = pane.ribbon.convert(pane.ribbon.bounds, to: nil)
                let list = pane.scrollView.convert(pane.scrollView.bounds, to: nil)
                #expect(!pane.ribbon.isHidden, "\(when)")
                #expect(ribbon == list, "\(when): the ribbon fills the list area exactly")
                for header in [pane.tabBar as NSView, pane.pathBar, pane.statusBar] {
                    let frame = header.convert(header.bounds, to: nil)
                    #expect(!header.isHidden && frame.height > 0, "\(when): \(type(of: header)) shown")
                    #expect(!frame.intersects(ribbon), "\(when): \(type(of: header)) not covered")
                }
            }
            check("on")
            // The dark preview paints only its own area (views don't clip by default): the tab strip and the
            // address row, drawn with the ribbon, stay light.
            #expect(pane.ribbon.clipsToBounds && pane.ribbon.preview.clipsToBounds && pane.ribbon.strip.clipsToBounds)
            rig.window.appearance = NSAppearance(named: .aqua)
            let root = pane.view
            let rep = try #require(root.bitmapImageRepForCachingDisplay(in: root.bounds))
            root.cacheDisplay(in: root.bounds, to: rep)
            for header in [pane.tabBar as NSView, pane.pathBar] {
                let frame = header.convert(header.bounds, to: root)
                let y = root.isFlipped ? frame.midY : root.bounds.height - frame.midY
                let color = try #require(rep.colorAt(x: Int(frame.minX + 4), y: Int(y)))
                #expect(color.brightnessComponent > 0.6, "\(type(of: header)) is not painted over: \(color)")
            }
            rig.window.setContentSize(NSSize(width: 900, height: 420))
            check("small window")
            rig.window.setContentSize(NSSize(width: 1400, height: 900))
            pane.toggleRibbonFullScreen()
            pane.ribbonFullScreen?.close()
            check("after full screen")
            _ = pane.tabs.newTab()
            pane.tabs.select(pane.tabs.list.tabs[0].id)
            check("after a tab switch")
        }
    }

    /// FR-R02 / FR-R03: a PDF gets a QuickLook preview made at the preview's size (not a tile enlarged), and the info
    /// line says how many pages it has.
    @Test func aPDFGetsALargePreviewAndItsPageCount() async throws {
        let rig = try await rig(pictures: 0)
        defer { rig.close() }
        try ThumbnailAppTests.writePDF(rig.start.appending(path: "book.pdf"), pages: 3)
        let pane = rig.controller.left
        pane.model.refresh()
        await rig.wait { pane.model.rows.contains { $0.entry?.name == "book.pdf" } }
        rig.window.setContentSize(NSSize(width: 1400, height: 900))
        pane.toggleRibbonHere()
        rig.window.contentView?.layoutSubtreeIfNeeded()
        pane.model.moveCursor(to: try row(pane, "book.pdf"))
        #expect(RibbonImageLoader.isDocument(pane.model.cursorRow) && !RibbonImageLoader.isPicture(pane.model.cursorRow))
        let canvas = pane.ribbon.preview
        await rig.wait { canvas.hasImage }
        let entry = try #require(pane.model.cursorRow?.entry)
        let picture = try #require(RibbonImageLoader.shared.cachedPreview(entry))
        #expect(picture.pixels > RibbonRules.tilePixels, "made at the preview's size, not a tile's")
        let image = try #require(picture.image)
        #expect(max(image.size.width, image.size.height) > CGFloat(RibbonRules.tilePixels))
        #expect(canvas.contentRect.height > 200, "drawn large in the preview: \(canvas.contentRect)")
        #expect(pane.ribbon.infoLabel.stringValue.contains("3 pages"), "\(pane.ribbon.infoLabel.stringValue)")
    }

    @Test func fullScreenOpensMovesThePaneAndCloses() async throws {
        let restore = offscreenFullScreen()
        defer { restore() }
        let rig = try await rig()
        defer { rig.close() }
        let pane = rig.controller.left
        pane.toggleRibbonHere()
        pane.model.moveCursor(to: try row(pane, "pic0001.png"))
        let item = try menuItem(#selector(WindowCommands.ribbonFullScreenCommand(_:)))
        #expect(rig.controller.validateMenuItem(item))
        rig.controller.ribbonFullScreenCommand(nil)
        let full = try #require(pane.ribbonFullScreen)
        #expect(full.window.styleMask == [.borderless] && full.window.frame == NSRect(x: -40_000, y: -40_000, width: 1280, height: 800))
        #expect(!full.window.isVisible)
        #expect(pane.tabs.active.showsRibbon, "the tab stays in ribbon mode behind it")
        let view = full.content
        #expect(full.window.firstResponder === view)
        #expect(view.positionLabel.stringValue == RibbonInfo.position(pane.model.cursor, of: pane.model.rows.count))
        // → moves the pane's cursor; the pane follows.
        view.keyDown(with: try arrow(124))
        #expect(pane.model.cursorRow?.entry?.name == "pic0002.png")
        #expect(pane.ribbon.preview.row?.entry?.name == "pic0002.png")
        SheetDriver.press(view.previousButton)
        #expect(pane.model.cursorRow?.entry?.name == "pic0001.png")
        // Space marks: "marked" in the name.
        view.keyDown(with: try key(49, " "))
        #expect(pane.model.selection.isSelected(pane.model.rows[pane.model.cursor]))
        #expect(view.nameLabel.stringValue.contains("marked"))
        // 0 / 1 and R.
        view.keyDown(with: try key(18, "1"))
        #expect(view.canvas.actualSize && view.actualButton.state == .on && view.fitButton.state == .off)
        view.keyDown(with: try key(29, "0"))
        #expect(!view.canvas.actualSize)
        view.keyDown(with: try key(15, "r"))
        #expect(view.ribbonHidden && view.ribbonButton.title == "Show Ribbon")
        SheetDriver.press(view.ribbonButton)
        #expect(!view.ribbonHidden)
        // The details: the folder and the picture's facts.
        await rig.wait { view.canvas.facts != nil }
        #expect(view.detailLabel.stringValue.contains("301 × 200"))
        // Esc closes; the pane has the keyboard, the cursor on the last shown item.
        view.keyDown(with: try key(53, "\u{1b}"))
        #expect(pane.ribbonFullScreen == nil && !full.isOpen)
        #expect(rig.window.firstResponder === pane.ribbon)
        #expect(pane.model.cursorRow?.entry?.name == "pic0001.png")
        // ⌥⌘F opens and closes it again.
        rig.controller.ribbonFullScreenCommand(nil)
        let second = try #require(pane.ribbonFullScreen)
        second.content.keyDown(with: try key(3, "f", [.command, .option]))
        #expect(pane.ribbonFullScreen == nil)
        // Leaving ribbon mode closes it too.
        rig.controller.ribbonFullScreenCommand(nil)
        #expect(pane.ribbonFullScreen != nil)
        pane.toggleRibbonHere()
        #expect(pane.ribbonFullScreen == nil)
        ScreenGuard.expectNothingOnScreen()
    }

    // MARK: 041: from the ribbon straight to the tree or thumbnails

    /// 041 SC-003: in ribbon mode the tree button, the View menu's Show Thumbnails and ⌃⇧⌘L-style commands switch
    /// straight to that view: the ribbon goes, the list shows in that mode, the keyboard stays in the pane.
    @Test func treeAndThumbnailsSwitchStraightFromTheRibbon() async throws {
        let rig = try await rig()
        defer { rig.close() }
        let pane = rig.controller.left
        let bar = pane.pathBar
        pane.toggleRibbonHere()
        pane.activate()
        #expect(pane.showsRibbon && rig.window.firstResponder === pane.ribbon)
        // The tree button.
        bar.treeButton.performClick(nil)
        #expect(pane.tabs.active.showsTree && pane.model.showsTree && !pane.tabs.active.showsRibbon)
        #expect(!pane.showsRibbon && pane.ribbon.isHidden && pane.table.enclosingScrollView?.isHidden == false)
        #expect(bar.treeButton.isOn && !bar.ribbonButton.isOn)
        #expect(bar.treeButton.contentTintColor == Theme.accent && bar.ribbonButton.contentTintColor != Theme.accent)
        #expect(rig.window.firstResponder === pane.table, "the keyboard follows the list")
        // Back to the ribbon (the tree goes), then the View menu's Show Thumbnails.
        bar.ribbonButton.performClick(nil)
        #expect(pane.showsRibbon && !pane.tabs.active.showsTree && !pane.model.showsTree)
        let thumbnails = try menuItem(#selector(WindowCommands.toggleThumbnailsCommand(_:)))
        #expect(rig.controller.validateMenuItem(thumbnails))
        rig.controller.toggleThumbnailsCommand(thumbnails)
        #expect(pane.tabs.active.showsThumbnails && !pane.tabs.active.showsRibbon && !pane.showsRibbon)
        #expect(bar.thumbnailsButton.isOn && !bar.ribbonButton.isOn)
        // The window's tree command from the ribbon too.
        rig.controller.toggleRibbonCommand(nil)
        #expect(pane.showsRibbon && !pane.tabs.active.showsThumbnails)
        rig.controller.toggleTreeCommand(nil)
        #expect(pane.tabs.active.showsTree && !pane.showsRibbon)
        ScreenGuard.expectNothingOnScreen()
    }

    // MARK: 040: the full screen's zoom slider

    /// 040 SC-001, SC-002, SC-004: the slider, the steps, Fit and 100% give the zooms; a larger picture pans within its
    /// edges, a smaller one stays centred; the next item opens fitted (after 1, at 100%); the zoom band stays when the
    /// ribbon hides.
    @Test func fullScreenZoomSliderStepsPanAndReset() async throws {
        let restore = offscreenFullScreen()
        defer { restore() }
        let rig = try await rig()
        defer { rig.close() }
        let pane = rig.controller.left
        pane.toggleRibbonHere()
        pane.model.moveCursor(to: try row(pane, "pic0001.png"))
        rig.controller.ribbonFullScreenCommand(nil)
        let full = try #require(pane.ribbonFullScreen)
        let view = full.content
        let canvas = view.canvas
        view.layoutSubtreeIfNeeded()
        await rig.wait { canvas.facts?.pixelWidth == 301 }
        #expect(canvas.allowsZoom && !pane.ribbon.preview.allowsZoom, "the tab's preview doesn't zoom (FR-021)")
        // The zoom group at the ribbon band's right end; the tiles stop before it (FR-001).
        #expect(view.zoomBand.frame == NSRect(x: 1280 - 260, y: 800 - RibbonRules.stripHeight, width: 260,
                                              height: RibbonRules.stripHeight))
        #expect(view.scroll.frame.width == CGFloat(1020))
        #expect(view.zoomSlider.toolTip == RibbonText.zoomTip && view.zoomInButton.toolTip == RibbonText.zoomInTip)
        // Fit: a 301 × 200 picture isn't enlarged, so Fit is 100%; the slider shows it (FR-002).
        #expect(canvas.zoomMode == .fit && canvas.zoom == 1 && view.zoomLabel.stringValue == RibbonText.percent(1))
        #expect(view.fitButton.state == .on && view.actualButton.state == .off)
        #expect(abs(view.zoomSlider.doubleValue - RibbonZoom.sliderValue(for: 1)) < 1e-9)
        #expect(!canvas.canPan && canvas.contentRect == NSRect(x: 490, y: 300, width: 301, height: 200))
        // The large icon steps in; neither Fit nor 100% is on (FR-003, FR-004).
        SheetDriver.press(view.zoomInButton)
        #expect(canvas.zoomMode == .zoom(1.5) && view.fitButton.state == .off && view.actualButton.state == .off)
        #expect(view.zoomLabel.stringValue == RibbonText.percent(1.5))
        // The slider zooms around the centre.
        view.zoomSlider.doubleValue = RibbonZoom.sliderValue(for: 6)
        _ = view.zoomSlider.sendAction(view.zoomSlider.action, to: view.zoomSlider.target)
        #expect(abs(canvas.zoom - 6) < 1e-6)
        var rect = canvas.contentRect
        #expect(rect.size == NSSize(width: 1806, height: 1200) && abs(rect.midX - 640) <= 1 && abs(rect.midY - 400) <= 1)
        // Panning stops at the edges (FR-012, SC-002).
        #expect(canvas.canPan)
        canvas.pan(dx: 10_000, dy: 10_000)
        rect = canvas.contentRect
        #expect(rect.minX == 0 && rect.minY == 0)
        canvas.pan(dx: -10_000, dy: -10_000)
        rect = canvas.contentRect
        #expect(rect.maxX == 1280 && rect.maxY == 800)
        // − steps out, 0 fits again, centred.
        view.keyDown(with: try key(27, "-"))
        #expect(canvas.zoomMode == .zoom(4))
        view.keyDown(with: try key(29, "0"))
        #expect(canvas.zoomMode == .fit && canvas.contentRect == NSRect(x: 490, y: 300, width: 301, height: 200))
        // ⌘= zooms through the key equivalent; the next item opens fitted (FR-014).
        #expect(view.performKeyEquivalent(with: try key(24, "=", [.command])))
        #expect(canvas.zoomMode == .zoom(1.5))
        view.keyDown(with: try arrow(124))
        #expect(pane.model.cursorRow?.entry?.name == "pic0002.png" && canvas.zoomMode == .fit)
        #expect(view.fitButton.state == .on)
        // A step before the next picture has loaded still applies (nothing drawn yet).
        view.keyDown(with: try key(24, "="))
        #expect(canvas.zoomMode == .zoom(1.5))
        view.keyDown(with: try key(29, "0"))
        // After 1, the next item opens at 100%.
        view.keyDown(with: try key(18, "1"))
        view.keyDown(with: try arrow(124))
        #expect(pane.model.cursorRow?.entry?.name == "pic0003.png" && canvas.zoomMode == .actualSize)
        #expect(view.actualButton.state == .on && view.fitButton.state == .off)
        // R hides the tiles; the zoom group keeps a small band of its own at the bottom right (FR-006).
        view.keyDown(with: try key(15, "r"))
        view.layoutSubtreeIfNeeded()
        #expect(view.ribbonBand.isHidden && !view.zoomBand.isHidden)
        #expect(view.zoomBand.frame == NSRect(x: 1280 - 260 - 12, y: 800 - 40 - 12, width: 260, height: 40))
        #expect(view.zoomBand.alpha > 0)
        // VoiceOver's increment steps the zoom (FR-005).
        await rig.wait { canvas.facts?.pixelWidth == 303 }
        #expect(view.zoomSlider.accessibilityPerformIncrement())
        #expect(canvas.zoomMode == .zoom(1.5))
        full.close()
        ScreenGuard.expectNothingOnScreen()
    }

    /// 040 FR-013, FR-017, SC-003: a PDF's 100% is its page in points; Fit fills the screen; a zoomed page asks for a
    /// sharper preview, up to the documents' cap.
    @Test func fullScreenZoomOfAPDFUsesItsPageAndRendersSharper() async throws {
        let restore = offscreenFullScreen()
        defer { restore() }
        let rig = try await rig(pictures: 0)
        defer { rig.close() }
        try ThumbnailAppTests.writePDF(rig.start.appending(path: "book.pdf"), pages: 2)
        let page = RibbonImageLoader.pdfPageSize(rig.start.appending(path: "book.pdf"))
        #expect(page?.width == 200 && page?.height == 300)
        #expect(RibbonImageLoader.pdfPageSize(rig.start.appending(path: "notes.txt")) == nil)
        let pane = rig.controller.left
        pane.model.refresh()
        await rig.wait { pane.model.rows.contains { $0.entry?.name == "book.pdf" } }
        pane.toggleRibbonHere()
        pane.model.moveCursor(to: try row(pane, "book.pdf"))
        rig.controller.ribbonFullScreenCommand(nil)
        let full = try #require(pane.ribbonFullScreen)
        let canvas = full.content.canvas
        full.content.layoutSubtreeIfNeeded()
        await rig.wait(10) { canvas.facts?.pageWidth == 200 }
        #expect(canvas.facts?.pageHeight == 300)
        // Fit fills the screen's height (a page may be enlarged to fit).
        #expect(canvas.contentRect.height == 800 && abs(canvas.zoom - 800.0 / 300) < 1e-6)
        full.content.perform(.actualSize)
        #expect(canvas.contentRect.size == NSSize(width: 200, height: 300))
        canvas.zoom(to: 8)
        let scale = Double(full.window.backingScaleFactor)
        let wanted = min(RibbonRules.previewPixels(side: 2400, scale: scale), RibbonRules.maxDocumentPixels)
        await rig.wait(15) { (canvas.picture?.pixels ?? 0) >= wanted }
        #expect((canvas.picture?.pixels ?? 0) >= wanted && (canvas.picture?.pixels ?? 0) <= RibbonRules.maxDocumentPixels)
        full.close()
        ScreenGuard.expectNothingOnScreen()
    }

    // MARK: 053: the scroll bar never covers the names

    /// The tiles show whole above the scroll bar, in `style`, and the band has its room.
    func expectTilesClearOfTheBar(_ scroll: RibbonScrollView, _ strip: RibbonStripView, _ style: NSScroller.Style) throws {
        let tiles = CGFloat(RibbonRules.stripHeight)
        scroll.scrollerStyle = style
        scroll.tile()
        #expect(scroll.frame.height == tiles + NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy))
        #expect(strip.frame.height == tiles && strip.tileRect(0).height == tiles)
        #expect(strip.visibleRect.intersection(strip.bounds).height == tiles, "style \(style.rawValue): the clip shows the whole tile")
        let tile = strip.convert(strip.tileRect(0), to: scroll)
        let bar = try #require(scroll.horizontalScroller)
        #expect(tile.minY == 0 && bar.frame.minY >= tile.maxY, "style \(style.rawValue): the bar is under the tiles")
    }

    @Test func thePanesRibbonGrowsForItsScrollBar() async throws {
        let rig = try await rig(pictures: 0)
        defer { rig.close() }
        let pane = rig.controller.left
        pane.toggleRibbonHere()
        let ribbon = pane.ribbon
        ribbon.layoutSubtreeIfNeeded()
        let tiles = CGFloat(RibbonRules.stripHeight)
        // Everything fits: the sizes of before (SC-002).
        #expect(CGFloat(pane.model.rows.count) * CGFloat(RibbonRules.tileWidth) <= ribbon.bounds.width)
        #expect(ribbon.scroll.frame.height == tiles && ribbon.preview.frame.height == ribbon.bounds.height - tiles)
        // More items arrive: the band grows, the preview gives up the height (SC-001).
        for index in 0..<30 {
            try Data().write(to: rig.start.appending(path: "more\(index).txt"))
        }
        pane.model.refresh()
        await rig.wait { pane.model.rows.count > 30 }
        await rig.wait { ribbon.needsLayout || ribbon.scroll.frame.height > tiles }
        ribbon.layoutSubtreeIfNeeded()
        #expect(ribbon.preview.frame.height == ribbon.bounds.height - ribbon.scroll.frame.height)
        for style in [NSScroller.Style.legacy, .overlay, .legacy] {
            try expectTilesClearOfTheBar(ribbon.scroll, ribbon.strip, style)
        }
        // They go again: the height of before.
        for index in 0..<30 {
            try FileManager.default.removeItem(at: rig.start.appending(path: "more\(index).txt"))
        }
        pane.model.refresh()
        await rig.wait { pane.model.rows.count < 30 }
        await rig.wait { ribbon.needsLayout || ribbon.scroll.frame.height == tiles }
        ribbon.layoutSubtreeIfNeeded()
        #expect(ribbon.scroll.frame.height == tiles)
        ScreenGuard.expectNothingOnScreen()
    }

    @Test func theRibbonsHeightFollowsTheWidth() async throws {
        let rig = try await rig()
        defer { rig.close() }
        let ribbon = RibbonPaneView(frame: NSRect(x: 0, y: 0, width: 400, height: 400))
        ribbon.model = rig.controller.left.model
        ribbon.reload()
        let fits = CGFloat(rig.controller.left.model.rows.count) * CGFloat(RibbonRules.tileWidth)
        let bar = NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy)
        for (width, extra) in [(fits, 0), (fits - 1, bar), (fits, 0), (fits + 1, 0)] {
            ribbon.setFrameSize(NSSize(width: width, height: 400))
            ribbon.layout()
            #expect(ribbon.scroll.frame.height == CGFloat(RibbonRules.stripHeight) + extra, "width \(width)")
            #expect(ribbon.preview.frame.height + ribbon.scroll.frame.height == 400)
        }
        ribbon.releasePictures()
    }

    @Test func theFullScreenRibbonGrowsForItsScrollBar() async throws {
        let restore = offscreenFullScreen()
        defer { restore() }
        let rig = try await rig(pictures: 14)
        defer { rig.close() }
        let pane = rig.controller.left
        pane.toggleRibbonHere()
        rig.controller.ribbonFullScreenCommand(nil)
        let full = try #require(pane.ribbonFullScreen)
        let view = full.content
        view.layoutSubtreeIfNeeded()
        for style in [NSScroller.Style.legacy, .overlay] {
            try expectTilesClearOfTheBar(view.scroll, view.strip, style)
        }
        #expect(view.ribbonBand.frame.height == view.scroll.frame.height && view.ribbonBand.frame.maxY == 800)
        #expect(view.zoomBand.frame.minY == view.ribbonBand.frame.minY && view.zoomBand.frame.height == view.ribbonBand.frame.height,
                "the zoom group lines up with the ribbon")
        full.close()
        ScreenGuard.expectNothingOnScreen()
    }

    // MARK: SC-004: 1,000 pictures

    @Test func aThousandPicturesStayResponsive() async throws {
        let rig = try await rig(pictures: 1_000, files: ["notes.txt"])
        defer { rig.close() }
        let pane = rig.controller.left
        await rig.wait(20) { pane.model.rows.count >= 1_002 }
        #expect(pane.model.rows.count >= 1_002)
        RibbonImageLoader.shared.clearCache()
        let clock = ContinuousClock()
        let start = clock.now
        pane.toggleRibbonHere()
        let strip = pane.ribbon.strip
        strip.display()
        // Scroll through the whole ribbon: End, then a page at a time back to the start.
        for target in stride(from: pane.model.rows.count - 1, through: 0, by: -strip.page) {
            pane.model.moveCursor(to: target)
            strip.display()
        }
        let elapsed = clock.now - start
        #expect(elapsed < .seconds(2), "toggle and scroll on the main thread took \(elapsed)")
        // Only the tiles in view ask for pictures; those that left the view were cancelled.
        #expect(strip.pendingCount <= strip.visibleTiles.count)
        #expect(RibbonImageLoader.shared.runningJobs <= strip.visibleTiles.count + 2)
        ScreenGuard.expectNothingOnScreen()
    }

    // MARK: 038: tooltips

    @Test func everyRibbonControlHasATooltip() async throws {
        let restore = offscreenFullScreen()
        defer { restore() }
        let rig = try await rig()
        defer { rig.close() }
        let pane = rig.controller.left
        pane.toggleRibbonHere()
        #expect(TooltipAudit.checked(in: pane.ribbon) >= 3, "preview, ⤢, ribbon")
        #expect(TooltipAudit.missing(in: rig.window.contentView).isEmpty, "\(TooltipAudit.missing(in: rig.window.contentView))")
        #expect(pane.ribbon.fullScreenButton.toolTip == "Show the picture on the whole screen ⌥⌘F")
        rig.controller.ribbonFullScreenCommand(nil)
        let full = try #require(pane.ribbonFullScreen)
        #expect(TooltipAudit.checked(in: full.content) >= 8)
        #expect(TooltipAudit.missing(in: full.content).isEmpty, "\(TooltipAudit.missing(in: full.content))")
        #expect(full.content.exitButton.toolTip == "Leave full screen and go back to the pane Esc")
        #expect(full.content.nextButton.toolTip == "Show the next item →")
        full.close()
        ScreenGuard.expectNothingOnScreen()
    }
}
