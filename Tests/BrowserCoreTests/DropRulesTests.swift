import Foundation
import Testing
@testable import BrowserCore

@Suite struct DropRulesTests {
    // MARK: - Targets (FR-005, FR-006)

    let pane = URL(filePath: "/x", directoryHint: .isDirectory)

    func row(_ name: String, _ kind: EntryKind) -> Row {
        .entry(Entry(url: URL(filePath: "/x/\(name)"), name: name, kind: kind, size: nil, modified: nil,
                     isHidden: false))
    }

    var rows: [Row] {
        [.parent(URL(filePath: "/", directoryHint: .isDirectory)),
         row("Sub", .folder), row("Link", .linkToFolder), row("a.txt", .file), row("l.txt", .linkToFile),
         row("gone", .brokenLink), row("Example.app", .package)]
    }

    @Test func folderRowsAndParentAreRowTargets() {
        #expect(DropRules.listTarget(rows: rows, row: 0, paneFolder: pane)
            == DropTarget(folder: URL(filePath: "/", directoryHint: .isDirectory), place: .row(0)))
        #expect(DropRules.listTarget(rows: rows, row: 1, paneFolder: pane)?.folder.path == "/x/Sub")
        #expect(DropRules.listTarget(rows: rows, row: 1, paneFolder: pane)?.place == .row(1))
        #expect(DropRules.listTarget(rows: rows, row: 2, paneFolder: pane)?.place == .row(2))
    }

    @Test func otherRowsAndEmptyAreaAreThePane() {
        for index in [3, 4, 5, 6, -1, 99] {
            #expect(DropRules.listTarget(rows: rows, row: index, paneFolder: pane) == DropTarget(folder: pane, place: .pane))
        }
        #expect(DropRules.listTarget(rows: [], row: -1, paneFolder: pane) == DropTarget(folder: pane, place: .pane))
    }

    @Test func noFolderYetIsNoTarget() {
        #expect(DropRules.listTarget(rows: rows, row: 1, paneFolder: nil) == nil)
    }

    @Test func tabTargets() {
        let shown = TabState(folder: URL(filePath: "/stale"))
        var list = TabList(first: shown)
        let background = TabState(folder: URL(filePath: "/c"))
        list.insertAfterActive(background)
        list.select(shown.id)
        let now = URL(filePath: "/now")
        #expect(DropRules.tabTarget(list: list, tab: background.id, shownFolder: now)
            == DropTarget(folder: URL(filePath: "/c"), place: .tab(background.id)))
        #expect(DropRules.tabTarget(list: list, tab: shown.id, shownFolder: now)
            == DropTarget(folder: now, place: .tab(shown.id)))
        #expect(DropRules.tabTarget(list: list, tab: nil, shownFolder: now)
            == DropTarget(folder: now, place: .tab(shown.id)))
        #expect(DropRules.tabTarget(list: list, tab: nil, shownFolder: nil)?.folder.path == "/stale")
        #expect(DropRules.tabTarget(list: list, tab: TabID(), shownFolder: now) == nil)
    }

    // MARK: - Modifiers (007: FileManager's operation keys)

    @Test func optionForcesCopyAndWinsCommandOrShiftForceMove() {
        #expect(DragModifiers().forced == nil)
        #expect(DragModifiers(option: true).forced == .copy)
        #expect(DragModifiers(command: true).forced == .move)
        #expect(DragModifiers(shift: true).forced == .move)
        #expect(DragModifiers(command: true, shift: true).forced == .move)
        #expect(DragModifiers(option: true, command: true).forced == .copy)
        #expect(DragModifiers(option: true, command: true, shift: true).forced == .copy)
    }

    // MARK: - Verdicts (FR-008, FR-009), temp folders only

    func verdict(_ items: [URL], into target: URL, _ modifiers: DragModifiers = DragModifiers(),
                 offer: DragOffer = DragOffer(copy: true, move: true), canStart: Bool = true) -> DropVerdict {
        DropRules.verdict(items: items, target: target, modifiers: modifiers, offer: offer, canStart: canStart)
    }

    @Test func copyIntoAnotherFolder() throws {
        let tree = try TempTree()
        let file = try tree.file("a.txt")
        let b = try tree.folder("B")
        // One volume (a temp folder): Move by default; ⌥ forces Copy; ⌘ / ⇧ Move (007).
        #expect(verdict([file], into: b) == .transfer(.move, sources: [file], into: DropRules.normalized(b)))
        #expect(verdict([file], into: b, DragModifiers(option: true)).operation == .copy)
        #expect(verdict([file], into: b, DragModifiers(option: true, command: true)).operation == .copy)
        #expect(verdict([file], into: b, DragModifiers(command: true)).operation == .move)
        #expect(verdict([file], into: b, DragModifiers(shift: true)).operation == .move)
    }

    @Test func folderSourceIsNormalized() throws {
        let tree = try TempTree()
        let folder = try tree.folder("F")
        let b = try tree.folder("B")
        let withSlash = URL(filePath: folder.path + "/", directoryHint: .isDirectory)
        #expect(verdict([withSlash], into: b) == .transfer(.move, sources: [URL(filePath: folder.path)], into: DropRules.normalized(b)))
    }

    @Test func refusalsInOrder() throws {
        let tree = try TempTree()
        let file = try tree.file("a.txt")
        let other = try tree.file("b.txt")
        let b = try tree.folder("B")
        #expect(verdict([file], into: b, canStart: false) == .refused(.busy))
        #expect(verdict([], into: b, canStart: false) == .refused(.busy))
        #expect(verdict([], into: b) == .refused(.noFile))
        let none = DragOffer(copy: false, move: false)
        #expect(verdict([file], into: b, offer: none) == .refused(.operationNotOffered))
        #expect(verdict([tree.root.appending(path: "missing.txt")], into: b) == .refused(.sourceGone))
        #expect(verdict([file], into: tree.root.appending(path: "nowhere")) == .refused(.targetMissing))
        #expect(verdict([file], into: other) == .refused(.targetMissing)) // a file is not a folder
    }

    @Test func brokenLinkSourceStillExists() throws {
        let tree = try TempTree()
        try tree.link("dangling", to: "/nonexistent-\(UUID().uuidString)")
        let b = try tree.folder("B")
        #expect(verdict([tree.root.appending(path: "dangling")], into: b).isAccepted)
    }

    @Test func folderOntoItselfOrInsideIsRefused() throws {
        let tree = try TempTree()
        let folder = try tree.folder("F")
        let sub = try tree.folder("F/Sub/Deep")
        #expect(verdict([folder], into: folder) == .refused(.intoItself))
        #expect(verdict([folder], into: sub) == .refused(.intoItself))
        try tree.link("ToSub", to: sub.path)
        #expect(verdict([folder], into: tree.root.appending(path: "ToSub")) == .refused(.intoItself))
    }

    @Test func sameFolderIsRefused() throws {
        let tree = try TempTree()
        let file = try tree.file("a.txt")
        let folder = try tree.folder("F")
        #expect(verdict([file], into: tree.root) == .refused(.sameFolder))
        #expect(verdict([folder], into: tree.root) == .refused(.sameFolder))
        try tree.link("Here", to: tree.root.path)
        #expect(verdict([file], into: tree.root.appending(path: "Here")) == .refused(.sameFolder))
        // Letter case reaches the same folder on a case-insensitive volume.
        let upper = URL(filePath: tree.root.deletingLastPathComponent().path + "/"
            + tree.root.lastPathComponent.uppercased())
        if FileManager.default.fileExists(atPath: upper.path) {
            #expect(verdict([file], into: upper) == .refused(.sameFolder))
        }
    }

    @Test func folderRowInTheSamePaneIsAccepted() throws {
        let tree = try TempTree()
        let file = try tree.file("a.txt")
        let inner = try tree.folder("Inner")
        #expect(verdict([file], into: inner) == .transfer(.move, sources: [file], into: DropRules.normalized(inner)))
    }

    @Test func parentFolderOfTheSourceFolderIsAcceptedWhenDifferent() throws {
        let tree = try TempTree()
        try tree.folder("Inner")
        let nested = try tree.file("n.txt", in: "Inner")
        #expect(verdict([nested], into: tree.root).isAccepted) // the `..` row of Inner
    }

    // MARK: - Several items (006)

    @Test func severalItemsCopyTogether() throws {
        let tree = try TempTree()
        let a = try tree.file("a.txt")
        let f = try tree.folder("F")
        let b = try tree.folder("B")
        #expect(verdict([a, f], into: b) == .transfer(.move, sources: [a, URL(filePath: f.path)], into: DropRules.normalized(b)))
    }

    @Test func anyFailingItemRefusesTheDrop() throws {
        let tree = try TempTree()
        let a = try tree.file("a.txt")
        let f = try tree.folder("F")
        let sub = try tree.folder("F/Sub")
        let b = try tree.folder("B")
        let inB = try tree.file("x.txt", in: "B")
        #expect(verdict([a, tree.root.appending(path: "gone")], into: b) == .refused(.sourceGone))
        #expect(verdict([a, f], into: sub) == .refused(.intoItself))
        #expect(verdict([a, inB], into: b) == .refused(.sameFolder))
    }

    @Test func theDraggingAppsOfferDecides() throws {
        let tree = try TempTree()
        let file = try tree.file("a.txt")
        let b = try tree.folder("B")
        let copyOnly = DragOffer(copy: true, move: false)
        let moveOnly = DragOffer(copy: false, move: true)
        // A default falls back to the other operation when only that one is offered.
        #expect(verdict([file], into: b, offer: copyOnly).operation == .copy)
        #expect(verdict([file], into: b, DragModifiers(option: true), offer: moveOnly) == .refused(.operationNotOffered))
        // A forced operation that isn't offered refuses.
        #expect(verdict([file], into: b, DragModifiers(command: true), offer: copyOnly) == .refused(.operationNotOffered))
        #expect(verdict([file], into: b, DragModifiers(command: true), offer: moveOnly).operation == .move)
    }

    @Test func sameVolumeComparesDevices() throws {
        let tree = try TempTree()
        let file = try tree.file("a.txt")
        #expect(DropRules.sameVolume(file, tree.root))
        #expect(!DropRules.sameVolume(tree.root.appending(path: "missing"), tree.root))
        // /dev is its own file system on macOS: another device.
        #expect(!DropRules.sameVolume(file, URL(filePath: "/dev")))
        #expect(verdict([file], into: URL(filePath: "/dev")).operation == .copy) // the rule only; nothing is written
    }
}
