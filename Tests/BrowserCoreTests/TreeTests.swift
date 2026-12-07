import Foundation
import Testing
@testable import BrowserCore

// 035 T001, T003, T005, T007, T009: Show as Tree (spec SC-001). Pure rules first, then the model with real folders.

/// An entry under `folder` (a real-looking absolute URL, so FolderTree keys work).
private func item(_ name: String, _ kind: EntryKind = .file, in folder: String = "/p", size: Int64? = nil,
                  hidden: Bool = false) -> Entry {
    Entry(url: URL(filePath: folder + "/" + name, directoryHint: kind.isFolderLike ? .isDirectory : .notDirectory),
          name: name, kind: kind, size: size, modified: nil, isHidden: hidden || name.hasPrefix("."))
}

private let root = URL(filePath: "/p", directoryHint: .isDirectory)
private let rootParent = URL(filePath: "/", directoryHint: .isDirectory)

/// The project of the Guides board: docs (guide.md, notes.md, images/), src (core/ with 3 files, ui/, main.swift),
/// tests/, scripts (2 files), README.md, Package.swift.
private func project() -> (entries: [Entry], children: [String: [Entry]]) {
    let entries = [item("docs", .folder), item("src", .folder), item("tests", .folder), item("scripts", .folder),
                   item("README.md"), item("Package.swift")]
    let children: [String: [Entry]] = [
        "/p/docs": [item("guide.md", in: "/p/docs"), item("notes.md", in: "/p/docs"), item("images", .folder, in: "/p/docs")],
        "/p/src": [item("core", .folder, in: "/p/src"), item("ui", .folder, in: "/p/src"), item("main.swift", in: "/p/src")],
        "/p/src/core": [item("parser.swift", in: "/p/src/core"), item("lexer.swift", in: "/p/src/core"),
                        item("tokens.swift", in: "/p/src/core")],
        "/p/scripts": [item("bundle.sh", in: "/p/scripts"), item("release.sh", in: "/p/scripts")],
    ]
    return (entries, children)
}

private func tree(open: [String], loaded: Bool = true) -> FolderTree {
    var tree = FolderTree(open: open)
    if loaded {
        for (path, entries) in project().children where open.contains(path) { tree.setChildren(entries, for: path) }
    }
    return tree
}

private func layout(_ tree: FolderTree, showHidden: Bool = false, sort: SortOrder = .default) -> TreeLayout {
    tree.build(root: root, entries: project().entries, parent: rootParent, showHidden: showHidden, sort: sort)
}

@Suite struct FolderTreeTests {
    @Test func aClosedTreeIsTheFolderWithGuides() {
        let built = layout(FolderTree())
        #expect(built.rows.names == ["..", "docs", "scripts", "src", "tests", "Package.swift", "README.md"])
        #expect(built.info.count == built.rows.count)
        #expect(built.info[0].depth == -1 && built.info[0].guides.isParentRow && built.info[0].guides.stub)
        #expect(built.info.dropFirst().allSatisfy { $0.depth == 0 })
        #expect(built.info[1].canOpen && !built.info[1].isOpen && built.info[1].count == nil)
        #expect(!built.info[5].canOpen)
        #expect(built.info.last?.guides.isLast == true)
        #expect(built.info[1...5].allSatisfy { !$0.guides.isLast })
        #expect(built.pending.isEmpty && built.shownOpen.isEmpty)
    }

    @Test func openFoldersNestTheirContentsWithRelativeIdentities() {
        let built = layout(tree(open: ["/p/src", "/p/src/core", "/p/docs"]))
        #expect(built.rows.names == ["..", "docs", "images", "guide.md", "notes.md", "scripts", "src", "core",
                                     "lexer.swift", "parser.swift", "tokens.swift", "ui", "main.swift", "tests",
                                     "Package.swift", "README.md"])
        let identities = built.rows.compactMap(\.entry).map(\.identity)
        #expect(identities.contains("src/core/parser.swift"))
        #expect(identities.contains("docs/images"))
        #expect(identities.first == "docs")
        #expect(Set(identities).count == identities.count, "identities are unique")
        let core = try! #require(built.rows.firstIndex { $0.entry?.identity == "src/core" })
        #expect(built.info[core].depth == 1 && built.info[core].isOpen && built.info[core].count == 3)
        #expect(built.info[core + 1].depth == 2)
        #expect(built.shownOpen.map(FolderTree.key) == ["/p/docs", "/p/src", "/p/src/core"])
    }

    @Test func openButNotLoadedFoldersArePending() {
        let built = layout(tree(open: ["/p/src", "/p/src/core"], loaded: false))
        #expect(built.pending.map(FolderTree.key) == ["/p/src"], "core is inside a folder not read yet")
        let src = try! #require(built.rows.firstIndex { $0.entry?.name == "src" })
        #expect(built.info[src].isOpen && built.info[src].count == nil && !built.info[src].guides.stub)
    }

    @Test func hiddenEntriesAndSortApplyAtEveryLevel() {
        var tree = FolderTree(open: ["/p/src"])
        tree.setChildren([item(".cache", .folder, in: "/p/src"), item("b.swift", in: "/p/src", size: 1),
                          item("a.swift", in: "/p/src", size: 9)], for: "/p/src")
        let entries = [item("src", .folder), item(".git", .folder)]
        let shown = tree.build(root: root, entries: entries, parent: nil, showHidden: false, sort: .default)
        #expect(shown.rows.names == ["src", "a.swift", "b.swift"])
        #expect(shown.info[0].count == 2)
        let all = tree.build(root: root, entries: entries, parent: nil, showHidden: true,
                             sort: SortOrder(column: .size, ascending: false))
        #expect(all.rows.names == [".git", "src", ".cache", "a.swift", "b.swift"])
        #expect(all.info[1].count == 3)
    }

    @Test func closeForgetsWhatIsInside() {
        var tree = tree(open: ["/p/src", "/p/src/core", "/p/docs"])
        tree.close("/p/src")
        #expect(tree.openPaths == ["/p/docs"])
        #expect(!tree.isLoaded("/p/src/core"))
        tree.closeAll()
        #expect(tree.openPaths.isEmpty)
        // Gone from its parent's listing: forgotten; a hidden one still listed stays; unknown parents stay.
        var pruned = FolderTree(open: ["/p/src", "/p/gone", "/p/.cache", "/p/src/old", "/z/y"])
        pruned.setChildren([], for: "/p/src")
        pruned.pruneMissing(root: "/p", rootEntries: [item("src", .folder), item(".cache", .folder)])
        #expect(pruned.openPaths == ["/p/.cache", "/p/src", "/z/y"])
        var other = FolderTree(open: ["/p/src", "/q/x", "/p"])
        other.keepInside("/p")
        #expect(other.openPaths == ["/p/src"])
        #expect(FolderTree.key(URL(filePath: "/p/src/", directoryHint: .isDirectory)) == "/p/src")
    }
}

@Suite struct TreeGuideTests {
    @Test func guideFlagsFollowTheShape() {
        let built = layout(tree(open: ["/p/src", "/p/src/core", "/p/docs"]))
        func guides(_ identity: String) -> TreeGuides {
            built.info[built.rows.firstIndex { $0.entry?.identity == identity }!].guides
        }
        // ├ docs (open, children below: stub).
        #expect(guides("docs") == TreeGuides(continues: [], isLast: false, stub: true, disclosure: true))
        // │ ├ images: docs has more siblings, images is not last.
        #expect(guides("docs/images") == TreeGuides(continues: [true], isLast: false, stub: false, disclosure: true))
        #expect(guides("docs/notes.md").isLast)
        // │ │ └ tokens.swift
        #expect(guides("src/core/tokens.swift") == TreeGuides(continues: [true, true], isLast: true))
        #expect(guides("src/main.swift") == TreeGuides(continues: [true], isLast: true))
        #expect(guides("README.md") == TreeGuides(continues: [], isLast: true))
    }

    @Test func segmentsForEachShape() {
        let tee = TreeGuideLayout.lines(TreeGuides(continues: [true], isLast: false), rowHeight: 20, iconSide: 16)
        #expect(tee.contains(GuideLine(x1: 8, y1: 0, x2: 8, y2: 20)), "│ for the continuing ancestor")
        #expect(tee.contains(GuideLine(x1: 30, y1: 0, x2: 30, y2: 20)), "├ full height")
        #expect(tee.contains(GuideLine(x1: 30, y1: 10, x2: 44, y2: 10)), "the branch to the icon")
        let elbow = TreeGuideLayout.lines(TreeGuides(continues: [false], isLast: true), rowHeight: 20, iconSide: 16)
        #expect(elbow == [GuideLine(x1: 30, y1: 0, x2: 30, y2: 10), GuideLine(x1: 30, y1: 10, x2: 44, y2: 10)])
        let open = TreeGuideLayout.lines(TreeGuides(continues: [], isLast: false, stub: true), rowHeight: 20, iconSide: 16)
        #expect(open.contains(GuideLine(x1: 30, y1: 18, x2: 30, y2: 20)), "the stub under the icon to its first child")
        let parent = TreeGuideLayout.lines(TreeGuides(stub: true, isParentRow: true), rowHeight: 48, iconSide: 40)
        #expect(parent == [GuideLine(x1: 8, y1: 44, x2: 8, y2: 48)])
        #expect(TreeGuideLayout.iconX(depth: 2) == 66 && TreeGuideLayout.iconX(depth: -1) == 0)
        // FR-D05: a level's line sits under the centre of its parent's 16 pt icon.
        #expect(TreeGuideLayout.lineX(level: 2) == TreeGuideLayout.iconX(depth: 1) + 8)
    }

    /// FR-D01, FR-D02: a folder row has the arrow instead of the branch; the arrow fits between line and icon.
    @Test func disclosureReplacesTheBranch() {
        let folder = TreeGuideLayout.lines(TreeGuides(continues: [true], isLast: false, disclosure: true),
                                           rowHeight: 20, iconSide: 16)
        #expect(folder == [GuideLine(x1: 8, y1: 0, x2: 8, y2: 20), GuideLine(x1: 30, y1: 0, x2: 30, y2: 20)])
        let lastFolder = TreeGuideLayout.lines(TreeGuides(continues: [], isLast: true, stub: true, disclosure: true),
                                               rowHeight: 20, iconSide: 16)
        #expect(lastFolder == [GuideLine(x1: 8, y1: 0, x2: 8, y2: 10), GuideLine(x1: 30, y1: 18, x2: 30, y2: 20)])
        for depth in 0..<4 {
            let x = TreeGuideLayout.disclosureX(depth: depth)
            #expect(x > TreeGuideLayout.lineX(level: depth))
            #expect(x + TreeGuideLayout.disclosureSide <= TreeGuideLayout.iconX(depth: depth))
            let zone = TreeGuideLayout.disclosureZone(depth: depth)
            #expect(zone.contains(x) && zone.upperBound == TreeGuideLayout.iconX(depth: depth))
            #expect(zone.lowerBound == Double(depth) * TreeGuideLayout.indent)
        }
    }

    /// FR-010: consecutive rows' lines meet at the row boundary, at the list's and at thumbnail height.
    @Test(arguments: [20.0, 48.0]) func linesAreContinuous(height: Double) {
        let side = height == 48 ? 40.0 : 16.0
        for open in [["/p/src", "/p/src/core", "/p/docs", "/p/scripts"], ["/p/src"], [], ["/p/src/core", "/p/src"]] {
            let built = layout(tree(open: open))
            let lines = built.info.map { TreeGuideLayout.lines($0.guides, rowHeight: height, iconSide: side) }
            for index in 0..<(lines.count - 1) {
                let bottom = TreeGuideLayout.edgeXs(lines[index], rowHeight: height, top: false)
                let top = TreeGuideLayout.edgeXs(lines[index + 1], rowHeight: height, top: true)
                #expect(bottom == top, "rows \(index)/\(index + 1) of \(open): \(bottom) vs \(top)")
            }
            #expect(TreeGuideLayout.edgeXs(lines.last ?? [], rowHeight: height, top: false).isEmpty,
                    "nothing runs off the last row")
        }
    }
}

@Suite struct TreeRuleTests {
    let built = layout(tree(open: ["/p/src", "/p/src/core"]))

    func index(_ identity: String) -> Int { built.rows.firstIndex { $0.entry?.identity == identity }! }

    @Test func rightKey() {
        #expect(TreeRules.rightKey(rows: built.rows, info: built.info, cursor: index("docs"))
            == .open(URL(filePath: "/p/docs", directoryHint: .isDirectory)))
        #expect(TreeRules.rightKey(rows: built.rows, info: built.info, cursor: index("src")) == .moveTo(index("src") + 1))
        #expect(TreeRules.rightKey(rows: built.rows, info: built.info, cursor: index("README.md")) == .none)
        #expect(TreeRules.rightKey(rows: built.rows, info: built.info, cursor: 0) == .none, "`..`")
        #expect(TreeRules.rightKey(rows: built.rows, info: built.info, cursor: index("src/ui")) == .open(
            URL(filePath: "/p/src/ui", directoryHint: .isDirectory)))
    }

    @Test func leftKey() {
        #expect(TreeRules.leftKey(rows: built.rows, info: built.info, cursor: index("src/core/lexer.swift"))
            == .moveTo(index("src/core")))
        #expect(TreeRules.leftKey(rows: built.rows, info: built.info, cursor: index("src/core")) == .moveTo(index("src")),
                "an open folder: to its parent, it stays open (FR-P01)")
        #expect(TreeRules.leftKey(rows: built.rows, info: built.info, cursor: index("src/ui")) == .moveTo(index("src")))
        #expect(TreeRules.leftKey(rows: built.rows, info: built.info, cursor: index("docs")) == .moveTo(0),
                "root level: the first row")
        #expect(TreeRules.leftKey(rows: built.rows, info: built.info, cursor: 0) == .none)
    }

    @Test func coveredDropsWhatIsInsideAMarkedFolder() {
        var src = item("src", .folder)
        src.identity = "src"
        var parser = item("parser.swift", in: "/p/src/core")
        parser.identity = "src/core/parser.swift"
        var guide = item("guide.md", in: "/p/docs")
        guide.identity = "docs/guide.md"
        var srcFile = item("src.txt")
        srcFile.identity = "src.txt"
        #expect(TreeRules.covered([src, parser, guide, srcFile]).map(\.identity) == ["src", "docs/guide.md", "src.txt"])
        #expect(TreeRules.covered([parser, guide]).count == 2)
        #expect(TreeRules.relativeFolder(of: "src/core/parser.swift") == "src/core")
        #expect(TreeRules.relativeFolder(of: "README.md") == "")
    }

    @Test func theOneTargetFolder() {
        var selection = Selection()
        // Nothing marked: the cursor folder, else none.
        #expect(TreeRules.copyTarget(rows: built.rows, cursor: index("src/ui"), selection: selection)
            == URL(filePath: "/p/src/ui", directoryHint: .isDirectory))
        #expect(TreeRules.copyTarget(rows: built.rows, cursor: index("src/main.swift"), selection: selection) == nil)
        #expect(TreeRules.copyTarget(rows: built.rows, cursor: 0, selection: selection) == nil, "`..` is not chosen")
        // One marked folder wins wherever the cursor is.
        selection.add(["docs"])
        #expect(TreeRules.copyTarget(rows: built.rows, cursor: index("README.md"), selection: selection)
            == URL(filePath: "/p/docs", directoryHint: .isDirectory))
        // A marked file inside the marked folder? Covered: still one.
        selection.add(["src/core"])
        #expect(TreeRules.copyTarget(rows: built.rows, cursor: index("src/ui"), selection: selection) == nil, "two folders")
        selection = Selection()
        selection.add(["README.md"])
        #expect(TreeRules.copyTarget(rows: built.rows, cursor: index("src"), selection: selection) == nil, "a file")
        selection = Selection()
        selection.add(["src", "src/core/lexer.swift"])
        #expect(TreeRules.copyTarget(rows: built.rows, cursor: 0, selection: selection)
            == URL(filePath: "/p/src", directoryHint: .isDirectory), "the file inside is covered")
    }

    @Test func dropTargets() {
        #expect(TreeRules.dropTarget(rows: built.rows, row: index("src/ui"))?.place == .row(index("src/ui")))
        #expect(TreeRules.dropTarget(rows: built.rows, row: 0)?.folder == rootParent)
        #expect(TreeRules.dropTarget(rows: built.rows, row: index("README.md")) == nil)
        #expect(TreeRules.dropTarget(rows: built.rows, row: -1) == nil, "empty space")
        #expect(TreeRules.dropTarget(rows: built.rows, row: 999) == nil)
    }

    @Test func transferTargets() {
        let sources = [URL(filePath: "/p/docs/guide.md"), URL(filePath: "/p/src/core/parser.swift"), URL(filePath: "/p/README.md")]
        let relative = ["docs", "src/core", ""]
        let into = URL(filePath: "/backup", directoryHint: .isDirectory)
        #expect(TreeRules.transferTargets(sources: sources, relativeFolders: relative, into: into, keepFolders: false)
            .map(\.path) == ["/backup/guide.md", "/backup/parser.swift", "/backup/README.md"])
        #expect(TreeRules.transferTargets(sources: sources, relativeFolders: relative, into: into, keepFolders: true)
            .map(\.path) == ["/backup/docs/guide.md", "/backup/src/core/parser.swift", "/backup/README.md"])
        #expect(TreeRules.folderList(["docs", "src/core", "", "docs", "scripts"]) == "docs/, src/core/, scripts/")
    }

    @Test func checkTargetsRefusesItemsOntoThemselves() throws {
        let temp = try TempTree()
        let file = try temp.file("a.txt")
        let folder = try temp.folder("f")
        #expect(TreeRules.checkTargets(sources: [file], targets: [file], into: temp.root, moving: false).refusal != nil)
        #expect(TreeRules.checkTargets(sources: [folder], targets: [folder.appending(path: "f/f")], into: temp.root,
                                       moving: true).refusal != nil)
        let fine = TreeRules.checkTargets(sources: [file], targets: [temp.root.appending(path: "new/a.txt")],
                                          into: temp.root, moving: false)
        #expect(fine.refusal == nil)
    }

    @Test func totalsSayHowManyFoldersTheMarksComeFrom() {
        var marks = Selection()
        let sized = layout({ var t = tree(open: ["/p/src", "/p/src/core", "/p/docs", "/p/scripts"])
            t.setChildren([item("parser.swift", in: "/p/src/core", size: 1_000), item("lexer.swift", in: "/p/src/core", size: 1_000)],
                          for: "/p/src/core")
            t.setChildren([item("guide.md", in: "/p/docs", size: 500)], for: "/p/docs")
            t.setChildren([item("bundle.sh", in: "/p/scripts", size: 500)], for: "/p/scripts")
            return t }())
        marks.add(["docs/guide.md", "src/core/parser.swift", "src/core/lexer.swift", "scripts/bundle.sh"])
        let totals = TreeRules.totals(rows: sized.rows, selection: marks)
        #expect(totals.isSelection)
        #expect(totals.text == "4 marked in 3 folders · " + SizeText.string(bytes: 3_000))
        marks.add(["src"])
        #expect(TreeRules.totals(rows: sized.rows, selection: marks).text
            == "3 marked in 3 folders · " + SizeText.string(bytes: 1_000) + " + 1 folder",
                "the files inside src are covered; src's own size is not known")
        let none = TreeRules.totals(rows: sized.rows, selection: Selection())
        #expect(!none.isSelection)
        #expect(TreeText.marked(1, folders: 1) == "1 marked in 1 folder")
    }

    @Test func cursorAfterClose() {
        let open = layout(tree(open: ["/p/src", "/p/src/core"]))
        let closed = layout(tree(open: []))
        let lexer = open.rows.firstIndex { $0.entry?.identity == "src/core/lexer.swift" }!
        #expect(closed.rows[TreeRules.cursorAfterClose(oldRows: open.rows, oldCursor: lexer, newRows: closed.rows)]
            .entry?.identity == "src")
        let readme = open.rows.firstIndex { $0.entry?.identity == "README.md" }!
        #expect(closed.rows[TreeRules.cursorAfterClose(oldRows: open.rows, oldCursor: readme, newRows: closed.rows)]
            .entry?.identity == "README.md")
    }

    @Test func savedPaths() {
        #expect(TreeRules.isValidRelative("src/core"))
        for bad in ["", "/abs", "a/../b", "./a", "a//b", "a/"] { #expect(!TreeRules.isValidRelative(bad), "\(bad)") }
        #expect(TreeRules.relativePaths(["/p/src", "/p/src/core", "/q/x", "/p"], in: "/p") == ["src", "src/core"])
        #expect(TreeRules.absolutePaths(["src", "../x", "src/core"], in: "/p") == ["/p/src", "/p/src/core"])
        #expect(TreeRules.absolutePaths(["usr"], in: "/") == ["/usr"])
    }

    @Test func menuStateAndApplies() {
        let local = TabState(folder: root)
        var on = local
        on.showsTree = true
        #expect(TreeRules.menuState(for: local) == ThumbnailMenuState(enabled: true, checked: false))
        #expect(TreeRules.menuState(for: on) == ThumbnailMenuState(enabled: true, checked: true))
        let connections = TabState(folder: root, isConnections: true)
        #expect(TreeRules.menuState(for: connections).note == "Not on the Connections tab")
        let server = TabState(folder: RemoteURL.make(RemoteRef(connection: ConnectionID(), path: "/srv")), showsTree: true)
        #expect(TreeRules.menuState(for: server) == ThumbnailMenuState(enabled: false, checked: false, note: "Not on server tabs"))
        #expect(!TreeRules.isShown(server))
        let roots = FindRoots(roots: [root], displayRoot: root, recursive: true, crossDevices: false)
        let found = TabState(folder: root, found: FoundList(query: FindQuery(masks: "*"), roots: roots, items: [],
                                                            summary: FindSummary(state: .complete, filesFound: 0)),
                             showsTree: true)
        #expect(!found.showsTree)
        #expect(TreeRules.menuState(for: found).note == "Not on Found tabs")
        #expect(TabText.accessibilityLabel(for: on).hasSuffix(", shown as a tree"))
    }
}

@Suite struct TreeExpandAllTests {
    /// A fake disk: folder path → entries.
    func disk(_ width: Int, _ depth: Int) -> [String: [Entry]] {
        var out: [String: [Entry]] = [:]
        func fill(_ path: String, _ level: Int) {
            guard level < depth else { out[path] = [item("leaf.txt", in: path)]; return }
            out[path] = (0..<width).map { item("d\($0)", .folder, in: path) } + [item("f.txt", in: path)]
            for index in 0..<width { fill(path + "/d\(index)", level + 1) }
        }
        fill("/p", 0)
        return out
    }

    @Test func opensEverythingWithinTheBounds() {
        let fake = disk(2, 3)
        let result = TreeExpandAll.run(start: root, showHidden: false) { fake[FolderTree.key($0)] }
        #expect(!result.capped)
        #expect(result.opened == 1 + 2 + 4 + 8)
        #expect(result.loaded.first?.path == "/p")
    }

    @Test func stopsAtEachBound() {
        let fake = disk(3, 6)
        let folders = TreeExpandAll.run(start: root, showHidden: false, folders: 10) { fake[FolderTree.key($0)] }
        #expect(folders.capped && folders.opened == 10)
        let depth = TreeExpandAll.run(start: root, showHidden: false, depth: 1) { fake[FolderTree.key($0)] }
        #expect(depth.capped && depth.opened == 4, "the start folder and its children only")
        let entries = TreeExpandAll.run(start: root, showHidden: false, entries: 9) { fake[FolderTree.key($0)] }
        #expect(entries.capped && entries.opened == 3)
    }

    @Test func neverFollowsLinksPackagesOrHiddenFolders() {
        let fake: [String: [Entry]] = [
            "/p": [item("link", .linkToFolder), item("App.app", .package), item(".git", .folder), item("src", .folder)],
            "/p/src": [], "/p/.git": [], "/p/link": [], "/p/App.app": [],
        ]
        var read: [String] = []
        let result = TreeExpandAll.run(start: root, showHidden: false) { url in
            read.append(FolderTree.key(url))
            return fake[FolderTree.key(url)]
        }
        #expect(result.loaded.map(\.path) == ["/p", "/p/src"])
        #expect(read == ["/p", "/p/src"])
        let hidden = TreeExpandAll.run(start: root, showHidden: true) { fake[FolderTree.key($0)] }
        #expect(hidden.loaded.map(\.path).contains("/p/.git"))
        // Known contents are reused, not read.
        read = []
        _ = TreeExpandAll.run(start: root, known: ["/p": fake["/p"]!], showHidden: false) { url in
            read.append(FolderTree.key(url))
            return fake[FolderTree.key(url)]
        }
        #expect(read == ["/p/src"])
    }
}

@Suite struct TreeMenuTests {
    @Test func keysAreFreeAndUnique() {
        #expect(Shortcut.showTree == Shortcut(.character("l"), command: true, shift: true, control: true))
        let all = Shortcut.all.map(\.shortcut)
        #expect(Set(all).count == all.count)
        for key in [Shortcut.showTree, .treeExpand, .treeCollapse, .treeExpandAll, .treeCollapseAll] {
            #expect(all.filter { $0 == key }.count == 1)
        }
        #expect(Shortcut.showTree != Shortcut.infoPanel)
    }

    @Test func theFolderMenuEndsWithShowAsTree() {
        let view = FolderMenuView(showsHidden: false, thumbnails: ThumbnailMenuState(enabled: true, checked: false),
                                  tree: ThumbnailMenuState(enabled: true, checked: true))
        let rows = ContextMenus.folderMenu(favorite: false, view: view)
        #expect(Array(rows.suffix(4)) == [.separator, .item(.showHiddenFiles), .item(.showThumbnails), .item(.showTree)])
        #expect(ContextMenus.state(of: .showTree, view: view) == view.tree)
        #expect(MenuItem.showTree.label() == "Show as Tree")
        #expect(MenuItem.showTree.shortcutHint(in: .folder) == .showTree)
        #expect(!MenuTargets.applies(.showTree, to: .folder))
    }

    @Test func aFolderRowInATreeGetsTheTreeGroup() {
        let folder = item("src", .folder)
        let open = ContextMenus.rowMenu(for: folder, tree: TreeRowMenu(isOpen: true, canSendHere: false))
        let items = open.compactMap { if case .item(let item) = $0 { item } else { nil } }
        #expect(items.starts(with: [.openWith, .treeCollapse, .treeExpandAll, .treeMakeRoot, .treeCopyHere, .treeMoveHere]))
        let closed = ContextMenus.rowMenu(for: folder, tree: TreeRowMenu(isOpen: false, canSendHere: true))
        #expect(closed.contains(.item(.treeExpand)) && !closed.contains(.item(.treeCollapse)))
        #expect(closed.contains { if case .submenu = $0 { true } else { false } }, "the Selection submenu stays")
        #expect(ContextMenus.state(of: .treeCopyHere, view: nil, tree: TreeRowMenu(isOpen: false, canSendHere: false))?.enabled == false)
        #expect(ContextMenus.state(of: .treeMoveHere, view: nil, tree: TreeRowMenu(isOpen: false, canSendHere: true))?.enabled == true)
        // A file row: none of it.
        let file = ContextMenus.rowMenu(for: item("a.txt"), tree: TreeRowMenu(isOpen: false, canSendHere: true))
        #expect(!file.contains(.item(.treeExpandAll)) && !file.contains(.item(.treeCopyHere)))
        // Not a tree: unchanged.
        #expect(ContextMenus.rowMenu(for: folder) == ContextMenus.rowMenu(for: folder, tree: nil))
        #expect(MenuItem.treeExpandAll.shortcutHint(in: .row) == .treeExpandAll)
        #expect(MenuItem.treeCopyHere.shortcutHint(in: .row) == .copy)
        #expect(MenuItem.treeMakeRoot.label() == "Make This the Root")
    }

    @Test func theServerEmptySpaceMenuShowsItDimmed() {
        let context = ServerMenuContext(place: .emptySpace, folderPath: "/srv", connected: true, shell: .available,
                                        other: .unavailable, canChange: true, showsHidden: true)
        let rows = ServerMenus.rows(context)
        let items = rows.compactMap(\.item)
        let thumbnails = items.firstIndex(of: .showThumbnails)
        #expect(thumbnails.map { items[$0 + 1] } == .showTree)
        guard case .item(let entry)? = rows.first(where: { $0.item == .showTree }) else {
            Issue.record("no Show as Tree row")
            return
        }
        #expect(!entry.enabled && !entry.checked && entry.note == "Not on server tabs")
        #expect(entry.shortcut == .showTree)
    }

    @Test func functionKeysTowardsATreeWithoutAFolder() {
        var context = FunctionKeyContext(hasFolder: true, cursorOnItem: true, hasCommandItems: true, canStartTransfer: true)
        #expect(FunctionKeyBar.isEnabled(.copy, in: context))
        context.otherTreeNeedsFolder = true
        #expect(!FunctionKeyBar.isEnabled(.copy, in: context) && !FunctionKeyBar.isEnabled(.move, in: context))
        #expect(FunctionKeyBar.isEnabled(.delete, in: context), "only F5 / F6 look at the other pane")
        let cells = FunctionKeyBar.cells(shift: false, context: context)
        let copy = cells.first { $0.action == .copy }
        #expect(copy?.enabled == false && copy?.note == "Choose one folder in the tree")
        #expect(cells.first { $0.action == .view }?.note == nil)
    }
}

@MainActor
@Suite struct TreeTabTests {
    func make(_ folder: URL) async -> PaneTabs {
        let model = PaneModel(side: .left, startFolder: folder, watchFolders: false)
        let tabs = PaneTabs(model: model)
        await model.start().value
        return tabs
    }

    func temp() throws -> TempTree {
        let tree = try TempTree()
        try tree.folder("A/B")
        try tree.file("a1.txt", in: "A")
        try tree.file("b.txt")
        return tree
    }

    @Test func toggleNewTabCloseReopenMove() async throws {
        let temp = try temp()
        let left = await make(temp.root)
        let right = await make(temp.root)
        let first = left.active.id
        left.toggleTree(first)
        #expect(left.active.showsTree && left.model.showsTree)
        // New Tab is flat.
        left.newTab()
        #expect(!left.active.showsTree && !left.model.showsTree)
        // The first tab keeps it; showing it again shows the tree.
        left.select(first)
        try await waitUntil(timeout: .seconds(15)) { left.model.showsTree }
        // Close + reopen, move.
        #expect(left.close(first) == .closed)
        left.reopen()
        #expect(left.active.id == first && left.active.showsTree)
        #expect(PaneTabs.move(first, from: left, to: right) == .moved(toIndex: 1, wasActive: true))
        #expect(right.list.tab(first)?.showsTree == true)
    }

    @Test func theOpenFoldersGoWithTheTab() async throws {
        let temp = try temp()
        let tabs = await make(temp.root)
        let first = tabs.active.id
        tabs.toggleTree(first)
        let a = try #require(tabs.model.rows.firstIndex { $0.entry?.name == "A" })
        tabs.model.moveCursor(to: a)
        tabs.model.treeRightKey()
        try await waitUntil(timeout: .seconds(15)) { tabs.model.rows.contains { $0.entry?.identity == "A/a1.txt" } }
        // Another tab, then back: A is open again.
        tabs.newTab()
        #expect(tabs.list.tab(first)?.treeOpen == [FolderTree.key(temp.root.appending(path: "A"))])
        tabs.select(first)
        try await waitUntil(timeout: .seconds(15)) { tabs.model.rows.contains { $0.entry?.identity == "A/a1.txt" } }
        // Off keeps the set with the tab; on again opens it.
        tabs.toggleTree(first)
        #expect(!tabs.model.showsTree && tabs.active.treeOpen.count == 1)
        tabs.toggleTree(first)
        try await waitUntil(timeout: .seconds(15)) { tabs.model.rows.contains { $0.entry?.identity == "A/a1.txt" } }
        // The snapshot carries the open folders.
        #expect(tabs.currentTabs().tabs[tabs.list.activeIndex].treeOpen == [FolderTree.key(temp.root.appending(path: "A"))])
    }

    @Test func thePinnedForkKeepsTheTree() async throws {
        let temp = try temp()
        let tabs = await make(temp.root)
        tabs.togglePin(tabs.active.id)
        tabs.toggleTree(tabs.active.id)
        let a = try #require(tabs.model.rows.firstIndex { $0.entry?.name == "A" })
        tabs.model.moveCursor(to: a)
        await tabs.model.openCursorRow()?.value
        #expect(tabs.list.count == 2)
        #expect(!tabs.active.pinned && tabs.active.showsTree)
    }

    @Test func serverAndConnectionsTabsRefuse() async throws {
        let temp = try temp()
        let tabs = await make(temp.root)
        tabs.showConnections()
        tabs.toggleTree(tabs.active.id)
        #expect(!tabs.active.showsTree)
        var list = TabList(first: TabState(folder: RemoteURL.make(RemoteRef(connection: ConnectionID(), path: "/"))))
        let changed = list.setTree(list.activeID, true)
        #expect(!changed && !list.active.showsTree)
    }
}

@Suite struct TreeSessionTests {
    let home = URL(filePath: "/Users/someone", directoryHint: .isDirectory)

    @Test func roundTrip() throws {
        let tabs = [TabSession(folder: "/a", tree: true, treeOpen: ["src", "src/core"]), TabSession(folder: "/b")]
        let state = SessionState(left: PaneSession(tabs: tabs, activeIndex: 0, home: home), right: .home(home))
        let data = SessionCodec.encode(state)
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let saved = try #require((object["left"] as? [String: Any])?["tabs"] as? [[String: Any]])
        #expect(saved[0]["tree"] as? Bool == true)
        #expect(saved[0]["treeOpen"] as? [String] == ["src", "src/core"])
        #expect(saved[1]["tree"] as? Bool == false && saved[1]["treeOpen"] == nil)
        #expect(try #require(SessionCodec.decode(data, home: home)) == state)
    }

    @Test func oldAndInvalidValues() throws {
        let json = """
        {"version":1,"left":{"activeTab":0,"tabs":[{"folder":"/a"},{"folder":"/b","tree":1,"treeOpen":"src"},
         {"folder":"/c","tree":true,"treeOpen":["ok", 3, "../up", "/abs", "a/b"]}]},
         "right":{"activeTab":0,"tabs":[{"folder":"/r"}]}}
        """
        let state = try #require(SessionCodec.decode(Data(json.utf8), home: home))
        #expect(state.left.tabs.map(\.tree) == [false, false, true])
        #expect(state.left.tabs.map(\.treeOpen) == [[], [], ["ok", "a/b"]])
        // A tree tab's cursor may be a relative path; a flat tab's may not.
        let cursors = """
        {"version":1,"left":{"activeTab":0,"tabs":[{"folder":"/a","tree":true,"cursorName":"src/x.swift"},
         {"folder":"/b","cursorName":"src/x.swift"},{"folder":"/c","tree":true,"cursorName":"../x"}]},
         "right":{"activeTab":0,"tabs":[{"folder":"/r"}]}}
        """
        let decoded = try #require(SessionCodec.decode(Data(cursors.utf8), home: home))
        #expect(decoded.left.tabs.map(\.cursorName) == ["src/x.swift", nil, nil])
    }

    @Test func tabStatesConvertBetweenAbsoluteAndRelative() {
        var tab = TabState(folder: URL(filePath: "/a", directoryHint: .isDirectory))
        tab.showsTree = true
        tab.treeOpen = ["/a/src", "/a/src/core", "/elsewhere"]
        let saved = TabSession(tab)
        #expect(saved.tree && saved.treeOpen == ["src", "src/core"])
        #expect(saved.tabState.showsTree && saved.tabState.treeOpen == ["/a/src", "/a/src/core"])
        #expect(!TabSession(folder: "/a").tabState.showsTree)
        #expect(!tab.copy().showsTree && tab.copy().treeOpen.isEmpty, "New Tab starts flat")
    }
}

/// The model in tree mode over a real folder (T007).
@MainActor
@Suite struct TreeModelTests {
    func temp() throws -> TempTree {
        let tree = try TempTree()
        try tree.folder("src/core")
        try tree.folder("src/ui")
        try tree.file("parser.swift", bytes: 10, in: "src/core")
        try tree.file("lexer.swift", bytes: 20, in: "src/core")
        try tree.file("main.swift", in: "src")
        try tree.folder("docs/images")
        try tree.file("guide.md", in: "docs")
        try tree.folder(".hidden")
        try tree.file("README.md")
        return tree
    }

    func make(_ temp: TempTree, watch: Bool = false) async -> PaneModel {
        let model = PaneModel(side: .left, startFolder: temp.root, watchFolders: watch)
        await model.start().value
        model.setTree([])
        return model
    }

    func row(_ model: PaneModel, _ identity: String) -> Int? {
        model.rows.firstIndex { $0.entry?.identity == identity }
    }

    func cursorIdentity(_ model: PaneModel) -> String? { model.cursorRow?.entry?.identity }

    @Test func arrowsOpenCloseAndMove() async throws {
        let temp = try temp()
        let model = await make(temp)
        #expect(model.showsTree)
        #expect(model.rows.names == ["..", "docs", "src", "README.md"])
        model.moveCursor(to: try #require(row(model, "src")))
        #expect(model.treeRightKey())
        try await waitUntil(timeout: .seconds(15)) { row(model, "src/core") != nil }
        #expect(model.rows.names == ["..", "docs", "src", "core", "ui", "main.swift", "README.md"])
        model.treeRightKey()
        #expect(cursorIdentity(model) == "src/core", "an open folder: → goes to its first child")
        model.treeRightKey()
        try await waitUntil(timeout: .seconds(15)) { row(model, "src/core/parser.swift") != nil }
        model.moveCursor(to: try #require(row(model, "src/core/parser.swift")))
        // FR-P01: every ← climbs one folder; nothing closes; from the root level to the top.
        model.treeLeftKey()
        #expect(cursorIdentity(model) == "src/core")
        model.treeLeftKey()
        #expect(cursorIdentity(model) == "src")
        #expect(row(model, "src/core/parser.swift") != nil, "src/core stays open")
        model.treeLeftKey()
        #expect(model.cursor == 0, "the top")
        #expect(!model.treeLeftKey(), "already at the top")
        // Marks inside a folder that closes go with it.
        model.moveCursor(to: try #require(row(model, "src/main.swift")))
        model.toggleSelection(advance: false)
        #expect(model.selection.count == 1)
        #expect(model.toggleTreeRow(try #require(row(model, "src"))))
        #expect(model.selection.isEmpty)
    }

    /// FR-D02, FR-D03: the arrow opens and closes a folder without moving the cursor; ⌥ opens everything inside.
    @Test func disclosureClicksKeepTheCursor() async throws {
        let temp = try temp()
        let model = await make(temp)
        model.moveCursor(to: try #require(row(model, "README.md")))
        #expect(model.toggleTreeRow(try #require(row(model, "src"))))
        try await waitUntil(timeout: .seconds(15)) { row(model, "src/core") != nil }
        #expect(cursorIdentity(model) == "README.md")
        #expect(!model.toggleTreeRow(try #require(row(model, "README.md"))), "a file does not toggle")
        #expect(!model.toggleTreeRow(0), "nor does ..")
        #expect(model.toggleTreeRow(try #require(row(model, "src"))))
        #expect(row(model, "src/core") == nil, "closed again")
        #expect(cursorIdentity(model) == "README.md")
        #expect(model.toggleTreeRow(try #require(row(model, "src")), all: true))
        try await waitUntil(timeout: .seconds(15)) { row(model, "src/core/parser.swift") != nil }
        #expect(row(model, "src/ui") != nil && row(model, "docs/guide.md") == nil)
        #expect(cursorIdentity(model) == "README.md")
    }

    @Test func expandAllAndCollapseAll() async throws {
        let temp = try temp()
        let model = await make(temp)
        model.moveCursor(to: try #require(row(model, "src")))
        await model.expandAllInside()?.value
        #expect(row(model, "src/core/lexer.swift") != nil && row(model, "src/ui") != nil)
        #expect(row(model, "docs/guide.md") == nil, "only inside the cursor folder")
        #expect(model.treeOpenPaths.count == 3)
        model.collapseAll()
        #expect(model.rows.names == ["..", "docs", "src", "README.md"])
        #expect(model.treeOpenPaths.isEmpty)
    }

    @Test func enteringAndGoingUpKeepTheContext() async throws {
        let temp = try temp()
        let model = await make(temp)
        model.moveCursor(to: try #require(row(model, "src")))
        await model.expandAllInside()?.value
        // ↩ on src: the root becomes src, core stays open.
        model.moveCursor(to: try #require(row(model, "src")))
        await model.openCursorRow()?.value
        #expect(model.folder?.lastPathComponent == "src")
        try await waitUntil(timeout: .seconds(15)) { row(model, "core/parser.swift") != nil }
        // `..`: src stays open in the parent's tree, the cursor on it.
        await model.goToParent()?.value
        try await waitUntil(timeout: .seconds(15)) { row(model, "src/core/parser.swift") != nil }
        #expect(cursorIdentity(model) == "src")
    }

    @Test func hiddenSortAndCoveredSelection() async throws {
        let temp = try temp()
        let model = await make(temp)
        model.moveCursor(to: try #require(row(model, "src")))
        await model.expandAllInside()?.value
        model.setShowHidden(true)
        #expect(row(model, ".hidden") != nil)
        model.setShowHidden(false)
        model.choose(.size)
        #expect(model.rows.names.first == "..")
        model.choose(.name)
        // Mark src and a file inside: one item to act on.
        model.moveCursor(to: try #require(row(model, "src")))
        model.toggleSelection(advance: false)
        model.moveCursor(to: try #require(row(model, "src/core/parser.swift")))
        model.toggleSelection(advance: false)
        #expect(model.selection.count == 2)
        #expect(model.selectedEntries.map(\.identity) == ["src"])
        #expect(model.commandEntries.count == 1)
        #expect(model.treeCopyTarget?.lastPathComponent == "src")
        #expect(model.identities(of: [temp.root.appending(path: "src/core/parser.swift")]) == ["src/core/parser.swift"])
        #expect(model.cursorName == "src/core/parser.swift", "the identity, so a restore finds it")
    }

    @Test func openFoldersFollowTheDisk() async throws {
        let temp = try temp()
        let model = await make(temp, watch: true)
        model.moveCursor(to: try #require(row(model, "docs")))
        model.treeRightKey()
        try await waitUntil(timeout: .seconds(15)) { row(model, "docs/guide.md") != nil }
        try await waitUntil(timeout: .seconds(15)) { model.treeWatchCount == 1 }
        try temp.file("new.md", in: "docs")
        try await waitUntil(timeout: .seconds(15)) { row(model, "docs/new.md") != nil }
        // The open folder is deleted: it closes quietly.
        try FileManager.default.removeItem(at: temp.root.appending(path: "docs"))
        try await waitUntil(timeout: .seconds(15)) { row(model, "docs") == nil }
        #expect(model.treeOpenPaths.isEmpty)
        model.stop()
    }

    @Test func aRestoredCursorWaitsForItsFolder() async throws {
        let temp = try temp()
        let model = PaneModel(side: .left, startFolder: temp.root, watchFolders: false)
        let src = FolderTree.key(temp.root.appending(path: "src"))
        model.setTree([src, src + "/core"], rebuild: false)
        await model.restore(folder: temp.root, sort: .default, cursorName: "src/core/parser.swift").value
        try await waitUntil(timeout: .seconds(15)) { cursorIdentity(model) == "src/core/parser.swift" }
        #expect(cursorIdentity(model) == "src/core/parser.swift")
    }

    @Test func aMissingOpenFolderIsDroppedSilently() async throws {
        let temp = try temp()
        let model = PaneModel(side: .left, startFolder: temp.root, watchFolders: false)
        await model.start().value
        model.setTree([FolderTree.key(temp.root.appending(path: "gone")), FolderTree.key(temp.root.appending(path: "src"))])
        try await waitUntil(timeout: .seconds(15)) { row(model, "src/core") != nil }
        #expect(model.treeOpenPaths == [FolderTree.key(temp.root.appending(path: "src"))], "gone is dropped silently")
        await model.refresh(placingCursorOn: nil)?.value
        model.setTree(nil)
        #expect(!model.showsTree && model.treeInfo.isEmpty)
        #expect(model.rows.names == ["..", "docs", "src", "README.md"])
    }
}

/// The delete dialog's folder text for tree items (035 bug fix 2026-12-07: the slash before the name was missing).
@Suite struct TreeDeletePrefixTests {
    @Test func endsWithASlash() {
        let root = URL(filePath: "/Users/u/dev")
        #expect(TreeRules.deletePrefix(of: URL(filePath: "/Users/u/dev/labs/tensor/sources/node_modules"), root: root)
            == "labs/tensor/sources/")
        #expect(TreeRules.deletePrefix(of: URL(filePath: "/Users/u/dev/a/x.txt"), root: root) == "a/")
        #expect(TreeRules.deletePrefix(of: URL(filePath: "/Users/u/dev/x.txt"), root: root) == nil, "in the root")
        #expect(TreeRules.deletePrefix(of: URL(filePath: "/etc/x"), root: URL(filePath: "/")) == "etc/")
        #expect(DeleteText.listLines([DeleteItem(url: URL(filePath: "/Users/u/dev/a/b"), kind: .folder)],
                                     relativeFolder: { TreeRules.deletePrefix(of: $0, root: root) })
            .first?.hasPrefix("a/b") == true)
    }
}
