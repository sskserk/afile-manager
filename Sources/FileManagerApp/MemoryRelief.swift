import AppKit
import BrowserCore

/// 045: giving memory back. Caches that can be rebuilt are emptied when macOS runs low on memory (FR-004) or the app
/// is hidden, and a closed tab's or a switched-off mode's pictures are dropped (FR-005). (Asking the allocator to hand
/// free pages back, FR-002, was dropped: on macOS 26 `malloc_zone_pressure_relief` returns nothing; research.md.)
@MainActor
enum MemoryRelief {
    /// Posted after the caches were emptied (tests; views keep what they show).
    static let didEmptyCaches = Notification.Name("fm.memory.didEmptyCaches")

    private static var pressureSource: DispatchSourceMemoryPressure?

    /// Starts listening to macOS's memory-pressure events (once, at launch).
    static func start() {
        guard pressureSource == nil else { return }
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler { MainActor.assumeIsolated { pressure() } }
        source.resume()
        pressureSource = source
    }

    /// FR-004: what a memory-pressure warning does (also the `memory-pressure` debug action).
    static func pressure() {
        emptyCaches()
    }

    /// Every cache the app can rebuild: thumbnails and their details, the ribbon's pictures, folder counts, icons.
    static func emptyCaches(thumbnails: ThumbnailLoader = .shared, ribbon: RibbonImageLoader = .shared,
                            counts: FolderCountLoader = .shared, icons: IconProvider = .shared) {
        thumbnails.clearCache()
        ribbon.clearCache()
        counts.removeAll()
        icons.clearCache()
        NotificationCenter.default.post(name: didEmptyCaches, object: nil)
    }

    /// FR-005: drops the cached pictures no tab still shows (`folders` from `PictureCacheRules.keptFolders`).
    static func dropPictures(keeping folders: Set<String>?, thumbnails: ThumbnailLoader = .shared,
                             ribbon: RibbonImageLoader = .shared) {
        guard let folders else { return }
        thumbnails.drop { !PictureCacheRules.keeps($0, folders: folders) }
        ribbon.drop { !PictureCacheRules.keeps($0, folders: folders) }
    }
}
