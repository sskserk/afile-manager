import Foundation
import Testing
@testable import BrowserCore

@Suite struct CopyScannerTests {
    @Test func walksPreOrderWithTotals() throws {
        let tree = try TempTree()
        try tree.folder("F/Sub")
        try tree.folder("F/Empty")
        try tree.file("b.txt", bytes: 10, in: "F")
        try tree.file("a.txt", bytes: 5, in: "F/Sub")
        let plan = try CopyScanner.scan(tree.root.appending(path: "F"))
        #expect(plan.items.map(\.relativePath) == ["", "Empty", "Sub", "Sub/a.txt", "b.txt"])
        #expect(plan.items.map(\.kind) == [.folder, .folder, .folder, .file, .file])
        #expect(plan.totalBytes == 15)
        #expect(plan.fileCount == 2)
        #expect(plan.folderCount == 3)
        #expect(plan.items[3].parentPath == "Sub")
        #expect(plan.items[4].parentPath == "")
        #expect(plan.items[0].parentPath == nil)
    }

    @Test func linksAreLeavesAndNeverFollowed() throws {
        let tree = try TempTree()
        try tree.folder("Target")
        try tree.file("inside.txt", bytes: 100, in: "Target")
        try tree.folder("F")
        try FileManager.default.createSymbolicLink(atPath: tree.root.appending(path: "F/toFolder").path,
                                                   withDestinationPath: "../Target")
        try FileManager.default.createSymbolicLink(atPath: tree.root.appending(path: "F/broken").path,
                                                   withDestinationPath: "missing")
        let plan = try CopyScanner.scan(tree.root.appending(path: "F"))
        #expect(plan.items.map(\.relativePath) == ["", "broken", "toFolder"])
        #expect(plan.items.dropFirst().allSatisfy { $0.kind == .link })
        #expect(plan.fileCount == 2)
    }

    @Test func singleFileAndLinkSources() throws {
        let tree = try TempTree()
        let file = try tree.file("one.bin", bytes: 42)
        let plan = try CopyScanner.scan(file)
        #expect(plan.items.count == 1)
        #expect(plan.totalBytes == 42)
        try tree.link("l", to: "one.bin")
        #expect(try CopyScanner.scan(tree.root.appending(path: "l")).items.first?.kind == .link)
    }

    @Test func missingSourceIsGone() {
        #expect(throws: CopyFailure.self) {
            try CopyScanner.scan(URL(filePath: "/nonexistent-\(UUID().uuidString)"))
        }
        do {
            _ = try CopyScanner.scan(URL(filePath: "/nonexistent-\(UUID().uuidString)"))
        } catch let failure as CopyFailure {
            #expect(failure.kind == .sourceGone)
        } catch {
            Issue.record("unexpected \(error)")
        }
    }

    @Test func unreadableFolderIsReported() throws {
        let tree = try TempTree()
        let locked = try tree.folder("F/Locked")
        try tree.file("x", in: "F/Locked")
        chmod(locked.path, 0o000)
        do {
            _ = try CopyScanner.scan(tree.root.appending(path: "F"))
            Issue.record("expected a failure")
        } catch let failure as CopyFailure {
            #expect(failure.kind == .sourceUnreadable)
            #expect(failure.path == locked.path)
        }
    }

    @Test func cancelStopsTheWalk() throws {
        let tree = try TempTree()
        try tree.folder("F")
        try tree.file("x", in: "F")
        #expect(throws: CopyScanner.Cancelled.self) {
            try CopyScanner.scan(tree.root.appending(path: "F"), isCancelled: { true })
        }
    }
}
