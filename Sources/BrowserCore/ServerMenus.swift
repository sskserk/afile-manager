import Foundation

// 031: the right-click menus of a server tab (boards 7.1, 7.2; contracts/server-menu-ui.md), as data. Every item
// is a command that has a key; the menu shows the key and runs the same command.

/// What the other pane shows, for F5 / F6's items (031 FR-005).
public enum OtherPane: Sendable, Equatable {
    /// A local folder: F5 downloads, F6 moves there. The folder's name.
    case localFolder(String)
    /// A connected tab of the same server: F5 copies on the server (shell), F6 renames into it. The folder's name.
    case sameServer(String)
    /// Another server, the Connections tab, a tab that isn't connected, nothing usable.
    case unavailable
}

/// The facts a server menu is built from (031 FR-003, data-model.md).
public struct ServerMenuContext: Sendable, Equatable {
    public enum Place: Sendable, Equatable {
        /// The items the menu acts on, by kind: one item, or several (a selection).
        case items([EntryKind])
        /// Empty space or `..`: the folder and the connection.
        case emptySpace
    }

    public var place: Place
    /// The right-clicked item's name (header and one-item labels).
    public var primaryName: String
    /// Its size, shown in a file's header.
    public var primarySize: Int64?
    /// The folder the tab shows (empty-space header).
    public var folderPath: String
    public var connectionName: String
    /// Connected and not stale.
    public var connected: Bool
    public var shell: ShellAvailability
    public var other: OtherPane
    /// No file operation runs and no sheet is up (F-key bar's rule).
    public var canChange: Bool
    public var clipboardHasFiles: Bool
    public var showsHidden: Bool
    public var canCloseTab: Bool

    public init(place: Place, primaryName: String = "", primarySize: Int64? = nil, folderPath: String = "/",
                connectionName: String = "", connected: Bool = true, shell: ShellAvailability = .unknown,
                other: OtherPane = .unavailable, canChange: Bool = true, clipboardHasFiles: Bool = false,
                showsHidden: Bool = false, canCloseTab: Bool = true) {
        self.place = place
        self.primaryName = primaryName
        self.primarySize = primarySize
        self.folderPath = folderPath
        self.connectionName = connectionName
        self.connected = connected
        self.shell = shell
        self.other = other
        self.canChange = canChange
        self.clipboardHasFiles = clipboardHasFiles
        self.showsHidden = showsHidden
        self.canCloseTab = canCloseTab
    }

    /// How many items the menu acts on (0 on empty space).
    public var count: Int {
        if case .items(let kinds) = place { return kinds.count }
        return 0
    }
}

/// One command of a server menu (data-model.md `ServerMenuItem`).
public enum ServerMenuItem: Sendable, Equatable, Hashable, CaseIterable {
    case view, edit, open, openInNewTab
    /// F5: Download to “x” (local other pane) or Copy to “x” (same server, shell).
    case transfer
    case downloadTo
    /// F6: Move to “x”.
    case move
    case duplicate, rename
    case newFolder, newFile, newLink
    case permissions, calculateSize
    case copyPath, copyAddress, copyName
    case insertPath, openSSHTerminal
    case deletePermanently
    case uploadFromClipboard, reload, showHiddenFiles, copyFolderPath, editConnection, disconnect
    /// 033: Show Thumbnails, always dimmed on a server tab (FR-011).
    case showThumbnails
    /// 035: Show as Tree, always dimmed on a server tab (FR-017).
    case showTree
    case reconnect, closeTab

    /// The key the menu shows (and that runs the same command).
    public var shortcut: Shortcut? {
        switch self {
        case .view: .view
        case .edit: .edit
        case .open: .open
        case .openInNewTab: .openInNewTab
        case .transfer: .copy
        case .move: .move
        case .duplicate: .duplicateOnServer
        case .rename: .rename
        case .newFolder: .newFolder
        case .newFile: .newFile
        case .newLink: .newLink
        case .permissions: .getInfo
        case .calculateSize: .calculateSize
        case .copyPath, .copyFolderPath: .copyPath
        case .insertPath: .insertPath
        case .openSSHTerminal: .openSSHTerminal
        case .deletePermanently: .moveToTrash
        case .uploadFromClipboard: .paste
        case .reload, .reconnect: .reload
        case .showHiddenFiles: .showHiddenFiles
        case .showThumbnails: .showThumbnails
        case .showTree: .showTree
        case .editConnection: .editConnection
        case .closeTab: .closeTab
        case .downloadTo, .copyAddress, .copyName, .disconnect: nil
        }
    }

    /// Changes something (or starts a transfer): dimmed while a file operation runs or a sheet is up.
    var changes: Bool {
        switch self {
        case .edit, .transfer, .downloadTo, .move, .duplicate, .rename, .newFolder, .newFile, .newLink, .permissions,
             .deletePermanently, .uploadFromClipboard: true
        default: false
        }
    }
}

/// One item line: what it runs, its title, its key, and its state.
public struct ServerMenuEntry: Sendable, Equatable {
    public let item: ServerMenuItem
    public let title: String
    public let shortcut: Shortcut?
    public let enabled: Bool
    public let checked: Bool
    /// 033: why the item is dimmed (the item's tooltip), when it says.
    public var note: String? = nil
}

public enum ServerMenuRow: Sendable, Equatable {
    case header(String)
    case separator
    case item(ServerMenuEntry)

    public var item: ServerMenuItem? {
        if case .item(let entry) = self { return entry.item }
        return nil
    }
}

public enum ServerMenus {
    /// 002's row-menu items a server never offers (031 spec: left out entirely).
    public static let neverOnServer: [MenuItem] = [.quickLook, .showInFinder, .openWith, .getInfo, .moveToTrash, .share]

    /// The menu for `context` (boards 7.1, 7.2), separators tidied.
    public static func rows(_ context: ServerMenuContext) -> [ServerMenuRow] {
        guard context.connected else { return lostRows(context) }
        switch context.place {
        case .emptySpace: return emptySpaceRows(context)
        case .items(let kinds): return itemRows(context, kinds: kinds)
        }
    }

    /// Whether the item needs a shell on the server (hidden without one).
    public static func needsShell(_ item: ServerMenuItem, other: OtherPane) -> Bool {
        switch item {
        case .duplicate, .openSSHTerminal: true
        case .transfer: if case .sameServer = other { true } else { false }
        default: false
        }
    }

    // MARK: Cases

    private static func itemRows(_ c: ServerMenuContext, kinds: [EntryKind]) -> [ServerMenuRow] {
        let several = kinds.count > 1
        let folder = !several && kinds.first == .folder
        var groups: [[ServerMenuItem]] = []
        if several {
            groups = [
                [.transfer, .downloadTo, .move, .duplicate],
                [.permissions, .calculateSize],
                [.copyPath, .copyAddress, .copyName],
                [.deletePermanently],
            ]
        } else {
            groups = [
                folder ? [.open, .openInNewTab] : [.view, .edit],
                [.transfer, .downloadTo, .move, .duplicate, .rename],
                [.newFolder, .newFile, .newLink],
                [.permissions, .calculateSize],
                [.copyPath, .copyAddress, .copyName],
                folder ? [.openSSHTerminal] : [.insertPath, .openSSHTerminal],
                [.deletePermanently],
            ]
        }
        let header = several ? CopyText.count(kinds.count, .item) : header(name: c.primaryName, size: folder ? nil : c.primarySize)
        return assemble(header: header, groups: groups, c)
    }

    private static func emptySpaceRows(_ c: ServerMenuContext) -> [ServerMenuRow] {
        assemble(header: c.folderPath, groups: [
            [.newFolder, .newFile, .uploadFromClipboard],
            [.reload, .showHiddenFiles, .showThumbnails, .showTree],
            [.copyFolderPath],
            [.openSSHTerminal, .editConnection, .disconnect],
        ], c)
    }

    private static func lostRows(_ c: ServerMenuContext) -> [ServerMenuRow] {
        let copies: [ServerMenuItem] = c.place == .emptySpace ? [.copyFolderPath] : [.copyPath, .copyAddress, .copyName]
        return assemble(header: L10n.tr("srv.menu.notConnected", c.connectionName),
                        groups: [[.reconnect], copies, [.editConnection, .closeTab]], c, lost: true)
    }

    private static func assemble(header: String, groups: [[ServerMenuItem]], _ c: ServerMenuContext,
                                 lost: Bool = false) -> [ServerMenuRow] {
        var rows: [ServerMenuRow] = [.header(header), .separator]
        for group in groups {
            for item in group where isShown(item, c, lost: lost) {
                rows.append(.item(ServerMenuEntry(item: item, title: title(item, c), shortcut: item.shortcut,
                                                  enabled: isEnabled(item, c), checked: item == .showHiddenFiles && c.showsHidden,
                                                  note: item == .showThumbnails || item == .showTree
                                                      ? ThumbnailText.notOnServer : nil)))
            }
            rows.append(.separator)
        }
        return tidy(rows)
    }

    private static func isShown(_ item: ServerMenuItem, _ c: ServerMenuContext, lost: Bool) -> Bool {
        if lost { return true }
        if needsShell(item, other: c.other), c.shell != .available { return false }
        switch item {
        case .transfer, .move: return c.other != .unavailable
        default: return true
        }
    }

    private static func isEnabled(_ item: ServerMenuItem, _ c: ServerMenuContext) -> Bool {
        switch item {
        case .uploadFromClipboard: return c.canChange && c.clipboardHasFiles
        case .closeTab: return c.canCloseTab
        case .showThumbnails, .showTree: return false
        default: return !item.changes || c.canChange
        }
    }

    // MARK: Labels

    /// The title of `item` in `context` (English in tests; every language in the app).
    public static func title(_ item: ServerMenuItem, _ c: ServerMenuContext) -> String {
        let several = c.count > 1
        let items = CopyText.count(c.count, .menuItem)
        let target: String = switch c.other {
        case .localFolder(let name), .sameServer(let name): MenuTargets.middleTruncate(name)
        case .unavailable: ""
        }
        let sameServer = if case .sameServer = c.other { true } else { false }
        return switch item {
        case .view: L10n.tr("menu.view")
        case .edit: L10n.tr("menu.edit")
        case .open: L10n.tr("common.open")
        case .openInNewTab: L10n.tr("fav.openInNewTab")
        case .transfer:
            switch (sameServer, several) {
            case (false, false): L10n.tr("srv.menu.downloadTo", target)
            case (false, true): L10n.tr("srv.menu.downloadItemsTo", items, target)
            case (true, false): L10n.tr("srv.menu.copyTo", target)
            case (true, true): L10n.tr("srv.menu.copyItemsTo", items, target)
            }
        case .downloadTo: several ? L10n.tr("srv.menu.downloadItemsChoose", items) : L10n.tr("srv.menu.downloadChoose")
        case .move: several ? L10n.tr("srv.menu.moveItemsTo", items, target) : L10n.tr("srv.menu.moveTo", target)
        case .duplicate: L10n.tr("srv.menu.duplicate")
        case .rename: L10n.tr("common.rename")
        case .newFolder: L10n.tr("srv.menu.newFolder")
        case .newFile: L10n.tr("srv.menu.newFile")
        case .newLink: L10n.tr("srv.menu.newLink")
        case .permissions: L10n.tr("srv.menu.permissions")
        case .calculateSize: L10n.tr("srv.menu.calculateSize")
        case .copyPath: several ? L10n.tr("srv.menu.copyPaths") : L10n.tr("menu.copyPath")
        case .copyAddress: L10n.tr("srv.menu.copyAddress")
        case .copyName: several ? L10n.tr("srv.menu.copyNames") : L10n.tr("srv.menu.copyName")
        case .insertPath: L10n.tr("srv.menu.insertPath")
        case .openSSHTerminal: L10n.tr("sftp.term.open")
        case .deletePermanently:
            several ? L10n.tr("srv.menu.deleteItemsPermanently", items) : L10n.tr("srv.menu.deletePermanently")
        case .uploadFromClipboard: L10n.tr("srv.menu.uploadClipboard")
        case .reload: L10n.tr("srv.menu.reload")
        case .showHiddenFiles: L10n.tr("menu.showHiddenFiles")
        case .showThumbnails: ThumbnailText.menuTitle
        case .showTree: TreeText.menuTitle
        case .copyFolderPath: L10n.tr("srv.menu.copyFolderPath")
        case .editConnection: RemoteText.menuEdit
        case .disconnect: RemoteText.disconnectItem
        case .reconnect: RemoteText.reconnectButton
        case .closeTab: TabText.closeTab
        }
    }

    /// One item's header: the name (middle-truncated), plus ` · size` for a file.
    static func header(name: String, size: Int64?) -> String {
        let shown = MenuTargets.middleTruncate(name)
        guard let size else { return shown }
        return "\(shown) · \(SizeText.string(bytes: size))"
    }

    /// No separator first (after the header's), last, or next to another.
    static func tidy(_ rows: [ServerMenuRow]) -> [ServerMenuRow] {
        var out: [ServerMenuRow] = []
        for row in rows {
            if row == .separator, out.isEmpty || out.last == .separator { continue }
            out.append(row)
        }
        while out.last == .separator { out.removeLast() }
        return out
    }
}
