import Foundation

/// The favourites both panes, the menus and Settings share (data-model.md FavoritesBook).
///
/// - Loaded once at launch. No file means a first launch, so the seed is saved (cmdr's seed-once); a
///   file that can't be read as favourites gives an empty list and is left alone until the next
///   change (no seed: it is not a first launch).
/// - Every change that changes something is written **at once** (each is one explicit command), then
///   the observers are told. Nothing is coalesced, nothing repeats (Constitution II).
@MainActor
public final class FavoritesBook {
    public static let fileName = "favorites.json"

    public private(set) var list: FavoriteList
    /// The last write threw (Application Support not writable); cleared by the next good write.
    public private(set) var lastSaveFailed = false
    /// How many times the store was written (tests, verification).
    public private(set) var writeCount = 0

    private let store: SessionStore
    private var observers: [Int: () -> Void] = [:]
    private var nextToken = 0

    /// `list` as given; nothing is read or written.
    public init(list: FavoriteList, store: SessionStore) {
        self.list = list
        self.store = store
    }

    /// The saved favourites; the seed (saved) when nothing was ever saved.
    public static func load(store: SessionStore, home: URL,
                            isFolder: (URL) -> Bool = PathRules.isExistingFolder) -> FavoritesBook {
        guard let data = store.read() else {
            let book = FavoritesBook(list: .seed(home: home, isFolder: isFolder), store: store)
            book.save()
            return book
        }
        return FavoritesBook(list: FavoritesCodec.decode(data) ?? FavoriteList(), store: store)
    }

    // MARK: Observers

    @discardableResult
    public func addObserver(_ observer: @escaping () -> Void) -> Int {
        nextToken += 1
        observers[nextToken] = observer
        return nextToken
    }

    public func removeObserver(_ token: Int) {
        observers[token] = nil
    }

    // MARK: Reading

    public var items: [Favorite] { list.items }
    public func contains(_ url: URL) -> Bool { list.contains(url) }
    public func favorite(for url: URL) -> Favorite? { list.index(of: url).map { list.items[$0] } }

    // MARK: Changes

    @discardableResult
    public func add(_ url: URL) -> FavoriteAddResult {
        let result = list.add(url)
        if result == .added { changed() }
        return result
    }

    @discardableResult
    public func remove(path: String) -> Bool {
        guard list.remove(path: path) else { return false }
        changed()
        return true
    }

    /// Adds `url`, or removes it when it is a favourite (⌃⌘T). `nil` when it was removed.
    @discardableResult
    public func toggle(_ url: URL) -> FavoriteAddResult? {
        if let key = FavoriteList.key(url), list.index(ofPath: key) != nil {
            remove(path: key)
            return nil
        }
        return add(url)
    }

    @discardableResult
    public func rename(path: String, to label: String?) -> Bool {
        guard list.rename(path: path, to: label) else { return false }
        changed()
        return true
    }

    @discardableResult
    public func move(path: String, by step: Int) -> Bool {
        guard list.move(path: path, by: step) else { return false }
        changed()
        return true
    }

    /// 034: a chip dropped at `index` (one save, like Move Left / Right).
    @discardableResult
    public func move(path: String, to index: Int) -> Bool {
        guard list.move(path: path, to: index) else { return false }
        changed()
        return true
    }

    @discardableResult
    public func removeAll() -> Bool {
        guard list.removeAll() else { return false }
        changed()
        return true
    }

    private func changed() {
        save()
        for observer in observers.values { observer() }
    }

    private func save() {
        do {
            try store.write(FavoritesCodec.encode(list))
            writeCount += 1
            lastSaveFailed = false
        } catch {
            // Kept in memory for this run; tried again on the next change (spec edge case).
            lastSaveFailed = true
        }
    }
}
