import Darwin
import Foundation
@testable import BrowserCore
import Testing

/// 050 SC-006: an idle app with an archive tab open shows no CPU. The debug build runs as its own process (like the
/// memory launch tests, and with them: `FM_MEMORY_TESTS=1`), opens a ZIP in the left pane by its debug actions, then
/// waits in `pause`, where nothing runs until a signal comes; no signal is sent while its CPU time is read.
@Suite("Archives: idle", .serialized,
       .enabled(if: ProcessInfo.processInfo.environment["FM_MEMORY_TESTS"] == "1"))
struct ArchiveIdleTests {
    /// The app's user + system CPU time, in seconds.
    static func cpuSeconds(_ pid: pid_t) -> Double? {
        var usage = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &usage) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        guard result == 0 else { return nil }
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        let ticks = Double(usage.ri_user_time + usage.ri_system_time)
        return ticks * Double(timebase.numer) / Double(timebase.denom) / 1e9
    }

    @Test("An open archive tab uses no CPU while nothing happens")
    func idleArchiveTab() async throws {
        let folder = try TempFolder()
        let source = folder.url.appending(path: "source", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: source.appending(path: "folder"), withIntermediateDirectories: true)
        try "hello\n".write(to: source.appending(path: "hello.txt"), atomically: true, encoding: .utf8)
        try "inside\n".write(to: source.appending(path: "folder/inner.txt"), atomically: true, encoding: .utf8)
        let zip = folder.url.appending(path: "docs.zip")
        _ = try ArchiveWriter.create(zip, sources: try ArchiveScanner.sources([source.appending(path: "hello.txt"),
                                                                             source.appending(path: "folder")]),
                                     options: ArchiveWriteOptions(format: .zip), password: nil)

        let run = try MemoryProbeRun(name: "archive-idle",
                                     script: "wait:2;openarchive:L:\(zip.path);wait:2;objects:open;pause:idle")
        defer { run.stop() }
        let start = Date()
        func marked(_ name: String) -> Bool {
            ((try? String(contentsOf: run.marksFile, encoding: .utf8)) ?? "").contains(name)
        }
        while !marked("pause:idle") {
            guard Date().timeIntervalSince(start) < 120 else { throw MemoryProbeRun.Failure("the app didn't reach the pause") }
            try await Task.sleep(for: .milliseconds(200))
        }
        #expect(run.objectsText().contains("\"archiveListings\":1"), "the archive is open: \(run.objectsText())")

        try await Task.sleep(for: .seconds(2)) // drawing and the first-run work settle
        let before = try #require(Self.cpuSeconds(run.pid))
        try await Task.sleep(for: .seconds(5))
        let after = try #require(Self.cpuSeconds(run.pid))
        let used = after - before
        print("archive idle: \(String(format: "%.1f", used * 1000)) ms of CPU in 5 s")
        // 1% of one core: no timer, no polling, no background work (CLAUDE.md).
        #expect(used < 0.05, "the idle app used \(used) s of CPU in 5 s")
    }
}
