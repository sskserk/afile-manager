import Foundation
import Testing
@testable import BrowserCore

/// 017: the favourites model, codec, book (seed-once, immediate save), missing status and the
/// session file left alone. In-memory store and temp folders only (constitution v2.2.0 VII).
@MainActor
@Suite struct FavoritesTests {
    let home = URL(filePath: "/Users/someone", directoryHint: .isDirectory)

    func url(_ path: String) -> URL { URL(filePath: path, directoryHint: .isDirectory) }

    // MARK: Model

    @Test func addAppendsStandardizedAndRefusesDuplicates() {
        var list = FavoriteList()
        #expect(list.add(url("/Users/someone/dev/slack")) == .added)
        #expect(list.add(url("/Users/someone/./dev/../dev/slack/")) == .duplicate)
        #expect(list.add(url("/tmp")) == .added)
        #expect(list.items.map(\.path) == ["/Users/someone/dev/slack", "/tmp"])
        #expect(list.items.map(\.name) == ["slack", "tmp"])
        #expect(list.contains(url("/tmp/")))
        #expect(!list.contains(url("/tmpx")))
    }

    @Test func keyIsLexicalAndValidated() {
        #expect(FavoriteList.key(path: "/") == "/")
        #expect(FavoriteList.key(path: "//a//b/") == "/a/b")
        #expect(FavoriteList.key(path: "/a/./b/../c") == "/a/c")
        #expect(FavoriteList.key(path: "/..") == "/")
        #expect(FavoriteList.key(path: "/private/tmp") == "/private/tmp") // never asks the disk
        #expect(FavoriteList.key(path: "relative/x") == nil)
        #expect(FavoriteList.key(path: "") == nil)
        #expect(FavoriteList.key(path: "/a\0b") == nil)
        #expect(FavoriteList.key(path: "/" + String(repeating: "a", count: 1024)) == nil)
        #expect(FavoriteList.key(path: "/" + String(repeating: "a", count: 1023)) != nil)
        var list = FavoriteList()
        #expect(list.add(URL(filePath: "/" + String(repeating: "b", count: 2000))) == .invalid)
        #expect(list.isEmpty)
    }

    @Test func limitIsThirty() {
        var list = FavoriteList()
        for index in 0..<FavoriteList.maxCount { #expect(list.add(url("/f\(index)")) == .added) }
        #expect(list.isFull)
        #expect(list.add(url("/one-more")) == .full)
        #expect(list.add(url("/f3")) == .duplicate) // a duplicate is reported as such even when full
        #expect(list.count == 30)
        // Decoded lists keep the first 30 only.
        let many = (0..<40).map { Favorite(path: "/g\($0)") }
        #expect(FavoriteList(many).count == 30)
        #expect(FavoriteList(many).items.last?.path == "/g29")
    }

    @Test func initDropsInvalidAndDuplicateEntries() {
        let list = FavoriteList([Favorite(path: "/a"), Favorite(path: "rel"), Favorite(path: "/a/"),
                                 Favorite(path: "/b", label: "  \n "), Favorite(path: "/c", label: "C\tlabel")])
        #expect(list.items == [Favorite(path: "/a"), Favorite(path: "/b"), Favorite(path: "/c", label: "C label")])
    }

    @Test func removeRenameMove() {
        var list = FavoriteList([Favorite(path: "/a"), Favorite(path: "/b"), Favorite(path: "/c")])
        #expect(list.rename(path: "/b", to: "  Bee\nhive  ") == true)
        #expect(list.favorite(path: "/b")?.name == "Bee hive")
        #expect(list.rename(path: "/b", to: "Bee hive") == false) // unchanged
        #expect(list.rename(path: "/b", to: "") == true)           // back to the folder's name
        #expect(list.favorite(path: "/b")?.label == nil)
        #expect(list.rename(path: "/b", to: "b") == false)         // the folder's own name: no label
        #expect(list.rename(path: "/zz", to: "x") == false)
        let long = String(repeating: "x", count: 100)
        list.rename(path: "/c", to: long)
        #expect(list.favorite(path: "/c")?.name.count == FavoriteList.maxLabelLength)

        #expect(!list.canMove(path: "/a", by: -1))
        #expect(list.move(path: "/a", by: -1) == false)
        #expect(list.move(path: "/a", by: 1) == true)
        #expect(list.items.map(\.path) == ["/b", "/a", "/c"])
        #expect(list.move(path: "/c", by: 1) == false)
        #expect(list.move(path: "/c", by: -1) == true)
        #expect(list.items.map(\.path) == ["/b", "/c", "/a"])

        #expect(list.remove(path: "/c") == true)
        #expect(list.remove(path: "/c") == false)
        #expect(list.removeAll() == true)
        #expect(list.removeAll() == false)
    }

    // MARK: 034: move to an index (chip drag)

    @Test func moveToIndex() {
        var list = FavoriteList(["/a", "/b", "/c", "/d"].map { Favorite(path: $0) })
        #expect(list.move(path: "/a", to: 2) == true)
        #expect(list.items.map(\.path) == ["/b", "/c", "/a", "/d"])
        #expect(list.move(path: "/d", to: 0) == true)
        #expect(list.items.map(\.path) == ["/d", "/b", "/c", "/a"])
        #expect(list.move(path: "/b", to: 3) == true) // to the end
        #expect(list.items.map(\.path) == ["/d", "/c", "/a", "/b"])
        // Refused, nothing changes: same place, unknown path, outside the list.
        #expect(!list.canMove(path: "/c", to: 1))
        #expect(list.move(path: "/c", to: 1) == false)
        #expect(list.move(path: "/zz", to: 0) == false)
        #expect(list.move(path: "/c", to: 4) == false)
        #expect(list.move(path: "/c", to: -1) == false)
        #expect(list.items.map(\.path) == ["/d", "/c", "/a", "/b"])
        #expect(list.canMove(path: "/c", to: 0))
    }

    @Test func moveToIndexKeepsLabels() {
        var list = FavoriteList([Favorite(path: "/a", label: "A"), Favorite(path: "/b")])
        #expect(list.move(path: "/a", to: 1) == true)
        #expect(list.items == [Favorite(path: "/b"), Favorite(path: "/a", label: "A")])
    }

    @Test func bookMoveToIndexSavesOnceAndTells() {
        let store = MemorySessionStore()
        let book = FavoritesBook(list: FavoriteList(["/a", "/b", "/c"].map { Favorite(path: $0) }), store: store)
        var notes = 0
        book.addObserver { notes += 1 }
        #expect(book.move(path: "/c", to: 0))
        #expect(store.writes == 1 && notes == 1)
        #expect(FavoritesCodec.decode(store.data!)?.items.map(\.path) == ["/c", "/a", "/b"])
        #expect(!book.move(path: "/c", to: 0)) // no change: no write, no note
        #expect(!book.move(path: "/x", to: 1))
        #expect(store.writes == 1 && notes == 1)
    }

    @Test func cleanLabel() {
        #expect(FavoriteList.cleanLabel("  ") == nil)
        #expect(FavoriteList.cleanLabel("a\u{0}b\r\nc") == "a b  c")
        #expect(FavoriteList.cleanLabel(" ok ") == "ok")
    }

    @Test func rootFavoriteNamedSlash() {
        var list = FavoriteList()
        list.add(url("/"))
        #expect(list.items.first?.name == "/")
    }

    @Test func seedIsCmdrsFourThatExist() throws {
        let tree = try TempTree()
        let fakeHome = try tree.folder("home")
        _ = try tree.folder("home/Desktop")
        _ = try tree.folder("home/Downloads")
        let seed = FavoriteList.seed(home: fakeHome) { url in
            url.path == "/Applications" || PathRules.isExistingFolder(url)
        }
        let base = FavoriteList.key(fakeHome)!
        #expect(seed.items.map(\.path) == ["/Applications", base + "/Desktop", base + "/Downloads"])
        #expect(seed.items.allSatisfy { $0.label == nil })
    }

    // MARK: Status

    @Test func statusAvailableMissingAndVolume() throws {
        let tree = try TempTree()
        let folder = try tree.folder("here")
        let file = try tree.file("plain")
        #expect(FavoriteStatus.of(path: folder.path) == .available)
        #expect(FavoriteStatus.of(path: folder.path + "/gone") == .missing)
        #expect(FavoriteStatus.of(path: file.path) == .missing)
        let mounted: (URL) -> Bool = { $0.path == "/Volumes/USB" }
        #expect(FavoriteStatus.of(path: "/Volumes/USB/x", isFolder: mounted) == .missing)
        #expect(FavoriteStatus.of(path: "/Volumes/Gone Disk/x/y", isFolder: mounted) == .volumeNotConnected("Gone Disk"))
        #expect(FavoriteStatus.of(path: "/Volumes", isFolder: { _ in false }) == .missing)
        #expect(FavoriteText.missingDetail(path: "/a", status: .volumeNotConnected("USB"))
                == "It is on “USB”, which is not connected.")
        #expect(FavoriteText.missingDetail(path: "/a", status: .missing) == "The folder /a no longer exists.")
        #expect(FavoriteText.chipLabel("slack", current: true, available: true) == "Favorite, slack, current folder")
        #expect(FavoriteText.chipLabel("x", current: false, available: false) == "Favorite, x, not available")
        #expect(FavoriteText.movedTo("dev", position: 3, count: 5) == "“dev” moved to position 3 of 5")
    }

    // MARK: Codec

    @Test func codecRoundTripWritesOnlyListedFields() throws {
        let list = FavoriteList([Favorite(path: "/Applications"), Favorite(path: "/Users/me/dev/slack", label: "Slack app")])
        let data = FavoritesCodec.encode(list)
        #expect(FavoritesCodec.decode(data) == list)
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(Set(object.keys) == ["version", "favorites"])
        #expect(object["version"] as? Int == 1)
        let entries = try #require(object["favorites"] as? [[String: Any]])
        #expect(Set(entries[0].keys) == ["path"])
        #expect(Set(entries[1].keys) == ["path", "name"])
        #expect(String(decoding: data, as: UTF8.self).contains("\"/Applications\"")) // slashes unescaped
        #expect(FavoritesCodec.decode(FavoritesCodec.encode(FavoriteList())) == FavoriteList())
    }

    @Test func codecRejectsWholeFile() {
        #expect(FavoritesCodec.decode(Data("garbage".utf8)) == nil)
        #expect(FavoritesCodec.decode(Data("[1]".utf8)) == nil)
        #expect(FavoritesCodec.decode(Data(#"{"favorites":[]}"#.utf8)) == nil)
        #expect(FavoritesCodec.decode(Data(#"{"version":2,"favorites":[]}"#.utf8)) == nil)
        #expect(FavoritesCodec.decode(Data(#"{"version":true,"favorites":[]}"#.utf8)) == nil)
        #expect(FavoritesCodec.decode(Data(#"{"version":"1","favorites":[]}"#.utf8)) == nil)
        var big = Data(#"{"version":1,"favorites":[],"pad":""#.utf8)
        big.append(Data(repeating: 0x61, count: FavoritesCodec.maxBytes))
        big.append(Data(#""}"#.utf8))
        #expect(FavoritesCodec.decode(big) == nil)
    }

    @Test func codecDropsBadEntries() {
        let json = #"""
        {"version":1,"favorites":[
          {"path":"/a"}, {"path":"rel"}, {"nopath":1}, 7, {"path":"/b/"}, {"path":"/x/../y"},
          {"path":"/a"}, {"path":"/c","name":5}, {"path":"/d","name":"  "}, {"path":"/e","name":"Eee"}
        ],"extra":true}
        """#
        let list = FavoritesCodec.decode(Data(json.utf8))
        #expect(list?.items == [Favorite(path: "/a"), Favorite(path: "/b"), Favorite(path: "/c"),
                                Favorite(path: "/d"), Favorite(path: "/e", label: "Eee")])
        #expect(FavoritesCodec.decode(Data(#"{"version":1}"#.utf8)) == FavoriteList())
        #expect(FavoritesCodec.decode(Data(#"{"version":1,"favorites":{}}"#.utf8)) == FavoriteList())
        #expect(FavoritesCodec.decode(Data(#"{"version":1.0,"favorites":[{"path":"/z"}]}"#.utf8))?.count == 1)
    }

    // MARK: Book

    @Test func firstLaunchSeedsAndSavesOnce() throws {
        let store = MemorySessionStore()
        let book = FavoritesBook.load(store: store, home: home) { url in
            ["/Applications", "/Users/someone/Documents"].contains(url.path)
        }
        #expect(book.items.map(\.path) == ["/Applications", "/Users/someone/Documents"])
        #expect(store.writes == 1)
        let saved = try #require(store.data)
        #expect(FavoritesCodec.decode(saved) == book.list)
        // Next launch: read verbatim, no new write.
        let again = FavoritesBook.load(store: store, home: home) { _ in true }
        #expect(again.list == book.list)
        #expect(store.writes == 1)
    }

    @Test func emptiedListStaysEmpty() {
        let store = MemorySessionStore()
        let book = FavoritesBook.load(store: store, home: home) { _ in true }
        #expect(book.removeAll())
        let again = FavoritesBook.load(store: store, home: home) { _ in true }
        #expect(again.items.isEmpty)
    }

    @Test func corruptFileGivesEmptyListWithoutSeedOrWrite() {
        let store = MemorySessionStore()
        store.data = Data("{ not json".utf8)
        let book = FavoritesBook.load(store: store, home: home) { _ in true }
        #expect(book.items.isEmpty)
        #expect(store.writes == 0)
        #expect(store.data == Data("{ not json".utf8)) // left alone until the next change
        book.add(url("/x"))
        #expect(FavoritesCodec.decode(store.data!)?.items == [Favorite(path: "/x")])

        let newer = MemorySessionStore()
        newer.data = Data(#"{"version":9,"favorites":[{"path":"/a"}]}"#.utf8)
        #expect(FavoritesBook.load(store: newer, home: home) { _ in true }.items.isEmpty)
        #expect(newer.writes == 0)
    }

    @Test func everyChangeSavesAtOnceAndNotifies() {
        let store = MemorySessionStore()
        let book = FavoritesBook(list: FavoriteList(), store: store)
        var notes = 0
        let token = book.addObserver { notes += 1 }
        #expect(book.add(url("/a")) == .added)
        #expect(book.add(url("/b")) == .added)
        #expect(book.add(url("/a")) == .duplicate)
        #expect(store.writes == 2 && notes == 2)
        #expect(book.rename(path: "/a", to: "Aye"))
        #expect(book.move(path: "/a", by: 1))
        #expect(!book.move(path: "/a", by: 1))
        #expect(store.writes == 4 && notes == 4)
        #expect(FavoritesCodec.decode(store.data!)?.items == [Favorite(path: "/b"), Favorite(path: "/a", label: "Aye")])
        #expect(book.toggle(url("/a")) == nil)  // removed
        #expect(book.toggle(url("/a")) == .added)
        #expect(book.favorite(for: url("/a/"))?.label == nil)
        book.removeObserver(token)
        #expect(book.remove(path: "/b"))
        #expect(notes == 6)
        #expect(store.writes == 7)
    }

    @Test func saveFailureKeepsTheChangeInMemory() {
        let store = MemorySessionStore()
        store.failWrites = true
        let book = FavoritesBook(list: FavoriteList(), store: store)
        #expect(book.add(url("/a")) == .added)
        #expect(book.lastSaveFailed)
        #expect(book.contains(url("/a")))
        store.failWrites = false
        book.add(url("/b"))
        #expect(!book.lastSaveFailed)
        #expect(FavoritesCodec.decode(store.data!)?.count == 2)
    }

    // MARK: Files: the session file is left alone (migration)

    @Test func favoritesFileSitsBesideAnUnchangedSessionFile() throws {
        let tree = try TempTree()
        let folder = tree.root.appending(path: "Support/local.test", directoryHint: .isDirectory)
        // A 016-era session.json (with 015's ignored terminalFolder), byte-exact.
        let sessionJSON = Data(#"""
        {"version":1,"activeSide":"right","left":{"activeTab":0,"tabs":[{"folder":"/a","pinned":true}]},
         "right":{"activeTab":0,"tabs":[{"folder":"/b"}]},"terminalFolder":"/tmp","showHidden":true}
        """#.utf8)
        let sessionStore = FileSessionStore(folder: folder)
        try sessionStore.write(sessionJSON)

        let favoritesStore = FileSessionStore(folder: folder, fileName: FavoritesBook.fileName)
        #expect(favoritesStore.file.lastPathComponent == "favorites.json")
        let book = FavoritesBook.load(store: favoritesStore, home: home) { $0.path == "/Applications" }
        book.add(url("/b"))
        book.rename(path: "/b", to: "Bee")

        // The session file is byte-identical and still decodes as before.
        #expect(sessionStore.read() == sessionJSON)
        let sessionData = try #require(sessionStore.read())
        let state = try #require(SessionCodec.decode(sessionData, home: home))
        #expect(state.activeSide == .right && state.showHidden)
        #expect(state.left.tabs.first?.pinned == true)

        // Clearing the session (Clear Saved Session / restore off) leaves favourites.
        sessionStore.remove()
        let reloaded = FavoritesBook.load(store: favoritesStore, home: home) { _ in true }
        #expect(reloaded.items == [Favorite(path: "/Applications"), Favorite(path: "/b", label: "Bee")])

        let files = FileManager.default
        #expect((try files.attributesOfItem(atPath: favoritesStore.file.path)[.posixPermissions] as? Int) == 0o600)
        #expect(try files.contentsOfDirectory(atPath: folder.path) == ["favorites.json"])
    }
}
