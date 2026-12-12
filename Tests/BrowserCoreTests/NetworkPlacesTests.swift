import Foundation
import Testing
@testable import BrowserCore

/// 047 T011: network values, offline.
@Suite struct NetworkPlacesTests {
    // MARK: Computers

    @Test func servicesWithOneNameAreOneComputerSortedByName() {
        let computers = NetworkComputer.merge([
            NetworkService(name: "studio-mac", kind: .smb),
            NetworkService(name: "Old TimeCapsule", kind: .afp),
            NetworkService(name: "nas", kind: .afp),
            NetworkService(name: "NAS", kind: .smb),
            NetworkService(name: "nas 10", kind: .smb),
            NetworkService(name: "nas 9", kind: .smb),
        ])
        #expect(computers.map(\.name) == ["nas", "nas 9", "nas 10", "Old TimeCapsule", "studio-mac"])
        #expect(computers[0].kinds == [.smb, .afp])
        #expect(computers[0].preferred == .smb) // FR-013
        #expect(computers[0].kindTitle == "AFP, SMB")
        #expect(computers[3].preferred == .afp)
        #expect(computers[3].service == NetworkService(name: "Old TimeCapsule", kind: .afp))
    }

    @Test func serviceTypes() {
        #expect(NetworkKind.smb.serviceType == "_smb._tcp")
        #expect(NetworkKind.afp.serviceType == "_afpovertcp._tcp")
    }

    // MARK: Endpoints (FR-014: host names)

    @Test func endpointNormalizesTheHostAndLeavesTheDefaultPortOut() {
        let nas = NetworkEndpoint(host: "AFM-Dev-NAS.local.", port: 14450, kind: .smb)
        #expect(nas.host == "afm-dev-nas.local")
        #expect(nas.serverURL.absoluteString == "smb://afm-dev-nas.local:14450")
        #expect(nas.url(share: "My Files").absoluteString == "smb://afm-dev-nas.local:14450/My%20Files")
        #expect(nas.smbutilAddress == "//afm-dev-nas.local:14450")
        let plain = NetworkEndpoint(host: "nas.local", port: 445, kind: .smb)
        #expect(plain.serverURL.absoluteString == "smb://nas.local")
        #expect(NetworkEndpoint(host: "tc.local", port: 548, kind: .afp).url(share: "Data").absoluteString
            == "afp://tc.local/Data")
    }

    // MARK: Connect to Server (FR-030)

    @Test func addressesParse() throws {
        let full = try ServerAddress.parse("smb://dev@afm-dev-studio.local:14451/work").get()
        #expect(full.endpoint == NetworkEndpoint(host: "afm-dev-studio.local", port: 14451, kind: .smb))
        #expect(full.share == "work" && full.user == "dev")
        #expect(full.url.absoluteString == "smb://dev@afm-dev-studio.local:14451/work")

        let bare = try ServerAddress.parse("  nas.local ").get()
        #expect(bare.endpoint.kind == .smb && bare.endpoint.host == "nas.local" && bare.share == nil)
        #expect(bare.url.absoluteString == "smb://nas.local")

        #expect(try ServerAddress.parse("//nas.local/Media").get().share == "Media")
        #expect(try ServerAddress.parse("cifs://nas.local/x").get().endpoint.kind == .smb)
        #expect(try ServerAddress.parse("AFP://tc.local/Data").get().endpoint.kind == .afp)
        #expect(try ServerAddress.parse("smb://nas.local/My%20Files/sub").get().share == "My Files")
    }

    @Test func badAddressesAreRefused() {
        #expect(ServerAddress.parse("   ") == .failure(.empty))
        #expect(ServerAddress.parse("ftp://nas.local") == .failure(.unsupportedScheme("ftp")))
        #expect(ServerAddress.parse("smb://") == .failure(.noHost))
        // The app never handles passwords (constitution 4.0.0).
        #expect(ServerAddress.parse("smb://dev:secret@nas.local/work") == .failure(.hasPassword))
    }

    // MARK: Share lists

    @Test func smbutilOutputGivesTheDiskShares() {
        let output = """
        Share                                           Type    Comments
        -------------------------------
        media                                           Disk
        My Files                                        Disk    Family photos
        IPC$                                            Pipe    IPC Service (Samba 4.23.8)
        ADMIN$                                          Disk    Remote Admin
        backups                                         Disk
        printer                                         Printer

        4 shares listed
        """
        #expect(ShareListParser.parse(output) == ["backups", "media", "My Files"])
        #expect(ShareListParser.parse("") == [])
        #expect(ShareListParser.parse("smbutil: server rejected the authentication: Authentication error") == [])
    }

    // MARK: The mount table

    @Test func mountSourcesParse() throws {
        let point = URL(filePath: "/Volumes/public")
        let guest = try #require(MountedShare(from: "//guest:@afm-dev-nas.local:14450/public", on: point))
        #expect(guest.host == "afm-dev-nas.local" && guest.port == 14450 && guest.share == "public")
        let user = try #require(MountedShare(from: "//afm@NAS.local./My%20Files", on: point))
        #expect(user.host == "nas.local" && user.port == nil && user.share == "My Files")
        #expect(MountedShare(from: "/dev/disk3s1", on: point) == nil)
        #expect(MountedShare(from: "//nas.local", on: point) == nil)
        #expect(MountedShare(from: "map auto_home", on: point) == nil)
    }

    @Test func mountedSharesMatchTheirServer() throws {
        let point = URL(filePath: "/Volumes/media")
        let nas = NetworkEndpoint(host: "afm-dev-nas.local.", port: 14450, kind: .smb)
        let mounted = try #require(MountedShare(from: "//guest:@afm-dev-nas.local:14450/media", on: point))
        #expect(mounted.matches(nas, share: "MEDIA"))
        #expect(!mounted.matches(nas, share: "public"))
        #expect(mounted.isOn(nas))
        #expect(!mounted.isOn(NetworkEndpoint(host: "afm-dev-nas.local", port: 445, kind: .smb)))
        let standard = try #require(MountedShare(from: "//u@nas.local/data", on: point))
        #expect(standard.matches(NetworkEndpoint(host: "nas.local", port: nil, kind: .smb), share: "data"))
        #expect(standard.matches(NetworkEndpoint(host: "nas.local", port: 445, kind: .smb), share: "data"))
    }

    // MARK: Failures

    @Test func statusesMapToWhatTheUserIsTold() {
        #expect(NetworkFailure(status: 80) == .signInNeeded) // EAUTH, measured (R9)
        #expect(NetworkFailure(status: 60) == .unreachable) // measured: nothing listens
        #expect(NetworkFailure(status: 2) == .notFound) // measured: Samba to a guest on a password-only share
        #expect(NetworkFailure(status: 61) == .unreachable)
        #expect(NetworkFailure(status: -128) == .cancelled)
        #expect(NetworkFailure(status: 12345) == .other(12345))
    }

    // MARK: The mount plan (FR-022)

    @Test func aGuestRefusalGoesToMacOSSignInOnce() {
        #expect(NetworkMountPlan.next(after: .signInNeeded, signInTried: false) == .retryWithSignIn)
        #expect(NetworkMountPlan.next(after: .notFound, signInTried: false) == .retryWithSignIn)
        #expect(NetworkMountPlan.next(after: .signInNeeded, signInTried: true) == .report(.signInNeeded))
        #expect(NetworkMountPlan.next(after: .notFound, signInTried: true) == .report(.notFound))
        // No dialog for a server that isn't there, nor after a cancel.
        #expect(NetworkMountPlan.next(after: .unreachable, signInTried: false) == .report(.unreachable))
        #expect(NetworkMountPlan.next(after: .cancelled, signInTried: true) == .report(.cancelled))
        #expect(NetworkText.failure(.cancelled, name: "x") == nil)
        #expect(NetworkText.failure(.notFound, name: "private") == "“private” isn’t there or can’t be opened")
    }
}
