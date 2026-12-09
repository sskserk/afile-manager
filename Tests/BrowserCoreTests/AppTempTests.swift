import Foundation
import Testing
@testable import BrowserCore

// 042: the app's own temporary folder (`<tmp>/afm/<run>`) and the launch cleanup that looks only inside it.

@MainActor
@Suite struct AppTempTests {
    /// A short base folder (socket paths must fit), owned by the test and removed after it.
    final class ShortBase {
        let path = "/private/tmp/aft-" + String(UUID().uuidString.prefix(6))
        /// Stands in for `/private/tmp` (the long-path fallback's place) so tests never look at the real one.
        let privateTmp: String
        init() throws {
            privateTmp = path + "/ptmp"
            try FileManager.default.createDirectory(atPath: privateTmp, withIntermediateDirectories: true)
        }
        deinit { try? FileManager.default.removeItem(atPath: path) }
        var afm: String { path + "/" + AppTempRun.folderName }
        func stale(now: Date = Date()) -> [String] {
            AppTempHousekeeping.staleRunFolders(base: path, privateTmp: privateTmp, uid: getuid(), now: now)
                .map { $0.path(percentEncoded: false).trimmingSuffix("/") }
        }
    }

    static func mode(_ path: String) -> Int? {
        (try? FileManager.default.attributesOfItem(atPath: path))?[.posixPermissions] as? Int
    }

    // MARK: AppTempRun

    @Test func runFolderIsMadeOnFirstUseLockedAndPrivate() throws {
        let base = try ShortBase()
        let run = AppTempRun(base: base.path, random: "abcdefgh")
        #expect(!FileManager.default.fileExists(atPath: base.afm))  // nothing until used
        let folder = try run.folder()
        #expect(folder == base.afm + "/abcdefgh")
        #expect(try run.folder() == folder)
        #expect(Self.mode(base.afm) == 0o700)
        #expect(Self.mode(folder) == 0o700)
        #expect(FileManager.default.fileExists(atPath: folder + "/" + AppTempRun.lockName))
        #expect(base.stale().isEmpty)  // locked by this run: live
        run.remove()
        #expect(!FileManager.default.fileExists(atPath: folder))
        #expect(FileManager.default.fileExists(atPath: base.afm))
    }

    @Test func longTempFolderFallsBackToPrivateTmp() throws {
        let long = "/" + String(repeating: "t", count: 95)
        let random = ConnectionManager.randomTag(8)
        let run = AppTempRun(base: long, random: random)
        let folder = try run.folder()
        #expect(folder == "/private/tmp/afm-\(getuid())-" + random)
        #expect(FileManager.default.fileExists(atPath: folder + "/" + AppTempRun.lockName))
        run.remove()
        #expect(!FileManager.default.fileExists(atPath: folder))
    }

    @Test func unusableAfmIsNeverUsed() throws {
        let base = try ShortBase()
        FileManager.default.createFile(atPath: base.afm, contents: Data())  // a file, not a folder
        let run = AppTempRun(base: base.path, random: "abcdefgh")
        #expect(try run.folder() == base.path + "/afm-abcdefgh")
        #expect(base.stale().isEmpty)
        run.remove()
        try FileManager.default.removeItem(atPath: base.afm)
        let elsewhere = base.path + "/elsewhere"
        try FileManager.default.createDirectory(atPath: elsewhere, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: base.afm, withDestinationPath: elsewhere)  // a link
        let linked = AppTempRun(base: base.path, random: "ijklmnop")
        #expect(try linked.folder() == base.path + "/afm-ijklmnop")
        linked.remove()
    }

    @Test func twoRunsGetTheirOwnFolders() throws {
        let base = try ShortBase()
        let one = AppTempRun(base: base.path)
        let two = AppTempRun(base: base.path)
        let first = try one.folder()
        let second = try two.folder()
        #expect(first != second)
        one.remove()
        #expect(FileManager.default.fileExists(atPath: second + "/" + AppTempRun.lockName))
        #expect(base.stale().isEmpty)
        two.remove()
    }

    // MARK: Housekeeping

    @Test func cleanupNeverLooksOutsideAfm() throws {
        let base = try ShortBase()
        for index in 0..<1000 {
            try FileManager.default.createDirectory(atPath: base.path + "/TemporaryDirectory.\(index)",
                                                    withIntermediateDirectories: false)
        }
        try FileManager.default.createDirectory(atPath: base.path + "/afm-oldstyle", withIntermediateDirectories: false)
        try FileManager.default.createDirectory(atPath: base.path + "/sh-oldstyle", withIntermediateDirectories: false)
        #expect(base.stale().isEmpty)
        let names = try FileManager.default.contentsOfDirectory(atPath: base.path)
        #expect(names.count == 1000 + 3)  // the foreign entries, the old-style ones and ptmp: untouched
    }

    @Test func deadRunsAreStaleLiveOnesAreNot() throws {
        let base = try ShortBase()
        // A crashed run: its .lock exists, nobody holds it.
        let dead = base.afm + "/deadbeef"
        try FileManager.default.createDirectory(atPath: dead, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: dead + "/" + AppTempRun.lockName, contents: Data())
        // A live run (another copy of the app is the same to the lock as another open here).
        let live = AppTempRun(base: base.path, random: "livelive")
        let liveFolder = try live.folder()
        // Just made by another copy, not locked yet: kept for a minute, stale after.
        let young = base.afm + "/youngone"
        try FileManager.default.createDirectory(atPath: young, withIntermediateDirectories: true)
        // Not a folder: ignored.
        FileManager.default.createFile(atPath: base.afm + "/afile", contents: Data())
        #expect(base.stale() == [dead])
        #expect(base.stale(now: Date().addingTimeInterval(AppTempHousekeeping.unlockedGrace + 5)) == [dead, young])
        #expect(!base.stale().contains(liveFolder))
        live.remove()
    }

    @Test func privateTmpFallbackFoldersAreJudgedTheSameWay() throws {
        let base = try ShortBase()
        let mine = base.privateTmp + "/afm-\(getuid())-deadbeef"
        let theirs = base.privateTmp + "/afm-\(getuid() + 1)-deadbeef"
        for folder in [mine, theirs] {
            try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: folder + "/" + AppTempRun.lockName, contents: Data())
        }
        #expect(base.stale() == [mine])
    }

    @Test func cleanupKeepsHooksTheTerminalJustInstalled() throws {
        let base = try ShortBase()
        let run = AppTempRun(base: base.path)
        let hooks = try ShellIntegration.install(in: URL(filePath: try run.folder(), directoryHint: .isDirectory))
        ConnectionManager.cleanUpStaleRuns(AppTempHousekeeping.staleRunFolders(base: base.path,
                                                                               privateTmp: base.privateTmp),
                                           runner: FakeRunner())
        #expect(FileManager.default.fileExists(atPath: hooks.appending(path: ShellIntegration.zshenvName).path))
        run.remove()
    }

    @Test func staleRunsEndTheirMastersThenGo() throws {
        let base = try ShortBase()
        let withSockets = base.afm + "/aaaaaaaa"
        let without = base.afm + "/bbbbbbbb"
        for folder in [withSockets, without] {
            try FileManager.default.createDirectory(atPath: folder + "/files", withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: folder + "/" + AppTempRun.lockName, contents: Data())
        }
        for name in ["c-111111", "c-222222", "k-111111"] {
            FileManager.default.createFile(atPath: withSockets + "/" + name, contents: Data())
        }
        let runner = FakeRunner()
        ConnectionManager.cleanUpStaleRuns(AppTempHousekeeping.staleRunFolders(base: base.path,
                                                                               privateTmp: base.privateTmp),
                                           runner: runner)
        #expect(!FileManager.default.fileExists(atPath: without))
        #expect(runner.started.count == 2)
        #expect(runner.started.allSatisfy { $0.invocation.arguments.contains("exit") })
        runner.started[0].finish()
        #expect(FileManager.default.fileExists(atPath: withSockets))
        runner.started[1].finish()
        #expect(!FileManager.default.fileExists(atPath: withSockets))
    }

    @Test func closeAllLeavesTheShellHooks() throws {
        let base = try ShortBase()
        let run = AppTempRun(base: base.path)
        let folder = try run.folder()
        let hooks = try ShellIntegration.install(in: URL(filePath: folder, directoryHint: .isDirectory))
        for name in ["c-111111", "k-111111", "a-111111"] {
            FileManager.default.createFile(atPath: folder + "/" + name, contents: Data())
        }
        try FileManager.default.createDirectory(atPath: folder + "/files/abcdef", withIntermediateDirectories: true)
        ConnectionManager.removeOwnItems(in: folder)
        let left = try FileManager.default.contentsOfDirectory(atPath: folder).sorted()
        #expect(left == [AppTempRun.lockName, hooks.lastPathComponent].sorted())
        run.remove()
    }
}

private extension String {
    func trimmingSuffix(_ suffix: String) -> String { hasSuffix(suffix) ? String(dropLast(suffix.count)) : self }
}
