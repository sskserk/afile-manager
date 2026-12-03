import Foundation
import Testing
@testable import BrowserCore

/// 029 FR-026, FR-027: copy, move and delete of found items from many folders (pure).
@Suite struct FoundTransferTests {
    func url(_ path: String) -> URL { URL(filePath: path, directoryHint: .notDirectory) }
    let destination = URL(filePath: "/dest", directoryHint: .isDirectory)

    @Test func nestedSourcesAreDroppedAndCounted() {
        let folders: Set<String> = ["/r/a", "/r/b"]
        let sources = [url("/r/a"), url("/r/a/x.txt"), url("/r/a/deep/y.txt"), url("/r/b"), url("/r/ab.txt"),
                       url("/r/c/z.txt")]
        let result = FoundTransfer.pruneNested(sources, isFolder: { folders.contains($0.path) })
        #expect(result.kept.map(\.path) == ["/r/a", "/r/b", "/r/ab.txt", "/r/c/z.txt"])
        #expect(result.inside == 2)
    }

    @Test func sameNamesAreNumberedAndTheFirstKeepsItsName() {
        let sources = [(url: url("/r/a/x.txt"), isFolder: false), (url: url("/r/b/x.txt"), isFolder: false),
                       (url: url("/r/c/x.txt"), isFolder: false), (url: url("/r/d/y.txt"), isFolder: false)]
        let targets = FoundTransfer.targets(for: sources, into: destination, existing: [])
        #expect(targets.map(\.lastPathComponent) == ["x.txt", "x (1).txt", "x (2).txt", "y.txt"])
        #expect(FoundTransfer.renamedCount(sources: sources.map(\.url), targets: targets) == 2)
    }

    @Test func foldersAreNumberedWhole() {
        let sources = [(url: url("/r/a/deploy.v2"), isFolder: true), (url: url("/r/b/deploy.v2"), isFolder: true)]
        let targets = FoundTransfer.targets(for: sources, into: destination, existing: [])
        #expect(targets.map(\.lastPathComponent) == ["deploy.v2", "deploy.v2 (1)"])
    }

    @Test func caseAndNormalizationClash() {
        let composed = "caf\u{E9}.txt"
        let decomposed = "cafe\u{301}.txt"
        let sources = [(url: url("/r/a/README.md"), isFolder: false), (url: url("/r/b/readme.md"), isFolder: false),
                       (url: url("/r/a/\(composed)"), isFolder: false), (url: url("/r/b/\(decomposed)"), isFolder: false)]
        let names = FoundTransfer.targets(for: sources, into: destination, existing: []).map(\.lastPathComponent)
        #expect(names[0] == "README.md")
        #expect(names[1] == "readme (1).md")
        #expect(names[2] == composed)
        #expect(FoundTransfer.key(names[3]) == FoundTransfer.key("caf\u{E9} (1).txt"))
    }

    @Test func numberedNamesAvoidTheDestinationAndEachOther() {
        let sources = [(url: url("/r/a/x.txt"), isFolder: false), (url: url("/r/b/x.txt"), isFolder: false),
                       (url: url("/r/c/x (1).txt"), isFolder: false)]
        let targets = FoundTransfer.targets(for: sources, into: destination, existing: ["X (1).txt", "x (2).txt"])
        let names = targets.map(\.lastPathComponent)
        // The first holder keeps its name even when the destination has it (003's clash rules decide).
        #expect(names[0] == "x.txt")
        #expect(names[1] == "x (3).txt")
        // "x (1).txt" is free in the batch but taken in the destination: as a first holder it keeps it.
        #expect(names[2] == "x (1).txt")
        #expect(Set(names.map(FoundTransfer.key)).count == names.count)
    }

    @Test func spansFolders() {
        #expect(!FoundTransfer.spansFolders([url("/r/a/x"), url("/r/a/y")]))
        #expect(FoundTransfer.spansFolders([url("/r/a/x"), url("/r/b/y")]))
    }

    @Test func deleteAcrossCloudDrivesIsRefused() {
        let home = URL(filePath: "/Users/test", directoryHint: .isDirectory)
        let google = "/Users/test/Library/CloudStorage/GoogleDrive-user@example.com/My Drive"
        let dropbox = "/Users/test/Library/CloudStorage/Dropbox"
        let a = DeleteItem(url: url("\(google)/a.pdf"), kind: .file)
        let b = DeleteItem(url: url("\(dropbox)/b.pdf"), kind: .file)
        let local = DeleteItem(url: url("/Users/test/dev/c.txt"), kind: .file)
        let online: (URL) -> Bool = { $0.path.contains("CloudStorage") }
        #expect(FoundTransfer.deleteRefusal([a, b], home: home, isOnlineOnly: online) == FindText.deleteMultiDrive)
        #expect(FoundTransfer.deleteRefusal([a, local], home: home, isOnlineOnly: online) == FindText.deleteMultiDrive)
        #expect(FoundTransfer.deleteRefusal([a], home: home, isOnlineOnly: online) == nil)
        #expect(FoundTransfer.deleteRefusal([local], home: home, isOnlineOnly: online) == nil)
        // Nothing online-only: 022 goes ahead.
        #expect(FoundTransfer.deleteRefusal([a, b, local], home: home, isOnlineOnly: { _ in false }) == nil)
    }
}
