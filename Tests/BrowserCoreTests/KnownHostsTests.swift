import Foundation
import Testing
@testable import BrowserCore

/// 030 T016: remembered host keys and the crash cleanup, on temporary folders only (never the real ~/.ssh).
@Suite struct KnownHostsTests {
    @Test func appendsOnlyNewLinesAndCreatesPrivately() throws {
        let tree = try TempTree()
        let privateFile = tree.root.appending(path: "k-XXXXXX")
        try "[127.0.0.1]:2222 ssh-ed25519 AAAAnew\n".write(to: privateFile, atomically: true, encoding: .utf8)
        let ssh = tree.root.appending(path: "home/.ssh", directoryHint: .isDirectory)
        let user = ssh.appending(path: "known_hosts")
        #expect(try KnownHosts.appendAccepted(from: privateFile, to: user) == 1)
        #expect(try String(contentsOf: user, encoding: .utf8) == "[127.0.0.1]:2222 ssh-ed25519 AAAAnew\n")
        #expect(try FileManager.default.attributesOfItem(atPath: ssh.path)[.posixPermissions] as? Int == 0o700)
        #expect(try FileManager.default.attributesOfItem(atPath: user.path)[.posixPermissions] as? Int == 0o600)
        // Again: nothing to add.
        #expect(try KnownHosts.appendAccepted(from: privateFile, to: user) == 0)
    }

    @Test func neverRewritesExistingBytes() throws {
        let tree = try TempTree()
        let user = tree.root.appending(path: "known_hosts")
        let original = "old.example.com ssh-rsa AAAAold\n# a comment\nno-newline-at-end ssh-ed25519 AAAAx"
        try original.write(to: user, atomically: true, encoding: .utf8)
        let privateFile = tree.root.appending(path: "k")
        try "old.example.com ssh-rsa AAAAold\nnew.example.com ssh-ed25519 AAAAnew\n\n".write(to: privateFile, atomically: true,
                                                                                               encoding: .utf8)
        #expect(try KnownHosts.appendAccepted(from: privateFile, to: user) == 1)
        let after = try String(contentsOf: user, encoding: .utf8)
        #expect(after.hasPrefix(original))
        #expect(after == original + "\nnew.example.com ssh-ed25519 AAAAnew\n")
    }

    @Test func missingPrivateFileAppendsNothing() throws {
        let tree = try TempTree()
        let user = tree.root.appending(path: "known_hosts")
        #expect(try KnownHosts.appendAccepted(from: tree.root.appending(path: "none"), to: user) == 0)
        #expect(!FileManager.default.fileExists(atPath: user.path))
    }

    @Test func firstUserFile() {
        let resolved = SSHResolvedConfig(userKnownHostsFiles: ["/run/k-1", "/Users/u/.ssh/custom_hosts"])
        #expect(KnownHosts.firstUserFile(resolved: resolved, useConfig: true, privateFile: "/run/k-1").path
            == "/Users/u/.ssh/custom_hosts")
        #expect(KnownHosts.firstUserFile(resolved: resolved, useConfig: false, privateFile: "/run/k-1", home: "/Users/u").path
            == "/Users/u/.ssh/known_hosts")
    }

    @Test func housekeepingFindsStaleRunsAndSockets() throws {
        let tree = try TempTree()
        let stale = try tree.folder("afm-aaaaaaaa")
        let current = try tree.folder("afm-bbbbbbbb")
        try tree.folder("other-folder")
        try tree.file("afm-notafolder")
        try tree.file("c-111111", in: "afm-aaaaaaaa")
        try tree.file("a-222222", in: "afm-aaaaaaaa")
        try tree.file("k-111111", in: "afm-aaaaaaaa")
        let found = SFTPHousekeeping.staleRunFolders(in: tree.root, current: current)
        #expect(found.map(\.lastPathComponent) == [stale.lastPathComponent])
        #expect(SFTPHousekeeping.controlSockets(in: stale).map(\.lastPathComponent) == ["c-111111"])
        #expect(SFTPHousekeeping.staleRunFolders(in: tree.root, current: nil).count == 2)
    }
}
