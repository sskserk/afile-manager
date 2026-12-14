import Foundation
import Testing
@testable import BrowserCore

/// 049: the activity line's model (FR-001–FR-011, FR-030–FR-032, FR-040–FR-042; SC-002).
@MainActor
@Suite struct ActivityTests {
    final class Log {
        var redraws = 0
        var said: [String] = []
        var results: [(Set<Side>, String, NoticeLifetime)] = []
    }

    func make(_ interval: Duration = .milliseconds(150)) -> (ActivityCenter, Log) {
        let center = ActivityCenter()
        let log = Log()
        center.redrawInterval = interval
        center.onChange = { log.redraws += 1 }
        center.onAnnounce = { log.said.append($0) }
        center.onResult = { log.results.append(($0, $1, $2)) }
        return (center, log)
    }

    @Test func startShowsTheItemInItsPanesOnly() {
        let (center, log) = make()
        let id = center.start(.trash, text: "Moving 3 items to Trash", sides: [.left])
        #expect(center.line(on: .left)?.activity.id == id)
        #expect(center.line(on: .left)?.others == 0)
        #expect(center.line(on: .right) == nil)
        #expect(log.redraws == 1)
        #expect(log.said == ["Moving 3 items to Trash"])
    }

    /// FR-007: work between panes shows in both, one item, one Stop.
    @Test func workBetweenPanesShowsInBoth() {
        let (center, _) = make()
        var stops = 0
        let id = center.start(.copy, text: "Copying", sides: [.left, .right], stop: { stops += 1 })
        #expect(center.line(on: .left)?.activity.id == id && center.line(on: .right)?.activity.id == id)
        center.stop(id)
        center.stop(id)
        #expect(stops == 1)
        #expect(center.activity(id)?.canStop == false)
    }

    /// FR-003: the most recent shows, with the count of the others.
    @Test func severalItemsShowTheMostRecentAndACount() {
        let (center, _) = make()
        let copy = center.start(.copy, text: "Copying", sides: [.left, .right])
        let mount = center.start(.mount, text: "Mounting", sides: [.left])
        #expect(center.line(on: .left)?.activity.id == mount)
        #expect(center.line(on: .left)?.others == 1)
        #expect(center.line(on: .right)?.activity.id == copy)
        center.finish(mount, .done(nil))
        #expect(center.line(on: .left)?.activity.id == copy)
        #expect(center.line(on: .left)?.others == 0)
        #expect(ActivityText.more(2) == "+2 more")
    }

    /// FR-005: success is timed, failures and stops last.
    @Test func resultsAreTimedOrLasting() {
        let (center, log) = make()
        let a = center.start(.copy, text: "a", sides: [.left])
        let b = center.start(.copy, text: "b", sides: [.right])
        let c = center.start(.copy, text: "c", sides: [.left, .right])
        let d = center.start(.copy, text: "d", sides: [.left])
        center.finish(a, .done("Copied 3 files"))
        center.finish(b, .failed("Couldn't copy"))
        center.finish(c, .stopped("Stopped: copied 1 of 3 files"))
        center.finish(d, .done(nil))
        #expect(log.results.count == 3)
        #expect(log.results[0].0 == [.left] && log.results[0].2 == .timed)
        #expect(log.results[1].0 == [.right] && log.results[1].2 == .untilReplaced)
        #expect(log.results[2].0 == [.left, .right] && log.results[2].2 == .untilReplaced)
        #expect(center.isEmpty)
        let e = center.start(.copy, text: "e", sides: [.left])
        center.finish(e, .stopped(nil))
        #expect(log.results.last?.1 == ActivityText.stopped)
    }

    /// FR-004 and FR-010: waiting redraws at once and is announced; progress steps are not.
    @Test func waitingIsAnnouncedProgressIsNot() {
        let (center, log) = make()
        let id = center.start(.copy, text: "Copying", sides: [.left])
        center.update(id, text: "Copying 1 of 9")
        center.setWaiting(id, true)
        center.setWaiting(id, true)
        #expect(log.said == ["Copying", ActivityText.waiting])
        #expect(center.activity(id)?.waiting == true)
        #expect(ActivityText.line(center.activity(id)!) == "\(ActivityText.waiting) · Copying 1 of 9")
        center.setWaiting(id, false)
        #expect(ActivityText.line(center.activity(id)!) == "Copying 1 of 9")
    }

    /// Cost: many updates in one interval make one redraw now and one at its end; none after the work ends.
    @Test func updatesAreCoalesced() async {
        let (center, log) = make(.milliseconds(150))
        let id = center.start(.copy, text: "0", sides: [.left])
        #expect(log.redraws == 1)
        for step in 1...50 { center.update(id, text: "\(step)", fraction: Double(step) / 50) }
        #expect(log.redraws == 1)
        // One redraw at the interval's end (waited for generously: a loaded machine runs the task late).
        for _ in 0..<100 where log.redraws < 2 { try? await Task.sleep(for: .milliseconds(50)) }
        #expect(log.redraws == 2)
        #expect(center.activity(id)?.text == "50" && center.activity(id)?.fraction == 1)
        center.update(id, text: "50")
        try? await Task.sleep(for: .milliseconds(250))
        #expect(log.redraws == 2)
        center.update(id, text: "51")
        center.finish(id, .done(nil))
        let after = log.redraws
        try? await Task.sleep(for: .milliseconds(300))
        #expect(log.redraws == after)
    }

    @Test func fractionIsClampedAndCanBecomeUnknown() {
        let (center, _) = make()
        let id = center.start(.download, text: "x", sides: [.left], fraction: 0.2)
        center.update(id, fraction: 3)
        #expect(center.activity(id)?.fraction == 1)
        center.update(id, fraction: .some(nil))
        #expect(center.activity(id)?.fraction == nil)
        center.update(id, text: "y")
        #expect(center.activity(id)?.fraction == nil)
    }

    /// FR-002: a click opens the sheet when there is one.
    @Test func openRunsTheSheetAction() {
        let (center, _) = make()
        var opened = 0
        let id = center.start(.copy, text: "x", sides: [.left], open: { opened += 1 })
        #expect(center.activity(id)?.canOpen == true)
        center.open(id)
        center.setOpen(id, nil)
        center.open(id)
        #expect(opened == 1)
        #expect(center.activity(id)?.canOpen == false)
    }

    /// FR-008: swap moves items with the panes' contents.
    @Test func swapMovesItems() {
        let (center, _) = make()
        let left = center.start(.size, text: "l", sides: [.left])
        let both = center.start(.copy, text: "b", sides: [.left, .right])
        center.swapSides()
        #expect(center.activity(left)?.sides == [.right])
        #expect(center.activity(both)?.sides == [.left, .right])
    }

    /// FR-031: Stop on everything; FR-032: the Dock amount.
    @Test func stopAllAndOverallFraction() {
        let (center, _) = make()
        var stopped: [String] = []
        let a = center.start(.copy, text: "a", sides: [.left], fraction: 0.5, stop: { stopped.append("a") })
        let b = center.start(.find, text: "b", sides: [.right], stop: { stopped.append("b") })
        #expect(center.overallFraction == nil)
        center.update(b, fraction: 0.25)
        #expect(center.overallFraction == 0.375)
        #expect(center.oldestStart == center.activity(a)?.started)
        center.stopAll()
        #expect(stopped == ["a", "b"])
    }

    @Test func noStopActionMeansNoStop() {
        let (center, _) = make()
        let id = center.start(.save, text: "Saving", sides: [.left])
        #expect(center.activity(id)?.canStop == false)
        center.stop(id)
        center.setStoppable(id, true)
        #expect(center.activity(id)?.canStop == false)
    }

    @Test func texts() {
        #expect(ActivityText.saving("notes.txt") == "Saving “notes.txt”…")
        #expect(ActivityText.savingTo("notes.txt", "Build") == "Saving “notes.txt” to Build…")
        #expect(ActivityText.reading("Downloads", items: 3000) == "Reading “Downloads”… 3,000 items")
        #expect(ActivityText.reading("Downloads", items: 0) == "Reading “Downloads”…")
        #expect(ActivityText.searching(folders: 1204, found: 37) == "Searching… 1,204 folders, 37 found")
        #expect(ActivityText.busy("Copying") == "Wait for “Copying” to finish.")
        #expect(ActivityText.serverOperation("Deleting", done: 2, total: 9) == "Deleting 2 of 9")
        #expect(ActivityText.downloading("log.txt", done: 0, total: 0) == "Downloading “log.txt”…")
        for kind in ActivityKind.allCases { #expect(!kind.symbol.isEmpty) }
    }

    // MARK: FR-040–FR-042: local names

    @Test func localNames() {
        let existing: Set = ["Notes", "a.txt"]
        #expect(LocalNames.problem("", existing: existing) == .empty)
        #expect(LocalNames.problem("  ", existing: existing) == .empty)
        #expect(LocalNames.problem("..", existing: existing) == .dots)
        #expect(LocalNames.problem("a/b", existing: existing) == .slash)
        #expect(LocalNames.problem("a:b", existing: existing) == .colon)
        #expect(LocalNames.problem("a\nb", existing: existing) == .unusable)
        #expect(LocalNames.problem(String(repeating: "x", count: 256), existing: existing) == .tooLong)
        #expect(LocalNames.problem("notes", existing: existing) == .exists("Notes"))
        #expect(LocalNames.problem("notes", existing: existing, caseSensitive: true) == nil)
        #expect(LocalNames.problem("Notes", existing: existing, caseSensitive: true) == .exists("Notes"))
        #expect(LocalNames.problem(".hidden", existing: existing) == nil)
        #expect(LocalNames.problem("New Folder", existing: existing) == nil)
        #expect(LocalNames.title(folder: true, in: "Downloads") == "New folder in Downloads")
        #expect(LocalNames.title(folder: false, in: "Downloads") == "New file in Downloads")
        #expect(NameProblem.colon.message == "A name can’t contain “:”.")
    }

    /// FR-043: F7 / ⇧F4 on a local tab follow the folder and the running file operation.
    @Test func localNewKeys() {
        let idle = FunctionKeyContext(hasFolder: true, cursorOnItem: false, hasCommandItems: false, canStartTransfer: true)
        var busy = idle
        busy.canStartTransfer = false
        let noFolder = FunctionKeyContext(hasFolder: false, cursorOnItem: false, hasCommandItems: false, canStartTransfer: true)
        for action in [FunctionKeyAction.newFolder, .newFile] {
            #expect(action.isBuilt)
            #expect(FunctionKeyBar.isEnabled(action, in: idle))
            #expect(!FunctionKeyBar.isEnabled(action, in: busy))
            #expect(!FunctionKeyBar.isEnabled(action, in: noFolder))
            #expect(!FunctionKeyBar.isEnabled(action, in: .none))
        }
    }
}
