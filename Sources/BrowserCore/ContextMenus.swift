import Foundation

/// One actionable context-menu item (data-model.md `MenuItem`). Labels and shortcut hints follow
/// FileManager's right-click menus (spec "FileManager item inventory").
public enum MenuItem: Sendable, Equatable, Hashable, CaseIterable {
    case open
    case openWith
    /// 003: copy the row to the other pane (F5).
    case copy
    /// 007: move the row to the other pane (F6).
    case move
    /// 002 follow-up: ⇧F6 Rename… for the one right-clicked item (008 FR-013's dialog).
    case rename
    /// 022: the row (or the selection) to the Trash (F8), or deleted for good (⇧F8).
    case moveToTrash
    case deletePermanently
    case showInFinder
    case openTerminalHere
    case share
    case copyName
    case copyPath
    /// Row menu, folder rows only: that folder in the other pane.
    case openInOtherPane
    case getInfo
    case quickLook
    case copyFolderName
    /// Folder menu: the pane's folder in the other pane (FileManager's "clone pane").
    case openFolderInOtherPane
    case swapPanes
    /// 013: Far's Ctrl+L / Ctrl+Q on the other side.
    case infoPanel
    case quickViewPanel
    /// Folder menu (004): a new tab on the pane's folder (FileManager's L10n.tr("ctx.newTabHere")).
    case newTabHere
    // 006: the row menu's Selection submenu (FileManager `SELECTION_ROWS`).
    case toggleSelection
    case selectAll
    case deselectAll
    /// Its label names the kind (`SelectionText.sameKindLabel`); `label()` gives the neutral one.
    case selectSameKind
    case invertSelection
    case selectFiles
    case deselectFiles
    /// 017: the row's folder (row menu) or the pane's folder (folder menu) joins the favourites, or
    /// leaves them when it is one (cmdr's `favorites_add_context`).
    case addToFavorites
    case removeFromFavorites
    /// 033: the folder menu's view group (FR-012): View › Show Hidden Files and Show Thumbnails, ticked when on.
    case showHiddenFiles
    case showThumbnails
    /// 035: the folder menu's Show as Tree (after Show Thumbnails).
    case showTree
    /// 035: a tree's folder row (FR-016): open or close it, open everything inside, make it the root, and send the
    /// other pane's items into it.
    case treeExpand
    case treeCollapse
    case treeExpandAll
    case treeMakeRoot
    case treeCopyHere
    case treeMoveHere
    /// 049 FR-043: New Folder (F7) and New File (⇧F4) in the shown folder.
    case newFolder
    case newFile
    /// 050 FR-042: Archive… (⌥F5), Archive to “‹name›.zip” (⌥⇧F5), each into its own ZIP; Extract… (⌥F9) on a file.
    case archive
    case quickArchive
    case archiveEach
    case extractArchive

    /// FileManager's English label. `name` is the target's name, used by Copy “‹name›” only.
    public func label(name: String = "") -> String {
        switch self {
        case .open: L10n.tr("common.open")
        case .openWith: L10n.tr("ctx.openWith")
        case .copy: L10n.tr("ctx.copy")
        case .move: L10n.tr("ctx.move")
        case .rename: L10n.tr("menu.renameEllipsis")
        case .moveToTrash: DeleteText.moveToTrashMenu
        case .deletePermanently: DeleteText.deletePermanentlyMenu
        case .showInFinder: L10n.tr("ctx.showInFinder")
        case .openTerminalHere: L10n.tr("ctx.openTerminalHere")
        case .share: L10n.tr("ctx.share")
        case .copyName: L10n.tr("ctx.copyName", MenuTargets.middleTruncate(name))
        case .copyPath: L10n.tr("ctx.copyPath")
        case .openInOtherPane: L10n.tr("ctx.openInOtherPane")
        case .getInfo: L10n.tr("ctx.getInfo")
        case .quickLook: L10n.tr("ctx.quickLook")
        case .copyFolderName: L10n.tr("ctx.copyFolderName")
        case .openFolderInOtherPane: L10n.tr("ctx.openFolderInOtherPane")
        case .swapPanes: L10n.tr("ctx.swapPanes")
        case .infoPanel: L10n.tr("ctx.infoPanel")
        case .quickViewPanel: L10n.tr("ctx.quickViewPanel")
        case .newTabHere: L10n.tr("ctx.newTabHere")
        case .toggleSelection: SelectionText.toggle
        case .selectAll: SelectionText.selectAll
        case .deselectAll: SelectionText.deselectAll
        case .selectSameKind: SelectionText.sameKindLabel(nil)
        case .invertSelection: SelectionText.invert
        case .selectFiles: SelectionText.selectFiles
        case .deselectFiles: SelectionText.deselectFiles
        case .addToFavorites: FavoriteText.add
        case .removeFromFavorites: FavoriteText.remove
        case .showHiddenFiles: L10n.tr("menu.showHiddenFiles")
        case .showThumbnails: ThumbnailText.menuTitle
        case .showTree: TreeText.menuTitle
        case .treeExpand: TreeText.expand
        case .treeCollapse: TreeText.collapse
        case .treeExpandAll: TreeText.expandAllInside
        case .treeMakeRoot: TreeText.makeRoot
        case .treeCopyHere: TreeText.copyHere
        case .treeMoveHere: TreeText.moveHere
        case .newFolder: L10n.tr("srv.menu.newFolder")
        case .newFile: L10n.tr("srv.menu.newFile")
        case .archive: ArchiveText.menuArchive
        case .quickArchive:
            ArchiveText.menuArchiveTo(MenuTargets.middleTruncate(UniqueName.split(name: name, isFolder: false).stem + ".zip"))
        case .archiveEach: ArchiveText.menuEachOwn
        case .extractArchive: ArchiveText.menuExtract
        }
    }

    /// The shortcut printed next to the item, exactly where FileManager prints one (FR-024).
    public func shortcutHint(in kind: MenuKind) -> Shortcut? {
        switch (kind, self) {
        case (.row, .archive): Shortcut.archive
        case (.row, .quickArchive): Shortcut.quickArchive
        case (.row, .extractArchive): Shortcut.extract
        case (.row, .copy): Shortcut.copy
        case (.row, .move): Shortcut.move
        case (.row, .rename): Shortcut.rename
        case (.row, .moveToTrash): Shortcut.moveToTrash
        case (.row, .deletePermanently): Shortcut.deletePermanently
        case (.row, .showInFinder): Shortcut.showInFinder
        case (.row, .copyPath): Shortcut.copyPath
        case (.row, .getInfo): Shortcut.getInfo
        case (_, .openTerminalHere): Shortcut.openTerminalHere
        case (.folder, .openFolderInOtherPane): Shortcut.clonePane
        case (.folder, .swapPanes): Shortcut.swapPanes
        case (.folder, .infoPanel): Shortcut.infoPanel
        case (.folder, .quickViewPanel): Shortcut.quickViewPanel
        case (.folder, .newTabHere): Shortcut.newTab
        case (.folder, .addToFavorites), (.folder, .removeFromFavorites): Shortcut.toggleFavorite
        case (.folder, .showHiddenFiles): Shortcut.showHiddenFiles
        case (.folder, .showThumbnails): Shortcut.showThumbnails
        case (.folder, .showTree): Shortcut.showTree
        case (.row, .treeExpand): Shortcut.treeExpand
        case (.row, .treeCollapse): Shortcut.treeCollapse
        case (.row, .treeExpandAll): Shortcut.treeExpandAll
        case (.row, .treeCopyHere): Shortcut.copy
        case (.row, .treeMoveHere): Shortcut.move
        case (.row, .toggleSelection): Shortcut.toggleSelection
        case (.row, .selectAll): Shortcut.selectAll
        case (.row, .deselectAll): Shortcut.deselectAll
        case (.row, .selectSameKind): Shortcut.selectSameKind
        case (.row, .invertSelection): Shortcut.invertSelection
        case (.row, .selectFiles): Shortcut.selectFiles
        case (.row, .deselectFiles): Shortcut.deselectFiles
        case (_, .newFolder): Shortcut.newFolder
        case (_, .newFile): Shortcut.newFile
        default: nil
        }
    }
}

/// 033: what the folder menu's view group shows: whether hidden files are shown, and Show Thumbnails' state for
/// the pane's shown tab.
public struct FolderMenuView: Sendable, Equatable {
    public var showsHidden: Bool
    public var thumbnails: ThumbnailMenuState
    /// 035: Show as Tree for the pane's shown tab.
    public var tree: ThumbnailMenuState

    public init(showsHidden: Bool, thumbnails: ThumbnailMenuState,
                tree: ThumbnailMenuState = ThumbnailMenuState(enabled: true, checked: false)) {
        self.showsHidden = showsHidden
        self.thumbnails = thumbnails
        self.tree = tree
    }
}

/// 035: what a tree's folder row menu needs (FR-016): whether the folder is open, and whether the other pane has
/// items to copy or move into it now.
public struct TreeRowMenu: Sendable, Equatable {
    public var isOpen: Bool
    public var canSendHere: Bool

    public init(isOpen: Bool, canSendHere: Bool) {
        self.isOpen = isOpen
        self.canSendHere = canSendHere
    }
}

/// Which menu an item sits in; decides shortcut hints.
public enum MenuKind: Sendable, Equatable {
    case row, folder
}

/// A key and its modifiers (display and menu-bar key equivalents).
public struct Shortcut: Sendable, Equatable, Hashable {
    public enum Key: Sendable, Equatable, Hashable {
        case character(String)
        /// 020: ⌥F1 / ⌥F2, Far's Change drive.
        case f1
        case f2
        case f3
        case f4
        case f5
        case f6
        /// 029: ⌥F7 Find File (Far's Alt+F7).
        case f7
        /// 022: F8 Move to Trash, ⇧F8 Delete Permanently.
        case f8
        case f9
    }

    public let key: Key
    public let command: Bool
    public let option: Bool
    public let shift: Bool
    public let control: Bool

    public init(_ key: Key, command: Bool = false, option: Bool = false, shift: Bool = false, control: Bool = false) {
        self.key = key
        self.command = command
        self.option = option
        self.shift = shift
        self.control = control
    }

    // FileManager's macOS defaults (registry_default_keys.tsv).
    public static let showInFinder = Shortcut(.character("o"), command: true, option: true)
    public static let copyPath = Shortcut(.character("c"), command: true, option: true)
    public static let getInfo = Shortcut(.character("i"), command: true)
    public static let openTerminalHere = Shortcut(.f9)
    public static let copy = Shortcut(.f5)
    public static let move = Shortcut(.f6)
    // 022: Far's F8 / ⇧F8 (cmdr file.delete / file.deletePermanently), and Finder's ⌘⌫ / ⌥⌘⌫ on the
    // File menu items (the list handles F8 itself, research R4).
    public static let moveToTrash = Shortcut(.f8)
    public static let deletePermanently = Shortcut(.f8, shift: true)
    public static let moveToTrashMenu = Shortcut(.character("\u{8}"), command: true)
    public static let deletePermanentlyMenu = Shortcut(.character("\u{8}"), command: true, option: true)
    // 008: cmdr's ⇧F6 rename (F2 is not used, spec Clarifications); F3 View and F4 Edit open the
    // file inside the app (009, 010).
    public static let rename = Shortcut(.f6, shift: true)
    public static let view = Shortcut(.f3)
    public static let edit = Shortcut(.f4)
    public static let quickLook = Shortcut(.character(" "), shift: true)
    public static let swapPanes = Shortcut(.character("u"), command: true)
    public static let clonePane = Shortcut(.character("c"), command: true, shift: true)
    public static let newTab = Shortcut(.character("t"), command: true)
    // 013: Far's Ctrl+L / Ctrl+Q panels, and ⌥F3 for Far's F3-on-a-folder size.
    public static let infoPanel = Shortcut(.character("l"), control: true)
    public static let quickViewPanel = Shortcut(.character("q"), control: true)
    public static let calculateSize = Shortcut(.f3, option: true)
    // 017: cmdr's ⌃D "Show favorites"; ⌃⌘T is Finder's "Add to Sidebar" (research R3).
    public static let showFavorites = Shortcut(.character("d"), control: true)
    public static let toggleFavorite = Shortcut(.character("t"), command: true, control: true)
    // 020: Far's Alt+F1 / Alt+F2 "Change drive", cmdr's ⌥F1 / ⌥F2 volume switcher.
    public static let leftLocation = Shortcut(.f1, option: true)
    public static let rightLocation = Shortcut(.f2, option: true)
    // 029: Far's Alt+F7 "Find file" (research R1: free in panes, the command line and the menus).
    public static let findFile = Shortcut(.f7, option: true)
    // 006 (FileManager `file-list.ts` selection commands).
    public static let toggleSelection = Shortcut(.character(" "))
    public static let selectAll = Shortcut(.character("a"), command: true)
    public static let deselectAll = Shortcut(.character("a"), command: true, shift: true)
    public static let selectSameKind = Shortcut(.character("="), option: true, shift: true)
    public static let invertSelection = Shortcut(.character("*"))
    public static let selectFiles = Shortcut(.character("+"))
    public static let deselectFiles = Shortcut(.character("-"))
    // 030: SFTP connections. ⇧F4 is New Connection in the Connections tab and the location menu (Far
    // NetBox), F7 New Folder (built for local and remote panes), ⇧⌘K Go › Connections, ⌥⌘T Open SSH
    // Terminal Here, ⌃⇧` Next Terminal Session (spec Clarifications; checked free 2026-12-03).
    public static let newConnection = Shortcut(.f4, shift: true)
    public static let newFolder = Shortcut(.f7)
    public static let goConnections = Shortcut(.character("k"), command: true, shift: true)
    public static let openSSHTerminal = Shortcut(.character("t"), command: true, option: true)
    public static let nextTerminalSession = Shortcut(.character("`"), shift: true, control: true)
    // 030 FR-067 (follow-up 2026-12-03): File › Edit Connection… for a server tab's connection; ⌘E, ⌥⌘E and ⇧⌘E
    // were all unused, and ⌥⌘E reads as "Edit".
    public static let editConnection = Shortcut(.character("e"), command: true, option: true)
    // 031 (server right-click menu, research R10; checked free 2026-12-04): ⇧F5 Duplicate on Server (Far's Shift+F5),
    // ⌥F6 New Link (Far's Alt+F6). ⇧F4 New File shares its key with New Connection (Connections tab and location
    // menu): the two are never live on one tab, so `newFile` is left out of `all` on purpose.
    public static let duplicateOnServer = Shortcut(.f5, shift: true)
    public static let newLink = Shortcut(.f6, option: true)
    public static let newFile = newConnection
    // The keys the server menus show that the lists and the menu bar already had.
    public static let open = Shortcut(.character("\r"))
    public static let openInNewTab = Shortcut(.character("\r"), command: true)
    public static let reload = Shortcut(.character("r"), command: true)
    public static let closeTab = Shortcut(.character("w"), command: true)
    public static let showHiddenFiles = Shortcut(.character("."), command: true, shift: true)
    public static let paste = Shortcut(.character("v"), command: true)
    public static let insertPath = Shortcut(.character("f"), control: true)
    // 033 (research R1): ⌃⌘T is Add to Favorites (017), so Show Thumbnails is ⌃⇧⌘T (Finder's pair ⌃⌘T / ⌃⇧⌘T).
    public static let showThumbnails = Shortcut(.character("t"), command: true, shift: true, control: true)
    // 035 (research R1, R2): ⌃⇧⌘L Show as Tree; → / ← open and close in a tree, ⌥→ / ⌥← everything (the arrows as
    // AppKit's function-key characters).
    public static let showTree = Shortcut(.character("l"), command: true, shift: true, control: true)
    public static let treeExpand = Shortcut(.character("\u{F703}"))
    public static let treeCollapse = Shortcut(.character("\u{F702}"))
    public static let treeExpandAll = Shortcut(.character("\u{F703}"), option: true)
    public static let treeCollapseAll = Shortcut(.character("\u{F702}"), option: true)

    // 047 (checked free 2026-12-11): ⌥⌘K Go › Network (⇧⌘K is Go › Connections, ⌘K Clear Terminal); ⌘E ejects a
    // mounted share in the Network list (Finder's key; ⌥⌘E is Edit Connection).
    public static let goNetwork = Shortcut(.character("k"), command: true, option: true)
    public static let ejectShare = Shortcut(.character("e"), command: true)

    /// 050 FR-120: archives.
    public static let archive = Shortcut(.f5, option: true)
    public static let archiveAlt = Shortcut(.f1, shift: true)
    public static let quickArchive = Shortcut(.f5, option: true, shift: true)
    public static let extract = Shortcut(.f9, option: true)
    public static let extractAlt = Shortcut(.f2, shift: true)
    public static let openInPane = Shortcut(.character("\u{F701}"), command: true)

    /// Every named shortcut of the menus and lists (tests: no two collide).
    public static let all: [(name: String, shortcut: Shortcut)] = [
        ("showInFinder", showInFinder), ("copyPath", copyPath), ("getInfo", getInfo),
        ("openTerminalHere", openTerminalHere), ("copy", copy), ("move", move), ("moveToTrash", moveToTrash),
        ("deletePermanently", deletePermanently), ("moveToTrashMenu", moveToTrashMenu),
        ("deletePermanentlyMenu", deletePermanentlyMenu), ("rename", rename), ("view", view), ("edit", edit),
        ("quickLook", quickLook), ("swapPanes", swapPanes), ("clonePane", clonePane), ("newTab", newTab),
        ("infoPanel", infoPanel), ("quickViewPanel", quickViewPanel), ("calculateSize", calculateSize),
        ("showFavorites", showFavorites), ("toggleFavorite", toggleFavorite), ("leftLocation", leftLocation),
        ("rightLocation", rightLocation), ("findFile", findFile), ("toggleSelection", toggleSelection),
        ("selectAll", selectAll), ("deselectAll", deselectAll), ("selectSameKind", selectSameKind),
        ("invertSelection", invertSelection), ("selectFiles", selectFiles), ("deselectFiles", deselectFiles),
        ("newConnection", newConnection), ("newFolder", newFolder), ("goConnections", goConnections),
        ("openSSHTerminal", openSSHTerminal), ("nextTerminalSession", nextTerminalSession),
        ("editConnection", editConnection), ("duplicateOnServer", duplicateOnServer), ("newLink", newLink),
        ("open", open), ("openInNewTab", openInNewTab), ("reload", reload), ("closeTab", closeTab),
        ("showHiddenFiles", showHiddenFiles), ("paste", paste), ("insertPath", insertPath),
        ("showThumbnails", showThumbnails), ("showTree", showTree), ("treeExpand", treeExpand),
        ("treeCollapse", treeCollapse), ("treeExpandAll", treeExpandAll), ("treeCollapseAll", treeCollapseAll),
        ("ribbonMode", ribbonMode), ("ribbonFullScreen", ribbonFullScreen),
        ("goNetwork", goNetwork), ("ejectShare", ejectShare),
        ("archive", archive), ("archiveAlt", archiveAlt), ("quickArchive", quickArchive), ("extract", extract),
        ("extractAlt", extractAlt), ("openInPane", openInPane),
    ]
}

/// One line of a context menu (data-model.md `MenuRow`).
public enum MenuRow: Sendable, Equatable {
    /// A disabled line naming the target.
    case header(String)
    case item(MenuItem)
    case separator
    /// A submenu (006: Selection).
    case submenu(String, [MenuRow])
}

/// The two right-click menus, as data (spec FR-004, FR-006, FR-010).
public enum ContextMenus {
    /// The Selection submenu's rows (FileManager `SELECTION_ROWS`).
    public static let selectionRows: [MenuRow] = [
        .item(.toggleSelection), .item(.selectAll), .item(.deselectAll), .item(.selectSameKind),
        .item(.invertSelection), .separator, .item(.selectFiles), .item(.deselectFiles),
    ]

    /// The row menu for the right-clicked `entry`; only the items that apply, tidy separators.
    /// `targets` are the items it acts on (the selection when `entry` is in it, 006); several
    /// targets change the header to "N items · size".
    /// `favorite` (017): nil leaves the favourites row out; false offers Add, true offers Remove
    /// (folders and links to folders only).
    /// 035: `tree` (a tree's row): a folder row gets the tree group after Open With (FR-016).
    public static func rowMenu(for entry: Entry, targets: [Entry] = [], favorite: Bool? = nil,
                               tree: TreeRowMenu? = nil) -> [MenuRow] {
        let treeGroups: [[MenuItem]] = tree.map { tree in
            [[tree.isOpen ? .treeCollapse : .treeExpand, .treeExpandAll, .treeMakeRoot], [.treeCopyHere, .treeMoveHere]]
        } ?? []
        let groups: [[MenuItem]] = [
            [.open, .openWith],
        ] + treeGroups + [
            [],
            [.copy, .move] + (targets.count > 1 ? [] : [.rename]) + [.moveToTrash, .deletePermanently],
            [.archive, .quickArchive, .archiveEach, .extractArchive],
            [.newFolder, .newFile],
            [.showInFinder, .openTerminalHere, .share, .copyName, .copyPath],
            [.openInOtherPane] + favoriteItem(favorite),
            [.getInfo, .quickLook],
        ]
        let headline = targets.count > 1 ? SelectionText.menuHeader(entries: targets) : header(for: entry)
        var rows: [MenuRow] = [.header(headline), .separator]
        let selectionIndex = 1 + treeGroups.count
        for (index, group) in groups.enumerated() {
            if index == selectionIndex {
                rows.append(.submenu(SelectionText.submenu, selectionRows))
            } else {
                rows.append(contentsOf: group.filter { MenuTargets.applies($0, to: entry.kind) }.map(MenuRow.item))
            }
            rows.append(.separator)
        }
        return tidy(rows)
    }

    /// The folder menu for a pane's current folder; `favorite` as in `rowMenu`. 033: with `view`, a last group with
    /// Show Hidden Files and Show Thumbnails (FR-012); their states come from `state(of:view:)`.
    public static func folderMenu(favorite: Bool? = nil, view: FolderMenuView? = nil) -> [MenuRow] {
        tidy([
            .item(.newFolder), .item(.newFile),
            .separator,
            .item(.openTerminalHere), .item(.openWith), .item(.showInFinder), .item(.copyPath),
            .item(.copyFolderName), .item(.getInfo), .item(.share),
            .separator,
            .item(.openFolderInOtherPane), .item(.swapPanes), .item(.newTabHere),
        ] + favoriteItem(favorite).map(MenuRow.item) + [
            .separator,
            .item(.infoPanel), .item(.quickViewPanel),
        ] + (view == nil ? [] : [.separator, .item(.showHiddenFiles), .item(.showThumbnails), .item(.showTree)]))
    }

    /// 033: the state of a ticked folder-menu item (Show Hidden Files, Show Thumbnails); nil for every other item
    /// (they are plain commands, enabled).
    public static func state(of item: MenuItem, view: FolderMenuView?, tree: TreeRowMenu? = nil) -> ThumbnailMenuState? {
        if let tree, item == .treeCopyHere || item == .treeMoveHere {
            return ThumbnailMenuState(enabled: tree.canSendHere, checked: false)
        }
        guard let view else { return nil }
        switch item {
        case .showHiddenFiles: return ThumbnailMenuState(enabled: true, checked: view.showsHidden)
        case .showThumbnails: return view.thumbnails
        case .showTree: return view.tree
        default: return nil
        }
    }

    private static func favoriteItem(_ favorite: Bool?) -> [MenuItem] {
        guard let favorite else { return [] }
        return [favorite ? .removeFromFavorites : .addToFavorites]
    }

    /// The header line: the name (middle-truncated), plus ` · size` for files.
    public static func header(for entry: Entry) -> String {
        let name = MenuTargets.middleTruncate(entry.name)
        guard !entry.kind.isFolderLike, let size = entry.size else { return name }
        return "\(name) · \(SizeText.string(bytes: size))"
    }

    /// No separator first, last, or next to another.
    static func tidy(_ rows: [MenuRow]) -> [MenuRow] {
        var out: [MenuRow] = []
        for row in rows {
            if row == .separator, out.isEmpty || out.last == .separator { continue }
            out.append(row)
        }
        while out.last == .separator { out.removeLast() }
        return out
    }
}
