import AppKit
@testable import BrowserCore
import Testing
@testable import FileManagerApp

// 037 T008: the address row's pane commands (no eye since FR-H01), Show Hidden Files per tab, the favourites bar without its hint and the
// title bar's Settings gear, offscreen (spec SC-001 – SC-005). Buttons are pressed in-process (`SheetDriver.press`).

@Suite("Pane commands", .serialized) @MainActor
struct PaneCommandsAppTests {
    init() { TestApp.start() }

    func rig(session: SessionState? = nil) async throws -> AppRig {
        let rig = try AppRig(files: [".secret", "a.txt", "b.txt"], session: session)
        for pane in [rig.controller.left, rig.controller.right] {
            pane.model.refresh()
            await rig.wait { pane.model.rows.contains { $0.entry?.name == "a.txt" } }
        }
        rig.controller.left.activate()
        return rig
    }

    func names(_ pane: PaneViewController) -> [String] { pane.model.rows.compactMap { $0.entry?.name } }

    func hiddenMenuItem() throws -> NSMenuItem {
        try #require(allItems(MainMenu.make()).map(\.item).first { $0.action == #selector(WindowCommands.toggleHiddenFiles(_:)) })
    }

    // MARK: 041: the icon colour follows the state

    /// 041 SC-001, SC-002: real clicks (`performClick`, the cell's own state change) and the app's sets keep each
    /// toggle's icon blue when on and grey when off.
    @Test func clickedTogglesRecolourTheirIcons() async throws {
        let rig = try await rig()
        defer { rig.close() }
        let pane = rig.controller.left
        let bar = pane.pathBar
        func blue(_ button: PaneCommandButton) -> Bool { button.contentTintColor == .controlAccentColor }
        func expectColour(_ button: PaneCommandButton, on: Bool, _ when: String) {
            #expect(button.isOn == on && blue(button) == on, "\(when): on \(button.isOn), blue \(blue(button))")
        }
        // SC-001: on by the menu / key, then clicked off.
        pane.toggleRibbonHere()
        expectColour(bar.ribbonButton, on: true, "ribbon on by the menu")
        bar.ribbonButton.performClick(nil)
        #expect(!pane.showsRibbon && !pane.tabs.active.showsRibbon)
        expectColour(bar.ribbonButton, on: false, "ribbon clicked off")
        // SC-002: each toggle clicked on and off.
        for (button, isOn) in [(bar.ribbonButton, { pane.tabs.active.showsRibbon }),
                               (bar.treeButton, { pane.tabs.active.showsTree }),
                               (bar.thumbnailsButton, { pane.tabs.active.showsThumbnails })] {
            button.performClick(nil)
            #expect(isOn())
            expectColour(button, on: true, "\(button.accessibilityLabel() ?? "") clicked on")
            button.performClick(nil)
            #expect(!isOn())
            expectColour(button, on: false, "\(button.accessibilityLabel() ?? "") clicked off")
        }
        // A click on the ribbon while the tree is on: tree off (grey), ribbon on (blue).
        bar.treeButton.performClick(nil)
        bar.ribbonButton.performClick(nil)
        expectColour(bar.treeButton, on: false, "tree after the ribbon")
        expectColour(bar.ribbonButton, on: true, "ribbon over the tree")
        ScreenGuard.expectNothingOnScreen()
    }

    // MARK: SC-001, SC-002

    @Test func eachPanesButtonsShowAndChangeOnlyItsTab() async throws {
        let rig = try await rig()
        defer { rig.close() }
        let (left, right) = (rig.controller.left, rig.controller.right)
        let focus = rig.window.firstResponder
        #expect(left.isActive && !right.isActive)
        for pane in [left, right] {
            #expect(pane.pathBar.accessibilityChildren()?.count == 6, "field, thumbnails, tree, ribbon (039), ⓘ, ☆: no eye (FR-H01)")
            #expect(pane.pathBar.thumbnailsButton.toolTip == "Show Thumbnails ⌃⇧⌘T")
            #expect(pane.pathBar.thumbnailsButton.accessibilityLabel() == "Show Thumbnails")
            #expect(pane.pathBar.thumbnailsButton.refusesFirstResponder && pane.pathBar.thumbnailsButton.isEnabled)
            #expect(pane.pathBar.treeButton.refusesFirstResponder && !pane.pathBar.treeButton.acceptsFirstResponder)
            #expect(pane.pathBar.treeButton.toolTip == "Show as Tree ⌃⇧⌘L")
            #expect(pane.pathBar.infoButton.toolTip == "Get Info ⌘I")
        }

        // The inactive pane's menu command: that pane's tab only, the keyboard stays.
        right.toggleHiddenHere()
        #expect(right.tabs.active.showsHidden)
        #expect(!left.tabs.active.showsHidden)
        #expect(names(right).contains(".secret"))
        #expect(!names(left).contains(".secret"))
        #expect(rig.window.firstResponder === focus)
        #expect(left.isActive && !right.isActive)
        #expect(rig.controller.showHidden, "the last value used is the window's default")

        // The inactive pane's tree button likewise.
        SheetDriver.press(right.pathBar.treeButton)
        #expect(right.tabs.active.showsTree && !left.tabs.active.showsTree)
        #expect(right.pathBar.treeButton.state == .on && left.pathBar.treeButton.state == .off)
        #expect(rig.window.firstResponder === focus)
        SheetDriver.press(right.pathBar.treeButton)
        #expect(!right.tabs.active.showsTree)

        // FR-H03: the inactive pane's thumbnails button likewise.
        SheetDriver.press(right.pathBar.thumbnailsButton)
        #expect(right.tabs.active.showsThumbnails && !left.tabs.active.showsThumbnails)
        #expect(right.pathBar.thumbnailsButton.state == .on && left.pathBar.thumbnailsButton.state == .off)
        #expect(rig.window.firstResponder === focus)
        right.activate()
        rig.controller.toggleThumbnailsCommand(nil)
        #expect(!right.tabs.active.showsThumbnails && right.pathBar.thumbnailsButton.state == .off,
                "the button follows ⌃⇧⌘T")
        ScreenGuard.expectNothingOnScreen()
    }

    @Test func theWindowCommandActsOnTheActivePaneAndTheTickFollowsIt() async throws {
        let rig = try await rig()
        defer { rig.close() }
        let (left, right) = (rig.controller.left, rig.controller.right)
        let item = try hiddenMenuItem()
        #expect(rig.controller.validateMenuItem(item) && item.state == .off)
        rig.controller.toggleHiddenFiles(nil)
        #expect(left.tabs.active.showsHidden && !right.tabs.active.showsHidden)
        #expect(names(left).contains(".secret") && !names(right).contains(".secret"))
        #expect(rig.controller.validateMenuItem(item) && item.state == .on)
        right.activate()
        #expect(rig.controller.validateMenuItem(item) && item.state == .off, "the tick shows the active pane's tab")

        // Tabs: each shows its own value; a new tab starts with its source's.
        left.activate()
        let first = left.tabs.active.id
        rig.controller.newTab(nil)
        #expect(left.tabs.active.showsHidden)
        rig.controller.toggleHiddenFiles(nil)
        #expect(!left.tabs.active.showsHidden)
        #expect(!rig.controller.showHidden)
        left.tabs.select(first)
        #expect(left.tabs.active.showsHidden)
        await rig.wait { names(left).contains(".secret") }
        #expect(names(left).contains(".secret"))

        // The empty-space menu's item acts on its pane's tab.
        let menu = try #require(right.table.menuForRow?(-1))
        let hidden = try #require(menu.items.first { $0.title == "Show Hidden Files" })
        #expect(hidden.state == .off)
        let target = try #require(hidden.target as? NSObject)
        _ = target.perform(try #require(hidden.action), with: hidden)
        #expect(right.tabs.active.showsHidden)
        ScreenGuard.expectNothingOnScreen()
    }

    /// FR-005: the button follows ⌘I, which shows the folder's info on `..` too; off with no rows.
    @Test func getInfoFollowsTheMenuOnTheParentRow() async throws {
        let rig = try await rig()
        defer { rig.close() }
        let pane = rig.controller.left
        #expect(pane.model.rows.first?.entry == nil, "the first row is ..")
        pane.model.moveCursor(to: 0)
        #expect(pane.pathBar.infoButton.isEnabled, "the .. row: the folder's info, as the menu")
        let file = try #require(pane.model.rows.firstIndex { $0.entry?.name == "a.txt" })
        pane.model.moveCursor(to: file)
        #expect(pane.pathBar.infoButton.isEnabled)
        pane.model.moveCursor(to: 0)
        pane.model.selectAll()
        #expect(pane.pathBar.infoButton.isEnabled, "marked items count")
    }

    @Test func serverTabsShowTheButtonsWithTheTreeDimmed() async throws {
        let rig = try AppRig(files: ["a.txt"])
        defer { rig.close() }
        let pane = rig.controller.left
        pane.activate()
        await rig.serverTab(in: pane, entries: [AppRig.file("a.txt"), AppRig.file(".dot")])
        pane.renderCommands()
        let bar = pane.pathBar
        #expect(!bar.thumbnailsButton.isHidden && !bar.treeButton.isHidden && !bar.infoButton.isHidden)
        #expect(!bar.thumbnailsButton.isEnabled, "033: no thumbnails on a server tab")
        #expect(!bar.treeButton.isEnabled)
        #expect(bar.infoButton.toolTip == "Permissions and Info… ⌘I")
        #expect(bar.infoButton.accessibilityLabel() == "Permissions and Info…")
        SheetDriver.press(bar.treeButton)
        #expect(!pane.tabs.active.showsTree)
        pane.toggleHiddenHere()
        #expect(pane.tabs.active.showsHidden)
        await rig.wait { pane.model.rows.contains { $0.entry?.name == ".dot" } }
        #expect(pane.model.rows.contains { $0.entry?.name == ".dot" })
    }

    @Test func theConnectionsListHidesTheButtons() async throws {
        let rig = try await rig()
        defer { rig.close() }
        let pane = rig.controller.left
        _ = pane.tabs.showConnections()
        let bar = pane.pathBar
        #expect(bar.thumbnailsButton.isHidden && bar.treeButton.isHidden && bar.infoButton.isHidden)
        #expect(!rig.controller.validateMenuItem(try hiddenMenuItem()))
        rig.controller.toggleHiddenFiles(nil)
        #expect(!pane.tabs.active.showsHidden)
        // Back to a folder tab: shown again.
        rig.controller.closeTab(nil)
        #expect(!bar.treeButton.isHidden)
    }

    @Test func theFieldShrinksFirst() async throws {
        let rig = try await rig()
        defer { rig.close() }
        let bar = rig.controller.left.pathBar
        bar.frame = NSRect(x: 0, y: 0, width: 600, height: PathBarView.height)
        bar.layoutSubtreeIfNeeded()
        let buttons = [bar.thumbnailsButton, bar.treeButton, bar.infoButton]
        #expect(buttons.map(\.frame.width) == [28, 28, 28])
        #expect(buttons.map(\.frame.height) == [24, 24, 24])
        #expect(bar.thumbnailsButton.frame.maxX <= bar.treeButton.frame.minX)
        #expect(bar.treeButton.frame.maxX <= bar.infoButton.frame.minX)
        bar.frame.size.width = 150
        bar.layoutSubtreeIfNeeded()
        #expect(buttons.map(\.frame.width) == [28, 28, 28])
        #expect(bar.thumbnailsButton.frame.minX > 0)
    }

    // MARK: SC-003

    @Test func theSessionKeepsEachTabsValue() async throws {
        let rig = try await rig()
        defer { rig.close() }
        rig.controller.right.toggleHiddenHere()
        let saved = rig.controller.sessionSnapshot()
        #expect(saved.right.tabs.map(\.hidden) == [true])
        #expect(saved.left.tabs.map(\.hidden) == [false])
        #expect(saved.showHidden)

        let again = try await self.rig(session: saved)
        defer { again.close() }
        #expect(again.controller.right.tabs.active.showsHidden)
        #expect(!again.controller.left.tabs.active.showsHidden)
        await again.wait { names(again.controller.right).contains(".secret") }
        #expect(names(again.controller.right).contains(".secret"))
        #expect(!names(again.controller.left).contains(".secret"))
    }

    @Test func anOldSessionGivesEveryTabTheWindowValue() async throws {
        let base = try AppRig(files: ["a.txt", ".dot"])
        defer { base.close() }
        let json = """
        {"version":1,"showHidden":true,
         "left":{"activeTab":0,"tabs":[{"folder":"\(base.start.path)"}]},
         "right":{"activeTab":0,"tabs":[{"folder":"\(base.start.path)"}]}}
        """
        let decoded = SessionCodec.decode(Data(json.utf8), home: base.start)
        let session = try #require(decoded)
        let rig = try await rig(session: session)
        defer { rig.close() }
        #expect(rig.controller.left.tabs.active.showsHidden && rig.controller.right.tabs.active.showsHidden)
        #expect(names(rig.controller.left).contains(".dot"))
    }

    // MARK: SC-005

    @Test func theFavoritesBarHasNoHintWithChips() throws {
        let window = OffscreenWindow(size: NSSize(width: 900, height: 100))
        let bar = FavoritesBarView(frame: NSRect(x: 0, y: 0, width: 900, height: FavoritesBarView.height))
        window.contentView?.addSubview(bar)
        bar.update(items: [])
        bar.layoutSubtreeIfNeeded()
        let empty = bar.accessibilityChildren()?.compactMap { $0 as? NSTextField } ?? []
        #expect(empty.map(\.stringValue) == [FavoriteText.barEmptyHint], "the empty bar keeps its hint")
        bar.update(items: [ChipItem(path: "/x/a", name: "a", current: false, status: .available)])
        bar.layoutSubtreeIfNeeded()
        let hints = bar.accessibilityChildren()?.compactMap { $0 as? NSTextField } ?? []
        #expect(hints.isEmpty)
        #expect(bar.visibleChipCount == 1)
        #expect(!bar.subviews.contains { ($0 as? NSTextField)?.isHidden == false })
    }

    // MARK: SC-004

    @Test func theTitleBarGearOpensSettings() async throws {
        let rig = try AppRig()
        defer { rig.close() }
        let accessory = rig.controller.settingsAccessory
        #expect(rig.window.titlebarAccessoryViewControllers.contains { $0 === accessory })
        #expect(accessory.layoutAttribute == .trailing)
        let gear = try #require(rig.controller.settingsButton)
        #expect(gear.action == #selector(AppDelegate.showSettings(_:)))
        #expect(gear.target == nil, "up the responder chain to the app delegate, as ⌘, does")
        #expect(!gear.isBordered && gear.refusesFirstResponder)
        #expect(gear.toolTip == "Settings… ⌘,")
        #expect(gear.accessibilityLabel() == "Settings…")
        #expect(AppDelegate.instancesRespond(to: #selector(AppDelegate.showSettings(_:))))
        ScreenGuard.expectNothingOnScreen()
    }
}
