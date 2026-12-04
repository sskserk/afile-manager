import Foundation
import Testing
@testable import BrowserCore
@testable import SSHTestSupport

// 030 T126 (FR-103): SFTPSession with real processes and the fake `ssh`/`sftp` script: fast, no server.

@Suite("SFTP fake tools") @MainActor
struct SFTPFakeToolTests {
    @Test func connectsListsAndReportsAMissingFolder() async throws {
        let fake = try FakeSSH()
        defer { fake.remove() }
        try fake.set("home", "/home/fake")
        try fake.listing("/home/fake", ["drwxr-xr-x    ? 1000     1000         4096 Dec  1 14:03 ."])
        try fake.listing("/srv/my site", [
            "drwxr-xr-x    ? 1000     1000         4096 Dec  1 14:03 .",
            "drwxr-xr-x    ? 1000     1000         4096 Dec  1 14:03 ..",
            "-rw-r--r--    ? 1000     1000           12 Jan  5  2021 index.html",
            "lrwxrwxrwx    ? 1000     1000            7 Dec  1 14:03 current",
            "drwxr-xr-x    ? 1000     1000         4096 Dec  1 14:03 a b",
        ])
        let session = fake.session()
        defer { session.disconnect() }
        let result = await within(10) { await session.connect(prompter: AnswerScript()) }
        #expect(try result?.get().home == "/home/fake")
        let listing = await within(10) { await session.list("/srv/my site") }
        let entries = try #require(try listing?.get().entries)
        #expect(entries.map(\.name) == ["index.html", "current", "a b"])
        #expect(entries.map(\.kind) == [.file, .linkToFile, .folder])
        #expect(fake.log.contains { $0.contains("-vv -b -") })
        let missing = await within(10) { await session.list("/nope") }
        #expect(missing == .failure(.notFound("/nope")))
        #expect(session.state.isConnected)
    }

    @Test func refusedSignIn() async throws {
        let fake = try FakeSSH()
        defer { fake.remove() }
        try fake.set("master", "refuse")
        try fake.set("master-stderr", "fake@fake.example.com: Permission denied (publickey).\n")
        let session = fake.session()
        let result = await within(10) { await session.connect(prompter: AnswerScript()) }
        #expect(result == .failure(.signInRefused))
        #expect(session.state == .failed(.signInRefused))
    }

    @Test func noSFTPWhenPwdPrintsNothing() async throws {
        let fake = try FakeSSH()
        defer { fake.remove() }
        // A start script whose output has no working directory: the server has no SFTP.
        try fake.set("home", "")
        let session = fake.session()
        defer { session.disconnect() }
        let result = await within(10) { await session.connect(prompter: AnswerScript()) }
        #expect(result == .failure(.noSFTP))
    }

    @Test func disconnectEndsTheFakeMaster() async throws {
        let fake = try FakeSSH()
        defer { fake.remove() }
        try fake.listing("/home/fake", [])
        let session = fake.session()
        _ = await within(10) { await session.connect(prompter: AnswerScript()) }
        #expect(session.state.isConnected)
        let pids = LocalSSHServer.processes(containing: fake.paths.controlSocket).map(\.pid)
        #expect(!pids.isEmpty)
        session.disconnect()
        #expect(waitForExit(pids))
        #expect(!FileManager.default.fileExists(atPath: fake.paths.controlSocket))
    }
}
