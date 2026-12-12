import AppKit
@testable import BrowserCore
import Foundation
@testable import FileManagerApp
@testable import SSHTestSupport
import Testing

/// 047 T015: the app's network services. Offline: how `smbutil`'s answers are read. Network suite (FM_NETWORK_TESTS=1):
/// discovery, resolving, share listing and NetFS mounting against the network target, real Bonjour and real SMB.
@Suite("Network services: offline") @MainActor
struct NetworkServicesOfflineTests {
    @Test func smbutilAnswersAreRead() {
        let ok = ShareLister.result(status: 0, reason: .exit, output: """
            Share                                           Type    Comments
            -------------------------------
            public                                          Disk
            IPC$                                            Pipe    IPC Service

            2 shares listed
            """, errors: "")
        #expect(ok == .success(["public"]))
        // The tool's real messages (research R1, R3, NetworkTargetTests).
        #expect(ShareLister.result(status: 77, reason: .exit, output: "",
                                   errors: "smbutil: server rejected the authentication: Authentication error")
            == .failure(.signInNeeded))
        #expect(ShareLister.result(status: 64, reason: .exit, output: "",
                                   errors: "smbutil: server connection failed: Connection refused") == .failure(.unreachable))
        #expect(ShareLister.result(status: 64, reason: .exit, output: "",
                                   errors: "smbutil: unable to list resources: Broken pipe") == .failure(.unreachable))
        #expect(ShareLister.result(status: 15, reason: .uncaughtSignal, output: "", errors: "") == .failure(.unreachable))
        #expect(ShareLister.result(status: 3, reason: .exit, output: "", errors: "odd") == .failure(.other(3)))
    }

    /// FR-040: nothing discovers until a list starts it, and stopping leaves nothing running.
    @Test func discoveryRunsOnlyBetweenStartAndStop() {
        let before = NetworkDiscovery.running
        let discovery = NetworkDiscovery()
        #expect(!discovery.isRunning && NetworkDiscovery.running == before)
        discovery.start()
        discovery.start()
        #expect(discovery.isRunning && NetworkDiscovery.running == before + 1)
        discovery.stop()
        discovery.stop()
        #expect(!discovery.isRunning && NetworkDiscovery.running == before)
    }

    @Test func aDroppedDiscoveryStops() {
        let before = NetworkDiscovery.running
        do {
            let discovery = NetworkDiscovery()
            discovery.start()
            #expect(NetworkDiscovery.running == before + 1)
        }
        #expect(NetworkDiscovery.running == before)
    }
}

@Suite("Network services: network suite", .serialized, .enabled(if: NetworkTarget.enabled, NetworkTarget.disabledReason))
@MainActor
struct NetworkServicesTests {
    let nasEndpoint = NetworkEndpoint(host: "afm-dev-nas.local", port: 14450, kind: .smb)
    let studioEndpoint = NetworkEndpoint(host: "afm-dev-studio.local", port: 14451, kind: .smb)
    /// Refusals are measured on the Vault, which no test signs in to (research R14).
    let vaultEndpoint = NetworkEndpoint(host: "afm-dev-vault.local", port: 14452, kind: .smb)
    let offlineEndpoint = NetworkEndpoint(host: "afm-dev-offline.local", port: 14459, kind: .smb)

    /// Waits up to `limit` for `condition`.
    func wait(_ limit: Duration = .seconds(10), _ condition: () -> Bool) async -> Bool {
        let clock = ContinuousClock()
        let end = clock.now + limit
        while clock.now < end {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return condition()
    }

    func temporaryFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "afm-net-\(LocalSSHServer.randomTag(8))", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    // MARK: Discovery (FR-011, FR-012)

    @Test func discoveryFindsTheTargetAndFollowsAComputerLeaving() async throws {
        try await NetworkTarget.ensureUp()
        let discovery = NetworkDiscovery()
        var seen = Set<NetworkService>()
        discovery.onChange = { seen = $0 }
        discovery.start()
        defer { discovery.stop() }
        let names = { Set(seen.map(\.name)) }
        #expect(await wait { names().isSuperset(of: ["AFM Dev NAS", "AFM Dev Studio", "AFM Dev Vault", "AFM Dev Offline"]) },
                "seen \(names().sorted())")
        #expect(seen.contains(NetworkService(name: "AFM Dev NAS", kind: .smb)))

        let temp = "AFM Dev Leaving \(LocalSSHServer.randomTag(4))"
        let advert = try NetworkTarget.advertise(name: temp, host: "afm-dev-leaving", port: 14457)
        #expect(await wait { names().contains(temp) })
        advert.terminate()
        advert.waitUntilExit()
        #expect(await wait { !names().contains(temp) })
    }

    @Test func stoppedDiscoveryReportsNothingMore() async throws {
        try await NetworkTarget.ensureUp()
        let discovery = NetworkDiscovery()
        var changes = 0
        discovery.onChange = { _ in changes += 1 }
        discovery.start()
        #expect(await wait { changes > 0 })
        discovery.stop()
        let after = changes
        let advert = try NetworkTarget.advertise(name: "AFM Dev After \(LocalSSHServer.randomTag(4))",
                                                 host: "afm-dev-after", port: 14456)
        defer { advert.terminate() }
        try await Task.sleep(for: .milliseconds(800))
        #expect(changes == after)
    }

    // MARK: Resolving (FR-014)

    @Test func resolvingGivesTheHostNameAndPort() async throws {
        try await NetworkTarget.ensureUp()
        let endpoint = await NetworkResolver.resolve(NetworkService(name: "AFM Dev NAS", kind: .smb))
        #expect(endpoint == nasEndpoint)
        #expect(await NetworkResolver.resolve(NetworkService(name: "AFM Dev Studio", kind: .smb)) == studioEndpoint)
    }

    @Test func resolvingAnUnknownComputerGivesUpInTime() async throws {
        try await NetworkTarget.ensureUp()
        let started = ContinuousClock.now
        let endpoint = await NetworkResolver.resolve(NetworkService(name: "AFM Nobody \(LocalSSHServer.randomTag(4))",
                                                                    kind: .smb), timeout: .seconds(1))
        #expect(endpoint == nil)
        // It gives up rather than wait for ever; the bound leaves room for a busy main queue (loaded machine).
        #expect(ContinuousClock.now - started < .seconds(8))
    }

    // MARK: Share lists (FR-020, FR-021)

    @Test func sharesListAsAGuest() async throws {
        try await NetworkTarget.ensureUp()
        // macOS keeps one SMB session per server: a listing next to another test's eject can stall (048).
        try await NetworkTarget.exclusively { () async throws in
            #expect(await ShareLister.list(nasEndpoint) == .success(["lab", "media", "private", "public"]))
        }
    }

    @Test func aServerThatWantsAPasswordSaysSo() async throws {
        try await NetworkTarget.ensureUp()
        try await NetworkTarget.exclusively { () async throws in
            #expect(await ShareLister.list(vaultEndpoint) == .failure(.signInNeeded))
        }
    }

    @Test func anUnreachableServerSaysSo() async throws {
        try await NetworkTarget.ensureUp()
        #expect(await ShareLister.list(offlineEndpoint) == .failure(.unreachable))
    }

    @Test func aCancelledListingNeverAnswers() async throws {
        try await NetworkTarget.ensureUp()
        try await NetworkTarget.exclusively { () async throws in
            var answered = false
            let lister = ShareLister.list(nasEndpoint) { _ in answered = true }
            lister.cancel()
            try await Task.sleep(for: .seconds(1))
            #expect(!answered)
        }
    }

    // MARK: Mounting (FR-022, FR-024)

    /// 048 FR-021: a share opened read-only takes no write, though the server would allow one.
    @Test func aReadOnlyMountRefusesAWrite() async throws {
        try await NetworkTarget.ensureUp()
        try await NetworkTarget.exclusively { () async throws in
            let folder = try temporaryFolder()
            defer { try? FileManager.default.removeItem(at: folder) }
            let mounter = ShareMounter(mountDirectory: folder)
            let point = try await mounter.mount(nasEndpoint.url(share: "public"), guest: true, allowUI: false, readOnly: true).get()
            var unmounted = false
            defer { if !unmounted { NetworkMount(point: point).unmount() } }
            let file = point.appending(path: "ro-\(LocalSSHServer.randomTag(6)).txt")
            #expect(throws: (any Error).self) { try Data("x".utf8).write(to: file) }
            #expect((try? FileManager.default.contentsOfDirectory(atPath: point.path)) != nil) // reading works
            unmounted = await mounter.unmount(point)
            #expect(unmounted)
        }
    }

    @Test func aGuestMountWritesIsInTheMountTableAndUnmounts() async throws {
        try await NetworkTarget.ensureUp()
        try await NetworkTarget.exclusively { () async throws in
            let folder = try temporaryFolder()
            defer { try? FileManager.default.removeItem(at: folder) }
            let mounter = ShareMounter(mountDirectory: folder)
            let point = try await mounter.mount(nasEndpoint.url(share: "public"), guest: true, allowUI: false).get()
            var unmounted = false
            defer { if !unmounted { NetworkMount(point: point).unmount() } }
            #expect(point.resolvingSymlinksInPath().path == folder.resolvingSymlinksInPath().path)
            let file = point.appending(path: "net-\(LocalSSHServer.randomTag(6)).txt")
            try Data("network".utf8).write(to: file)
            #expect(try String(contentsOf: file, encoding: .utf8) == "network")
            try FileManager.default.removeItem(at: file)

            let mounted = MountTable.networkShares().first { $0.point.resolvingSymlinksInPath() == point.resolvingSymlinksInPath() }
            #expect(mounted?.matches(nasEndpoint, share: "public") == true, "\(MountTable.networkShares())")

            unmounted = await mounter.unmount(point)
            #expect(unmounted)
            #expect(!NetworkTarget.isMounted(point))
            #expect(!MountTable.networkShares().contains { $0.point.resolvingSymlinksInPath() == point.resolvingSymlinksInPath() })
        }
    }

    @Test func aGuestMountOfAPasswordShareWantsSignIn() async throws {
        try await NetworkTarget.ensureUp()
        try await NetworkTarget.exclusively { () async throws in
            let folder = try temporaryFolder()
            defer { try? FileManager.default.removeItem(at: folder) }
            let mounter = ShareMounter(mountDirectory: folder)
            // Samba answers a guest on a password-only share with "no such file" (2): the app then asks macOS to sign in.
            #expect(await mounter.mount(nasEndpoint.url(share: "private"), guest: true, allowUI: false) == .failure(.notFound))
            #expect(await mounter.mount(vaultEndpoint.url(share: "work"), guest: true, allowUI: false) == .failure(.signInNeeded))
        }
    }

    @Test func aWrongPasswordIsRefusedWithoutUI() async throws {
        try await NetworkTarget.ensureUp()
        try await NetworkTarget.exclusively { () async throws in
            let folder = try temporaryFolder()
            defer { try? FileManager.default.removeItem(at: folder) }
            // Test-only: a password in the URL. The app never builds one (ServerAddress refuses it).
            let url = try #require(URL(string: "smb://dev:wrong@afm-dev-vault.local:14452/work"))
            #expect(await ShareMounter(mountDirectory: folder).mount(url, guest: false, allowUI: false) == .failure(.signInNeeded))
        }
    }

    @Test func theRightPasswordMounts() async throws {
        try await NetworkTarget.ensureUp()
        try await NetworkTarget.exclusively { () async throws in
            let folder = try temporaryFolder()
            defer { try? FileManager.default.removeItem(at: folder) }
            let mounter = ShareMounter(mountDirectory: folder)
            let url = try #require(URL(string: "smb://dev:dev-pass@afm-dev-studio.local:14451/work"))
            let point = try await mounter.mount(url, guest: false, allowUI: false).get()
            defer { NetworkMount(point: point).unmount() }
            #expect(FileManager.default.fileExists(atPath: point.appending(path: "Projects/plan.txt").path))
            let mounted = MountTable.networkShares().first { $0.point.resolvingSymlinksInPath() == point.resolvingSymlinksInPath() }
            #expect(mounted?.matches(studioEndpoint, share: "work") == true)
        }
    }

    @Test func anUnreachableShareFails() async throws {
        try await NetworkTarget.ensureUp()
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(await ShareMounter(mountDirectory: folder).mount(offlineEndpoint.url(share: "x"), guest: true, allowUI: false)
            == .failure(.unreachable))
    }
}
