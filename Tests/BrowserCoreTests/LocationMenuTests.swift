import Foundation
import Testing
@testable import BrowserCore

/// 020: the pane location menu (Far's Change drive, cmdr's volume switcher). Every path is made up under
/// a fake home, with fake volumes and drives; nothing reads a real volume or cloud mount. The only account
/// text is a placeholder.
@Suite struct LocationMenuTests {
    let home = URL(filePath: "/Users/test", directoryHint: .isDirectory)
    let gDrive = "/Users/test/Library/CloudStorage/GoogleDrive-user@example.com"

    func url(_ path: String) -> URL { URL(filePath: path, directoryHint: .isDirectory) }

    var startup: LocationVolume { LocationVolume(name: "Macintosh HD", url: url("/"), isStartup: true) }
    var usb: LocationVolume { LocationVolume(name: "USB", url: url("/Volumes/USB"), isEjectable: true) }
    var share: LocationVolume { LocationVolume(name: "Share", url: url("/Volumes/Share"), isNetwork: true) }
    var archive: LocationVolume { LocationVolume(name: "Archive", url: url("/Volumes/Archive")) }

    var googleDrive: CloudDrive {
        CloudDrive(provider: .googleDrive, root: url(gDrive), account: "user@example.com")
    }

    var iCloud: CloudDrive {
        CloudDrive(provider: .iCloudDrive, root: url("/Users/test/Library/Mobile Documents/com~apple~CloudDocs"),
                   account: nil)
    }

    func build(current: String?, volumes: [LocationVolume]? = nil, cloud: [CloudDrive]? = nil,
               favorites: [Favorite] = [], existing: Set<String>? = nil,
               available: @escaping (String) -> Bool = { _ in true }) -> [LocationGroup] {
        let folders = existing ?? ["/Users/test/Desktop", "/Users/test/Documents", "/Users/test/Downloads", "/Applications"]
        return LocationMenu.build(current: current.map(url), home: home, volumes: volumes ?? [startup, usb],
                                  cloud: cloud ?? [googleDrive], favorites: favorites,
                                  isFolder: { folders.contains(LocationMenu.key($0)) }, favoriteAvailable: available)
    }

    func rows(_ groups: [LocationGroup]) -> [LocationItem] { groups.flatMap(\.items) }

    func checked(_ groups: [LocationGroup]) -> [String] { rows(groups).filter(\.isCurrent).map(\.title) }

    // MARK: Sections and order

    @Test func sectionsInFarOrder() {
        let groups = build(current: "/Users/test", favorites: [Favorite(path: "/Users/test/Projects")])
        #expect(groups.map(\.section) == [.places, .volumes, .cloud, .favorites])
        #expect(groups.map(\.section.title) == ["Places", "Volumes", "Cloud Storage", "Favorites"])
        #expect(groups[0].items.map(\.title) == ["Home", "Desktop", "Documents", "Downloads", "Applications"])
        #expect(groups[0].items.map(\.kind) == [.home, .desktop, .documents, .downloads, .applications])
        #expect(groups[2].items.map(\.title) == ["Google Drive"])
        #expect(groups[3].items.map(\.title) == ["Projects"])
    }

    @Test func homeAlwaysButMissingStandardFoldersLeftOut() {
        let groups = build(current: nil, existing: ["/Users/test/Documents"])
        #expect(groups[0].items.map(\.title) == ["Home", "Documents"])
    }

    @Test func startupDiskFirstThenVolumesByNameEjectableMarked() {
        let groups = build(current: nil, volumes: [usb, share, archive, startup])
        let volumes = groups.first { $0.section == .volumes }?.items ?? []
        // 047 FR-002: the network share is listed under Network, not Volumes.
        #expect(volumes.map(\.title) == ["Macintosh HD", "Archive", "USB ⏏"])
        #expect(volumes[0].kind == .startupDisk)
        #expect(volumes[2].kind == .volume(ejectable: true, network: false))
        #expect(volumes[1].tooltip == "/Volumes/Archive")
        let network = groups.first { $0.section == .network }?.items ?? []
        #expect(network.map(\.title) == ["Share ⏏"])
        #expect(network[0].kind == .volume(ejectable: true, network: true))
        #expect(network[0].tooltip == "/Volumes/Share, network volume")
    }

    @Test func volumeWithoutNameUsesItsFolderName() {
        let groups = build(current: nil, volumes: [startup, LocationVolume(name: "", url: url("/Volumes/Untitled"))])
        #expect(rows(groups).contains { $0.title == "Untitled" && $0.path == "/Volumes/Untitled" })
    }

    // MARK: Cloud drives (019), present or absent

    @Test func noCloudDriveMeansNoSection() {
        let groups = build(current: "/Users/test", cloud: [])
        #expect(!groups.contains { $0.section == .cloud })
        #expect(groups.map(\.section) == [.places, .volumes])
    }

    @Test func cloudDrivesKeepDiscoveryOrderAndTitles() {
        let second = CloudDrive(provider: .googleDrive, root: url("/Users/test/Library/CloudStorage/GoogleDrive-other@example.com"),
                                account: "other@example.com")
        let groups = build(current: nil, cloud: [googleDrive, second, iCloud])
        let cloud = groups.first { $0.section == .cloud }?.items ?? []
        #expect(cloud.map(\.title) == ["Google Drive — user@example.com", "Google Drive — other@example.com", "iCloud Drive"])
        #expect(cloud[0].kind == .cloud(.googleDrive))
        #expect(cloud[0].path == gDrive)
    }

    @Test func cloudDiscoveryOnATemporaryHomeFeedsTheMenu() throws {
        let tmp = FileManager.default.temporaryDirectory.appending(path: "loc-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: tmp) }
        // No CloudStorage folder at all: no section.
        var groups = LocationMenu.build(current: tmp, home: tmp, volumes: [startup], cloud: CloudDrives.discover(home: tmp),
                                        favorites: [])
        #expect(!groups.contains { $0.section == .cloud })
        let container = tmp.appending(path: "Library/CloudStorage/GoogleDrive-user@example.com", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: container, withIntermediateDirectories: true)
        groups = LocationMenu.build(current: container, home: tmp, volumes: [startup], cloud: CloudDrives.discover(home: tmp),
                                    favorites: [])
        let cloud = groups.first { $0.section == .cloud }?.items ?? []
        #expect(cloud.map(\.title) == ["Google Drive"])
        #expect(cloud.first?.isCurrent == true)
    }

    // MARK: Favorites and duplicates

    @Test func favoritesDedupedAgainstEarlierRowsAndDimmedWhenMissing() {
        let favorites = [Favorite(path: "/Users/test/Desktop"), Favorite(path: "/Applications"),
                         Favorite(path: gDrive), Favorite(path: "/Users/test/Projects"),
                         Favorite(path: "/Users/test/Gone", label: "Old"), Favorite(path: "/Users/test/Projects")]
        let groups = build(current: nil, favorites: favorites, available: { $0 != "/Users/test/Gone" })
        let favs = groups.first { $0.section == .favorites }?.items ?? []
        #expect(favs.map(\.title) == ["Projects", "Old"])
        #expect(favs.map(\.kind) == [.favorite(available: true), .favorite(available: false)])
        #expect(Set(rows(groups).map(\.path)).count == rows(groups).count)
    }

    @Test func onlyDuplicateFavoritesMeansNoFavoritesSection() {
        let groups = build(current: nil, favorites: [Favorite(path: "/Users/test/Documents"), Favorite(path: "/")])
        #expect(!groups.contains { $0.section == .favorites })
    }

    // MARK: The checked row (cmdr's checkmark)

    @Test func closestContainingRowIsChecked() {
        #expect(checked(build(current: "/Users/test")) == ["Home"])
        #expect(checked(build(current: "/Users/test/Music/Live")) == ["Home"])
        #expect(checked(build(current: "/Users/test/Documents/Taxes/2026")) == ["Documents"])
        #expect(checked(build(current: gDrive + "/My Drive/Reports")) == ["Google Drive"])
        #expect(checked(build(current: "/Volumes/USB/Photos")) == ["USB ⏏"])
        #expect(checked(build(current: "/usr/local")) == ["Macintosh HD"])
        #expect(checked(build(current: "/Applications/Utilities")) == ["Applications"])
        #expect(checked(build(current: nil)).isEmpty)
    }

    @Test func favoritesAreNeverChecked() {
        let groups = build(current: "/Users/test/Projects/app", favorites: [Favorite(path: "/Users/test/Projects")])
        #expect(checked(groups) == ["Home"])
    }

    @Test func prefixOfANameIsNotContainment() {
        // "/Users/test/Documents2" is not inside Documents.
        #expect(checked(build(current: "/Users/test/Documents2")) == ["Home"])
        #expect(checked(build(current: "/Volumes/USB2", volumes: [startup, usb])) == ["Macintosh HD"])
    }

    @Test func trailingSlashesDoNotMatter() {
        #expect(checked(build(current: "/Users/test/Downloads/")) == ["Downloads"])
    }

    // MARK: Hotkeys

    @Test func firstNineNonFavoriteRowsGetDigits() {
        let more = (1...5).map { LocationVolume(name: "Disk \($0)", url: url("/Volumes/Disk\($0)")) }
        let groups = build(current: nil, volumes: [startup] + more, favorites: [Favorite(path: "/Users/test/Projects")])
        let all = rows(groups)
        let digits = all.compactMap(\.hotkey)
        #expect(digits == (1...9).map(String.init))
        #expect(all.prefix(9).allSatisfy { $0.hotkey != nil })
        #expect(all.filter { $0.kind.isFavorite }.allSatisfy { $0.hotkey == nil })
        #expect(all.first { $0.title == "Disk 4" }?.hotkey == nil)
    }

    @Test func hotkeysRunAcrossSections() {
        let groups = build(current: nil, existing: [])
        // Home 1, Macintosh HD 2, USB 3, Google Drive 4.
        #expect(rows(groups).map(\.hotkey) == ["1", "2", "3", "4"])
    }

    // MARK: The tab strip's button (path only)

    @Test func buttonKindFromPathAlone() {
        #expect(LocationMenu.buttonKind(for: url("/Users/test"), home: home) == .home)
        #expect(LocationMenu.buttonKind(for: url("/Users/test/Desktop/x"), home: home) == .desktop)
        #expect(LocationMenu.buttonKind(for: url("/Users/test/Documents"), home: home) == .documents)
        #expect(LocationMenu.buttonKind(for: url("/Users/test/Downloads/a/b"), home: home) == .downloads)
        #expect(LocationMenu.buttonKind(for: url(gDrive + "/My Drive"), home: home) == .cloud(.googleDrive))
        #expect(LocationMenu.buttonKind(for: url("/Applications/Utilities"), home: home) == .applications)
        #expect(LocationMenu.buttonKind(for: url("/Volumes/USB/x"), home: home) == .volume(ejectable: false, network: false))
        #expect(LocationMenu.buttonKind(for: url("/usr"), home: home) == .startupDisk)
        #expect(LocationMenu.buttonKind(for: url("/Volumes"), home: home) == .startupDisk)
        #expect(LocationMenu.buttonKind(for: nil, home: home) == .startupDisk)
    }

    @Test func buttonNameNeverShowsTheAccount() {
        #expect(LocationMenu.buttonName(for: url(gDrive + "/My Drive"), home: home, startupName: "Macintosh HD") == "Google Drive")
        #expect(LocationMenu.buttonName(for: url("/Volumes/USB/x"), home: home, startupName: "Macintosh HD") == "USB")
        #expect(LocationMenu.buttonName(for: url("/etc"), home: home, startupName: "Macintosh HD") == "Macintosh HD")
        #expect(LocationMenu.buttonName(for: url("/Users/test/Music"), home: home, startupName: "Macintosh HD") == "Home")
    }

    @Test func symbolsAndTexts() {
        #expect(LocationKind.cloud(.googleDrive).symbolName == "cloud")
        #expect(LocationKind.volume(ejectable: true, network: false).symbolName == "externaldrive")
        #expect(LocationKind.volume(ejectable: false, network: true).symbolName == "network")
        #expect(LocationKind.favorite(available: false).symbolName == "star.slash")
        #expect(LocationText.buttonTooltip("Google Drive", side: .left) == "Google Drive — Change location (⌥F1)")
        #expect(LocationText.buttonTooltip("Home", side: .right) == "Home — Change location (⌥F2)")
        #expect(LocationText.menuTitle(.left) == "Left Pane Location…")
        #expect(LocationText.gone("USB") == "USB isn’t available right now.")
        #expect(Shortcut.leftLocation == Shortcut(.f1, option: true))
        #expect(Shortcut.rightLocation == Shortcut(.f2, option: true))
    }
}

// MARK: - 030 SFTP section (T037)

@Suite struct LocationMenuSFTPTests {
    let home = URL(filePath: "/Users/test", directoryHint: .isDirectory)

    func build(_ list: ConnectionList?, current: ConnectionID? = nil) -> [LocationGroup] {
        LocationMenu.build(current: nil, home: home,
                           volumes: [LocationVolume(name: "Macintosh HD", url: URL(filePath: "/"), isStartup: true)],
                           cloud: [CloudDrive(provider: .iCloudDrive,
                                              root: URL(filePath: "/Users/test/Library/Mobile Documents/com~apple~CloudDocs"),
                                              account: nil)],
                           favorites: [Favorite(path: "/Users/test/Projects")], connections: list,
                           currentConnection: current, isFolder: { _ in false })
    }

    @Test func sectionComesAfterCloudWithRecentsAllAndNew() throws {
        var list = ConnectionList()
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        for (index, name) in ["a", "b", "c", "d", "e", "f"].enumerated() {
            list.save(Connection(name: name, host: "\(name).example.com", user: "deploy",
                                 lastUsed: base.addingTimeInterval(Double(index))))
        }
        list.save(Connection(name: "never", host: "n"))
        let current = list.connections[4].id
        let groups = build(list, current: current)
        #expect(groups.map(\.section) == [.places, .volumes, .cloud, .sftp, .favorites])
        let sftp = try #require(groups.first { $0.section == .sftp })
        #expect(sftp.items.map(\.title) == ["f", "e", "d", "c", "b", "All Connections…", "New Connection…"])
        #expect(sftp.items.filter(\.isCurrent).map(\.title) == ["e"])
        #expect(sftp.items[0].kind == .connection(list.connections[5].id))
        #expect(sftp.items[0].kind.symbolName == "server.rack")
        #expect(sftp.items[0].tooltip == "deploy@f.example.com")
        #expect(sftp.items[5].kind == .allConnections && sftp.items[6].kind == .newConnection)
        #expect(LocationSection.sftp.title == "SFTP")
        // Digits continue over the SFTP rows (020's first nine), never on favourites.
        let digits = groups.flatMap(\.items).compactMap(\.hotkey)
        #expect(digits == ["1", "2", "3", "4", "5", "6", "7", "8", "9"])
        #expect(groups.last?.items.allSatisfy { $0.hotkey == nil } == true)
        // Nothing local is checked for a remote pane.
        #expect(groups.flatMap(\.items).filter(\.isCurrent).count == 1)
    }

    @Test func withoutSavedConnectionsOnlyAllAndNew() throws {
        let groups = build(ConnectionList())
        let sftp = try #require(groups.first { $0.section == .sftp })
        #expect(sftp.items.map(\.kind) == [.allConnections, .newConnection])
        #expect(build(nil).allSatisfy { $0.section != .sftp })
    }
}
