import Foundation
import Testing
@testable import BrowserCore

/// 047 T012/T013: the Network list as data and the location menu's Network section, offline.
@Suite struct NetworkBrowserTests {
    let nas = NetworkService(name: "AFM Dev NAS", kind: .smb)
    let studio = NetworkService(name: "AFM Dev Studio", kind: .smb)
    let capsule = NetworkService(name: "Old Capsule", kind: .afp)
    let endpoint = NetworkEndpoint(host: "afm-dev-nas.local.", port: 14450, kind: .smb)

    func names(_ browser: NetworkBrowser) -> [String] { browser.rows.map(\.name) }

    // MARK: Computers (FR-010, FR-012)

    @Test func emptyListOffersConnectToServerOnly() {
        let browser = NetworkBrowser()
        #expect(browser.rows == [.connectToServer] && browser.isEmpty)
        #expect(browser.action(for: .open) == .connectToServer)
        #expect(browser.statusLine == "Computers: 0")
    }

    @Test func computersAppearSortedAndConnectToServerStaysLast() {
        var browser = NetworkBrowser()
        browser.update(services: [studio, nas, capsule])
        #expect(names(browser) == ["AFM Dev NAS", "AFM Dev Studio", "Old Capsule", "Connect to Server…"])
        #expect(browser.rows[2].kind == "AFP" && browser.rows[0].kind == "SMB")
        #expect(browser.statusLine == "Computers: 3")
    }

    @Test func theCursorStaysOnItsComputerAsOthersComeAndGo() {
        var browser = NetworkBrowser()
        browser.update(services: [studio, capsule])
        browser.select(.computer("old capsule"))
        #expect(browser.cursor == 1)
        browser.update(services: [studio, capsule, nas]) // NAS sorts first
        #expect(browser.cursorRow?.name == "Old Capsule" && browser.cursor == 2)
        browser.update(services: [nas, capsule])
        #expect(browser.cursorRow?.name == "Old Capsule")
    }

    @Test func aVanishedComputerLeavesTheCursorInPlace() {
        var browser = NetworkBrowser()
        browser.update(services: [nas, studio, capsule])
        browser.select(.computer("afm dev studio"))
        browser.update(services: [nas, capsule])
        #expect(browser.cursor == 1 && browser.cursorRow?.name == "Old Capsule")
    }

    @Test func searchingShowsInTheInfoLine() {
        var browser = NetworkBrowser()
        browser.setSearching(true)
        #expect(browser.infoLine == "Looking for computers…")
        browser.setSearching(false)
        #expect(browser.infoLine.isEmpty)
    }

    // MARK: Keys

    @Test func keysOnTheComputers() {
        var browser = NetworkBrowser()
        browser.update(services: [nas])
        #expect(browser.action(for: .open) == .openComputer(NetworkComputer(name: "AFM Dev NAS", kinds: [.smb])))
        #expect(browser.action(for: .up) == .close) // ⌫ at the top closes the list
        #expect(browser.action(for: .close) == .close)
        #expect(browser.action(for: .eject) == nil)
        #expect(browser.action(for: .connectToServer) == .connectToServer)
    }

    // MARK: Shares (FR-020, FR-022, FR-024)

    @Test func sharesShowWithUpAndTheirMountState() throws {
        var browser = NetworkBrowser()
        browser.update(services: [nas, studio])
        let computer = try #require(browser.computers.first)
        let media = try #require(MountedShare(from: "//guest:@afm-dev-nas.local:14450/media",
                                              on: URL(filePath: "/Volumes/media")))
        browser.update(mounted: [media])
        browser.showShares(["media", "private", "public"], of: computer, at: endpoint)
        #expect(names(browser) == ["..", "media", "private", "public"])
        #expect(browser.cursor == 1)
        #expect(browser.rows[1].state == "Mounted" && browser.rows[2].state == "Not mounted")
        #expect(browser.statusLine == "Shares: 3 · mounted: 1")
        #expect(browser.infoLine == "Shares of AFM Dev NAS (smb://afm-dev-nas.local:14450)")
        #expect(browser.action(for: .eject) == .eject(NetworkShare(name: "media", mountPoint: URL(filePath: "/Volumes/media"))))
        browser.moveCursor(to: 2)
        #expect(browser.action(for: .eject) == nil)
        #expect(browser.action(for: .open) == .openShare(NetworkShare(name: "private"), computer: computer, endpoint: endpoint))
        #expect(browser.action(for: .up) == .leaveShares(computer))
        browser.moveCursor(to: 0)
        #expect(browser.action(for: .open) == .leaveShares(computer))
    }

    @Test func leavingSharesPutsTheCursorOnTheComputerAndCountsItsMounts() throws {
        var browser = NetworkBrowser()
        browser.update(services: [nas, studio])
        let computer = try #require(browser.computers.first)
        browser.showShares(["media", "public"], of: computer, at: endpoint)
        let media = try #require(MountedShare(from: "//guest:@afm-dev-nas.local:14450/media",
                                              on: URL(filePath: "/Volumes/media")))
        browser.update(mounted: [media])
        #expect(browser.rows[1].state == "Mounted")
        browser.leaveShares()
        #expect(browser.level == .computers && browser.cursorRow?.name == "AFM Dev NAS")
        #expect(browser.rows[0].state == "Mounted: 1" && browser.rows[1].state == "")
    }

    @Test func discoveryWhileInSharesDoesNotDisturbThem() throws {
        var browser = NetworkBrowser()
        browser.update(services: [nas])
        let computer = try #require(browser.computers.first)
        browser.showShares(["media"], of: computer, at: endpoint)
        browser.update(services: [nas, studio])
        #expect(names(browser) == ["..", "media"] && browser.cursor == 1)
        browser.leaveShares()
        #expect(names(browser) == ["AFM Dev NAS", "AFM Dev Studio", "Connect to Server…"])
    }

    // MARK: The location menu (FR-001, FR-003)

    @Test func theMenuHasANetworkSectionWithMountedSharesThenTheNetworkRow() {
        let home = URL(filePath: "/Users/test", directoryHint: .isDirectory)
        let volumes = [
            LocationVolume(name: "Macintosh HD", url: URL(filePath: "/"), isStartup: true),
            LocationVolume(name: "media", url: URL(filePath: "/Volumes/media"), isNetwork: true),
            LocationVolume(name: "USB", url: URL(filePath: "/Volumes/USB"), isEjectable: true),
        ]
        let groups = LocationMenu.build(current: home, home: home, volumes: volumes, cloud: [], favorites: [],
                                        network: true, isFolder: { _ in false })
        #expect(groups.map(\.section) == [.places, .volumes, .network])
        #expect(groups[2].section.title == "Network")
        #expect(groups[2].items.map(\.title) == ["media ⏏", "Network"])
        #expect(groups[2].items[1].kind == .network && groups[2].items[1].path == LocationMenu.networkPath)
        #expect(groups[2].items[1].kind.symbolName == "globe")
        #expect(!groups[2].items[1].isCurrent)
        // Without `network` (an app that doesn't pass it) only the mounted shares are there.
        let plain = LocationMenu.build(current: home, home: home, volumes: volumes, cloud: [], favorites: [],
                                       isFolder: { _ in false })
        #expect(plain.first { $0.section == .network }?.items.map(\.title) == ["media ⏏"])
    }

    @Test func aPaneInsideAShareChecksTheShare() {
        let home = URL(filePath: "/Users/test", directoryHint: .isDirectory)
        let volumes = [LocationVolume(name: "media", url: URL(filePath: "/Volumes/media"), isNetwork: true)]
        let groups = LocationMenu.build(current: URL(filePath: "/Volumes/media/Albums"), home: home, volumes: volumes,
                                        cloud: [], favorites: [], network: true, isFolder: { _ in false })
        let network = groups.first { $0.section == .network }?.items ?? []
        #expect(network.map(\.isCurrent) == [true, false])
    }
}

extension NetworkBrowserTests {
    /// Regression: the first computers to arrive take the cursor from Connect to Server (Return opens a computer).
    @Test func firstComputersTakeTheCursor() {
        var browser = NetworkBrowser()
        browser.update(services: [studio])
        #expect(browser.cursor == 0 && browser.cursorRow?.name == "AFM Dev Studio")
        browser.moveCursor(to: 1) // the user chose Connect to Server: it stays there as computers come
        browser.update(services: [studio, nas])
        #expect(browser.cursorRow == .connectToServer)
    }

    // MARK: Info (FR-050)

    @Test func theInfoSectionSaysWhatTheRowIsAndWhereItAnswers() throws {
        var browser = NetworkBrowser()
        browser.update(services: [NetworkService(name: "NAS", kind: .smb)])
        let computer = try #require(browser.computers.first)
        let endpoint = NetworkEndpoint(host: "nas.local.", port: 14450, kind: .smb)
        // Not looked up yet: no address, the place is known.
        #expect(browser.cursorPlace?.computer == computer)
        #expect(browser.cursorPlace?.endpoint == nil)
        let row = try #require(browser.cursorRow)
        let unresolved = try #require(NetworkText.infoSection(row, computer: computer, endpoint: nil, resolving: true))
        #expect(unresolved.rows.map(\.value) == ["NAS", "SMB", NetworkText.infoResolving])
        browser.remember(endpoint, for: computer)
        #expect(browser.endpoint(for: computer) == endpoint)
        let resolvedRow = try #require(browser.cursorRow)
        let resolved = try #require(NetworkText.infoSection(resolvedRow, computer: computer,
                                                            endpoint: browser.cursorPlace?.endpoint))
        #expect(resolved.rows.map(\.value) == ["NAS", "SMB", "smb://nas.local:14450", "nas.local", "14,450"]
            || resolved.rows.map(\.value) == ["NAS", "SMB", "smb://nas.local:14450", "nas.local", "14450"])

        // A mounted share: its computer, its address, where it is mounted.
        let point = URL(filePath: "/Volumes/media", directoryHint: .isDirectory)
        let mounted = try #require(MountedShare(from: "//nas.local:14450/media", on: point))
        browser.update(mounted: [mounted])
        browser.showShares(["media"], of: computer, at: endpoint)
        let shareRow = try #require(browser.cursorRow)
        let share = try #require(NetworkText.infoSection(shareRow, computer: computer,
                                                         endpoint: browser.cursorPlace?.endpoint))
        #expect(share.rows.map(\.label).contains(L10n.tr("panel.row.mountedAt")))
        #expect(share.rows.contains { $0.value == "smb://nas.local:14450/media" })
        #expect(share.rows.contains { $0.value == "/Volumes/media" })
        #expect(share.rows.contains { $0.value == "NAS" })
        // `..` and Connect to Server have none.
        browser.moveCursor(to: 0)
        #expect(browser.cursorPlace == nil)
        #expect(NetworkText.infoSection(.connectToServer, computer: nil, endpoint: nil) == nil)
    }

    // MARK: The properties popover (FR-053)

    @Test func thePopoverSaysWhatEachRowIsAndOffersItsActions() throws {
        let computer = NetworkComputer(name: "NAS", kinds: [.smb])
        let endpoint = NetworkEndpoint(host: "nas.local", port: 14450, kind: .smb)
        let point = URL(filePath: "/Volumes/public", directoryHint: .isDirectory)
        let mounted = try #require(MountedShare(from: "//nas.local:14450/public", on: point))

        let looking = try #require(NetworkProperties.make(.computer(computer, mounted: 0), computer: computer,
                                                          endpoint: nil, resolving: true))
        #expect(looking.rows.first?.value == NetworkText.infoResolving)
        #expect(looking.address == nil)
        #expect(looking.buttons.map(\.enabled) == [false, true])

        let found = try #require(NetworkProperties.make(.computer(computer, mounted: 1), computer: computer,
                                                        endpoint: endpoint, resolving: false, mounted: [mounted]))
        #expect(found.subtitle == NetworkText.computerSubtitle("SMB"))
        #expect(found.address == "smb://nas.local:14450")
        #expect(found.rows.map(\.value) == ["smb://nas.local:14450", "nas.local", "14450", "public (/Volumes/public)"])
        #expect(found.buttons.map(\.action) == [.copyAddress("smb://nas.local:14450"), .open])
        #expect(found.buttons.last?.isDefault == true)

        let gone = try #require(NetworkProperties.make(.computer(computer, mounted: 0), computer: computer,
                                                       endpoint: nil, resolving: false))
        #expect(gone.notFound && gone.icon == .computerNotFound)
        #expect(gone.buttons.map(\.action) == [.connectToServer])

        let share = try #require(NetworkProperties.make(.share(NetworkShare(name: "media")), computer: computer,
                                                        endpoint: endpoint, resolving: false))
        #expect(share.title == "media" && share.subtitle == NetworkText.shareSubtitle("NAS"))
        #expect(share.buttons.map(\.action) == [.copyAddress("smb://nas.local:14450/media"), .mount])

        let mountedShare = try #require(NetworkProperties.make(.share(NetworkShare(name: "public", mountPoint: point)),
                                                               computer: computer, endpoint: endpoint, resolving: false,
                                                               space: (free: 1_000, total: 4_000)))
        #expect(mountedShare.icon == .mountedShare)
        #expect(mountedShare.rows.map(\.label).contains(L10n.tr("panel.row.available")))
        #expect(mountedShare.rows.contains { $0.value == "/Volumes/public" })
        #expect(mountedShare.buttons.map(\.action) == [.eject, .open])

        #expect(NetworkProperties.make(.connectToServer, computer: nil, endpoint: nil, resolving: false) == nil)
        #expect(NetworkProperties.make(.up(computer), computer: computer, endpoint: endpoint, resolving: false) == nil)
    }
}
