import Darwin
import Foundation

/// 052 T003: the app as its own process (as `MemoryLaunchTests` starts it: debug build, in the background, a temporary
/// session folder), sampled from this test process. Every 0.5 s the test reads the app's footprint
/// (`proc_pid_rusage`) and the load average, and sends SIGUSR1; the app's debug probe (DebugProbe.swift, installed
/// only with `FM_DEBUG_ACTIONS`) answers with one line: its footprint, live malloc bytes, live allocations
/// (`malloc_zone_statistics`) and allocated bytes. No timer runs in the app. A `pause:<name>` step stops the app's
/// script; the test runs its checkpoint (`leaks` into a memory graph, then `leaks` and `heap` on that graph) and sends
/// SIGUSR2 to go on.
final class MemoryProbeRun: @unchecked Sendable {
    static let repo = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
    static let executable = repo.appending(path: ".build/debug/FileManager")
    static let research = repo.appending(path: "specs/052-memory-peaks/research", directoryHint: .isDirectory)

    struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }

    /// One answered sample.
    struct Sample {
        var t: Double
        var footprint: UInt64
        var liveBytes: UInt64
        var allocations: Int
        var allocatedBytes: UInt64
        var externalFootprint: UInt64 = 0
        var load: Double = 0
        var marker = ""
    }

    /// What a `pause` checkpoint found.
    struct Checkpoint {
        var label: String
        var t: Double
        var leaks: Int
        var graphNodes: Int
        var graphKB: Int
        /// The app's own classes (heap's BINARY column "FileManager") and their instance counts.
        var classes: [String: Int]
        /// Every class heap names ("name [binary]"): instance count and bytes.
        var allClasses: [String: (count: Int, bytes: Int)] = [:]
        /// Median of the app's last three samples before the pause.
        var liveBytes: UInt64
        var allocations: Int
        var footprint: UInt64
    }

    let name: String
    let folder: URL
    let process = Process()
    private var marksSeen = 0
    private(set) var marks: [(t: Double, name: String)] = []
    private(set) var samples: [Sample] = []
    private(set) var checkpoints: [Checkpoint] = []
    private var external: [(t: Double, footprint: UInt64, load: Double)] = []
    /// Run with MallocStackLogging (T006): checkpoints keep their memory graphs.
    let keepGraphs: Bool

    var heapFile: URL { folder.appending(path: "heap.tsv") }
    var marksFile: URL { folder.appending(path: "marks.tsv") }
    var objectsFile: URL { folder.appending(path: "objects.jsonl") }
    var doneFile: URL { folder.appending(path: "done") }
    var pid: pid_t { process.processIdentifier }

    init(name: String, script: String, environment extra: [String: String] = [:], keepGraphs: Bool = false) throws {
        guard FileManager.default.isExecutableFile(atPath: Self.executable.path(percentEncoded: false)) else {
            throw Failure("build the app first: swift build")
        }
        self.name = name
        self.keepGraphs = keepGraphs
        folder = URL(filePath: NSTemporaryDirectory(), directoryHint: .isDirectory)
            .appending(path: "fm-probe-\(name)-" + UUID().uuidString.prefix(8), directoryHint: .isDirectory)
        let session = folder.appending(path: "session", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: session, withIntermediateDirectories: true)
        process.executableURL = Self.executable
        process.arguments = ["-AppearanceFollowsSystem", "NO", "-AppTheme", "graphite", "-RestoreSession", "NO"]
        var environment = ProcessInfo.processInfo.environment
        environment["FM_DEBUG_BACKGROUND"] = "1"
        environment["FM_DEBUG_SESSION_DIR"] = session.path(percentEncoded: false)
        environment["FM_DEBUG_DONE"] = doneFile.path(percentEncoded: false)
        environment["FM_DEBUG_HEAP"] = heapFile.path(percentEncoded: false)
        environment["FM_DEBUG_MARKS"] = marksFile.path(percentEncoded: false)
        environment["FM_DEBUG_OBJECTS"] = objectsFile.path(percentEncoded: false)
        environment["FM_DEBUG_ACTIONS"] = script + ";done"
        for (key, value) in extra { environment[key] = value }
        process.environment = environment
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
    }

    deinit {
        stop()
        if !keepGraphs { try? FileManager.default.removeItem(at: folder) }
    }

    func stop() {
        // Not `waitUntilExit()`: it runs this thread's run loop and, called from a test's task, can miss the end of an
        // app that is already gone and wait for ever. Only this run's own app is ended.
        guard process.isRunning else { return }
        process.terminate()
        for _ in 0..<100 where process.isRunning { usleep(100_000) }
        if process.isRunning { kill(pid, SIGKILL) }
    }

    // MARK: Running

    /// Samples until the script's `done` and `tail` seconds more; runs a checkpoint at each `pause`.
    func run(tail: Double = 2, timeout: Double = 5_400) async throws {
        let start = Date()
        // The probe's signal handler is in place after this mark (a signal before it would end the app).
        while !(try readMarks().contains { $0.name == "probe-ready" }) {
            guard process.isRunning, Date().timeIntervalSince(start) < 120 else { throw Failure("\(name): the app didn't start") }
            try await Task.sleep(for: .milliseconds(100))
        }
        var doneAt: Date?
        while process.isRunning {
            let tick = Date()
            guard tick.timeIntervalSince(start) < timeout else { throw Failure("\(name): timed out") }
            var load = [0.0, 0.0, 0.0]
            getloadavg(&load, 3)
            external.append((tick.timeIntervalSince1970, MemoryFootprint.of(pid: pid), load[0]))
            kill(pid, SIGUSR1)
            for mark in try readMarks() where mark.name.hasPrefix("pause:") {
                try await Task.sleep(for: .milliseconds(300)) // the last sample's answer
                try checkpoint(String(mark.name.dropFirst("pause:".count)), at: mark.t)
                kill(pid, SIGUSR2)
            }
            if doneAt == nil, FileManager.default.fileExists(atPath: doneFile.path(percentEncoded: false)) { doneAt = Date() }
            if let doneAt, Date().timeIntervalSince(doneAt) >= tail { break }
            let next = tick.addingTimeInterval(0.5).timeIntervalSinceNow
            if next > 0 { try await Task.sleep(for: .milliseconds(Int(next * 1000))) }
        }
        try await Task.sleep(for: .milliseconds(300))
        stop()
        merge()
    }

    /// New marks since the last call (all of them are kept in `marks`).
    private func readMarks() throws -> [(t: Double, name: String)] {
        guard let text = try? String(contentsOf: marksFile, encoding: .utf8) else { return [] }
        let lines = text.split(separator: "\n")
        guard lines.count > marksSeen else { return [] }
        let new = lines[marksSeen...].compactMap { line -> (t: Double, name: String)? in
            let parts = line.split(separator: "\t", maxSplits: 1)
            guard parts.count == 2, let t = Double(parts[0]) else { return nil }
            return (t, String(parts[1]))
        }
        marksSeen = lines.count
        marks.append(contentsOf: new)
        return new
    }

    private func appSamples() -> [Sample] {
        guard let text = try? String(contentsOf: heapFile, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").compactMap { line in
            let f = line.split(separator: "\t")
            guard f.count == 5, let t = Double(f[0]), let fp = UInt64(f[1]), let live = UInt64(f[2]),
                  let count = Int(f[3]), let allocated = UInt64(f[4]) else { return nil }
            return Sample(t: t, footprint: fp, liveBytes: live, allocations: count, allocatedBytes: allocated)
        }
    }

    // MARK: Checkpoints

    private func checkpoint(_ label: String, at t: Double) throws {
        let graph = folder.appending(path: "\(label).memgraph").path(percentEncoded: false)
        _ = Self.tool("/usr/bin/leaks", ["\(pid)", "--outputGraph=\(graph)"])
        let leaksText = Self.tool("/usr/bin/leaks", [graph])
        let heapText = Self.tool("/usr/bin/heap", ["-q", graph])
        if !keepGraphs { try? FileManager.default.removeItem(atPath: graph) }
        var leaks = -1, nodes = 0, kb = 0
        for line in leaksText.split(separator: "\n") {
            if line.contains(" leaks for "), let n = line.split(separator: ":").last?.split(separator: " ").first {
                leaks = Int(n) ?? -1
            }
            if line.contains("nodes malloced for") {
                let words = line.split(separator: " ")
                if let i = words.firstIndex(of: "nodes") { nodes = Int(words[i - 1]) ?? 0 }
                if let i = words.firstIndex(of: "KB") { kb = Int(words[i - 1]) ?? 0 }
            }
        }
        var classes: [String: Int] = [:]
        var all: [String: (count: Int, bytes: Int)] = [:]
        var inTable = false
        for line in heapText.split(separator: "\n") {
            if line.contains("=====") { inTable = true; continue }
            guard inTable else { continue }
            if line.hasPrefix("---") || line.contains("All zones") { if !all.isEmpty { break } else { continue } }
            // COUNT BYTES AVG CLASS_NAME… [TYPE] [BINARY]: columns by position (the header's widths).
            let text = String(line)
            guard text.count > 52 else { continue }
            let words = text.prefix(32).split(separator: " ")
            guard words.count == 3, let count = Int(words[0]), let bytes = Int(words[1]) else { continue }
            let rest = String(text.dropFirst(32))
            let name = String(rest.prefix(50)).trimmingCharacters(in: .whitespaces)
            let tail = rest.dropFirst(50).split(separator: " ", omittingEmptySubsequences: true)
            let binary = tail.count >= 2 ? String(tail[tail.count - 1]) : (tail.count == 1 && !["Swift", "ObjC", "C", "C++", "CFType"].contains(String(tail[0])) ? String(tail[0]) : "")
            let key = binary.isEmpty ? name : "\(name) [\(binary)]"
            all[key] = ((all[key]?.count ?? 0) + count, (all[key]?.bytes ?? 0) + bytes)
            if binary == "FileManager" { classes[name, default: 0] += count }
        }
        // "All zones: N nodes malloced - Sizes: 896KB[2] 96KB[2] …": the blocks of 64 KB and more.
        if let line = heapText.split(separator: "\n").first(where: { $0.contains(" - Sizes: ") }) {
            for word in line.split(separator: " ") {
                let parts = word.split(whereSeparator: { $0 == "[" || $0 == "]" })
                guard parts.count == 2, let count = Int(parts[1]) else { continue }
                let unit = parts[0].hasSuffix("MB") ? 1_048_576.0 : (parts[0].hasSuffix("KB") ? 1_024.0 : 0)
                guard let size = Double(parts[0].dropLast(2)), size * unit >= 65_536 else { continue }
                all["block \(parts[0])"] = (count, Int(size * unit) * count)
            }
        }
        let before = appSamples().filter { $0.t <= t + 0.2 }.suffix(3)
        func median<T: Comparable>(_ values: [T]) -> T? { values.isEmpty ? nil : values.sorted()[values.count / 2] }
        checkpoints.append(Checkpoint(label: label, t: t, leaks: leaks, graphNodes: nodes, graphKB: kb, classes: classes,
                                      allClasses: all,
                                      liveBytes: median(before.map(\.liveBytes)) ?? 0,
                                      allocations: median(before.map(\.allocations)) ?? 0,
                                      footprint: median(before.map(\.footprint)) ?? 0))
    }

    static func tool(_ path: String, _ arguments: [String]) -> String {
        let process = Process()
        process.executableURL = URL(filePath: path)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return "" }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: Results

    /// The app's samples with the test's footprint reading and load average (the nearest one before each) and the
    /// markers (each on the first sample at or after it).
    private func merge() {
        var merged = appSamples()
        var e = 0
        for i in merged.indices {
            while e + 1 < external.count, external[e + 1].t <= merged[i].t { e += 1 }
            if e < external.count, external[e].t <= merged[i].t {
                merged[i].externalFootprint = external[e].footprint
                merged[i].load = external[e].load
            }
        }
        for mark in marks where mark.name != "probe-ready" {
            let index = merged.firstIndex { $0.t >= mark.t } ?? (merged.isEmpty ? nil : merged.count - 1)
            if let index { merged[index].marker += (merged[index].marker.isEmpty ? "" : "|") + mark.name }
        }
        samples = merged
    }

    var startTime: Double { samples.first?.t ?? 0 }

    static let mb = 1_048_576.0

    /// The chart file: t_seconds, footprint_mb, live_heap_mb, allocations, marker.
    func chartCSV() -> String {
        var text = "t_seconds,footprint_mb,live_heap_mb,allocations,marker\n"
        for s in samples {
            text += String(format: "%.2f,%.2f,%.2f,%d,%@\n", s.t - startTime, Double(s.footprint) / Self.mb,
                           Double(s.liveBytes) / Self.mb, s.allocations, s.marker)
        }
        return text
    }

    /// Every column (the test's own footprint reading, allocated bytes, load average).
    func rawCSV() -> String {
        var text = "t_seconds,footprint_mb,live_heap_mb,allocations,allocated_mb,footprint_ext_mb,load1,marker\n"
        for s in samples {
            text += String(format: "%.2f,%.2f,%.2f,%d,%.2f,%.2f,%.2f,%@\n", s.t - startTime, Double(s.footprint) / Self.mb,
                           Double(s.liveBytes) / Self.mb, s.allocations, Double(s.allocatedBytes) / Self.mb,
                           Double(s.externalFootprint) / Self.mb, s.load, s.marker)
        }
        return text
    }

    func checkpointsCSV() -> String {
        var text = "label,t_seconds,live_heap_mb,allocations,footprint_mb,leaks,graph_nodes,graph_mb,app_objects\n"
        for c in checkpoints {
            let objects = c.classes.values.reduce(0, +)
            text += String(format: "%@,%.2f,%.2f,%d,%.2f,%d,%d,%.2f,%d\n", c.label, c.t - startTime,
                           Double(c.liveBytes) / Self.mb, c.allocations, Double(c.footprint) / Self.mb, c.leaks,
                           c.graphNodes, Double(c.graphKB) / 1024, objects)
        }
        return text
    }

    /// The `objects` lines the app wrote, by label.
    func objects() -> [String: [String: Any]] {
        guard let text = try? String(contentsOf: objectsFile, encoding: .utf8) else { return [:] }
        var result: [String: [String: Any]] = [:]
        for line in text.split(separator: "\n") {
            guard let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let label = object["label"] as? String else { continue }
            result[label] = object
        }
        return result
    }

    func objectsText() -> String { (try? String(contentsOf: objectsFile, encoding: .utf8)) ?? "" }

    func write(_ text: String, as name: String, in subfolder: String? = nil) throws {
        var dir = Self.research
        if let subfolder { dir = dir.appending(path: subfolder, directoryHint: .isDirectory) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try text.write(to: dir.appending(path: name), atomically: true, encoding: .utf8)
    }

    // MARK: Step figures (T005)

    struct StepFigures {
        var before: Double, peak: Double, kept: Double, live: Double, liveBefore: Double, liveAfter: Double
        var allocationsAfter: Int, load: Double, seconds: Double
    }

    /// Before: median footprint of the samples in the 3 s before `start`; peak: highest footprint from `start` to
    /// `end`; kept: median footprint in the last 3 s before `end`, minus before; live: live heap there, minus before.
    func figures(start: String, end: String) -> StepFigures? {
        guard let s = marks.first(where: { $0.name == start })?.t, let e = marks.first(where: { $0.name == end })?.t
        else { return nil }
        func median(_ v: [Double]) -> Double { v.isEmpty ? .nan : v.sorted()[v.count / 2] }
        let pre = samples.filter { $0.t < s && $0.t >= s - 3 }
        let during = samples.filter { $0.t >= s && $0.t <= e + 0.3 }
        let post = samples.filter { $0.t <= e + 0.3 && $0.t >= e - 3 }
        let before = median(pre.map { Double($0.footprint) / Self.mb })
        let after = median(post.map { Double($0.footprint) / Self.mb })
        let liveBefore = median(pre.map { Double($0.liveBytes) / Self.mb })
        let liveAfter = median(post.map { Double($0.liveBytes) / Self.mb })
        return StepFigures(before: before, peak: during.map { Double($0.footprint) / Self.mb }.max() ?? .nan,
                           kept: after - before, live: liveAfter - liveBefore, liveBefore: liveBefore,
                           liveAfter: liveAfter, allocationsAfter: post.last?.allocations ?? 0,
                           load: samples.map(\.load).reduce(0, +) / Double(max(samples.count, 1)),
                           seconds: e - s)
    }
}
