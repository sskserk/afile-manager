import Foundation
import Testing
@testable import BrowserCore

/// 045: caches bounded by bytes, and which cached pictures are still of use.
@Suite struct MemoryRulesTests {
    /// MT-01: the total cost evicts the oldest first; the count limit still holds; an item costlier than the limit
    /// is not kept.
    @Test func lruEvictsByTotalCost() {
        var cache = LRUCache<String, Int>(limit: 10, costLimit: 100)
        cache.set(1, for: "a", cost: 40)
        cache.set(2, for: "b", cost: 40)
        #expect(cache.totalCost == 80)
        _ = cache.value(for: "a") // "b" is now the oldest
        cache.set(3, for: "c", cost: 40)
        #expect(!cache.contains("b") && cache.contains("a") && cache.contains("c"))
        #expect(cache.totalCost == 80)
        cache.set(4, for: "huge", cost: 101)
        #expect(!cache.contains("huge") && cache.totalCost == 80)
        // Replacing a value replaces its cost.
        cache.set(5, for: "a", cost: 10)
        #expect(cache.totalCost == 50)
        var counted = LRUCache<Int, Int>(limit: 3, costLimit: 1_000)
        for index in 0..<10 { counted.set(index, for: index, cost: 1) }
        #expect(counted.count == 3 && counted.totalCost == 3)
        cache.removeAll()
        #expect(cache.count == 0 && cache.totalCost == 0)
    }

    @Test func lruRemovesByKey() {
        var cache = LRUCache<String, Int>(limit: 10, costLimit: 100)
        for name in ["/a/1", "/a/2", "/b/1"] { cache.set(0, for: name, cost: 10) }
        cache.removeAll { $0.hasPrefix("/a/") }
        #expect(cache.count == 1 && cache.contains("/b/1") && cache.totalCost == 10)
        cache.remove("/b/1")
        #expect(cache.count == 0 && cache.totalCost == 0)
        // Removed keys don't come back when older entries are evicted later.
        for index in 0..<20 { cache.set(index, for: "k\(index)", cost: 10) }
        #expect(cache.count == 10 && cache.totalCost == 100)
    }

    /// MT-02: the picture caches stay within their byte limits whatever they are fed.
    @Test func pictureCachesStayWithinTheirBytes() {
        let caches: [(count: Int, bytes: Int, side: Int)] = [
            (ThumbnailRules.imageCacheLimit, ThumbnailRules.imageCacheBytes, 80),
            (RibbonRules.tileCacheLimit, RibbonRules.tileCacheBytes, 160),
            (RibbonRules.previewCacheLimit, RibbonRules.previewCacheBytes, 3_000),
        ]
        for limits in caches {
            var cache = LRUCache<Int, Int>(limit: limits.count, costLimit: limits.bytes)
            for index in 0..<1_000 {
                cache.set(index, for: index, cost: PictureCost.bytes(width: limits.side, height: limits.side * 3 / 4))
                #expect(cache.totalCost <= limits.bytes)
            }
            #expect(cache.count > 0)
        }
        #expect(PictureCost.bytes(width: 100, height: 50) == 20_000)
    }

    @Test func keptFoldersFollowTheTabs() {
        func tab(_ path: String, thumbnails: Bool = false, ribbon: Bool = false) -> TabState {
            var state = TabState(folder: URL(filePath: path, directoryHint: .isDirectory))
            state.showsThumbnails = thumbnails
            state.showsRibbon = ribbon
            return state
        }
        let folders = PictureCacheRules.keptFolders([tab("/p", thumbnails: true), tab("/q", ribbon: true), tab("/r")])
        #expect(folders == ["/p", "/q"])
        #expect(PictureCacheRules.keeps("/p/a.png", folders: folders))
        #expect(PictureCacheRules.keeps("/p/sub/b.png", folders: folders), "a tree shows subfolders' files")
        #expect(!PictureCacheRules.keeps("/pp/a.png", folders: folders))
        #expect(!PictureCacheRules.keeps("/r/a.png", folders: folders))
        #expect(PictureCacheRules.keptFolders([tab("/r")]) == [])
        // A pane's tab still stores the folder it left from; the folder it shows now counts too.
        #expect(PictureCacheRules.keptFolders([tab("/r", thumbnails: true)], shown: [URL(filePath: "/s")]) == ["/r", "/s"])
        #expect(PictureCacheRules.keeps("/x/a.png", folders: ["/"]))
        #expect(PictureCacheRules.keeps("/x/a.png", folders: nil))
    }
}
