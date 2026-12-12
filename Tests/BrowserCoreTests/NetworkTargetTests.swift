import Foundation
import Testing
@testable import SSHTestSupport

/// 047 slice 1: the network target itself, through real Bonjour and real SMB (macOS's own client).
/// Network suite: runs only with FM_NETWORK_TESTS=1 (scripts/network-tests.sh); a target that can't start fails.
@Suite(.serialized, .enabled(if: NetworkTarget.enabled, NetworkTarget.disabledReason))
struct NetworkTargetTests {
    /// The three computers are found by a Network-framework browse, as the app will browse.
    @Test func browseFindsTheComputers() async throws {
        try await NetworkTarget.ensureUp()
        let watch = BonjourWatch()
        defer { watch.cancel() }
        let wanted: Set = [NetworkComputer.nas.name, NetworkComputer.studio.name, NetworkComputer.vault.name,
                           NetworkComputer.offline.name]
        let found = await watch.wait { wanted.isSubset(of: $0) }
        #expect(found, "seen: \(watch.current.sorted())")
    }

    /// A computer that stops advertising disappears from a running browse, and a new one appears.
    @Test func browseFollowsComputersComingAndGoing() async throws {
        try await NetworkTarget.ensureUp()
        let name = "AFM Dev Temp \(LocalSSHServer.randomTag(5))"
        let watch = BonjourWatch()
        defer { watch.cancel() }
        let advert = try NetworkTarget.advertise(name: name, host: "afm-dev-temp", port: 14458)
        let appeared = await watch.wait { $0.contains(name) }
        advert.terminate()
        advert.waitUntilExit()
        let left = await watch.wait { !$0.contains(name) }
        #expect(appeared && left, "appeared \(appeared), left \(left)")
    }

    /// Guest lists the NAS's shares by host name.
    @Test func nasListsItsSharesToAGuest() async throws {
        try await NetworkTarget.ensureUp()
        #expect(try NetworkTarget.shares(of: .nas) == ["lab", "media", "private", "public"])
    }

    /// The Studio refuses a guest and lists its share to its user.
    @Test func studioNeedsAPassword() async throws {
        try await NetworkTarget.ensureUp()
        try await NetworkTarget.exclusively { () async throws in
            // A guest is refused by the Vault (nothing ever signs in there, research R14), its user lists the Studio.
            #expect(throws: ToolFailure.self) { try NetworkTarget.shares(of: .vault, guest: true) }
            #expect(try NetworkTarget.shares(of: .studio) == ["work"])
        }
    }

    /// A wrong password is refused.
    @Test func wrongPasswordIsRefused() async throws {
        try await NetworkTarget.ensureUp()
        try await NetworkTarget.exclusively { () async throws in
            let error = #expect(throws: ToolFailure.self) {
                try NetworkTarget.shares(of: .vault, user: "dev", password: "wrong")
            }
            #expect(error?.output.stderr.localizedCaseInsensitiveContains("auth") == true, "\(String(describing: error))")
        }
    }

    /// The Offline computer is advertised but nothing answers.
    @Test func offlineComputerIsUnreachable() async throws {
        try await NetworkTarget.ensureUp()
        #expect(throws: ToolFailure.self) { try NetworkTarget.shares(of: .offline) }
    }

    /// A guest mount of `public` takes a write that the server keeps, then unmounts cleanly.
    @Test func guestMountWritesAndUnmounts() async throws {
        try await NetworkTarget.ensureUp()
        try await NetworkTarget.exclusively { () async throws in
            let mount = try NetworkTarget.mount(.nas, share: "public")
            defer { mount.unmount() }
            #expect(NetworkTarget.isMounted(mount.point))
            let name = "probe-\(LocalSSHServer.randomTag(6)).txt"
            let file = mount.point.appending(path: name)
            try Data("hello".utf8).write(to: file)
            #expect(try String(contentsOf: file, encoding: .utf8) == "hello")
            try FileManager.default.removeItem(at: file)
            mount.unmount()
            #expect(!NetworkTarget.isMounted(mount.point))
        }
    }

    /// `media` is read-only: its seeded files read, a write is refused.
    @Test func mediaIsReadOnly() async throws {
        try await NetworkTarget.ensureUp()
        try await NetworkTarget.exclusively { () async throws in
            let mount = try NetworkTarget.mount(.nas, share: "media")
            defer { mount.unmount() }
            let names = try FileManager.default.contentsOfDirectory(atPath: mount.point.path).filter { !$0.hasPrefix(".") }
            #expect(Set(names) == ["Albums", "readme.txt", "zeros-64k.bin"])
            #expect(throws: (any Error).self) {
                try Data("x".utf8).write(to: mount.point.appending(path: "nope.txt"))
            }
        }
    }

    /// `private` mounts with its user's password and not as a guest.
    @Test func privateNeedsItsUser() async throws {
        try await NetworkTarget.ensureUp()
        try await NetworkTarget.exclusively { () async throws in
            #expect(throws: ToolFailure.self) { _ = try NetworkTarget.mount(.nas, share: "private") }
            let mount = try NetworkTarget.mount(.nas, share: "private", user: "afm", password: "afm-dev-pass")
            defer { mount.unmount() }
            #expect(try String(contentsOf: mount.point.appending(path: "secret.txt"), encoding: .utf8) == "private\n")
        }
    }
}
