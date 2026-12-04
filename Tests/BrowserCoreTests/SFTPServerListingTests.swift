import Foundation
import Testing
@testable import BrowserCore
@testable import SSHTestSupport

// 030 T122 (FR-100): real `ls -lnaf` output from a real server, parsed; navigation.

@Suite("SFTP real server: listing") @MainActor
struct SFTPServerListingTests {
    private func entry(_ listing: SFTPListing, _ name: String) -> Entry? {
        listing.entries.first { $0.name == name }
    }

    @Test func kindsSizesRightsAndDates() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        let folder = try server.makeFolder("kinds")
        try server.seed(folder, [
            "file.txt": .file("hello"),
            "big.bin": .bytes(123_457),
            "sub": .folder,
            "sub/inner.txt": .file("x"),
            ".hidden": .file(""),
            "to-file": .link("file.txt"),
            "to-folder": .link("sub"),
            "broken": .link("nowhere"),
        ])
        chmod(folder + "/file.txt", 0o640)
        let stamp = Date(timeIntervalSince1970: 1_600_000_000) // 2020-09-13, more than six months ago
        try FileManager.default.setAttributes([.modificationDate: stamp], ofItemAtPath: folder + "/big.bin")
        let rig = try SessionRig(server: server)
        defer { rig.close() }
        try await rig.connected()
        let listing = try await rig.list(folder).get()
        #expect(listing.unreadableLines == 0)
        #expect(listing.entries.map(\.name).sorted() == [".hidden", "big.bin", "broken", "file.txt", "sub", "to-file", "to-folder"])
        let file = try #require(entry(listing, "file.txt"))
        #expect(file.kind == .file)
        #expect(file.size == 5)
        #expect(file.remoteRights == "rw-r-----")
        #expect(file.permissions == 0o640)
        #expect(file.modifiedPrecision == .minute)
        if let modified = file.modified { #expect(abs(modified.timeIntervalSinceNow) < 600) }
        #expect(RemoteURL.ref(of: file.url)?.path == folder + "/file.txt")
        let big = try #require(entry(listing, "big.bin"))
        #expect(big.size == 123_457)
        #expect(big.modifiedPrecision == .day)
        if let modified = big.modified {
            #expect(Calendar.current.isDate(modified, equalTo: stamp, toGranularity: .day))
        }
        #expect(entry(listing, "sub")?.kind == .folder)
        #expect(entry(listing, ".hidden")?.isHidden == true)
        // `ls -l` doesn't follow links: every link is listed as a link; opening one tries it as a folder (R5).
        for name in ["to-file", "to-folder", "broken"] { #expect(entry(listing, name)?.kind == .linkToFile, "\(name)") }
    }

    @Test func oddNames() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        let folder = try server.makeFolder("names")
        let names = ["with space", "  leading spaces", "trailing space ", "-dash", "--rf", "Ünïcødé ✓", "日本語.txt",
                     "quote\"s", "back\\slash", "star*", "question?", "[brackets]", "it's", "tab\there", "%percent",
                     "emoji 🎉", "e\u{301}"]
        for name in names { try Data("x".utf8).write(to: URL(filePath: folder + "/" + name)) }
        let rig = try SessionRig(server: server)
        defer { rig.close() }
        try await rig.connected()
        let listing = try await rig.list(folder).get()
        let listed = Set(listing.entries.map(\.name))
        for name in names where name != "tab\there" {
            #expect(listed.contains(name) || listed.contains(name.precomposedStringWithCanonicalMapping), "\(name) missing in \(listed)")
        }
        // Every usable name round-trips: listing it by path finds exactly it.
        for name in names where SFTPQuote.isUsable(name) && name != "tab\there" {
            let result = try await rig.run([.lsItem(folder + "/" + name)])
            #expect((try? result.get()) != nil, "ls of \(name): \(result)")
        }
        #expect(listing.unreadableLines == 0)
    }

    @Test func nameWithALineBreakIsCountedNotMisread() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        let folder = try server.makeFolder("newline")
        try Data().write(to: URL(filePath: folder + "/line\nbreak"))
        try Data().write(to: URL(filePath: folder + "/plain"))
        let rig = try SessionRig(server: server)
        defer { rig.close() }
        try await rig.connected()
        let listing = try await rig.list(folder).get()
        #expect(listing.entries.contains { $0.name == "plain" })
        #expect(!listing.entries.contains { $0.name == "line\nbreak" })
        // The client escapes control bytes: the name is listed but marked unusable, or its tail can't be read.
        let marked = listing.entries.filter(\.isUnusableName)
        #expect(marked.count + listing.unreadableLines >= 1, "\(listing)")
    }

    @Test func emptyFolder() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        let folder = try server.makeFolder("empty")
        let rig = try SessionRig(server: server)
        defer { rig.close() }
        try await rig.connected()
        let listing = try await rig.list(folder).get()
        #expect(listing.entries.isEmpty)
        #expect(listing.unreadableLines == 0)
    }

    @Test func folderWithoutPermissionAndMissingFolder() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        let folder = try server.makeFolder("denied")
        try server.seed(folder, ["closed/secret": .file("s"), "file": .file("f")])
        chmod(folder + "/closed", 0o000)
        defer { chmod(folder + "/closed", 0o755) }
        let rig = try SessionRig(server: server)
        defer { rig.close() }
        try await rig.connected()
        let denied = try await rig.list(folder + "/closed")
        #expect(denied == .failure(.permissionDenied(folder + "/closed")))
        let missing = try await rig.list(folder + "/missing")
        #expect(missing == .failure(.notFound(folder + "/missing")))
        let notFolder = try await rig.list(folder + "/file")
        #expect(notFolder == .failure(.notADirectory(folder + "/file")), "\(notFolder)")
        // The connection survives failed listings.
        #expect(rig.session.state.isConnected)
        #expect(try await rig.names(folder) == ["closed", "file"])
    }

    @Test func threeThousandItems() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        let folder = try server.makeFolder("big")
        await server.makeFiles(folder, count: 3000) { "item-\($0).txt" }
        let rig = try SessionRig(server: server)
        defer { rig.close() }
        try await rig.connected()
        let started = ContinuousClock.now
        let listing = try await rig.list(folder).get()
        #expect(listing.entries.count == 3000)
        #expect(listing.unreadableLines == 0)
        #expect(ContinuousClock.now - started < .seconds(10))
    }

    @Test func homeAndNavigation() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        let folder = try server.makeFolder("nav")
        try server.seed(folder, ["a/b/c.txt": .file("c"), "link": .link("a/b")])
        let rig = try SessionRig(server: server)
        defer { rig.close() }
        let connected = try await rig.connected()
        #expect(rig.session.home == connected.home)
        #expect(try await rig.names(folder + "/a") == ["b"])
        #expect(try await rig.names(folder + "/a/b") == ["c.txt"])
        // Up again, and through `..` written in the path.
        #expect(try await rig.names(RemotePath.parent(of: folder + "/a/b")!) == ["b"])
        #expect(try await rig.names(folder + "/a/b/..") == ["b"])
        // A link to a folder can be opened as a folder.
        #expect(try await rig.names(folder + "/link") == ["c.txt"])
        // A typed path is resolved against the current folder and home.
        #expect(RemotePath.resolve(typed: "~", current: folder, home: connected.home) == connected.home)
        #expect(RemotePath.resolve(typed: "a/b", current: folder, home: connected.home) == folder + "/a/b")
        #expect(try await rig.list(folder + "/nope") == .failure(.notFound(folder + "/nope")))
    }

    @Test func pathsWithGlobCharactersAreNotExpanded() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        let folder = try server.makeFolder("glob")
        try server.seed(folder, ["d*/one": .file("1"), "dx/two": .file("2"), "[x]/three": .file("3"), "x/four": .file("4")])
        let rig = try SessionRig(server: server)
        defer { rig.close() }
        try await rig.connected()
        #expect(try await rig.names(folder + "/d*") == ["one"])
        #expect(try await rig.names(folder + "/[x]") == ["three"])
    }
}
