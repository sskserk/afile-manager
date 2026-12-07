import AppKit
import BrowserCore

/// 031: the items a server right-click menu acts on, carried by each of its menu items. A command that finds them on
/// its sender uses them; from its key it uses the pane's selection, else the cursor item (research R11).
final class ServerMenuTargets: NSObject {
    let entries: [Entry]

    init(_ entries: [Entry]) {
        self.entries = entries
    }

    /// The menu's targets when `sender` is a server menu item.
    @MainActor
    static func of(_ sender: Any?) -> [Entry]? {
        ((sender as? NSMenuItem)?.representedObject as? ServerMenuTargets)?.entries
    }
}

/// Turns `ServerMenus.rows` into an `NSMenu` whose items send the same selectors as the keys they show
/// (contracts/server-menu-ui.md "Keys"), through the responder chain (the list has the keyboard while the menu is
/// up), with the targets attached.
@MainActor
enum ServerMenuBuilder {
    static func menu(_ rows: [ServerMenuRow], targets: [Entry]) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let box = ServerMenuTargets(targets)
        for row in rows {
            switch row {
            case .separator:
                menu.addItem(.separator())
            case .header(let text):
                let item = NSMenuItem(title: text, action: nil, keyEquivalent: "")
                item.isEnabled = false
                menu.addItem(item)
            case .item(let entry):
                let item = NSMenuItem(title: entry.title, action: selector(entry.item), keyEquivalent: "")
                item.target = nil
                // Which item this is (Copy Path and Copy Folder Path, Reload and Reconnect share a selector).
                item.identifier = identifier(entry.item)
                item.representedObject = box
                item.isEnabled = entry.enabled
                item.state = entry.checked ? .on : .off
                // 033: why a dimmed item is dimmed ("Not on server tabs").
                item.toolTip = entry.note
                if let shortcut = entry.shortcut { KeyEquivalents.apply(shortcut, to: item) }
                menu.addItem(item)
            }
        }
        return menu
    }

    static func identifier(_ item: ServerMenuItem) -> NSUserInterfaceItemIdentifier {
        NSUserInterfaceItemIdentifier("server.\(item)")
    }

    /// The selector of each item: the one its key's menu bar item (or list key) sends.
    static func selector(_ item: ServerMenuItem) -> Selector {
        switch item {
        case .view: #selector(ItemCommands.viewCommand(_:))
        case .edit: #selector(ItemCommands.editCommand(_:))
        case .open: #selector(ItemCommands.openItem(_:))
        case .openInNewTab: #selector(ServerItemCommands.openInNewTabCommand(_:))
        case .transfer: #selector(ItemCommands.copyCommand(_:))
        case .downloadTo: #selector(ServerItemCommands.downloadToCommand(_:))
        case .move: #selector(ItemCommands.moveCommand(_:))
        case .duplicate: #selector(ServerItemCommands.duplicateOnServerCommand(_:))
        case .rename: #selector(ItemCommands.renameCommand(_:))
        case .newFolder: #selector(ServerItemCommands.newFolderCommand(_:))
        case .newFile: #selector(ServerItemCommands.newFileCommand(_:))
        case .newLink: #selector(ServerItemCommands.newLinkCommand(_:))
        case .permissions: #selector(ItemCommands.getInfoCommand(_:))
        case .calculateSize: #selector(PanelCommands.calculateSizeCommand(_:))
        case .copyPath, .copyFolderPath: #selector(ItemCommands.copyPathCommand(_:))
        case .copyAddress: #selector(ServerItemCommands.copyAddressCommand(_:))
        case .copyName: #selector(ItemCommands.copyFilenameCommand(_:))
        case .insertPath: #selector(CommandLineCommands.insertPathCommand(_:))
        case .openSSHTerminal: #selector(ServerWindowCommands.openSSHTerminalCommand(_:))
        case .deletePermanently: #selector(ItemCommands.deletePermanentlyCommand(_:))
        case .uploadFromClipboard: #selector(PaneTableView.paste(_:))
        case .reload, .reconnect: #selector(PaneCommands.refresh(_:))
        case .showHiddenFiles: #selector(WindowCommands.toggleHiddenFiles(_:))
        case .showThumbnails: #selector(WindowCommands.toggleThumbnailsCommand(_:))
        case .showTree: #selector(WindowCommands.toggleTreeCommand(_:))
        case .editConnection: #selector(ConnectionCommands.editConnectionCommand(_:))
        case .disconnect: #selector(ServerWindowCommands.disconnectCommand(_:))
        case .closeTab: #selector(TabCommands.closeTab(_:))
        }
    }
}
