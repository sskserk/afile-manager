import Foundation
import Testing
@testable import BrowserCore

@Suite struct ContextMenuTests {
    func items(_ rows: [MenuRow]) -> [MenuItem?] {
        rows.map { if case .item(let item) = $0 { item } else { nil } }
    }

    @Test func fileRowMenuMatchesFileManagerOrder() {
        let rows = ContextMenus.rowMenu(for: entry("report.pdf", .file, size: 1_240_000))
        #expect(rows == [
            .header("report.pdf · 1.24 MB"), .separator,
            .item(.open), .item(.openWith), .separator,
            .submenu(SelectionText.submenu, ContextMenus.selectionRows), .separator,
            .item(.copy), .item(.move), .item(.rename), .item(.moveToTrash), .item(.deletePermanently), .separator,
            .item(.archive), .item(.quickArchive), .item(.archiveEach), .item(.extractArchive), .separator, // 050 FR-042
            .item(.newFolder), .item(.newFile), .separator, // 049 FR-043
            .item(.showInFinder), .item(.openTerminalHere), .item(.share), .item(.copyName), .item(.copyPath),
            .separator,
            .item(.getInfo), .item(.quickLook),
        ])
    }

    @Test func folderRowMenuHasNoOpenButHasOtherPane() {
        for kind in [EntryKind.folder, .package, .linkToFolder] {
            let rows = ContextMenus.rowMenu(for: entry("Docs", kind))
            #expect(rows == [
                .header("Docs"), .separator,
                .item(.openWith), .separator,
                .submenu(SelectionText.submenu, ContextMenus.selectionRows), .separator,
                .item(.copy), .item(.move), .item(.rename), .item(.moveToTrash), .item(.deletePermanently), .separator,
                .item(.archive), .item(.quickArchive), .item(.archiveEach), .separator, // 050 FR-042
                .item(.newFolder), .item(.newFile), .separator, // 049 FR-043
                .item(.showInFinder), .item(.openTerminalHere), .item(.share), .item(.copyName), .item(.copyPath),
                .separator, .item(.openInOtherPane),
                .separator, .item(.getInfo), .item(.quickLook),
            ])
        }
    }

    @Test func linkToFileIsLikeAFile() {
        let file = ContextMenus.rowMenu(for: entry("a.txt", .file, size: 1)).dropFirst()
        let link = ContextMenus.rowMenu(for: entry("a.txt", .linkToFile, size: 1)).dropFirst()
        #expect(Array(file) == Array(link))
    }

    @Test func brokenLinkGetsOnlyTheSafeItems() {
        let rows = ContextMenus.rowMenu(for: entry("broken", .brokenLink))
        #expect(rows == [
            .header("broken"), .separator,
            .submenu(SelectionText.submenu, ContextMenus.selectionRows), .separator,
            .item(.copy), .item(.move), .item(.rename), .item(.moveToTrash), .item(.deletePermanently), .separator,
            .item(.newFolder), .item(.newFile), .separator, // 049 FR-043
            .item(.showInFinder), .item(.openTerminalHere), .item(.copyName), .item(.copyPath),
            .separator, .item(.getInfo),
        ])
    }

    /// 002 follow-up FR-R01: Rename… acts on one item, so a menu for several leaves it out.
    @Test func renameOnlyForOneItem() {
        let a = entry("a.txt", .file, size: 1), b = entry("b.txt", .file, size: 1)
        #expect(items(ContextMenus.rowMenu(for: a, targets: [a])).contains(.rename))
        #expect(!items(ContextMenus.rowMenu(for: a, targets: [a, b])).contains(.rename))
        #expect(items(ContextMenus.rowMenu(for: a, targets: [a, b])).contains(.move))
    }

    @Test func folderMenuMatchesFileManager() {
        #expect(ContextMenus.folderMenu() == [
            .item(.newFolder), .item(.newFile), .separator, // 049 FR-043
            .item(.openTerminalHere), .item(.openWith), .item(.showInFinder), .item(.copyPath),
            .item(.copyFolderName), .item(.getInfo), .item(.share), .separator,
            .item(.openFolderInOtherPane), .item(.swapPanes), .item(.newTabHere),
            // 013: Far's Ctrl+L / Ctrl+Q panels.
            .separator, .item(.infoPanel), .item(.quickViewPanel),
        ])
        #expect(MenuItem.newTabHere.label() == "New tab here")
        #expect(MenuItem.newTabHere.shortcutHint(in: .folder) == Shortcut(.character("t"), command: true))
    }

    @Test func severalTargetsChangeTheHeader() {
        let a = entry("a.txt", .file, size: 1_000_000)
        let b = entry("b.txt", .file, size: 200_000)
        let rows = ContextMenus.rowMenu(for: a, targets: [a, b])
        #expect(rows.first == .header("2 items · 1.20 MB"))
        #expect(ContextMenus.rowMenu(for: a, targets: [a, entry("F", .folder)]).first == .header("2 items"))
        #expect(ContextMenus.rowMenu(for: a, targets: [a]).first == .header("a.txt · 1.00 MB"))
    }

    @Test func selectionSubmenuMatchesFileManager() {
        #expect(ContextMenus.selectionRows == [
            .item(.toggleSelection), .item(.selectAll), .item(.deselectAll), .item(.selectSameKind),
            .item(.invertSelection), .separator, .item(.selectFiles), .item(.deselectFiles),
        ])
        #expect(MenuItem.toggleSelection.label() == "Toggle selection")
        #expect(MenuItem.invertSelection.label() == "Invert selection")
        #expect(MenuItem.selectFiles.label() == "Select files…")
        #expect(MenuItem.toggleSelection.shortcutHint(in: .row) == Shortcut(.character(" ")))
        #expect(MenuTargets.lines([URL(filePath: "/a/x"), URL(filePath: "/a/y")], names: false) == "/a/x\n/a/y")
        #expect(MenuTargets.lines([URL(filePath: "/a/x"), URL(filePath: "/a/y")], names: true) == "x\ny")
    }

    @Test func separatorsAreTidied() {
        #expect(ContextMenus.tidy([.separator, .item(.open), .separator, .separator, .item(.getInfo), .separator])
            == [.item(.open), .separator, .item(.getInfo)])
    }

    @Test func labelsAreFileManagers() {
        #expect(MenuItem.copyName.label(name: "a b.txt") == "Copy “a b.txt”")
        #expect(MenuItem.openFolderInOtherPane.label() == "Open this folder in the other pane")
        #expect(MenuItem.quickLook.label() == "Quick look")
        #expect(MenuItem.getInfo.label() == "Get info")
        #expect(MenuItem.move.label() == "Move…")
        #expect(MenuItem.move.shortcutHint(in: .row) == Shortcut(.f6))
        // 002 follow-up: Rename… after Move…, with ⇧F6.
        #expect(MenuItem.rename.label() == "Rename…")
        #expect(MenuItem.rename.shortcutHint(in: .row) == Shortcut(.f6, shift: true))
        // 022: after Move…, with Far's keys as hints.
        #expect(MenuItem.moveToTrash.label() == "Move to Trash")
        #expect(MenuItem.moveToTrash.shortcutHint(in: .row) == Shortcut(.f8))
        #expect(MenuItem.deletePermanently.label() == "Delete Permanently…")
        #expect(MenuItem.deletePermanently.shortcutHint(in: .row) == Shortcut(.f8, shift: true))
        #expect(MenuItem.moveToTrash.shortcutHint(in: .folder) == nil)
    }

    @Test func shortcutHintsOnlyWhereFileManagerPrintsThem() {
        let row = MenuItem.allCases.filter { $0.shortcutHint(in: .row) != nil }
        let expectedRow: Set<MenuItem> = [.copy, .move, .rename, .moveToTrash, .deletePermanently, .showInFinder, .openTerminalHere, .copyPath, .getInfo,
                                           .toggleSelection, .selectAll, .deselectAll, .selectSameKind,
                                           .invertSelection, .selectFiles, .deselectFiles,
                                           // 035: a tree's folder row.
                                           .treeExpand, .treeCollapse, .treeExpandAll, .treeCopyHere, .treeMoveHere,
                                           .newFolder, .newFile, // 049
                                           .archive, .quickArchive, .extractArchive] // 050
        #expect(Set(row) == expectedRow)
        let folder = MenuItem.allCases.filter { $0.shortcutHint(in: .folder) != nil }
        let expectedFolder: Set<MenuItem> = [.openTerminalHere, .openFolderInOtherPane, .swapPanes, .newTabHere,
                                              .infoPanel, .quickViewPanel, .addToFavorites, .removeFromFavorites,
                                              .showHiddenFiles, .showThumbnails, // 033: the view group
                                              .showTree, // 035
                                              .newFolder, .newFile] // 049
        #expect(Set(folder) == expectedFolder)
        #expect(MenuItem.openTerminalHere.shortcutHint(in: .row) == Shortcut(.f9))
        #expect(MenuItem.copy.shortcutHint(in: .row) == Shortcut(.f5))
        #expect(MenuItem.copy.label() == "Copy…")
    }

    @Test func headerTruncatesLongNames() {
        let long = String(repeating: "a", count: 80) + ".txt"
        let header = ContextMenus.header(for: entry(long, .file, size: 5))
        #expect(header.hasSuffix(".txt · 5 bytes"))
        #expect(header.hasPrefix("aaaa"))
        #expect(header.contains("…"))
    }
}

@Suite struct MenuTargetTests {
    let folder = URL(filePath: "/Users/me/Docs", directoryHint: .isDirectory)

    @Test func parentRowActsOnTheFolder() {
        let parent = Row.parent(URL(filePath: "/Users/me"))
        #expect(MenuTargets.pathTarget(cursor: parent, folder: folder) == folder)
        #expect(MenuTargets.nameTarget(cursor: parent, folder: folder) == "Docs")
        #expect(MenuTargets.pathTarget(cursor: nil, folder: folder) == folder)
        let file = Row.entry(entry("a.txt"))
        #expect(MenuTargets.pathTarget(cursor: file, folder: folder).path == "/x/a.txt")
        #expect(MenuTargets.nameTarget(cursor: file, folder: folder) == "a.txt")
    }

    @Test func terminalFolderPrefersAFolderRow() {
        #expect(MenuTargets.terminalFolder(cursor: .entry(entry("Sub", .folder)), folder: folder).path == "/x/Sub")
        #expect(MenuTargets.terminalFolder(cursor: .entry(entry("a.txt")), folder: folder) == folder)
        #expect(MenuTargets.terminalFolder(cursor: .parent(URL(filePath: "/")), folder: folder) == folder)
    }

    @Test func rootFolderNameIsSlash() {
        #expect(MenuTargets.folderName(of: URL(filePath: "/")) == "/")
        #expect(MenuTargets.folderName(of: folder) == "Docs")
        #expect(MenuTargets.folderName(of: URL(filePath: "/a/it's “q” 😀/")) == "it's “q” 😀")
    }

    @Test func openWithPutsTheDefaultFirstOnce() {
        let preview = URL(filePath: "/System/Applications/Preview.app")
        let safari = URL(filePath: "/Applications/Safari.app")
        let order = MenuTargets.openWithOrder(apps: [safari, preview, safari], defaultApp: preview)
        #expect(order.map(\.url) == [preview, safari])
        #expect(order.map(\.isDefault) == [true, false])
        #expect(MenuTargets.openWithOrder(apps: [], defaultApp: nil).isEmpty)
    }

    @Test func middleTruncation() {
        #expect(MenuTargets.middleTruncate("short.txt") == "short.txt")
        let long = String(repeating: "x", count: 60) + ".jpeg"
        let cut = MenuTargets.middleTruncate(long)
        #expect(cut.count == 50)
        #expect(cut.hasSuffix(".jpeg"))
        #expect(cut.contains("…"))
        let noExt = String(repeating: "y", count: 70)
        #expect(MenuTargets.middleTruncate(noExt).count == 50)
    }
}

@MainActor
@Suite struct PaneModelMenuTests {
    func make(_ folder: URL, side: Side = .left) async -> PaneModel {
        let model = PaneModel(side: side, startFolder: folder, watchFolders: false)
        await model.start().value
        return model
    }

    @Test func returnOnAFileAsksToOpenIt() async throws {
        let tree = try TempTree()
        try tree.file("a.txt")
        try tree.link("broken", to: "/nonexistent-\(UUID().uuidString)")
        let model = await make(tree.root)
        var opened: [String] = []
        model.onOpenFile = { opened.append($0.lastPathComponent) }
        model.moveCursor(to: model.rows.names.firstIndex(of: "a.txt")!)
        #expect(model.openCursorRow() == nil)
        model.moveCursor(to: model.rows.names.firstIndex(of: "broken")!)
        #expect(model.openCursorRow() == nil)
        #expect(opened == ["a.txt"])
        #expect(model.folder?.path == tree.root.path)
    }

    @Test func openFolderShowsItWithCursorFirst() async throws {
        let tree = try TempTree()
        let sub = try tree.folder("Sub")
        try tree.file("x.txt", in: "Sub")
        let model = await make(tree.root)
        await model.open(folder: sub).value
        #expect(model.folder?.lastPathComponent == "Sub")
        #expect(model.cursor == 0)
    }

    @Test func exchangeSwapsFolderCursorAndSort() async throws {
        let a = try TempTree()
        try a.file("1.txt"); try a.file("2.txt")
        let b = try TempTree()
        try b.file("z.txt")
        let left = await make(a.root)
        let right = await make(b.root, side: .right)
        left.moveCursor(to: 2)
        right.choose(.size)
        var changes = 0
        left.onChange = { _ in changes += 1 }
        right.onChange = { _ in changes += 1 }
        left.exchange(with: right)
        #expect(left.folder?.path == b.root.path)
        #expect(right.folder?.path == a.root.path)
        #expect(right.cursor == 2)
        #expect(left.sort.column == .size)
        #expect(right.sort.column == .name)
        #expect(changes == 2)
        #expect(left.side == .left)
    }

    @Test func showNoticeSetsTheMessage() async throws {
        let tree = try TempTree()
        let model = await make(tree.root)
        model.showNotice("Could not open")
        #expect(model.notice == "Could not open")
    }

    // MARK: 017 favourites rows

    @Test func favoriteRowOnFoldersAndLinksToFolders() {
        for kind in [EntryKind.folder, .linkToFolder] {
            let add = ContextMenus.rowMenu(for: entry("Docs", kind), favorite: false)
            let remove = ContextMenus.rowMenu(for: entry("Docs", kind), favorite: true)
            #expect(add.contains(.item(.addToFavorites)) && !add.contains(.item(.removeFromFavorites)))
            #expect(remove.contains(.item(.removeFromFavorites)) && !remove.contains(.item(.addToFavorites)))
            // Right after Open in the other pane, in its group.
            let index = add.firstIndex(of: .item(.addToFavorites))!
            #expect(add[index - 1] == .item(.openInOtherPane))
        }
        for kind in [EntryKind.file, .linkToFile, .package, .brokenLink] {
            let rows = ContextMenus.rowMenu(for: entry("x", kind, size: 1), favorite: false)
            #expect(!rows.contains(.item(.addToFavorites)) && !rows.contains(.item(.removeFromFavorites)))
        }
    }

    @Test func nilFavoriteKeepsTheEarlierMenus() {
        let folder = entry("Docs", .folder)
        #expect(!ContextMenus.rowMenu(for: folder).contains(.item(.addToFavorites)))
        #expect(!ContextMenus.folderMenu().contains(.item(.addToFavorites)))
        #expect(ContextMenus.folderMenu().count + 1 == ContextMenus.folderMenu(favorite: false).count)
    }

    @Test func folderMenuFavoriteRowAndHint() {
        let rows = ContextMenus.folderMenu(favorite: false)
        let index = rows.firstIndex(of: .item(.addToFavorites))!
        #expect(rows[index - 1] == .item(.newTabHere))
        #expect(ContextMenus.folderMenu(favorite: true).contains(.item(.removeFromFavorites)))
        #expect(MenuItem.addToFavorites.shortcutHint(in: .folder) == Shortcut(.character("t"), command: true, control: true))
        #expect(MenuItem.addToFavorites.shortcutHint(in: .row) == nil)
        #expect(MenuItem.addToFavorites.label() == "Add to Favorites")
        #expect(MenuItem.removeFromFavorites.label() == "Remove from Favorites")
        #expect(Shortcut.showFavorites == Shortcut(.character("d"), control: true))
    }

    /// 030 T005: the new shortcuts, and no two named shortcuts share a key; none takes a key the menu bar
    /// already uses (⇧⌘T Reopen Closed Tab, ⌃⌘T Toggle Favorite, ⌘K Clear Terminal, ⇧⌘G Go to Folder).
    @Test func sftpShortcutsAreFreeAndDistinct() {
        #expect(Shortcut.newConnection == Shortcut(.f4, shift: true))
        #expect(Shortcut.newFolder == Shortcut(.f7))
        #expect(Shortcut.goConnections == Shortcut(.character("k"), command: true, shift: true))
        #expect(Shortcut.openSSHTerminal == Shortcut(.character("t"), command: true, option: true))
        #expect(Shortcut.nextTerminalSession == Shortcut(.character("`"), shift: true, control: true))
        var seen: [Shortcut: String] = [:]
        for (name, shortcut) in Shortcut.all {
            if let other = seen[shortcut] { Issue.record("\(name) collides with \(other)") }
            seen[shortcut] = name
        }
        let menuBar = [
            Shortcut(.character("t"), command: true, shift: true), Shortcut(.character("t"), command: true, control: true),
            Shortcut(.character("k"), command: true), Shortcut(.character("g"), command: true, shift: true),
            Shortcut(.character("t"), command: true), Shortcut(.character("w"), command: true),
        ]
        for shortcut in [Shortcut.newConnection, .newFolder, .goConnections, .openSSHTerminal, .nextTerminalSession] {
            #expect(!menuBar.contains(shortcut))
        }
    }
}
