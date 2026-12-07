import AppKit
@testable import BrowserCore
@testable import FileManagerApp
import Testing

// 034 T007: dragging favourite chips, offscreen. The bar's tracking loop is not run: the tests build mouse, key and
// app events with NSEvent's factory methods and pass them straight to `beginPress` / `trackPress` (never posted to
// the window or the app). Favourites live in the rig's state folder.

@Suite("Favourite chip drag", .serialized) @MainActor
struct FavoriteChipDragTests {
    init() { TestApp.start() }

    static let names = ["Downloads", "dev", "smith", "wheel", "school"]

    // MARK: Helpers

    /// A window with five favourites (real folders in the rig's temporary folder).
    func rig(names: [String] = names) throws -> (AppRig, FavoritesBarView) {
        let rig = try AppRig()
        for name in names {
            let url = rig.folder.appending(path: name, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            rig.controller.favorites.add(url)
        }
        let bar = try #require(SheetDriver.views(FavoritesBarView.self, in: rig.window.contentView).first)
        rig.window.contentView?.layoutSubtreeIfNeeded()
        bar.layoutSubtreeIfNeeded()
        return (rig, bar)
    }

    func order(_ rig: AppRig) -> [String] { rig.controller.favorites.items.map(\.name) }

    func savedOrder(_ rig: AppRig) -> [String]? {
        let store = FileSessionStore(folder: rig.state, fileName: FavoritesBook.fileName)
        return store.read().flatMap(FavoritesCodec.decode)?.items.map(\.name)
    }

    /// A mouse event at a point in the bar's coordinates.
    func mouse(_ type: NSEvent.EventType, _ bar: FavoritesBarView, _ x: CGFloat, _ y: CGFloat,
               flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
        let point = bar.convert(NSPoint(x: x, y: y), to: nil)
        return try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: flags, timestamp: 0,
                                               windowNumber: bar.window?.windowNumber ?? 0, context: nil,
                                               eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1))
    }

    func escape() throws -> NSEvent {
        try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                                      context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                                      isARepeat: false, keyCode: 53))
    }

    func deactivated() throws -> NSEvent {
        try #require(NSEvent.otherEvent(with: .appKitDefined, location: .zero, modifierFlags: [], timestamp: 0,
                                        windowNumber: 0, context: nil,
                                        subtype: NSEvent.EventSubtype.applicationDeactivated.rawValue, data1: 0, data2: 0))
    }

    /// Presses chip `index` at its centre and drags the pointer to the given x positions (bar coordinates).
    func drag(_ bar: FavoritesBarView, chip index: Int, through xs: [CGFloat], y: CGFloat? = nil) throws {
        let frame = bar.chipFrames[index]
        #expect(bar.beginPress(onChipAt: index, event: try mouse(.leftMouseDown, bar, frame.midX, frame.midY)))
        for x in xs { #expect(bar.trackPress(try mouse(.leftMouseDragged, bar, x, y ?? frame.midY))) }
    }

    func release(_ bar: FavoritesBarView, at x: CGFloat, y: CGFloat? = nil, flags: NSEvent.ModifierFlags = []) throws {
        let midY = bar.chipFrames.first?.midY ?? 16
        #expect(!bar.trackPress(try mouse(.leftMouseUp, bar, x, y ?? midY, flags: flags)))
        #expect(bar.dragState == nil)
    }

    func menuItems(_ menu: NSMenu) -> [String] { menu.items.filter { $0.action != nil }.map(\.title) }

    // MARK: US1 drag

    @Test func draggingAChipReordersSavesOnceAndAnnounces() throws {
        let (rig, bar) = try rig()
        defer { rig.close() }
        #expect(bar.visibleChipCount == 5)
        let writes = rig.controller.favorites.writeCount
        let home = bar.chipFrames
        // "school" (last) dragged left to just past the centre of "smith" (index 2).
        let start = home[4].midX
        let shift = home[2].midX - home[4].minX - 1 // its left edge just before smith's centre
        try drag(bar, chip: 4, through: [start - 3, start - 10, start + shift])
        #expect(bar.dragState?.isDragging == true)
        #expect(bar.dragState?.target == 2)
        try release(bar, at: start + shift)
        #expect(order(rig) == ["Downloads", "dev", "school", "smith", "wheel"])
        #expect(rig.controller.favorites.writeCount == writes + 1)
        #expect(savedOrder(rig) == order(rig))
        #expect(rig.controller.left.lastAnnouncement == "“school” moved to position 3 of 5")
        // The bar and the ★▾ menu follow.
        rig.window.contentView?.layoutSubtreeIfNeeded()
        #expect(bar.items.map(\.name) == order(rig))
        #expect(bar.chipFrames.map(\.minX) == bar.chipFrames.map(\.minX).sorted())
        let menu = rig.controller.left.favoritesMenu()
        #expect(Array(menuItems(menu).prefix(5)) == order(rig))
    }

    @Test func theOthersSlideAsideWhileDragging() throws {
        let (rig, bar) = try rig()
        defer { rig.close() }
        let home = bar.chipFrames
        // "Downloads" (first) dragged right past dev's centre: dev slides to the start, a gap opens after it.
        let start = home[0].midX
        let x = start + (home[1].midX - home[0].maxX) + 1
        try drag(bar, chip: 0, through: [x])
        let gap = CGFloat(FavoritesBarLayout.gap)
        var frames = bar.chipFrames
        #expect(bar.dragState?.target == 1)
        #expect(frames[1].minX == home[0].minX)                       // dev took the first place
        #expect(frames[0].minX == home[0].minX + (x - start))         // Downloads follows the pointer
        #expect(frames[2].minX == home[2].minX)                       // the rest stay
        #expect(frames[0].minY == home[0].minY)                       // horizontally only
        // Far right: clamped to the last chip's right edge; everyone slides left.
        #expect(bar.trackPress(try mouse(.leftMouseDragged, bar, 5000, home[0].midY + 6)))
        frames = bar.chipFrames
        #expect(frames[0].maxX == home[4].maxX)
        #expect(frames[1].minX == home[0].minX)
        #expect(frames[4].minX == frames[3].maxX + gap)
        #expect(bar.dragState?.target == 4)
        // Esc: everything goes back, nothing saved.
        let writes = rig.controller.favorites.writeCount
        #expect(!bar.trackPress(try escape()))
        #expect(bar.dragState == nil)
        #expect(bar.chipFrames == home)
        #expect(order(rig) == Self.names)
        #expect(rig.controller.favorites.writeCount == writes)
    }

    @Test func droppingAtTheStartPlaceChangesNothing() throws {
        let (rig, bar) = try rig()
        defer { rig.close() }
        let writes = rig.controller.favorites.writeCount
        let home = bar.chipFrames
        try drag(bar, chip: 2, through: [home[2].midX + 20, home[2].midX + 2])
        #expect(bar.dragState?.isDragging == true)
        var clicks = 0
        bar.onChip = { _, _ in clicks += 1 }
        try release(bar, at: home[2].midX + 2)
        #expect(clicks == 0) // a drag never clicks, even released on its own chip
        #expect(order(rig) == Self.names)
        #expect(rig.controller.favorites.writeCount == writes)
        #expect(bar.chipFrames == home)
    }

    @Test func theCurrentAndAnUnavailableChipDrag() async throws {
        let (rig, bar) = try rig(names: ["a", "b"])
        defer { rig.close() }
        // The panes' folder (current, highlighted) and a folder that isn't there (dimmed).
        let pane = rig.controller.left
        pane.model.refresh()
        await rig.wait { pane.model.folder != nil }
        pane.activate()
        rig.controller.favorites.add(try #require(pane.model.folder))
        rig.controller.favorites.add(rig.folder.appending(path: "gone", directoryHint: .isDirectory))
        rig.window.contentView?.layoutSubtreeIfNeeded()
        #expect(bar.items[2].current)
        #expect(!bar.items[3].status.isAvailable)
        var home = bar.chipFrames
        try drag(bar, chip: 2, through: [home[2].midX - 10, -200])
        try release(bar, at: -200)
        #expect(bar.items.map(\.name) == ["start", "a", "b", "gone"])
        #expect(bar.items[0].current)
        rig.window.contentView?.layoutSubtreeIfNeeded()
        home = bar.chipFrames
        try drag(bar, chip: 3, through: [home[3].midX - 10, home[1].minX])
        try release(bar, at: home[1].minX)
        #expect(order(rig) == ["start", "gone", "a", "b"])
        #expect(bar.items[1].status.isAvailable == false)
        #expect(savedOrder(rig) == order(rig))
    }

    // MARK: US2 clicks stay clicks

    @Test func aShortPressIsStillAClickWithItsModifiers() throws {
        let (rig, bar) = try rig()
        defer { rig.close() }
        let writes = rig.controller.favorites.writeCount
        var clicks: [(String, ChipClick)] = []
        bar.onChip = { clicks.append(($0, $1)) }
        let frame = bar.chipFrames[1]
        let cases: [(NSEvent.ModifierFlags, NSEvent.ModifierFlags, ChipClick)] = [
            ([], [], .focused), ([.option], [], .otherPane), ([], [.command], .newTab), ([.option], [.command], .otherPane),
        ]
        for (down, up, expected) in cases {
            #expect(bar.beginPress(onChipAt: 1, event: try mouse(.leftMouseDown, bar, frame.midX, frame.midY, flags: down)))
            // A wobble under the threshold: 4 pt sideways, more vertically.
            #expect(bar.trackPress(try mouse(.leftMouseDragged, bar, frame.midX + 4, frame.midY + 6)))
            #expect(bar.dragState?.isDragging == false)
            try release(bar, at: frame.midX + 4, y: frame.midY + 6, flags: up)
            #expect(clicks.last?.0 == bar.items[1].path)
            #expect(clicks.last?.1 == expected)
        }
        #expect(clicks.count == cases.count)
        #expect(order(rig) == Self.names)
        #expect(rig.controller.favorites.writeCount == writes)
    }

    @Test func releasedOffTheChipWithoutADragDoesNothing() throws {
        let (rig, bar) = try rig()
        defer { rig.close() }
        var clicks = 0
        bar.onChip = { _, _ in clicks += 1 }
        let frame = bar.chipFrames[0]
        #expect(bar.beginPress(onChipAt: 0, event: try mouse(.leftMouseDown, bar, frame.midX, frame.midY)))
        #expect(bar.trackPress(try mouse(.leftMouseDragged, bar, frame.midX + 2, frame.maxY + 20)))
        try release(bar, at: frame.midX + 2, y: frame.maxY + 20)
        #expect(clicks == 0)
        #expect(order(rig) == Self.names)
    }

    @Test func oneChipOnlyClicks() throws {
        let (rig, bar) = try rig(names: ["only"])
        defer { rig.close() }
        var clicks = 0
        bar.onChip = { _, _ in clicks += 1 }
        let frame = bar.chipFrames[0]
        #expect(bar.beginPress(onChipAt: 0, event: try mouse(.leftMouseDown, bar, frame.midX, frame.midY)))
        #expect(bar.trackPress(try mouse(.leftMouseDragged, bar, frame.midX + 15, frame.midY)))
        #expect(bar.dragState?.isDragging == false)
        try release(bar, at: frame.midX + 15)
        #expect(clicks == 1)
    }

    // MARK: US3 cancel

    @Test func farAboveOrBelowTheBarOrLosingFocusCancels() throws {
        let (rig, bar) = try rig()
        defer { rig.close() }
        let writes = rig.controller.favorites.writeCount
        let home = bar.chipFrames
        let height = bar.bounds.height
        // Far below (into the list): the preview goes back to the original order; release there cancels.
        try drag(bar, chip: 0, through: [home[3].midX])
        #expect(bar.dragState?.target == 3)
        #expect(bar.trackPress(try mouse(.leftMouseDragged, bar, home[3].midX, 2 * height + 1)))
        #expect(bar.dragState?.isOutside == true)
        #expect(Array(bar.chipFrames.dropFirst()) == Array(home.dropFirst()))
        // Back in: the drag resumes.
        #expect(bar.trackPress(try mouse(.leftMouseDragged, bar, home[3].midX, home[0].midY)))
        #expect(bar.dragState?.target == 3)
        try release(bar, at: home[3].midX, y: 2 * height + 1)
        #expect(bar.chipFrames == home)
        // Far above.
        try drag(bar, chip: 1, through: [home[4].midX])
        try release(bar, at: home[4].midX, y: -height - 1)
        // The app losing focus.
        try drag(bar, chip: 2, through: [home[0].midX])
        #expect(!bar.trackPress(try deactivated()))
        #expect(bar.dragState == nil)
        #expect(bar.chipFrames == home)
        #expect(order(rig) == Self.names) // nothing moved, nothing removed
        #expect(rig.controller.favorites.writeCount == writes)
    }

    @Test func aListChangeDuringADragCancelsIt() throws {
        let (rig, bar) = try rig()
        defer { rig.close() }
        let home = bar.chipFrames
        try drag(bar, chip: 0, through: [home[2].midX])
        let extra = rig.folder.appending(path: "extra", directoryHint: .isDirectory)
        rig.controller.favorites.add(extra)
        #expect(bar.dragState == nil)
        #expect(!bar.trackPress(try mouse(.leftMouseUp, bar, home[2].midX, home[0].midY)))
        #expect(order(rig) == Self.names + ["extra"])
    }

    // MARK: Overflow, other windows, the menu items

    @Test func overflowDragsOnlyAmongTheVisibleChips() throws {
        let window = OffscreenWindow(size: NSSize(width: 360, height: 100))
        let bar = FavoritesBarView(frame: NSRect(x: 0, y: 0, width: 360, height: FavoritesBarView.height))
        window.contentView?.addSubview(bar)
        let names = ["alpha-folder", "beta-folder", "gamma-folder", "delta-folder", "epsilon-folder", "zeta-folder"]
        bar.update(items: names.map { ChipItem(path: "/x/" + $0, name: $0, current: false, status: .available) })
        bar.layoutSubtreeIfNeeded()
        let visible = bar.visibleChipCount
        #expect(visible >= 2 && visible < names.count)
        var moves: [(String, Int)] = []
        bar.onMoveChip = { moves.append(($0, $1)) }
        let home = bar.chipFrames
        // The first chip dragged to the far right lands at the last *visible* place, never among the hidden ones.
        try drag(bar, chip: 0, through: [5000])
        #expect(bar.chipFrames[0].maxX == home[visible - 1].maxX)
        try release(bar, at: 5000)
        #expect(moves.count == 1 && moves[0].0 == "/x/alpha-folder" && moves[0].1 == visible - 1)
        // In the list, the hidden favourites keep their order after the visible ones.
        var list = FavoriteList(names.map { Favorite(path: "/x/" + $0) })
        #expect(list.move(path: moves[0].0, to: moves[0].1) == true)
        #expect(Array(list.items.map(\.path).suffix(names.count - visible)) == Array(names.suffix(names.count - visible)).map { "/x/" + $0 })
        // A hidden chip can't be pressed.
        let event = try mouse(.leftMouseDown, bar, 10, 10)
        #expect(!bar.beginPress(onChipAt: visible, event: event))
    }

    @Test func anotherWindowSharingTheBookShowsTheNewOrder() throws {
        let (rig, bar) = try rig()
        defer { rig.close() }
        let otherWindow = OffscreenWindow()
        let pane = PaneSession(tabs: [TabSession(folder: rig.start.path)], activeIndex: 0, home: rig.start)
        let other = MainWindowController(session: SessionState(left: pane, right: pane),
                                         saver: SessionSaver(store: FileSessionStore(folder: rig.state), enabled: false),
                                         favorites: rig.controller.favorites, connections: rig.connections,
                                         window: otherWindow)
        other.shell.sendOverride = { _ in }
        defer { other.shell.stop() }
        let otherBar = try #require(SheetDriver.views(FavoritesBarView.self, in: otherWindow.contentView).first)
        let home = bar.chipFrames
        try drag(bar, chip: 1, through: [home[1].midX + 10, 5000])
        try release(bar, at: 5000)
        #expect(otherBar.items.map(\.name) == ["Downloads", "smith", "wheel", "school", "dev"])
        #expect(Array(menuItems(other.left.favoritesMenu()).prefix(5)) == otherBar.items.map(\.name))
    }

    @Test func moveLeftAndRightStillWorkAndAnnounce() throws {
        let (rig, _) = try rig()
        defer { rig.close() }
        let pane = rig.controller.left
        func fire(_ title: String, on name: String, enabled: Bool = true) throws {
            let path = try #require(rig.controller.favorites.items.first { $0.name == name }?.path)
            let menu = try #require(pane.chipMenu(for: path))
            let item = try #require(menu.items.first { $0.title == title })
            #expect(item.isEnabled == enabled)
            _ = (item.target as? NSObject)?.perform(item.action, with: item)
        }
        try fire(FavoriteText.moveRight, on: "dev")
        #expect(order(rig) == ["Downloads", "smith", "dev", "wheel", "school"])
        #expect(pane.lastAnnouncement == "“dev” moved to position 3 of 5")
        try fire(FavoriteText.moveLeft, on: "Downloads", enabled: false) // dimmed at the start: nothing happens
        #expect(order(rig) == ["Downloads", "smith", "dev", "wheel", "school"])
        try fire(FavoriteText.moveLeft, on: "school")
        #expect(order(rig) == ["Downloads", "smith", "dev", "school", "wheel"])
        #expect(savedOrder(rig) == order(rig))
    }
}
