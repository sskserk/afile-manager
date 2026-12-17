import AppKit
import BrowserCore
import CArchive
import Foundation
import Testing

/// 052 T004 / T005: memory discovery on the app as its own process (Support/MemoryProbe.swift). Slow (minutes each),
/// so they run only with `FM_MEMORY_PROBE=1`; `FM_PROBE_KINDS` / `FM_PROBE_STEPS` (comma lists) pick a subset and
/// `FM_PROBE_RUNS` the runs per step (5). Offline, temporary folders only. Results go to specs/052-memory-peaks/research.
@Suite("Memory: probe", .serialized,
       .enabled(if: ProcessInfo.processInfo.environment["FM_MEMORY_PROBE"] == "1"))
struct MemoryProbeTests {
    static let environment = ProcessInfo.processInfo.environment
    static let sevenZipPassword = "fixture-pw"

    static func selected(_ key: String) -> Set<String>? {
        environment[key].map { Set($0.split(separator: ",").map(String.init)) }
    }

    // MARK: Fixtures

    /// The folders and archives the scripts open, made once per test.
    final class Fixtures {
        let root: TempFolder
        init() throws { root = try TempFolder() }

        func folder(_ name: String) throws -> URL {
            let url = root(name)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            return url
        }

        /// `count` empty files.
        func files(_ name: String, count: Int) throws -> URL {
            let url = try folder(name)
            PictureFixtures.makeFiles(count: count, in: url)
            return url
        }

        /// `count` 1,000-px pictures.
        func pictures(_ name: String, count: Int = 200) throws -> URL {
            let url = try folder(name)
            try PictureFixtures.make(count: count, side: 1_000, in: url)
            return url
        }

        /// A folder whose first row is `tree`: 20 folders of 100 files, each with 5 folders of 20 files (121
        /// folders, 4,120 entries: inside Expand All's bounds).
        func nested(_ name: String) throws -> URL {
            let parent = try folder(name)
            let tree = parent.appending(path: "tree")
            for d in 0..<20 {
                let dir = tree.appending(path: String(format: "d%02d", d))
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                PictureFixtures.makeFiles(count: 100, in: dir)
                for s in 0..<5 {
                    let sub = dir.appending(path: "s\(s)")
                    try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
                    PictureFixtures.makeFiles(count: 20, in: sub)
                }
            }
            return parent
        }

        /// A folder holding `big` (20,000 files): Expand All on it lists them all as tree rows.
        func bigTreeParent(_ name: String) throws -> URL {
            let parent = try folder(name)
            let big = parent.appending(path: "big")
            try FileManager.default.createDirectory(at: big, withIntermediateDirectories: true)
            PictureFixtures.makeFiles(count: 20_000, in: big)
            return parent
        }

        /// An archive of `count` empty files, `top/f<n>/a/b/c/file<i>.txt`, 1,000 per folder (libarchive straight).
        func archive(_ count: Int, sevenZip: Bool) throws -> URL {
            let url = root("big-\(count).\(sevenZip ? "7z" : "zip")")
            guard let w = archive_write_new() else { throw MemoryProbeRun.Failure("archive_write_new") }
            defer { archive_write_free(w) }
            if sevenZip { archive_write_set_format_7zip(w) } else { archive_write_set_format_zip(w) }
            guard archive_write_open_filename(w, url.path) == ARCHIVE_OK, let e = archive_entry_new() else {
                throw MemoryProbeRun.Failure("archive open")
            }
            defer { archive_entry_free(e) }
            for i in 0..<count {
                archive_entry_clear(e)
                archive_entry_set_pathname(e, "top/f\(i / 1000)/a/b/c/file\(i).txt")
                archive_entry_set_filetype(e, 0o100000)
                archive_entry_set_perm(e, 0o644)
                archive_entry_set_size(e, 0)
                archive_entry_set_mtime(e, 1_700_000_000, 0)
                archive_write_header(w, e)
            }
            archive_write_close(w)
            return url
        }

        /// A 7z with hidden names (the listing itself needs the password): 2,000 small files, by the app's writer.
        func protectedSevenZip() throws -> URL {
            let source = try folder("protected-src/docs")
            for d in 0..<20 {
                let dir = source.appending(path: "d\(d)")
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                for i in 0..<100 {
                    try Data("file \(i) of folder \(d)\n".utf8).write(to: dir.appending(path: "f\(i).txt"))
                }
            }
            let url = root("protected.7z")
            _ = try ArchiveWriter.create(url, sources: try ArchiveScanner.sources([source]),
                                         options: ArchiveWriteOptions(format: .sevenZip, hideNames: true),
                                         password: ArchiveSecret(MemoryProbeTests.sevenZipPassword))
            return url
        }

        /// A text file of about `megabytes` MB.
        func text(_ megabytes: Int) throws -> URL {
            let url = root("large.txt")
            let line = "The quick brown fox jumps over the lazy dog, line number padding 0123456789.\n"
            let chunk = String(repeating: line, count: 13_000) // ~1 MB
            FileManager.default.createFile(atPath: url.path, contents: nil)
            let handle = try FileHandle(forWritingTo: url)
            for _ in 0..<megabytes { handle.write(Data(chunk.utf8)) }
            try handle.close()
            return url
        }

        /// One `side`×`side` PNG.
        func picture(side: Int) throws -> URL {
            let dir = try folder("bigpicture")
            try PictureFixtures.make(count: 1, side: side, in: dir)
            return dir.appending(path: "picture-0000.png")
        }

        /// `count` small files (100 bytes) in `name`, and an empty target folder.
        func copySource(count: Int) throws -> (source: URL, target: URL) {
            let source = try folder("copy-src/small")
            let bytes = Data(repeating: 0x61, count: 100)
            for i in 0..<count { FileManager.default.createFile(atPath: source.appending(path: "s\(i).txt").path, contents: bytes) }
            return (source, try folder("copy-dst"))
        }
    }

    // MARK: FR-005 tab-close cycles (T004)

    enum TabKind: String, CaseIterable, Sendable {
        case plain, large, pictures, tree, zip, protected7z

        static var selected: [TabKind] {
            let only = MemoryProbeTests.selected("FM_PROBE_KINDS")
            return allCases.filter { only?.contains($0.rawValue) ?? true }
        }
    }

    /// The steps that open and use one tab of `kind` (after `newtab:L`).
    static func use(_ kind: TabKind, _ f: Fixtures) throws -> [String] {
        switch kind {
        case .plain:
            let folder = try f.files("plain", count: 50)
            return ["open:L:\(folder.path)", "wait:2"]
        case .large:
            let folder = try f.files("large", count: 20_000)
            return ["open:L:\(folder.path)", "wait:5"]
        case .pictures:
            let folder = try f.pictures("pictures")
            return ["open:L:\(folder.path)", "wait:3", "thumbs:L", "wait:6", "ribbon:L", "wait:8"]
        case .tree:
            let parent = try f.nested("nested")
            return ["open:L:\(parent.path)", "wait:2", "tree:L", "wait:2", "expandall:L", "wait:6"]
        case .zip:
            let zip = try f.archive(100_000, sevenZip: false)
            return ["openarchive:L:\(zip.path)", "wait:12", "archivein:L:top/f42/a/b/c", "wait:3"]
        case .protected7z:
            let archive = try f.protectedSevenZip()
            return ["openarchive:L:\(archive.path)", "wait:3", "password:\(sevenZipPassword)", "wait:5",
                    "archivein:L:docs/d7", "wait:3"]
        }
    }

    /// FR-005 asks for 5; `FM_PROBE_CYCLES=20` is the long run that shows whether a small rise levels off (its files
    /// are named `tabclose20-<kind>`).
    static let cycles = max(2, Int(environment["FM_PROBE_CYCLES"] ?? "") ?? 5)

    static func cycleScript(_ use: [String]) -> String {
        var steps = ["wait:4", "objects:b0", "pause:b0"]
        for i in 1...Self.cycles {
            steps += ["mark:c\(i)-open", "newtab:L"] + use + ["objects:c\(i)-used", "mark:c\(i)-close", "closetab:L",
                      "mark:c\(i)-closed", "wait:5", "objects:b\(i)", "pause:b\(i)"]
        }
        return steps.joined(separator: ";")
    }

    /// T008 diagnosis: the same cycles with MallocStackLogging on the app; for each close, what is alive that wasn't
    /// before the open (`heap --diffFrom`, types named from the allocation stacks) goes to research/runs/stacks.
    /// `FM_PROBE_STACKS` names the kinds.
    @Test(arguments: TabKind.allCases.filter { MemoryProbeTests.selected("FM_PROBE_STACKS")?.contains($0.rawValue) ?? false })
    func tabCloseStacks(_ kind: TabKind) async throws {
        let fixtures = try Fixtures()
        let run = try MemoryProbeRun(name: "stacks-\(kind.rawValue)", script: Self.cycleScript(try Self.use(kind, fixtures)),
                                     environment: ["MallocStackLogging": "1"], keepGraphs: true)
        try await run.run()
        let labels = run.checkpoints.map(\.label)
        for (a, b) in zip(labels, labels.dropFirst()) {
            let older = run.folder.appending(path: "\(a).memgraph").path(percentEncoded: false)
            let newer = run.folder.appending(path: "\(b).memgraph").path(percentEncoded: false)
            let diff = MemoryProbeRun.tool("/usr/bin/heap", ["-q", "-s", "--diffFrom=\(older)", newer])
            try run.write(String(diff.prefix(60_000)), as: "\(kind.rawValue)-\(b)-vs-\(a).txt", in: "runs/stacks")
        }
        if let last = labels.last {
            let graph = run.folder.appending(path: "\(last).memgraph").path(percentEncoded: false)
            let first = run.folder.appending(path: "b0.memgraph").path(percentEncoded: false)
            let diff = MemoryProbeRun.tool("/usr/bin/heap", ["-q", "-s", "--diffFrom=\(first)", graph])
            try run.write(String(diff.prefix(60_000)), as: "\(kind.rawValue)-\(last)-vs-b0.txt", in: "runs/stacks")
            // Keep the graphs for malloc_history by address (scratch, not the repository).
            print("graphs kept in \(run.folder.path)")
        }
        try run.write(run.checkpointsCSV(), as: "\(kind.rawValue)-checkpoints.csv", in: "runs/stacks")
    }

    @Test(arguments: TabKind.selected)
    func tabClose(_ kind: TabKind) async throws {
        let fixtures = try Fixtures()
        let use = try Self.use(kind, fixtures)
        let run = try MemoryProbeRun(name: "tabclose-\(kind.rawValue)", script: Self.cycleScript(use))
        try await run.run()
        let name = "tabclose\(Self.cycles == 5 ? "" : "\(Self.cycles)")-\(kind.rawValue)"
        try run.write(Self.allClassesCSV(run.checkpoints), as: "\(name)-classes-all.csv", in: "runs")
        try run.write(run.chartCSV(), as: "\(name).csv")
        try run.write(run.rawCSV(), as: "\(name)-raw.csv", in: "runs")
        try run.write(run.checkpointsCSV(), as: "\(name)-checkpoints.csv", in: "runs")
        try run.write(run.objectsText(), as: "\(name)-objects.jsonl", in: "runs")
        try run.write(Self.classesCSV(run.checkpoints), as: "\(name)-classes.csv", in: "runs")
        let verdict = Self.verdict(kind.rawValue, run)
        try run.write(verdict.text, as: "\(name)-verdict.txt", in: "runs")
        #expect(verdict.passed, "\(verdict.text)")
    }

    /// The app's classes whose instance count differs between any two checkpoints.
    static func classesCSV(_ checkpoints: [MemoryProbeRun.Checkpoint]) -> String {
        let names = Set(checkpoints.flatMap(\.classes.keys)).filter { name in
            Set(checkpoints.map { $0.classes[name] ?? 0 }).count > 1
        }.sorted()
        var text = "class," + checkpoints.map(\.label).joined(separator: ",") + "\n"
        for name in names {
            text += "\"\(name)\"," + checkpoints.map { String($0.classes[name] ?? 0) }.joined(separator: ",") + "\n"
        }
        // Every binary's classes: the 30 whose bytes changed most from the first checkpoint to the last.
        guard let first = checkpoints.first, let last = checkpoints.last else { return text }
        let keys = Set(first.allClasses.keys).union(last.allClasses.keys)
        let moved = keys.map { ($0, (last.allClasses[$0]?.bytes ?? 0) - (first.allClasses[$0]?.bytes ?? 0)) }
            .sorted { abs($0.1) > abs($1.1) }.prefix(30)
        text += "\nclass (all binaries; bytes),bytes_delta_first_to_last," + checkpoints.map { $0.label + "_count" }.joined(separator: ",") + "\n"
        for (key, delta) in moved {
            text += "\"\(key)\",\(delta)," + checkpoints.map { String($0.allClasses[key]?.count ?? 0) }.joined(separator: ",") + "\n"
        }
        return text
    }

    /// Every class of every binary at every checkpoint, count and bytes, and the blocks of 64 KB and more by size
    /// ("block <size>"): a jump in live heap can be named from it.
    static func allClassesCSV(_ checkpoints: [MemoryProbeRun.Checkpoint]) -> String {
        var text = "class," + checkpoints.map { "\($0.label)_count,\($0.label)_bytes" }.joined(separator: ",") + "\n"
        for key in Set(checkpoints.flatMap(\.allClasses.keys)).sorted() {
            text += "\"\(key.replacingOccurrences(of: "\"", with: "'"))\","
                + checkpoints.map { "\($0.allClasses[key]?.count ?? 0),\($0.allClasses[key]?.bytes ?? 0)" }.joined(separator: ",") + "\n"
        }
        return text
    }

    /// FR-005's pass rule: after each close and 5 s idle, live heap within 2 MB of before the open; the live tab
    /// objects as before the open; no leaks; no upward trend over the cycles.
    static func verdict(_ kind: String, _ run: MemoryProbeRun) -> (passed: Bool, text: String) {
        let points = run.checkpoints
        let objects = run.objects()
        var lines: [String] = ["FR-005 \(kind)"]
        var passed = points.count == cycles + 1
        if !passed { lines.append("only \(points.count) checkpoints") }
        let mb = MemoryProbeRun.mb
        // Not tab objects: the closed-tab records Reopen Closed Tab keeps (004 FR-018, at most 10: a folder path and
        // the tab's settings), and the icon cache, one icon per file type, shared by every tab (045, at most 500).
        let ignored: Set<String> = ["t", "label", "closedTabs", "icons"]
        for i in 1..<max(points.count, 1) where points.count > 1 {
            let before = points[i - 1], after = points[i]
            let delta = (Double(after.liveBytes) - Double(before.liveBytes)) / mb
            var notes: [String] = []
            if abs(delta) > 2 { notes.append(String(format: "live heap %+.2f MB", delta)); passed = false }
            if after.leaks != 0 { notes.append("leaks \(after.leaks)"); passed = false }
            if let o1 = objects[before.label], let o2 = objects[after.label] {
                for key in o1.keys.sorted() where !ignored.contains(key) {
                    let a = "\(o1[key] ?? "-")", b = "\(o2[key] ?? "-")"
                    if a != b { notes.append("\(key) \(a)→\(b)"); passed = false }
                }
            } else {
                notes.append("objects missing"); passed = false
            }
            let grew = after.classes.filter { $0.value > (before.classes[$0.key] ?? 0) }
                .map { "\($0.key) +\($0.value - (before.classes[$0.key] ?? 0))" }.sorted()
            lines.append(String(format: "cycle %d: live %.2f → %.2f MB (%+.2f), allocations %d → %d, footprint %.1f → %.1f MB, leaks %d, app objects %d → %d%@%@",
                                i, Double(before.liveBytes) / mb, Double(after.liveBytes) / mb, delta,
                                before.allocations, after.allocations, Double(before.footprint) / mb,
                                Double(after.footprint) / mb, after.leaks,
                                before.classes.values.reduce(0, +), after.classes.values.reduce(0, +),
                                notes.isEmpty ? "" : "; FAIL: " + notes.joined(separator: ", "),
                                grew.isEmpty ? "" : "; classes up: " + grew.prefix(12).joined(separator: ", ")))
        }
        if points.count == cycles + 1 {
            // Trend: least-squares slope of live heap over the closes, and last minus first.
            let ys = points.dropFirst().map { Double($0.liveBytes) / mb }
            let xs = (1...ys.count).map(Double.init)
            let mx = xs.reduce(0, +) / Double(xs.count), my = ys.reduce(0, +) / Double(ys.count)
            var sxy = 0.0, sxx = 0.0
            for (x, y) in zip(xs, ys) {
                sxy += (x - mx) * (y - my)
                sxx += (x - mx) * (x - mx)
            }
            let slope = sxy / sxx
            let rise = ys.last! - ys.first!
            let trendOK = slope <= 0.5 && rise <= 2
            if !trendOK { passed = false }
            let base = Double(points[0].liveBytes) / mb
            lines.append(String(format: "trend: slope %+.3f MB/cycle, close %d − close 1 %+.2f MB, close %d − start %+.2f MB%@",
                                slope, cycles, rise, cycles, ys.last! - base, trendOK ? "" : " (FAIL)"))
            lines.append(String(format: "footprint: start %.1f MB, after closes %@ MB", Double(points[0].footprint) / mb,
                                points.dropFirst().map { String(format: "%.1f", Double($0.footprint) / mb) }.joined(separator: ", ")))
        }
        // The live-heap rule without cycle 1: what the first open costs once (frameworks loaded on first use: method
        // caches, Swift metadata, Metal shaders, ICU tables; research.md names them per kind) is not held by the tab.
        if !passed, points.count == cycles + 1 {
            let mb = MemoryProbeRun.mb
            let later = (2...cycles).allSatisfy { abs(Double(points[$0].liveBytes) - Double(points[$0 - 1].liveBytes)) / mb <= 2 }
            let failing = lines.filter { $0.contains("; FAIL: ") }
            let firstOnly = failing.count == 1 && failing[0].hasPrefix("cycle 1:")
                && failing[0].components(separatedBy: "; FAIL: ")[1].components(separatedBy: ";")[0].hasPrefix("live heap")
                && !failing[0].components(separatedBy: "; FAIL: ")[1].components(separatedBy: ";")[0].contains(", ")
                && !lines.contains { $0.hasPrefix("trend:") && $0.contains("(FAIL)") }
            if later && firstOnly { lines.append("cycles 2–\(cycles) within the rule; only the first open's one-time cost is above it") }
        }
        lines.append(passed ? "PASS" : "FAIL")
        return (passed, lines.joined(separator: "\n") + "\n")
    }

    // MARK: Steps S1–S6 (T005)

    enum Step: String, CaseIterable, Sendable {
        case s1Pictures = "S1-pictures"
        case s2LargeTree = "S2-large-tree"
        case s3Zip10k = "S3-zip-10k", s3Zip100k = "S3-zip-100k", s3Zip1m = "S3-zip-1m"
        case s37z10k = "S3-7z-10k", s37z100k = "S3-7z-100k", s37z1m = "S3-7z-1m"
        case s4Text = "S4-view-text", s4Picture = "S4-view-picture"
        case s5Copy = "S5-copy-10k"
        case s6Terminal = "S6-terminal-10k"

        static var selected: [Step] {
            let only = MemoryProbeTests.selected("FM_PROBE_STEPS")
            return allCases.filter { only?.contains($0.rawValue) ?? true }
        }
    }

    /// The step's actions, and extra environment for the app.
    static func body(_ step: Step, _ f: Fixtures) throws -> (steps: [String], environment: [String: String]) {
        func archive(_ count: Int, _ sevenZip: Bool, wait: Int) throws -> [String] {
            let url = try f.archive(count, sevenZip: sevenZip)
            return ["newtab:L", "openarchive:L:\(url.path)", "wait:\(wait)", "archivein:L:top/f7/a/b/c", "wait:3",
                    "objects:used", "closetab:L"]
        }
        switch step {
        case .s1Pictures:
            let folder = try f.pictures("pictures")
            return (["newtab:L", "open:L:\(folder.path)", "wait:3", "thumbs:L", "wait:6", "ribbon:L", "wait:8",
                     "objects:used", "closetab:L"], [:])
        case .s2LargeTree:
            let parent = try f.bigTreeParent("bigtree")
            return (["newtab:L", "open:L:\(parent.path)/big", "wait:5", "open:L:\(parent.path)", "wait:3", "tree:L",
                     "wait:2", "expandall:L", "wait:10", "objects:used", "closetab:L"], [:])
        case .s3Zip10k: return (try archive(10_000, false, wait: 6), [:])
        case .s3Zip100k: return (try archive(100_000, false, wait: 15), [:])
        case .s3Zip1m: return (try archive(1_000_000, false, wait: 100), [:])
        case .s37z10k: return (try archive(10_000, true, wait: 6), [:])
        case .s37z100k: return (try archive(100_000, true, wait: 15), [:])
        case .s37z1m: return (try archive(1_000_000, true, wait: 100), [:])
        case .s4Text:
            let file = try f.text(50)
            return (["view:L:\(file.path)", "wait:8", "objects:used", "closeview", "wait:1"], [:])
        case .s4Picture:
            let file = try f.picture(side: 8_000)
            return (["view:L:\(file.path)", "wait:8", "objects:used", "closeview", "wait:1"], [:])
        case .s5Copy:
            let (source, target) = try f.copySource(count: 10_000)
            return (["copy:L:\(source.path)|\(target.path)", "wait:6", "confirmcopy", "wait:45", "objects:used"], [:])
        case .s6Terminal:
            // A shell with no startup files of the user's and its history in the temporary folder.
            let zdot = try f.folder("zdotdir")
            return (["run:seq 1 10000", "wait:12", "objects:used"], ["SHELL": "/bin/zsh", "ZDOTDIR": zdot.path,
                                                                    "HISTFILE": zdot.appending(path: "history").path])
        }
    }

    // MARK: Allocation sites (T006)

    /// FR-003: the step once more with MallocStackLogging on the app, paused at its peak (after the use, before the
    /// close); the live allocations there grouped by the app or library function that asked for them
    /// (`malloc_history -callTree -invert -chargeSystemLibraries`), top 10 by bytes. `FM_PROBE_SITES` names the steps.
    @Test(arguments: Step.allCases.filter { MemoryProbeTests.selected("FM_PROBE_SITES")?.contains($0.rawValue) ?? false })
    func allocationSites(_ step: Step) async throws {
        let fixtures = try Fixtures()
        var (body, environment) = try Self.body(step, fixtures)
        let at = body.firstIndex { $0.hasPrefix("objects:used") } ?? body.count
        body.insert("pause:peak", at: at)
        environment["MallocStackLogging"] = "1"
        let script = (["wait:8", "mark:step-start"] + body + ["mark:step-done", "wait:3", "mark:step-end"]).joined(separator: ";")
        let run = try MemoryProbeRun(name: "sites-\(step.rawValue)", script: script, environment: environment, keepGraphs: true)
        try await run.run()
        let graph = run.folder.appending(path: "peak.memgraph").path(percentEncoded: false)
        let tree = MemoryProbeRun.tool("/usr/bin/malloc_history", [graph, "-callTree", "-invert", "-chargeSystemLibraries"])
        let bySize = MemoryProbeRun.tool("/usr/bin/malloc_history", [graph, "-allBySize"])
        try run.write(tree, as: "sites-\(step.rawValue)-calltree.txt", in: "runs")
        try run.write(String(bySize.prefix(400_000)), as: "sites-\(step.rawValue)-bysize.txt", in: "runs")
        try? FileManager.default.removeItem(at: run.folder)
    }

    @Test(arguments: Step.selected)
    func step(_ step: Step) async throws {
        let runs = Int(Self.environment["FM_PROBE_RUNS"] ?? "") ?? 5
        let fixtures = try Fixtures()
        let (body, environment) = try Self.body(step, fixtures)
        let summary = MemoryProbeRun.research.appending(path: "steps-summary.csv")
        if !FileManager.default.fileExists(atPath: summary.path) {
            try FileManager.default.createDirectory(at: MemoryProbeRun.research, withIntermediateDirectories: true)
            try "step,run,before_mb,peak_mb,kept_mb,live_before_mb,live_after_mb,live_delta_mb,allocations_after,step_seconds,load1_avg\n"
                .write(to: summary, atomically: true, encoding: .utf8)
        }
        for index in 1...runs {
            if step == .s5Copy {
                // A fresh, empty target each run.
                let target = fixtures.root("copy-dst")
                try? FileManager.default.removeItem(at: target)
                try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
            }
            let script = (["wait:8", "mark:step-start"] + body + ["mark:step-done", "wait:10", "mark:step-end"])
                .joined(separator: ";")
            let run = try MemoryProbeRun(name: step.rawValue, script: script, environment: environment)
            try await run.run()
            try run.write(run.rawCSV(), as: "\(step.rawValue)-run\(index).csv", in: "runs")
            try run.write(run.objectsText(), as: "\(step.rawValue)-run\(index)-objects.jsonl", in: "runs")
            let figures = try #require(run.figures(start: "step-start", end: "step-end"))
            let line = String(format: "%@,%d,%.2f,%.2f,%.2f,%.2f,%.2f,%.2f,%d,%.1f,%.1f\n", step.rawValue, index,
                              figures.before, figures.peak, figures.kept, figures.liveBefore, figures.liveAfter,
                              figures.live, figures.allocationsAfter, figures.seconds, figures.load)
            let handle = try FileHandle(forWritingTo: summary)
            handle.seekToEndOfFile()
            handle.write(Data(line.utf8))
            try handle.close()
            if step == .s5Copy {
                let copied = (try? FileManager.default.contentsOfDirectory(atPath: fixtures.root("copy-dst/small").path).count) ?? 0
                #expect(copied == 10_000, "copied \(copied)")
            }
        }
    }
}
