import AppKit
@testable import BrowserCore
@testable import FileManagerApp
import Testing
@testable import SSHTestSupport

/// 047 T017 (offline): the Network list in a whole window, with a fake discovery, resolver, share lister and mounter.
/// Nothing here touches the network, Bonjour, /Volumes or the keychain (constitution 4.0.0 VII); the real services
/// are covered by `NetworkServicesTests` against the local network target.
@MainActor
@Suite(.serialized) struct NetworkListTests {
    final class FakeDiscovery: NetworkDiscovering {
        var onChange: ((Set<NetworkService>) -> Void)?
        private(set) var running = false
        func start() { running = true }
        func stop() { running = false }
        func found(_ names: String...) { onChange?(Set(names.map { NetworkService(name: $0, kind: .smb) })) }
    }

    final class FakeMounter: ShareMounting {
        struct Call: Equatable { let url: URL; let guest: Bool; let allowUI: Bool; var readOnly = false }
        var calls: [Call] = []
        var answers: [Result<URL, NetworkFailure>] = []
        var unmounted: [URL] = []

        func mount(_ url: URL, guest: Bool, allowUI: Bool, readOnly: Bool,
                   completion: @escaping @MainActor (Result<URL, NetworkFailure>) -> Void) -> Cancellable? {
            calls.append(Call(url: url, guest: guest, allowUI: allowUI, readOnly: readOnly))
            let answer = answers.isEmpty ? .failure(.other(1)) : answers.removeFirst()
            DispatchQueue.main.async { completion(answer) }
            return nil
        }

        func unmount(_ point: URL, completion: @escaping @MainActor (Bool) -> Void) {
            unmounted.append(point)
            DispatchQueue.main.async { completion(true) }
        }
    }

    final class NoWork: Cancellable { func cancel() {} }
    final class Counter { var value = 0 }

    struct Rig {
        let app: AppRig
        let pane: PaneViewController
        let list: NetworkListView
        let discovery: FakeDiscovery
        let mounter: FakeMounter
        let resolves: Counter
    }

    static let nas = NetworkEndpoint(host: "nas.local", port: nil, kind: .smb)

    func rig(shares: Result<[String], NetworkFailure> = .success(["media", "public"]),
             mounted: [MountedShare] = []) async throws -> Rig {
        let app = try AppRig()
        let pane = app.controller.left
        let list = pane.networkList
        let discovery = FakeDiscovery()
        let mounter = FakeMounter()
        list.makeDiscovery = { discovery }
        list.mounter = mounter
        let resolves = Counter()
        list.resolve = { _ in
            resolves.value += 1
            return Self.nas
        }
        list.listShares = { _, completion in
            DispatchQueue.main.async { completion(shares) }
            return NoWork()
        }
        list.mountedShares = { mounted }
        // The popover is drawn but never put on screen (no window shows in tests).
        list.presentPopover = { _, _, _ in }
        // The start folder has landed (a landing clears the pane's notice).
        #expect(await app.wait(20) { pane.model.folder != nil })
        return Rig(app: app, pane: pane, list: list, discovery: discovery, mounter: mounter, resolves: resolves)
    }

    // MARK: Showing and hiding (FR-010, FR-011, FR-040)

    @Test func discoveryRunsOnlyWhileTheListShows() async throws {
        let r = try await rig()
        defer { r.app.close() }
        #expect(!r.discovery.running)
        #expect(r.list.isHidden)
        r.pane.showNetwork()
        #expect(r.discovery.running)
        #expect(!r.list.isHidden)
        #expect(r.pane.showsNetwork)
        r.list.perform(.close)
        #expect(!r.discovery.running)
        #expect(r.list.isHidden)
        #expect(!r.pane.showsNetwork)
        #expect(r.list.browser.rows == NetworkBrowser().rows) // nothing kept
    }

    @Test func computersAppearAndTheCursorTakesTheFirst() async throws {
        let r = try await rig()
        defer { r.app.close() }
        r.pane.showNetwork()
        r.discovery.found("Studio", "NAS")
        #expect(r.list.browser.rows.map(\.name) == ["NAS", "Studio", NetworkText.connectToServer])
        #expect(r.list.cursorIndex == 0)
        #expect(r.list.table.numberOfRows == 3)
    }

    @Test func anotherFolderClosesTheList() async throws {
        let r = try await rig()
        defer { r.app.close() }
        r.pane.showNetwork()
        r.pane.model.open(folder: r.app.folder)
        #expect(await r.app.wait(20) { !r.pane.showsNetwork })
        #expect(!r.discovery.running)
    }

    @Test func fileCommandsAreOffWhileTheListShows() async throws {
        let r = try await rig()
        defer { r.app.close() }
        r.pane.showNetwork()
        #expect(r.pane.functionKeyContext == .none)
        let copy = NSMenuItem(title: "Copy", action: #selector(MainWindowController.selectAll(_:)), keyEquivalent: "")
        #expect(!r.app.controller.validateMenuItem(copy))
        let network = NSMenuItem(title: "Network", action: #selector(MainWindowController.goNetworkCommand(_:)),
                                 keyEquivalent: "")
        #expect(r.app.controller.validateMenuItem(network))
    }

    @Test func goNetworkShowsTheListInTheActivePane() async throws {
        let r = try await rig()
        defer { r.app.close() }
        r.app.controller.goNetworkCommand(nil)
        #expect(r.app.controller.left.showsNetwork || r.app.controller.right.showsNetwork)
    }

    // MARK: Shares and mounting (FR-020, FR-022)

    @Test func aComputerShowsItsSharesThenUpLeaves() async throws {
        let r = try await rig()
        defer { r.app.close() }
        r.pane.showNetwork()
        r.discovery.found("NAS")
        r.list.perform(.open)
        #expect(await r.app.wait(20) { r.list.browser.rows.count == 3 })
        #expect(r.list.browser.rows.map(\.name) == ["..", "media", "public"])
        #expect(r.list.cursorIndex == 1)
        r.list.perform(.up)
        #expect(r.list.browser.rows.map(\.name) == ["NAS", NetworkText.connectToServer])
    }

    @Test func aShareMountsAsGuestThenOpensInThePane() async throws {
        let r = try await rig()
        defer { r.app.close() }
        r.mounter.answers = [.success(r.app.start)]
        r.pane.showNetwork()
        r.discovery.found("NAS")
        r.list.perform(.open)
        #expect(await r.app.wait(20) { r.list.browser.rows.count == 3 })
        r.list.perform(.open) // media
        #expect(await r.app.wait(20) { !r.pane.showsNetwork })
        #expect(r.mounter.calls == [.init(url: Self.nas.url(share: "media"), guest: true, allowUI: false)])
        #expect(r.pane.model.folder?.standardizedFileURL == r.app.start.standardizedFileURL)
        #expect(!r.discovery.running)
    }

    @Test func aRefusedGuestGoesToMacOSSignInOnce() async throws {
        let r = try await rig()
        defer { r.app.close() }
        r.mounter.answers = [.failure(.notFound), .failure(.signInNeeded)]
        r.pane.showNetwork()
        r.discovery.found("NAS")
        r.list.perform(.open)
        #expect(await r.app.wait(20) { r.list.browser.rows.count == 3 })
        r.list.perform(.open)
        #expect(await r.app.wait(20) { r.mounter.calls.count == 2 && !r.list.isBusy })
        #expect(r.mounter.calls.map(\.allowUI) == [false, true])
        #expect(r.mounter.calls.map(\.guest) == [true, false])
        #expect(r.pane.model.notice == NetworkText.failure(.signInNeeded, name: "media"))
        #expect(r.pane.showsNetwork)
    }

    @Test func aServerThatWantsAPasswordGoesToMacOSAtOnce() async throws {
        let r = try await rig(shares: .failure(.signInNeeded))
        defer { r.app.close() }
        r.mounter.answers = [.failure(.cancelled)]
        r.pane.showNetwork()
        r.discovery.found("NAS")
        r.list.perform(.open)
        #expect(await r.app.wait(20) { r.mounter.calls.count == 1 && !r.list.isBusy })
        #expect(r.mounter.calls == [.init(url: Self.nas.serverURL, guest: false, allowUI: true)])
        // A cancel says nothing more.
        #expect(r.pane.model.notice != NetworkText.failure(.signInNeeded, name: "NAS"))
    }

    @Test func aMountedShareOpensWithoutMountingAndEjects() async throws {
        let point = URL(filePath: "/Volumes/media", directoryHint: .isDirectory)
        let mounted = try #require(MountedShare(from: "//guest@nas.local/media", on: point))
        let r = try await rig(mounted: [mounted])
        defer { r.app.close() }
        r.pane.showNetwork()
        r.discovery.found("NAS")
        r.list.perform(.open)
        #expect(await r.app.wait(20) { r.list.browser.rows.count == 3 })
        #expect(r.list.browser.rows.dropFirst().first?.state == NetworkText.mounted)
        r.list.perform(.eject)
        #expect(await r.app.wait(20) { r.mounter.unmounted == [point] })
        #expect(r.mounter.calls.isEmpty)
    }

    @Test func aShareMountedMeanwhileOpensItsMount() async throws {
        let point = URL(filePath: "/Volumes/media", directoryHint: .isDirectory)
        let r = try await rig()
        defer { r.app.close() }
        r.mounter.answers = [.failure(.other(17))] // EEXIST
        r.pane.showNetwork()
        r.discovery.found("NAS")
        r.list.perform(.open)
        #expect(await r.app.wait(20) { r.list.browser.rows.count == 3 })
        // Mounted by someone else after the list was read.
        let mounted = try #require(MountedShare(from: "//nas.local/media", on: point))
        r.list.mountedShares = { [mounted] }
        r.list.perform(.open)
        #expect(await r.app.wait(20) { !r.pane.showsNetwork })
        #expect(r.mounter.calls.count == 1)
    }

    @Test func anUnreachableServerIsANotice() async throws {
        let r = try await rig(shares: .failure(.unreachable))
        defer { r.app.close() }
        r.pane.showNetwork()
        r.discovery.found("NAS")
        r.list.perform(.open)
        #expect(await r.app.wait(20) { !r.list.isBusy })
        #expect(r.pane.model.notice == NetworkText.unreachable("NAS"))
        #expect(r.mounter.calls.isEmpty) // no dialog for a server that isn't there
    }

    // MARK: Properties (FR-050–052)

    @Test func infoShowsAComputerLookingItUpOnlyWhenAsked() async throws {
        let r = try await rig()
        defer { r.app.close() }
        r.pane.showNetwork()
        r.discovery.found("NAS")
        #expect(r.pane.commandsState.infoEnabled) // ⓘ is on for a computer
        #expect(r.resolves.value == 0)
        #expect(r.app.controller.sidePanel == nil)
        r.app.controller.infoPanelCommand(nil) // ⌃L
        let panel = try #require(r.app.controller.sidePanel)
        #expect(panel.kind == .info)
        #expect(await r.app.wait(20) { panel.shownText.contains("smb://nas.local") }, "\(panel.shownText)")
        #expect(panel.shownText.contains("NAS") && panel.shownText.contains(NetworkText.infoHost))
        #expect(r.resolves.value == 1)
        // ⌘I now opens the popover; the lookup isn't repeated.
        r.pane.getInfoCommand(nil)
        #expect(r.list.propertiesPopover != nil)
        #expect(r.resolves.value == 1)
        // Connect to Server has no properties: ⓘ is off.
        r.list.moveCursor(to: 1)
        #expect(!r.pane.commandsState.infoEnabled)
        #expect(!r.list.infoAvailable)
    }

    @Test func infoFollowsTheCursorIntoTheShares() async throws {
        let point = URL(filePath: "/Volumes/media", directoryHint: .isDirectory)
        let mounted = try #require(MountedShare(from: "//nas.local/media", on: point))
        let r = try await rig(mounted: [mounted])
        defer { r.app.close() }
        r.pane.showNetwork()
        r.discovery.found("NAS")
        r.app.controller.infoPanelCommand(nil) // ⌃L stays on over the list
        let panel = try #require(r.app.controller.sidePanel)
        r.list.perform(.open)
        #expect(await r.app.wait(20) { r.list.browser.rows.count == 3 })
        #expect(r.list.mountPointUnderCursor == point) // ⌘I here: Finder's Get Info of /Volumes/media
        #expect(await r.app.wait(20) { panel.shownText.contains("/Volumes/media") }, "\(panel.shownText)")
        #expect(panel.shownText.contains("smb://nas.local/media"))
        r.list.moveCursor(to: 2) // public, not mounted
        #expect(r.list.mountPointUnderCursor == nil)
        #expect(await r.app.wait(20) { panel.shownText.contains("smb://nas.local/public") })
        #expect(panel.shownText.contains(NetworkText.notMounted))
    }

    @Test func theInfoButtonOpensThePopoverAndItFillsIn() async throws {
        let r = try await rig()
        defer { r.app.close() }
        r.pane.showNetwork()
        r.discovery.found("NAS")
        #expect(r.resolves.value == 0)
        r.pane.getInfoHere() // ⓘ
        let popover = try #require(r.list.propertiesPopover)
        #expect(r.app.controller.sidePanel == nil) // not the side panel
        #expect(popover.properties.title == "NAS")
        #expect(await r.app.wait(20) { popover.properties.address == "smb://nas.local" }, "\(popover.properties)")
        #expect(r.resolves.value == 1)
        #expect(popover.buttonTitles == [NetworkText.copyAddress, L10n.tr("common.open")])
        // Copy Address: the app's clipboard (a private one in tests), and the popover closes.
        popover.press(0)
        #expect(Clipboard.board.string(forType: .string) == "smb://nas.local")
        #expect(r.list.propertiesPopover == nil)
    }

    @Test func thePopoverClosesWhenTheCursorMovesAndOpensTheRow() async throws {
        let r = try await rig()
        defer { r.app.close() }
        r.pane.showNetwork()
        r.discovery.found("NAS", "Studio")
        r.list.showProperties()
        #expect(r.list.propertiesPopover != nil)
        r.list.moveCursor(to: 1)
        #expect(r.list.propertiesPopover == nil)
        // Open on a computer does what Return does: its shares.
        r.list.moveCursor(to: 0)
        r.list.showProperties()
        let popover = try #require(r.list.propertiesPopover)
        #expect(await r.app.wait(20) { popover.properties.address != nil })
        popover.press(1)
        #expect(await r.app.wait(20) { r.list.browser.rows.first?.name == ".." })
        #expect(r.list.browser.rows.map(\.name) == ["..", "media", "public"])
        // A share not mounted: Copy Address, Mount; Mount mounts it.
        r.mounter.answers = [.success(r.app.start)]
        r.list.showProperties()
        let share = try #require(r.list.propertiesPopover)
        #expect(share.buttonTitles == [NetworkText.copyAddress, NetworkText.mount])
        #expect(share.properties.subtitle == NetworkText.shareSubtitle("NAS"))
        share.press(1)
        #expect(await r.app.wait(20) { !r.pane.showsNetwork })
        #expect(r.mounter.calls.first?.url == Self.nas.url(share: "media"))
    }

    @Test func aMountedSharesPopoverEjects() async throws {
        let point = URL(filePath: "/Volumes/media", directoryHint: .isDirectory)
        let mounted = try #require(MountedShare(from: "//nas.local/media", on: point))
        let r = try await rig(mounted: [mounted])
        defer { r.app.close() }
        r.pane.showNetwork()
        r.discovery.found("NAS")
        r.list.perform(.open)
        #expect(await r.app.wait(20) { r.list.browser.rows.count == 3 })
        r.list.showProperties()
        let popover = try #require(r.list.propertiesPopover)
        #expect(popover.buttonTitles == [NetworkText.eject, L10n.tr("common.open")])
        #expect(popover.properties.rows.contains { $0.value == "/Volumes/media" })
        popover.press(0)
        #expect(await r.app.wait(20) { r.mounter.unmounted == [point] })
        #expect(r.list.propertiesPopover == nil)
    }

    @Test func aComputerThatDoesNotAnswerOffersConnectToServer() async throws {
        let r = try await rig()
        defer { r.app.close() }
        r.list.resolve = { _ in nil }
        r.pane.showNetwork()
        r.discovery.found("Gone")
        r.list.showProperties()
        let popover = try #require(r.list.propertiesPopover)
        #expect(await r.app.wait(20) { popover.properties.notFound })
        #expect(popover.properties.note == NetworkText.notFoundNote)
        #expect(popover.buttonTitles == [NetworkText.connectToServer])
        // ..and nothing on Connect to Server itself.
        r.list.moveCursor(to: 1)
        r.list.showProperties()
        #expect(r.list.propertiesPopover == nil)
    }

    @Test func whatIsUnderTheListIsHiddenAndItsCommandsAreOff() async throws {
        let r = try await rig()
        defer { r.app.close() }
        #expect(!r.pane.scrollView.isHidden)
        r.pane.showNetwork()
        #expect(r.pane.scrollView.isHidden) // its header's "Sort by…" tip no longer shows through
        let copyPath = NSMenuItem(title: "", action: #selector(PaneViewController.copyPathCommand(_:)), keyEquivalent: "")
        #expect(!r.pane.validateMenuItem(copyPath))
        let switchPane = NSMenuItem(title: "", action: #selector(PaneCommands.switchPane(_:)), keyEquivalent: "")
        #expect(r.pane.validateMenuItem(switchPane))
        r.list.perform(.close)
        #expect(!r.pane.scrollView.isHidden)
        #expect(r.pane.validateMenuItem(copyPath))
    }

    // MARK: Connect to Server (FR-030)

    @Test func aTypedAddressMountsOrIsRefused() async throws {
        let r = try await rig()
        defer { r.app.close() }
        r.mounter.answers = [.success(r.app.start)]
        r.pane.connect(to: "smb://user:secret@nas.local/media")
        #expect(r.pane.model.notice == NetworkText.addressProblem(.hasPassword))
        #expect(r.mounter.calls.isEmpty)
        r.pane.connect(to: "smb://nas.local/media")
        #expect(await r.app.wait(20) { !r.mounter.calls.isEmpty && !r.list.isBusy })
        #expect(r.mounter.calls.first?.guest == true)
    }
}

/// 047 T017 (network suite, FM_NETWORK_TESTS=1): the whole path in a window against the network target: real
/// Bonjour, real `smbutil`, a real NetFS guest mount, but into a temporary folder (never /Volumes).
@MainActor
@Suite("Network list: network suite", .serialized, .enabled(if: NetworkTarget.enabled, NetworkTarget.disabledReason))
struct NetworkListNetworkTests {
    @Test func theNASIsFoundListedMountedOpenedAndEjected() async throws {
        try await NetworkTarget.ensureUp()
        try await NetworkTarget.exclusively { () async throws in try await wholePath() }
    }

    private func wholePath() async throws {
        let app = try AppRig()
        defer { app.close() }
        let mountFolder = app.folder.appending(path: "mnt", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: mountFolder, withIntermediateDirectories: true)
        let mounter = ShareMounter(mountDirectory: mountFolder)
        let pane = app.controller.left
        let list = pane.networkList
        list.mounter = mounter
        #expect(await app.wait(20) { pane.model.folder != nil })
        pane.showNetwork()
        // The list's own discovery (the global count is shared with suites running alongside).
        let discovery = try #require(list.discovery as? NetworkDiscovery)
        #expect(discovery.isRunning)
        #expect(await app.wait(15) { list.browser.rows.contains { $0.name == "AFM Dev NAS" } },
                "\(list.browser.rows.map(\.name))")
        let row = try #require(list.browser.rows.firstIndex { $0.name == "AFM Dev NAS" })
        list.moveCursor(to: row)
        list.perform(.open)
        #expect(await app.wait(20) { list.browser.rows.contains { $0.name == "public" } && !list.isBusy },
                "\(list.browser.rows.map(\.name)) \(pane.model.notice ?? "")")
        #expect(list.browser.rows.map(\.name) == ["..", "lab", "media", "private", "public"])

        // `lab`: this test's own share (macOS mounts a share only once; the other suites mount the others).
        let labRow = try #require(list.browser.rows.firstIndex { $0.name == "lab" })
        list.moveCursor(to: labRow)
        list.perform(.open)
        #expect(await app.wait(20) { !pane.showsNetwork }, "\(pane.model.notice ?? "")")
        let start = pane.model.folder
        #expect(await app.wait(10) { pane.model.folder != start })
        let point = try #require(pane.model.folder)
        defer { if NetworkTarget.isMounted(point) { NetworkMount(point: point).unmount() } }
        #expect(NetworkTarget.isMounted(point))
        #expect(point.resolvingSymlinksInPath().path.hasPrefix(mountFolder.resolvingSymlinksInPath().path))
        #expect(!discovery.isRunning && list.discovery == nil) // the list closed: discovery stopped

        // Back in the list, the share shows as mounted and ⌘E ejects it.
        pane.model.open(folder: try #require(start))
        #expect(await app.wait { pane.model.folder == start })
        pane.showNetwork()
        #expect(await app.wait(15) { list.browser.rows.contains { $0.name == "AFM Dev NAS" } })
        list.moveCursor(to: try #require(list.browser.rows.firstIndex { $0.name == "AFM Dev NAS" }))
        list.perform(.open)
        #expect(await app.wait(20) { list.browser.rows.contains { $0.name == "lab" } && !list.isBusy })
        let mountedRow = try #require(list.browser.rows.firstIndex { $0.name == "lab" })
        #expect(list.browser.rows[mountedRow].state == NetworkText.mounted)
        list.moveCursor(to: mountedRow)
        list.perform(.eject)
        #expect(await app.wait(15) { !NetworkTarget.isMounted(point) })
        let second = try #require(list.discovery as? NetworkDiscovery)
        pane.hideNetwork(refocus: false)
        #expect(!second.isRunning && list.discovery == nil)
    }
}
