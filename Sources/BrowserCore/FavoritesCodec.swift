import Foundation

/// The JSON form of the favourites (spec "Saved favourites", data-model.md FavoritesCodec):
/// `{ "version": 1, "favorites": [ { "path": …, "name": … } ] }`. Nothing else is written.
public enum FavoritesCodec {
    public static let version = 1
    /// A file larger than this is not read.
    public static let maxBytes = 64 * 1024

    public static func encode(_ list: FavoriteList) -> Data {
        let entries: [[String: Any]] = list.items.map { item in
            var entry: [String: Any] = ["path": item.path]
            if let label = item.label { entry["name"] = label }
            return entry
        }
        let object: [String: Any] = ["version": version, "favorites": entries]
        // Every value is a JSON type, so serialization can't fail; `?? Data()` is never used.
        return (try? JSONSerialization.data(withJSONObject: object,
                                            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])) ?? Data()
    }

    /// The saved list, or nil when the whole file is to be ignored: too large, not a JSON object, or
    /// another version. A bad entry is dropped on its own; a bad name falls back to the folder's.
    public static func decode(_ data: Data) -> FavoriteList? {
        guard data.count <= maxBytes,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rawVersion = object["version"] as? NSNumber,
              CFGetTypeID(rawVersion) != CFBooleanGetTypeID(),
              rawVersion.doubleValue == Double(version) else { return nil }
        guard let entries = object["favorites"] as? [Any] else { return FavoriteList() }
        let items: [Favorite] = entries.compactMap { raw in
            guard let entry = raw as? [String: Any], let path = entry["path"] as? String,
                  let key = FavoriteList.key(path: path), key == path || key == trimmed(path) else { return nil }
            return Favorite(path: key, label: entry["name"] as? String)
        }
        return FavoriteList(items)
    }

    /// A saved path may carry a trailing `/`; anything else that standardizing would change (`..`,
    /// `.`, `//`) is not what this app writes, so such an entry is dropped rather than guessed at.
    private static func trimmed(_ path: String) -> String {
        var path = path
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return path
    }
}
