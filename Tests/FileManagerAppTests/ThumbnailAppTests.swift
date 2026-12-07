import AppKit
@testable import BrowserCore
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import FileManagerApp

// 033 T015: Show Thumbnails in the app, offscreen (spec SC-002): the three menus' wiring and enablement on local,
// server and Connections tabs, the row height of the shown tab, tab switching and moving, the session round trip,
// the second line for a generated PNG and PDF, the dataless rule, the tab's label and mark.

@Suite("Show Thumbnails", .serialized) @MainActor
struct ThumbnailAppTests {
    init() { TestApp.start() }

    // MARK: Helpers

    func localRig(_ files: [String] = ["a.txt"]) async throws -> AppRig {
        let rig = try AppRig(files: files)
        let pane = rig.controller.left
        pane.model.refresh()
        await rig.wait { !pane.model.rows.isEmpty }
        pane.activate()
        return rig
    }

    func viewItem() throws -> NSMenuItem {
        let bar = MainMenu.make()
        let item = bar.items.compactMap(\.submenu).flatMap(\.items)
            .first { $0.action == #selector(WindowCommands.toggleThumbnailsCommand(_:)) }
        return try #require(item)
    }

    /// The View item as the window validates it now.
    func validatedViewItem(_ rig: AppRig) throws -> (enabled: Bool, item: NSMenuItem) {
        let item = try viewItem()
        return (rig.controller.validateMenuItem(item), item)
    }

    func tabItem(_ pane: PaneViewController, _ id: TabID? = nil) throws -> (menu: NSMenu, item: NSMenuItem) {
        let menu = try #require(pane.tabBar.menuForTab?(id ?? pane.tabs.active.id))
        let item = try #require(menu.items.first { $0.identifier?.rawValue == "tab.showThumbnails" })
        return (menu, item)
    }

    func fire(_ item: NSMenuItem) {
        guard let action = item.action, let target = item.target as? NSObject else {
            Issue.record("“\(item.title)” has no target")
            return
        }
        _ = target.perform(action, with: item)
    }

    func tabItemView(_ pane: PaneViewController, _ id: TabID) -> TabItemView? {
        SheetDriver.views(TabItemView.self, in: pane.tabBar).first { $0.tab.id == id }
    }

    // MARK: Menus

    @Test func theViewItemFollowsShowHiddenFilesWithItsKey() throws {
        let item = try viewItem()
        let menu = try #require(item.menu)
        let index = menu.index(of: item)
        #expect(menu.items[index - 1].action == #selector(WindowCommands.toggleHiddenFiles(_:)))
        #expect(item.title == "Show Thumbnails")
        #expect(item.keyEquivalent == "t")
        #expect(item.keyEquivalentModifierMask == [.command, .shift, .control])
        // ⌃⌘T stays Add to Favorites (research R1).
        let favorite = allItems(MainMenu.make()).map(\.item)
            .first { $0.action == #selector(FavoriteCommands.toggleFavoriteCommand(_:)) }
        #expect(favorite?.keyEquivalentModifierMask == [.command, .control])
    }

    @Test func togglingChangesTheShownTabsRowHeight() async throws {
        let rig = try await localRig()
        defer { rig.close() }
        let pane = rig.controller.left
        #expect(pane.table.rowHeight == 20)
        var (enabled, item) = try validatedViewItem(rig)
        #expect(enabled)
        #expect(item.state == .off)
        rig.controller.toggleThumbnailsCommand(nil)
        #expect(pane.tabs.active.showsThumbnails)
        #expect(pane.table.rowHeight == 48)
        #expect(pane.showsThumbnails)
        (enabled, item) = try validatedViewItem(rig)
        #expect(enabled && item.state == .on)
        // The tab's mark and label (FR-014).
        let tab = try #require(tabItemView(pane, pane.tabs.active.id))
        #expect(!tab.thumbnailMark.isHidden)
        #expect(tab.thumbnailMark.toolTip == "Thumbnails shown")
        #expect(tab.accessibilityLabel()?.hasSuffix(", thumbnails shown") == true)
        // The other pane is untouched.
        #expect(rig.controller.right.table.rowHeight == 20)
        rig.controller.toggleThumbnailsCommand(nil)
        #expect(pane.table.rowHeight == 20)
        #expect(tab.thumbnailMark.isHidden)
        ScreenGuard.expectNothingOnScreen()
    }

    @Test func theTabMenuItemFollowsPinTabAndActsOnItsTab() async throws {
        let rig = try await localRig()
        defer { rig.close() }
        let pane = rig.controller.left
        let first = pane.tabs.active.id
        pane.tabs.newTab()
        let (menu, item) = try tabItem(pane, first)
        let index = menu.index(of: item)
        #expect(menu.items[index - 1].title == TabText.pinLabel(pinned: false))
        #expect(item.isEnabled && item.state == .off)
        #expect(item.keyEquivalent == "t" && item.keyEquivalentModifierMask == [.command, .shift, .control])
        fire(item)
        #expect(pane.tabs.list.tab(first)?.showsThumbnails == true)
        #expect(!pane.tabs.active.showsThumbnails, "the shown tab is another one")
        #expect(pane.table.rowHeight == 20)
        #expect(try tabItem(pane, first).item.state == .on)
        // Showing it applies it.
        pane.tabs.select(first)
        #expect(pane.table.rowHeight == 48)
    }

    @Test func theEmptySpaceMenuEndsWithTheViewGroup() async throws {
        let rig = try await localRig()
        defer { rig.close() }
        let pane = rig.controller.left
        let menu = try #require(pane.table.menuForRow?(-1))
        // 035: Show as Tree ends the group, after these two.
        let items = menu.items.filter { !$0.isSeparatorItem }.dropLast()
        let hidden = try #require(items.dropLast().last)
        let thumbnails = try #require(items.last)
        #expect(hidden.title == "Show Hidden Files" && hidden.state == .off)
        #expect(thumbnails.title == "Show Thumbnails" && thumbnails.state == .off && thumbnails.isEnabled)
        #expect(thumbnails.keyEquivalentModifierMask == [.command, .shift, .control])
        fire(thumbnails)
        #expect(pane.table.rowHeight == 48)
        let again = try #require(pane.table.menuForRow?(-1)?.items.dropLast().last)
        #expect(again.state == .on)
        fire(hidden)
        #expect(pane.model.showHidden, "the window's Show Hidden Files")
        rig.controller.toggleHiddenFiles(nil)
    }

    @Test func serverTabsDimTheItemsAndKeepNormalRows() async throws {
        let rig = try AppRig(files: ["a.txt"])
        defer { rig.close() }
        let pane = rig.controller.left
        pane.activate()
        await rig.serverTab(in: pane, entries: [AppRig.file("a.png"), AppRig.folder("docs")])
        #expect(pane.model.showsRemote)
        let (enabled, viewItem) = try validatedViewItem(rig)
        #expect(!enabled && viewItem.state == .off)
        #expect(viewItem.toolTip == "Not on server tabs")
        rig.controller.toggleThumbnailsCommand(nil)
        #expect(!pane.tabs.active.showsThumbnails)
        #expect(pane.table.rowHeight == 20)
        let tab = try tabItem(pane).item
        #expect(!tab.isEnabled && tab.toolTip == "Not on server tabs")
        let empty = try #require(pane.table.menuForRow?(-1))
        let item = try #require(empty.items.first { $0.identifier == ServerMenuBuilder.identifier(.showThumbnails) })
        #expect(!item.isEnabled && item.toolTip == "Not on server tabs")
        let index = empty.index(of: item)
        #expect(empty.items[index - 1].identifier == ServerMenuBuilder.identifier(.showHiddenFiles))
        #expect(Responders.handler(for: item, in: rig.window) != nil)
    }

    @Test func theConnectionsTabDimsTheItems() async throws {
        let rig = try await localRig()
        defer { rig.close() }
        let pane = rig.controller.left
        _ = pane.tabs.showConnections()
        #expect(pane.tabs.active.isConnections)
        let (enabled, _) = try validatedViewItem(rig)
        #expect(!enabled)
        let item = try tabItem(pane).item
        #expect(!item.isEnabled && item.toolTip == "Not on the Connections tab")
        #expect(pane.table.rowHeight == 20)
    }

    // MARK: Tabs and session

    @Test func theStateFollowsTabSwitchingAndMoving() async throws {
        let rig = try await localRig()
        defer { rig.close() }
        let left = rig.controller.left
        let right = rig.controller.right
        let first = left.tabs.active.id
        rig.controller.toggleThumbnailsCommand(nil)
        left.tabs.newTab()
        #expect(!left.tabs.active.showsThumbnails, "a new tab starts off")
        #expect(left.table.rowHeight == 20)
        left.tabs.select(first)
        #expect(left.table.rowHeight == 48)
        // Move it to the other pane (Tab › Move Tab to Other Pane).
        rig.controller.moveTabToOtherPane(nil)
        #expect(left.table.rowHeight == 20)
        #expect(right.tabs.list.tab(first)?.showsThumbnails == true)
        right.tabs.select(first)
        #expect(right.table.rowHeight == 48)
        // Close and reopen keep it.
        right.tabs.close(first)
        #expect(right.table.rowHeight == 20)
        right.tabs.reopen()
        #expect(right.tabs.active.id == first)
        #expect(right.table.rowHeight == 48)
    }

    @Test func theSessionKeepsIt() async throws {
        let rig = try await localRig()
        defer { rig.close() }
        rig.controller.toggleThumbnailsCommand(nil)
        let snapshot = rig.controller.sessionSnapshot()
        #expect(snapshot.left.tabs.map(\.thumbnails) == [true])
        #expect(snapshot.right.tabs.map(\.thumbnails) == [false])
        // Through the file's form and back, then a relaunch.
        let home = FileManager.default.homeDirectoryForCurrentUser
        let decoded = try #require(SessionCodec.decode(SessionCodec.encode(snapshot), home: home))
        let again = try AppRig(files: ["a.txt"], session: decoded)
        defer { again.close() }
        let pane = again.controller.left
        await again.wait { !pane.model.rows.isEmpty }
        #expect(pane.tabs.active.showsThumbnails)
        #expect(pane.table.rowHeight == 48)
        #expect(again.controller.right.table.rowHeight == 20)
    }

    // MARK: The second line

    static func writePNG(_ url: URL, width: Int, height: Int) throws {
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.9, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try #require(context.makeImage())
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
    }

    static func writePDF(_ url: URL, pages: Int) throws {
        var box = CGRect(x: 0, y: 0, width: 200, height: 300)
        let context = try #require(CGContext(url as CFURL, mediaBox: &box, nil))
        for page in 0..<pages {
            context.beginPDFPage(nil)
            context.setFillColor(CGColor(gray: CGFloat(page) / CGFloat(max(pages, 1)), alpha: 1))
            context.fill(CGRect(x: 20, y: 20, width: 100, height: 100))
            context.endPDFPage()
        }
        context.closePDF()
    }

    @Test func theSecondLineForAGeneratedPNGAndPDF() async throws {
        let rig = try AppRig(files: ["notes.txt"])
        defer { rig.close() }
        try Self.writePNG(rig.start.appending(path: "picture.png"), width: 1206, height: 924)
        try Self.writePDF(rig.start.appending(path: "paper.pdf"), pages: 2)
        let pane = rig.controller.left
        pane.model.refresh()
        await rig.wait { pane.model.rows.count >= 3 }
        pane.activate()
        rig.controller.toggleThumbnailsCommand(nil)
        let name = try #require(pane.table.tableColumns.firstIndex { $0.identifier == ColumnID.name.identifier })
        func cell(_ file: String) throws -> EntryCellView {
            let row = try #require(pane.model.rows.firstIndex { $0.entry?.name == file })
            return try #require(pane.table.view(atColumn: name, row: row, makeIfNecessary: true) as? EntryCellView)
        }
        let png = try cell("picture.png")
        let pdf = try cell("paper.pdf")
        let text = try cell("notes.txt")
        #expect(png.identifier == EntryCells.thumbnailNameID)
        #expect(png.imageView?.frame.width == 40 || png.imageView?.image?.size.width == 40)
        await rig.wait(10) { png.detailField?.stringValue == "1,206 × 924" && pdf.detailField?.stringValue == "2 pages" }
        #expect(png.detailField?.stringValue == "1,206 × 924")
        #expect(pdf.detailField?.stringValue == "2 pages")
        #expect(png.accessibilityLabel()?.hasSuffix(", 1,206 × 924") == true)
        #expect(text.detailField?.stringValue == "")
        #expect(text.detailField?.isHidden == true, "a text file has one line, centred")
        #expect(text.imageView?.image?.size == NSSize(width: 40, height: 40), "its icon at the square's size")
        let key = ThumbnailKey(entry: try #require(pane.model.rows.compactMap(\.entry).first { $0.name == "paper.pdf" }))
        #expect(ThumbnailLoader.shared.cachedDetail(key) == .some(.pages(2)))
        // QuickLook's preview replaces the icon in the square once it arrives (no other change to the cell).
        let pngKey = ThumbnailKey(entry: try #require(pane.model.rows.compactMap(\.entry).first { $0.name == "picture.png" }))
        await rig.wait(10) { ThumbnailLoader.shared.cachedPreview(pngKey) != nil }
        let preview = try #require(ThumbnailLoader.shared.cachedPreview(pngKey))
        #expect(png.imageView?.image === preview)
        #expect(png.frame.height == 48)
        // The readers on their own, too.
        #expect(ThumbnailLoader.imageSize(rig.start.appending(path: "picture.png")) == .pixels(width: 1206, height: 924))
        #expect(ThumbnailLoader.pdfPages(rig.start.appending(path: "paper.pdf")) == .pages(2))
        #expect(ThumbnailLoader.detailKind(of: rig.start.appending(path: "x.mov")) == .video)
        #expect(ThumbnailLoader.detailKind(of: rig.start.appending(path: "notes.txt")) == .none)
        ScreenGuard.expectNothingOnScreen()
    }

    // MARK: The loader's rules

    final class Count: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        func add() { lock.withLock { value += 1 } }
        var count: Int { lock.withLock { value } }
    }

    func entry(_ url: URL, onlineOnly: Bool = false) -> Entry {
        Entry(url: url, name: url.lastPathComponent, kind: .file, size: 10, modified: Date(timeIntervalSince1970: 5),
              isHidden: false, isOnlineOnly: onlineOnly)
    }

    @Test func anOnlineOnlyFileIsNeverRead() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "afm-thumbs-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let png = folder.appending(path: "cloud.png")
        try Self.writePNG(png, width: 10, height: 10)
        let loader = ThumbnailLoader()
        let reads = Count()
        var generated = 0
        loader.readDetail = { _, _ in reads.add(); return nil }
        loader.generate = { _, _, done in generated += 1; done(nil); return {} }
        // The listing says online-only: no job at all.
        #expect(loader.request(entry(png, onlineOnly: true), scale: 2, onPreview: { _ in }, onDetail: { _ in }) == nil)
        #expect(loader.startedChecks == 0)
        // The listing is stale, the file's own flag says dataless now: checked, never read, never sent to QuickLook.
        loader.isOnlineOnly = { _ in true }
        let ticket = loader.request(entry(png), scale: 2, onPreview: { _ in }, onDetail: { _ in })
        #expect(ticket != nil)
        let key = ThumbnailKey(entry: entry(png))
        for _ in 0..<500 where !loader.isSettled(key) { try await Task.sleep(for: .milliseconds(5)) }
        #expect(loader.isSettled(key))
        #expect(loader.startedChecks == 1)
        #expect(reads.count == 0)
        #expect(generated == 0)
        #expect(loader.startedPreviews == 0)
        #expect(loader.cachedPreview(key) == nil)
    }

    @Test func requestsAreSharedAndCancelledByTheLastRow() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "afm-thumbs-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let png = folder.appending(path: "a.png")
        try Self.writePNG(png, width: 30, height: 20)
        let loader = ThumbnailLoader()
        loader.isOnlineOnly = { _ in false }
        var cancelled = 0
        var pending: [@MainActor (CGImage?) -> Void] = []
        loader.generate = { _, _, done in
            pending.append(done)
            return { cancelled += 1 }
        }
        var details: [ThumbnailDetail] = []
        let file = entry(png)
        let first = loader.request(file, scale: 2, onPreview: { _ in }, onDetail: { details.append($0) })
        let second = loader.request(file, scale: 2, onPreview: { _ in }, onDetail: { details.append($0) })
        let one = try #require(first)
        let two = try #require(second)
        for _ in 0..<500 where pending.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        #expect(pending.count == 1, "one QuickLook request for both rows")
        #expect(details == [.pixels(width: 30, height: 20), .pixels(width: 30, height: 20)])
        loader.cancel(one)
        #expect(cancelled == 0, "the other row still waits")
        loader.cancel(two)
        #expect(cancelled == 1)
        // A late answer after the cancel is dropped.
        pending.first?(nil)
        #expect(loader.cachedPreview(ThumbnailKey(entry: file)) == nil)

        // A finished preview is cached and handed to the rows that wait; the next request needs nothing.
        var shown: [NSImage] = []
        let three = loader.request(file, scale: 2, onPreview: { shown.append($0) }, onDetail: { _ in })
        #expect(three != nil)
        for _ in 0..<500 where pending.count < 2 { try await Task.sleep(for: .milliseconds(5)) }
        let image = try #require(CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
                                           space: CGColorSpaceCreateDeviceRGB(),
                                           bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage())
        pending.last?(image)
        #expect(shown.count == 1)
        #expect(shown.first?.size == NSSize(width: 40, height: 40))
        #expect(loader.cachedPreview(ThumbnailKey(entry: file)) != nil)
        #expect(loader.request(file, scale: 2, onPreview: { _ in }, onDetail: { _ in }) == nil)
    }

    /// QuickLook itself, once, on a generated PNG (no window, nothing shown): a thumbnail arrives.
    @Test func quickLookMakesAThumbnail() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "afm-thumbs-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let png = folder.appending(path: "q.png")
        try Self.writePNG(png, width: 300, height: 200)
        var result: CGImage??
        _ = ThumbnailLoader.quickLook(png, scale: 2) { result = .some($0) }
        for _ in 0..<1000 where result == nil { try await Task.sleep(for: .milliseconds(10)) }
        let image = try #require(result ?? nil, "QuickLook answered with a thumbnail")
        #expect(image.width > 0 && image.width <= 80)
    }
}
