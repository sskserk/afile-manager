import AppKit
import Foundation
import Testing

/// 045 MT-20 – MT-25: the app as its own process, its memory read by pid. Slow (a minute or more each), so they
/// run only with `FM_MEMORY_TESTS=1`. The app is the debug build's executable (`swift build`), started in the
/// background (`FM_DEBUG_BACKGROUND`: no activation, no screenshots) with a temporary session folder; outside a
/// bundle its preferences are its own domain, never the user's app's.
@Suite("Memory: launch", .serialized,
       .enabled(if: ProcessInfo.processInfo.environment["FM_MEMORY_TESTS"] == "1"))
struct MemoryLaunchTests {
    static let repo = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    static let executable = repo.appending(path: ".build/debug/FileManager")
    /// Where the numbers go (read into specs/045-memory-footprint/research.md).
    static let report = URL(filePath: NSTemporaryDirectory()).appending(path: "fm-memory-report.txt")

    /// A running copy of the app.
    final class RunningApp {
        let process = Process()
        let session: TempFolder
        let done: URL

        init(script: String?) throws {
            session = try TempFolder()
            done = session.url.appending(path: "done")
            process.executableURL = MemoryLaunchTests.executable
            process.arguments = ["-AppearanceFollowsSystem", "NO", "-AppTheme", "graphite", "-RestoreSession", "NO"]
            var environment = ProcessInfo.processInfo.environment
            environment["FM_DEBUG_BACKGROUND"] = "1"
            environment["FM_DEBUG_SESSION_DIR"] = session.path
            environment["FM_DEBUG_DONE"] = done.path(percentEncoded: false)
            environment["FM_DEBUG_ACTIONS"] = (script.map { $0 + ";" } ?? "") + "done"
            process.environment = environment
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
        }

        var pid: pid_t { process.processIdentifier }

        /// Waits for the script's `done`, then `idle` seconds, and reads the footprint (MB).
        func idleFootprint(idle: Double = 10, timeout: Double = 600) async throws -> Double {
            let start = Date()
            while !FileManager.default.fileExists(atPath: done.path(percentEncoded: false)) {
                guard process.isRunning, Date().timeIntervalSince(start) < timeout else {
                    throw Failure("the app ended or the script didn't finish")
                }
                try await Task.sleep(for: .milliseconds(250))
            }
            try await Task.sleep(for: .seconds(idle))
            let pid = self.pid
            return await MemoryFootprint.settled { MemoryFootprint.of(pid: pid) }
        }

        /// `leaks` on the running app: the number of leaks it reports.
        func leakCount() throws -> Int {
            let leaks = Process()
            leaks.executableURL = URL(filePath: "/usr/bin/leaks")
            leaks.arguments = ["\(pid)"]
            let pipe = Pipe()
            leaks.standardOutput = pipe
            leaks.standardError = FileHandle.nullDevice
            try leaks.run()
            let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            leaks.waitUntilExit()
            guard let line = output.split(separator: "\n").first(where: { $0.contains(" leaks for ") }),
                  let number = line.split(separator: ":").last?.split(separator: " ").first, let count = Int(number)
            else { throw Failure("no leaks summary") }
            return count
        }

        func stop() {
            if process.isRunning { process.terminate() }
            process.waitUntilExit()
        }
    }

    struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }

    /// The pictures and the large folder the browsing script opens.
    final class Fixtures {
        let pictures: TempFolder
        let large: TempFolder

        init() throws {
            pictures = try TempFolder()
            try PictureFixtures.make(count: 200, side: 1_000, in: pictures.url)
            large = try TempFolder()
            PictureFixtures.makeFiles(count: 20_000, in: large.url)
        }

        /// One round of browsing (MT-21): pictures in Thumbnails and Ribbon Mode in a new tab, a large folder as a
        /// tree in another, both closed again.
        var round: String {
            ["newtab:L", "open:L:\(pictures.path)", "wait:3", "thumbs:L", "wait:6", "ribbon:L", "wait:8", "ribbon:L",
             "thumbs:L", "closetab:L",
             "newtab:L", "open:L:\(large.path)", "wait:4", "tree:L", "wait:2", "tree:L", "closetab:L", "wait:2"]
                .joined(separator: ";")
        }
    }

    static func record(_ line: String) {
        let text = "\(Date.now.ISO8601Format()) \(line)\n"
        if let handle = try? FileHandle(forWritingTo: report) {
            handle.seekToEndOfFile()
            handle.write(Data(text.utf8))
            try? handle.close()
        } else {
            try? Data(text.utf8).write(to: report)
        }
    }

    init() throws {
        guard FileManager.default.isExecutableFile(atPath: Self.executable.path(percentEncoded: false)) else {
            throw Failure("build the app first: swift build")
        }
    }

    /// MT-20: the idle footprint after launch.
    @Test func launch() async throws {
        let app = try RunningApp(script: nil)
        defer { app.stop() }
        let megabytes = try await app.idleFootprint()
        Self.record(String(format: "MT-20 launch idle: %.1f MB (budget %.1f)", megabytes, MemoryBudget.launch))
        #expect(megabytes <= MemoryBudget.launch, "launch \(megabytes) MB")
    }

    /// MT-21: one round of browsing returns to near the launch reading.
    @Test func browsing() async throws {
        let fixtures = try Fixtures()
        let app = try RunningApp(script: "wait:10;done;" + fixtures.round)
        defer { app.stop() }
        // The first `done` marks the launch reading; the second the end of the script.
        let launch = try await app.idleFootprint(idle: 0)
        try FileManager.default.removeItem(at: app.done)
        let after = try await app.idleFootprint()
        Self.record(String(format: "MT-21 browsing: launch %.1f MB, after %.1f MB (+%.1f, budget +%.1f)",
                           launch, after, after - launch, MemoryBudget.afterBrowsing))
        #expect(after - launch <= MemoryBudget.afterBrowsing, "after browsing \(after) MB, launch \(launch) MB")
    }

    /// MT-22, MT-25: ten rounds; the idle footprint stays under the long-use budget, and nothing leaks.
    @Test func longUse() async throws {
        let fixtures = try Fixtures()
        let script = Array(repeating: fixtures.round, count: 10).joined(separator: ";")
        let app = try RunningApp(script: script)
        defer { app.stop() }
        let megabytes = try await app.idleFootprint()
        let leaks = try app.leakCount()
        Self.record(String(format: "MT-22 long use idle: %.1f MB (budget %.1f); MT-25 leaks: %d",
                           megabytes, MemoryBudget.longUse, leaks))
        #expect(megabytes <= MemoryBudget.longUse, "long use \(megabytes) MB")
        #expect(leaks == 0)
    }
}
