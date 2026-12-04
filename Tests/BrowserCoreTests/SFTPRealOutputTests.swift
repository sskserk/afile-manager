import Foundation
import Testing
@testable import BrowserCore

// 030 T127–T129: pure tests pinning the real OpenSSH 10 output the real-server tests found (FR-104).

@Suite struct SFTPRealOutputTests {
    @Test func openSSH10HostKeyQuestion() {
        let text = "The authenticity of host '[127.0.0.1]:64354 ([127.0.0.1]:64354)' can't be established.\n"
            + "ED25519 key fingerprint is: SHA256:V1t8PwNy86wrnTWbgxlJeDnC96+2QUwExbejrWIi6EQ\n"
            + "This key is not known by any other names.\nAre you sure you want to continue connecting (yes/no/[fingerprint])? "
        #expect(AskPassPrompt.classify(text: text, kind: "", method: .agent)
            == .hostKey(HostKeyQuestion(host: "127.0.0.1", port: 64354, keyType: "ED25519",
                                        fingerprint: "SHA256:V1t8PwNy86wrnTWbgxlJeDnC96+2QUwExbejrWIi6EQ")))
        // The older form still reads.
        let old = "The authenticity of host 'h.example.com (192.0.2.1)' can't be established.\n"
            + "ED25519 key fingerprint is SHA256:abc.\nAre you sure you want to continue connecting (yes/no/[fingerprint])? "
        #expect(AskPassPrompt.classify(text: old, kind: "", method: .agent)
            == .hostKey(HostKeyQuestion(host: "h.example.com", port: nil, keyType: "ED25519", fingerprint: "SHA256:abc")))
    }

    @Test func listingOfAPathKeepsOnlyNames() {
        let folder = RemoteRef(connection: ConnectionID(), path: "/srv/my site")
        let listing = SFTPListingParser.parse(lines: [
            "drwxr-xr-x    ? 501      0             256 Dec  4 09:51 /srv/my site/.",
            "drwxr-xr-x    ? 501      0             448 Dec  4 09:51 /srv/my site/..",
            "-rw-r--r--    ? 501      0               5 Dec  4 09:51 /srv/my site/a b",
            "lrwxr-xr-x    ? 501      0               3 Dec  4 09:51 /srv/my site/link",
        ], folder: folder, now: Date(timeIntervalSince1970: 1_764_850_000), calendar: Calendar(identifier: .gregorian))
        #expect(listing.entries.map(\.name) == ["a b", "link"])
        #expect(RemoteURL.ref(of: listing.entries[0].url)?.path == "/srv/my site/a b")
    }

    @Test func notFoundAndSoftFailures() {
        let context = RemoteErrorContext(name: "n", host: "h", path: "/x")
        #expect(SSHFailure.classify(stderr: "File \"/x\" not found.\n", exitStatus: 1, context: context) == .notFound("/x"))
        #expect(SSHFailure.classify(stderr: "Can't ls: \"/x\" not found\n", exitStatus: 1, context: context) == .notFound("/x"))
        #expect(SFTPBatch.isSoftFailure(stderr: "remote readdir(\"/x\"): Permission denied\n"))
        #expect(!SFTPBatch.isSoftFailure(stderr: ""))
        #expect(SSHFailure.classify(stderr: "remote readdir(\"/x\"): Permission denied\n", exitStatus: 0, context: context)
            == .permissionDenied("/x"))
    }

    @Test func debugLinesAreDroppedAndExtensionsRead() {
        let stderr = """
        debug1: OpenSSH_10.5p1, LibreSSL 3.3.6
        debug2: Server supports extension "posix-rename@openssh.com" revision 1
        debug2: Server supports extension "hardlink@openssh.com" revision 1
        debug2: Server supports extension "copy-data" revision 1
        stat remote: No such file or directory
        """
        #expect(SFTPBatch.withoutDebugLines(stderr) == "stat remote: No such file or directory")
        let capabilities = ServerCapabilities.parse(stderr.split(separator: "\n").map(String.init))
        #expect(capabilities == ServerCapabilities(posixRename: true, hardlink: true, copyData: true))
        let args = SSHCommandLine.client(paths: try! SessionPaths(runFolder: "/tmp/r", tag: "aaaaaa", askPassSocket: "/tmp/r/a"),
                                         host: "h", base: [:], verbose: true).arguments
        #expect(args.prefix(3) == ["-vv", "-b", "-"])
    }

    @Test func controlSocketLeavesRoomForSSHsTemporaryName() throws {
        // ssh binds `<ControlPath>.<16 characters>` first: 86 + 17 = 103 bytes, the most sockaddr_un holds.
        #expect(SessionPaths.maxControlSocketBytes + 17 == 103)
        let folder = "/" + String(repeating: "f", count: SessionPaths.maxControlSocketBytes - 10)
        _ = try SessionPaths(runFolder: folder, tag: "abcdef", askPassSocket: "/tmp/a")
        #expect(throws: SessionPathError.self) {
            try SessionPaths(runFolder: folder + "f", tag: "abcdef", askPassSocket: "/tmp/a")
        }
    }

    @Test func homeIsTheUserRecordsHome() {
        #expect(SSHCommandLine.userHome.hasPrefix("/"))
        #expect(!SSHCommandLine.userHome.contains("/Library/Containers/"))
        let files = SSHCommandLine.knownHostsFiles(paths: try! SessionPaths(runFolder: "/tmp/r", tag: "aaaaaa", askPassSocket: "/tmp/r/a"),
                                                   resolved: SSHResolvedConfig(), useConfig: false, home: "/Users/someone")
        #expect(files == ["/tmp/r/k-aaaaaa", "/Users/someone/.ssh/known_hosts"])
    }

    @Test func toolsAreInjectable() {
        let tools = SSHTools(ssh: "/opt/fake/ssh", sftp: "/opt/fake/sftp")
        let paths = try! SessionPaths(runFolder: "/tmp/r", tag: "aaaaaa", askPassSocket: "/tmp/r/a")
        let connection = Connection(name: "n", host: "h", auth: .agent)
        #expect(SSHCommandLine.resolve(connection, base: [:], tools: tools).executable == "/opt/fake/ssh")
        #expect(SSHCommandLine.check(paths: paths, host: "h", base: [:], tools: tools).executable == "/opt/fake/ssh")
        #expect(SSHCommandLine.client(paths: paths, host: "h", base: [:], tools: tools).executable == "/opt/fake/sftp")
        #expect(SSHCommandLine.master(connection, resolved: SSHResolvedConfig(), paths: paths,
                                      askPass: AskPassEnv(executable: "/a", socket: "/s", token: "t"), base: [:],
                                      tools: tools).executable == "/opt/fake/ssh")
        #expect(SSHCommandLine.client(paths: paths, host: "h", base: [:]).executable == "/usr/bin/sftp")
    }
}
