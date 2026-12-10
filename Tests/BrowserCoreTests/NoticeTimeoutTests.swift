import Foundation
import Testing
@testable import BrowserCore

/// 046: pane notices go away by themselves.
@MainActor
@Suite struct NoticeTimeoutTests {
    func make(_ tree: TempTree, lifetime: Duration = .milliseconds(200)) async -> PaneModel {
        let model = PaneModel(side: .left, startFolder: tree.root, watchFolders: false)
        await model.start().value
        model.noticeLifetime = lifetime
        return model
    }

    /// Waits up to `limit` for `condition`.
    func waitFor(_ limit: Duration = .seconds(5), _ condition: () -> Bool) async -> Bool {
        let clock = ContinuousClock()
        let end = clock.now + limit
        while clock.now < end {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }

    @Test func defaultLifetimeIsFiveSeconds() {
        let model = PaneModel(side: .left, startFolder: URL(filePath: "/"), watchFolders: false)
        #expect(model.noticeLifetime == .seconds(5))
    }

    /// FR-001, FR-005: the notice clears by itself and the pane is told.
    @Test func noticeClearsAfterItsLifetime() async throws {
        let tree = try TempTree()
        let model = await make(tree)
        var told = 0
        model.onChange = { if $0 == .notice { told += 1 } }
        model.showNotice("Copied 3 files")
        #expect(model.notice == "Copied 3 files")
        #expect(await waitFor { model.notice == nil })
        #expect(told == 2)
    }

    /// FR-002: an older timer never clears a newer notice.
    @Test func newerNoticeKeepsItsOwnTime() async throws {
        let tree = try TempTree()
        let model = await make(tree, lifetime: .milliseconds(400))
        model.showNotice("first")
        try await Task.sleep(for: .milliseconds(250))
        model.showNotice("second")
        try await Task.sleep(for: .milliseconds(250))
        #expect(model.notice == "second")
        #expect(await waitFor { model.notice == nil })
    }

    /// FR-003: a line about work still running stays; the result replacing it is timed.
    @Test func lastingNoticeStaysUntilReplaced() async throws {
        let tree = try TempTree()
        let model = await make(tree, lifetime: .milliseconds(100))
        model.showNotice("Calculating size …", lasting: .untilReplaced)
        try await Task.sleep(for: .milliseconds(400))
        #expect(model.notice == "Calculating size …")
        model.showNotice("12 MB")
        #expect(await waitFor { model.notice == nil })
    }

    /// FR-004: navigation still clears at once.
    @Test func navigationClearsTheNotice() async throws {
        let tree = try TempTree()
        try tree.folder("sub")
        let model = await make(tree, lifetime: .seconds(60))
        model.showNotice("Copied 1 file")
        await model.open(folder: tree.root.appending(path: "sub")).value
        #expect(model.notice == nil)
    }

    /// FR-006: notices swapped with the panes still go.
    @Test func swappedNoticesStillClear() async throws {
        let one = try TempTree()
        let two = try TempTree()
        let left = await make(one)
        let right = await make(two)
        left.showNotice("left")
        right.showNotice("right")
        left.exchange(with: right)
        #expect(left.notice == "right" && right.notice == "left")
        #expect(await waitFor { left.notice == nil && right.notice == nil })
    }
}
