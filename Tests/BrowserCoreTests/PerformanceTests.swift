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
}
