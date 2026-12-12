import Foundation

// 020: Far Manager's "Change drive" menu (Alt+F1 / Alt+F2) as cmdr's volume switcher (⌥F1 / ⌥F2):
// one menu per pane listing places, volumes, cloud drives and favourites. Everything here is pure:
// the app reads the volume table, the cloud drives and the favourites when the menu opens and passes
// them in, so tests never touch a real volume or cloud mount.

/// A section of the location menu, in menu order (data-model.md `LocationSection`).
public enum LocationSection: Sendable, Equatable, CaseIterable {
    /// 030: SFTP comes after Cloud Storage. 047: Network after Volumes.
    case places, volumes, network, cloud, sftp, favorites

    public var title: String {
        switch self {
        case .places: LocationText.places
        case .volumes: LocationText.volumes
        case .network: NetworkText.section
        case .cloud: CloudText.section
        case .sftp: RemoteText.menuSection
        case .favorites: FavoriteText.submenu
        }
    }
}

/// What a row is (data-model.md `LocationKind`).
public enum LocationKind: Sendable, Equatable {
    case home, desktop, documents, downloads, applications
    case startupDisk
    case volume(ejectable: Bool, network: Bool)
    case cloud(CloudProvider)
    case favorite(available: Bool)
    /// 030: a saved connection (recent), All Connections…, New Connection….
    case connection(ConnectionID)
    case allConnections
    case newConnection
    /// 048 FR-050: a computer or share the user pinned (not a folder).
    case networkPin(NetworkPin)
    /// 047: the Network row (the pane shows the Network list; not a folder).
    case network

    public var isFavorite: Bool {
        if case .favorite = self { return true }
        return false
    }

    /// 030: a row of the SFTP section (not a folder).
    public var isSFTP: Bool {
        switch self {
        case .connection, .allConnections, .newConnection: true
        default: false
        }
    }

    /// The SF Symbol the menu row and the tab strip's button show.
    public var symbolName: String {
        switch self {
        case .home: "house"
        case .desktop: "menubar.dock.rectangle"
        case .documents: "doc.text"
        case .downloads: "arrow.down.circle"
        case .applications: "square.grid.3x3"
        case .startupDisk: "internaldrive"
        case .volume(let ejectable, let network):
            network ? "network" : (ejectable ? "externaldrive" : "externaldrive.fill")
        case .cloud(let provider): provider == .iCloudDrive ? "icloud" : "cloud"
        case .favorite(let available): available ? "star" : "star.slash"
        case .connection: "server.rack"
        case .allConnections: "list.bullet"
        case .newConnection: "plus"
        case .networkPin(let pin): pin.share == nil ? "desktopcomputer" : "folder"
        case .network: "globe"
        }
    }
}

/// A mounted volume, as the app read it from the volume table (data-model.md `LocationVolume`).
public struct LocationVolume: Sendable, Equatable {
    public let name: String
    public let url: URL
    /// The root file system (`/`).
    public let isStartup: Bool
    /// Ejectable or removable media.
    public let isEjectable: Bool
    /// Not a local volume (SMB, AFP, NFS, WebDAV…).
    public let isNetwork: Bool

    public init(name: String, url: URL, isStartup: Bool = false, isEjectable: Bool = false, isNetwork: Bool = false) {
        self.name = name
        self.url = url
        self.isStartup = isStartup
        self.isEjectable = isEjectable
        self.isNetwork = isNetwork
    }
}

/// One row (data-model.md `LocationItem`).
public struct LocationItem: Sendable, Equatable {
    public let title: String
    /// Standardized, no trailing slash.
    public let path: String
    public let kind: LocationKind
    public let section: LocationSection
    /// The one checked row: the closest non-favourite row containing the pane's folder (cmdr).
    public internal(set) var isCurrent: Bool
    /// "1"…"9" on the first nine non-favourite rows (Far's numbered drives).
    public internal(set) var hotkey: String?
    /// 030: the tooltip when it isn't the path (a connection's address).
    public internal(set) var detail: String?

    public init(title: String, path: String, kind: LocationKind, section: LocationSection,
                isCurrent: Bool = false, hotkey: String? = nil, detail: String? = nil) {
        self.title = title
        self.path = path
        self.kind = kind
        self.section = section
        self.isCurrent = isCurrent
        self.hotkey = hotkey
        self.detail = detail
    }

    public var url: URL { URL(filePath: path, directoryHint: .isDirectory) }

    /// The row's tooltip: its real path, and what kind of volume it is when that matters.
    public var tooltip: String {
        if let detail { return detail }
        if case .volume(_, true) = kind { return LocationText.networkTooltip(path) }
        return path
    }
}

/// A non-empty section and its rows.
public struct LocationGroup: Sendable, Equatable {
    public let section: LocationSection
    public let items: [LocationItem]
}

public enum LocationMenu {
    /// Rows with a digit (1–9).
    public static let hotkeyCount = 9
    /// 047: the Network row's path (not a folder).
    public static let networkPath = "network://list"

    /// The menu's groups for a pane showing `current` (data-model.md "Rules"). `isFolder` says whether a
    /// standard place exists; `favoriteAvailable` whether a favourite's folder is there now.
    public static func build(current: URL?, home: URL, volumes: [LocationVolume], cloud: [CloudDrive],
                             favorites: [Favorite], connections: ConnectionList? = nil,
                             currentConnection: ConnectionID? = nil, network: Bool = false,
                             pins: [NetworkPin] = [], mountedShares: [MountedShare] = [],
                             isFolder: (URL) -> Bool = PathRules.isExistingFolder,
                             favoriteAvailable: (String) -> Bool = { _ in true }) -> [LocationGroup] {
        var seen = Set<String>()
        var rows: [LocationItem] = []
        func add(_ title: String, _ url: URL, _ kind: LocationKind, _ section: LocationSection) {
            let path = key(url)
            guard seen.insert(path).inserted else { return }
            rows.append(LocationItem(title: title, path: path, kind: kind, section: section))
        }

        // Places: Home always; the standard folders when they exist.
        add(LocationText.home, home, .home, .places)
        let standard: [(String, URL, LocationKind)] = [
            (LocationText.desktop, home.appending(path: "Desktop", directoryHint: .isDirectory), .desktop),
            (LocationText.documents, home.appending(path: "Documents", directoryHint: .isDirectory), .documents),
            (LocationText.downloads, home.appending(path: "Downloads", directoryHint: .isDirectory), .downloads),
            (LocationText.applications, URL(filePath: "/Applications", directoryHint: .isDirectory), .applications),
        ]
        for (title, url, kind) in standard where isFolder(url) { add(title, url, kind, .places) }

        // Volumes: the startup disk first, then the rest by name.
        let startup = volumes.filter(\.isStartup)
        let others = volumes.filter { !$0.isStartup }.sorted { a, b in
            let order = volumeName(a).localizedStandardCompare(volumeName(b))
            return order == .orderedSame ? key(a.url) < key(b.url) : order == .orderedAscending
        }
        for volume in startup { add(volumeName(volume), volume.url, .startupDisk, .volumes) }
        for volume in others {
            let name = volumeName(volume)
            // 047 FR-001/002: network volumes are listed under Network, each with ⏏ (a share can be unmounted).
            add(volume.isEjectable || volume.isNetwork ? LocationText.ejectable(name) : name, volume.url,
                .volume(ejectable: volume.isEjectable || volume.isNetwork, network: volume.isNetwork),
                volume.isNetwork ? .network : .volumes)
        }
        // 048 FR-050: the pinned places; a pinned share that is mounted is listed above already.
        for pin in pins where !pin.isMounted(in: mountedShares) {
            rows.append(LocationItem(title: pin.title, path: "network://\(pin.computer)/\(pin.share ?? "")",
                                     kind: .networkPin(pin), section: .network, detail: pin.detail))
        }
        // 047 FR-001: the Network row after the mounted shares. Opening the menu does no network work (FR-003).
        if network {
            rows.append(LocationItem(title: NetworkText.network, path: networkPath, kind: .network, section: .network))
        }

        // Cloud Storage: 019's order and titles (the account only when two names clash).
        for (drive, title) in zip(cloud, CloudDrives.menuTitles(cloud)) {
            add(title, drive.root, .cloud(drive.provider), .cloud)
        }

        // 030 SFTP: up to five recent connections (by last used), All Connections…, New Connection…. Shown
        // only when the app passes its connections.
        if let connections {
            for connection in connections.recent() {
                rows.append(LocationItem(title: connection.name, path: "\(RemoteURL.scheme)://\(connection.id)",
                                         kind: .connection(connection.id), section: .sftp,
                                         isCurrent: connection.id == currentConnection, detail: connection.address()))
            }
            rows.append(LocationItem(title: RemoteText.menuAll, path: "\(RemoteURL.scheme)-connections://all",
                                     kind: .allConnections, section: .sftp))
            rows.append(LocationItem(title: RemoteText.menuNew, path: "\(RemoteURL.scheme)-connections://new",
                                     kind: .newConnection, section: .sftp))
        }

        // Favorites: the user's list, never checked, no digits.
        for favorite in favorites {
            add(favorite.name, favorite.url, .favorite(available: favoriteAvailable(favorite.path)), .favorites)
        }

        // The checked row and the digits.
        if let current, let index = containing(key(current), in: rows) { rows[index].isCurrent = true }
        var digit = 0
        for index in rows.indices where !rows[index].kind.isFavorite && digit < hotkeyCount {
            digit += 1
            rows[index].hotkey = String(digit)
        }

        return LocationSection.allCases.compactMap { section in
            let items = rows.filter { $0.section == section }
            return items.isEmpty ? nil : LocationGroup(section: section, items: items)
        }
    }

    /// The index of the closest non-favourite row whose folder is `path` or holds it; nil if none.
    static func containing(_ path: String, in rows: [LocationItem]) -> Int? {
        var best: (index: Int, length: Int)?
        for (index, row) in rows.enumerated() where !row.kind.isFavorite && !row.kind.isSFTP && contains(row.path, path) {
            if best == nil || row.path.count > best!.length { best = (index, row.path.count) }
        }
        return best?.index
    }

    /// Whether the folder `root` is `path` or one of its ancestors.
    static func contains(_ root: String, _ path: String) -> Bool {
        if root == "/" { return path.hasPrefix("/") }
        return path == root || path.hasPrefix(root + "/")
    }

    static func key(_ url: URL) -> String {
        CloudDrives.trimmed(url.standardizedFileURL.path(percentEncoded: false))
    }

    static func volumeName(_ volume: LocationVolume) -> String {
        if !volume.name.isEmpty { return volume.name }
        let path = key(volume.url)
        return path == "/" ? "/" : (path as NSString).lastPathComponent
    }

    // MARK: - The tab strip's button

    /// The kind of location the pane is in, from the path alone (nothing is read: the button is redrawn
    /// on every folder change). A folder under `/Volumes/<name>` is a volume whose ejectable / network
    /// state the path can't tell.
    public static func buttonKind(for folder: URL?, home: URL = CloudDrives.userHome) -> LocationKind {
        guard let folder else { return .startupDisk }
        if let drive = CloudDrives.locate(folder, home: home) { return .cloud(drive.provider) }
        let path = key(folder)
        let homePath = key(home)
        if contains(homePath, path) {
            for (name, kind) in [("Desktop", LocationKind.desktop), ("Documents", .documents), ("Downloads", .downloads)]
            where contains(homePath + "/" + name, path) {
                return kind
            }
            return .home
        }
        if contains("/Applications", path) { return .applications }
        if volumeRoot(path) != nil { return .volume(ejectable: false, network: false) }
        return .startupDisk
    }

    /// The name the button's tooltip and VoiceOver use; `startupName` is the startup disk's name.
    public static func buttonName(for folder: URL?, home: URL = CloudDrives.userHome, startupName: String) -> String {
        switch buttonKind(for: folder, home: home) {
        case .home: LocationText.home
        case .desktop: LocationText.desktop
        case .documents: LocationText.documents
        case .downloads: LocationText.downloads
        case .applications: LocationText.applications
        case .cloud: folder.flatMap { CloudDrives.locate($0, home: home)?.name } ?? CloudText.section
        case .volume: folder.flatMap { volumeRoot(key($0)) } ?? startupName
        case .network: NetworkText.network
        case .startupDisk, .favorite, .connection, .allConnections, .newConnection, .networkPin: startupName
        }
    }

    /// The volume name of a path under `/Volumes/<name>`, nil otherwise.
    static func volumeRoot(_ path: String) -> String? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: true)
        guard parts.count >= 2, parts[0] == "Volumes" else { return nil }
        return String(parts[1])
    }
}
