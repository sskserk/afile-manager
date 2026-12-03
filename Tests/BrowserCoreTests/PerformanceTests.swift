import Foundation
import Testing
@testable import BrowserCore

/// SC-002: 1,000 entries in < 0.1 s, 10,000 in < 1 s (read + filter + sort).
@Suite(.serialized) struct PerformanceTests {
    func timeLoad(count: Int) async throws -> Duration {
        let tree = try TempTree()
        for i in 0..<count {
            FileManager.default.createFile(atPath: tree.root.appending(path: "file\(i).txt").path, contents: nil)
        }
        let clock = ContinuousClock()
        return try await clock.measure {
            let result = await PaneModel.load(tree.root, showHidden: false, sort: .default)
            _ = try result.get()
        }
    }

    @Test func thousandEntries() async throws {
        let elapsed = try await timeLoad(count: 1_000)
        #expect(elapsed < .milliseconds(100), "1k entries took \(elapsed)")
    }

    @Test func tenThousandEntries() async throws {
        let elapsed = try await timeLoad(count: 10_000)
        #expect(elapsed < .seconds(1), "10k entries took \(elapsed)")
    }

    /// 029 SC-001: a name search over a 20k-item temp tree ends well within its budget.
    @Test func findOverTwentyThousandItems() throws {
        let tree = try TempTree()
        for folder in 0..<200 {
            let url = try tree.folder("d\(folder)")
            for file in 0..<99 {
                FileManager.default.createFile(atPath: url.appending(path: "file\(file).txt").path, contents: nil)
            }
        }
        let roots = FindRoots(roots: [tree.root], displayRoot: tree.root, recursive: true, crossDevices: false)
        let clock = ContinuousClock()
        var summary = FindSummary()
        let elapsed = clock.measure {
            summary = FindEngine.run(query: FindQuery(masks: "file1*"), roots: roots,
                                     home: URL(filePath: "/nonexistent-home"), cancel: FindCancel()) { _ in }
        }
        #expect(summary.state == .complete)
        #expect(summary.checked == 200 * 100)
        #expect(summary.filesFound == 200 * 11)
        #expect(elapsed < .seconds(5), "20k items took \(elapsed)")
    }

    /// 029 SC-002: Stop during a large file's text scan takes effect within half a second.
    @Test func cancelDuringALargeTextScan() throws {
        let tree = try TempTree()
        let url = tree.root.appending(path: "big.txt")
        let line = Data((String(repeating: "abcdefghij", count: 12) + "\n").utf8)
        var data = Data(capacity: 40_000_000)
        while data.count < 40_000_000 { data.append(line) }
        try data.write(to: url)
        let matcher = try TextMatcher.make(text: "needle", caseSensitive: false, wholeWords: false, regex: true).get()
        let cancel = FindCancel()
        let done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var result: ContentResult?
        DispatchQueue.global(qos: .userInitiated).async {
            result = FileContentScanner.scan(path: url.path, followLinks: false, matcher: matcher, cancel: cancel)
            done.signal()
        }
        Thread.sleep(forTimeInterval: 0.05)
        let clock = ContinuousClock()
        let start = clock.now
        cancel.cancel()
        done.wait()
        let latency = clock.now - start
        #expect(result == .cancelled || result == .noMatch)
        #expect(latency < .milliseconds(500), "cancel took \(latency)")
    }
}
