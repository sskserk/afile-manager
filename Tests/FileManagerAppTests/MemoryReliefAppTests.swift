import AppKit
@testable import BrowserCore
import Testing
@testable import FileManagerApp

/// 045 MT-03, MT-10 – MT-12, MT-14: the caches give their memory back. These run inside the shared test process, where other
/// suites allocate at the same time, so they check what the caches hold (entries and decoded bytes), which is exact;
/// the footprint itself is measured on the app's own process by `MemoryLaunchTests`.
@Suite("Memory: relief", .serialized) @MainActor
struct MemoryReliefAppTests {
    init() { TestApp.start() }

    func entry(_ url: URL, kind: EntryKind = .file) -> Entry {
        Entry(url: url, name: url.lastPathComponent, kind: kind, size: 10, modified: Date(timeIntervalSince1970: 5),
              isHidden: false)
    }

    func waitFor(_ seconds: Double = 20, _ condition: () -> Bool) async {
        let end = Date().addingTimeInterval(seconds)
        while !condition(), Date() < end { try? await Task.sleep(for: .milliseconds(20)) }
    }

    /// MT-03: the icon cache keeps at most its limit, however many packages it has seen.
    @Test func iconCacheIsBounded() {
        let icons = IconProvider()
        for index in 0..<1_000 {
            _ = icons.icon(for: entry(URL(filePath: "/nowhere/app-\(index).app"), kind: .package))
        }
        #expect(icons.cachedCount == IconProvider.cacheLimit)
        icons.clearCache()
        #expect(icons.cachedCount == 0)
    }

    /// MT-10: a memory-pressure warning empties every cache that can be rebuilt.
    @Test func pressureEmptiesTheCaches() async throws {
        let pictures = try TempFolder()
        try PictureFixtures.make(count: 30, side: 400, in: pictures.url)
        let urls = try FileManager.default.contentsOfDirectory(at: pictures.url, includingPropertiesForKeys: nil)
        let thumbnails = ThumbnailLoader()
        thumbnails.readDetail = { _, _ in nil }
        thumbnails.generate = { url, _, done in
            let source = CGImageSourceCreateWithURL(url as CFURL, nil)
            done(source.flatMap { CGImageSourceCreateThumbnailAtIndex($0, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 80,
            ] as CFDictionary) })
            return {}
        }
        let ribbon = RibbonImageLoader()
        let counts = FolderCountLoader()
        let icons = IconProvider()
        for url in urls {
            _ = thumbnails.request(entry(url), scale: 2, onPreview: { _ in }, onDetail: { _ in })
            _ = ribbon.requestTile(entry(url)) { _ in }
            _ = icons.icon(for: entry(url))
        }
        counts.request(entry(pictures.url, kind: .folder)) { _ in }
        await waitFor { thumbnails.cachedPreviewCount == urls.count && ribbon.cachedCount == urls.count
            && counts.cachedCount == 1 }
        #expect(thumbnails.cachedPreviewBytes > 0 && ribbon.cachedBytes > 0 && icons.cachedCount > 0)

        MemoryRelief.emptyCaches(thumbnails: thumbnails, ribbon: ribbon, counts: counts, icons: icons)
        #expect(thumbnails.cachedPreviewCount == 0 && thumbnails.cachedPreviewBytes == 0)
        #expect(ribbon.cachedCount == 0 && ribbon.cachedBytes == 0)
        #expect(counts.cachedCount == 0 && icons.cachedCount == 0)
    }

    enum Mode { case thumbnails, ribbon }

    /// The left pane shows `pictures` in a new tab in `mode`, and the pictures it shows are loaded and cached.
    func showPictures(_ pictures: TempFolder, in rig: AppRig, mode: Mode) async throws -> PaneViewController {
        let pane = rig.controller.left
        pane.activate()
        pane.tabs.newTab()
        pane.model.open(folder: pictures.url)
        await rig.wait { pane.model.rows.count > 10 }
        try await turnOn(mode, in: pane, pictures: pictures)
        return pane
    }

    func turnOn(_ mode: Mode, in pane: PaneViewController, pictures: TempFolder) async throws {
        switch mode {
        case .thumbnails:
            pane.tabs.toggleThumbnails(pane.tabs.active.id)
            let name = try #require(pane.table.tableColumns.firstIndex { $0.identifier == ColumnID.name.identifier })
            for row in 0..<min(pane.model.rows.count, 12) { _ = pane.table.view(atColumn: name, row: row, makeIfNecessary: true) }
        case .ribbon:
            pane.toggleRibbonHere()
            let picture = try #require(pane.model.rows.firstIndex { $0.entry?.name.hasSuffix(".png") == true })
            pane.model.moveCursor(to: picture + 1)
        }
        await waitFor { self.cached(under: pictures) > 0 }
    }

    func cached(under folder: TempFolder) -> Int {
        let name = folder.url.lastPathComponent
        let inside: (String) -> Bool = { $0.contains("/" + name + "/") }
        return ThumbnailLoader.shared.cachedCount(where: inside) + RibbonImageLoader.shared.cachedCount(where: inside)
    }

    /// MT-11: closing the tab drops its pictures.
    @Test func closingTheTabDropsItsPictures() async throws {
        let pictures = try TempFolder()
        try PictureFixtures.make(count: 40, side: 600, in: pictures.url)
        let rig = try AppRig(files: ["a.txt"])
        defer { rig.close() }
        let pane = try await showPictures(pictures, in: rig, mode: .ribbon)
        try await turnOn(.thumbnails, in: pane, pictures: pictures)
        #expect(cached(under: pictures) > 0)
        _ = pane.tabs.close(pane.tabs.active.id, confirmed: true)
        await waitFor(5) { self.cached(under: pictures) == 0 }
        #expect(cached(under: pictures) == 0)
    }

    /// MT-12: turning Ribbon Mode or Thumbnails off drops the pictures too.
    @Test func turningTheModesOffDropsThePictures() async throws {
        let pictures = try TempFolder()
        try PictureFixtures.make(count: 40, side: 600, in: pictures.url)
        let rig = try AppRig(files: ["a.txt"])
        defer { rig.close() }
        let pane = try await showPictures(pictures, in: rig, mode: .ribbon)
        #expect(cached(under: pictures) > 0)
        pane.toggleRibbonHere()
        await waitFor(5) { self.cached(under: pictures) == 0 }
        #expect(cached(under: pictures) == 0, "Ribbon Mode off")
        try await turnOn(.thumbnails, in: pane, pictures: pictures)
        #expect(cached(under: pictures) > 0)
        pane.tabs.toggleThumbnails(pane.tabs.active.id)
        await waitFor(5) { self.cached(under: pictures) == 0 }
        #expect(cached(under: pictures) == 0, "Thumbnails off")
    }

    /// MT-14: opening and closing the pictures five times leaves nothing of them behind.
    @Test func repeatedUseLeavesNothingBehind() async throws {
        let pictures = try TempFolder()
        try PictureFixtures.make(count: 30, side: 600, in: pictures.url)
        let rig = try AppRig(files: ["a.txt"])
        defer { rig.close() }
        for round in 0..<5 {
            let pane = try await showPictures(pictures, in: rig, mode: round % 2 == 0 ? .ribbon : .thumbnails)
            #expect(cached(under: pictures) > 0, "round \(round) filled the caches")
            _ = pane.tabs.close(pane.tabs.active.id, confirmed: true)
            await waitFor(5) { self.cached(under: pictures) == 0 }
            #expect(cached(under: pictures) == 0, "round \(round)")
        }
    }
}
