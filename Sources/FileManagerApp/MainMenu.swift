import AppKit
import BrowserCore

/// Menu actions, sent through the responder chain to the active pane or the window controller
/// (contracts/keyboard-and-menus.md).
@MainActor
@objc protocol PaneCommands {
    func sortByName(_ sender: Any?)
    func sortByExt(_ sender: Any?)
    func sortBySize(_ sender: Any?)
    func sortByModified(_ sender: Any?)
    func refresh(_ sender: Any?)
    func goToEnclosingFolder(_ sender: Any?)
    func switchPane(_ sender: Any?)
}

/// Commands on the active pane's cursor row or folder (002 contracts/keyboard-and-menus.md).
@MainActor
@objc protocol ItemCommands {
    func openItem(_ sender: Any?)
    func copyCommand(_ sender: Any?)
    func moveCommand(_ sender: Any?)
    /// ⇧F6 (008): rename the cursor item through 007's Move dialog.
    func renameCommand(_ sender: Any?)
    /// F8 / ⇧F8 (022): to the Trash, or deleted for good, after a confirmation.
    func moveToTrashCommand(_ sender: Any?)
    func deletePermanentlyCommand(_ sender: Any?)
    /// F3 / F4 (008 slots): open the cursor file in the app's own viewer (009) or editor (010).
    func viewCommand(_ sender: Any?)
    func editCommand(_ sender: Any?)
    func showInFinderCommand(_ sender: Any?)
    func openTerminalHereCommand(_ sender: Any?)
    func getInfoCommand(_ sender: Any?)
    func quickLookCommand(_ sender: Any?)
    func copyPathCommand(_ sender: Any?)
    func copyFilenameCommand(_ sender: Any?)
    func swapPanesCommand(_ sender: Any?)
    func clonePaneCommand(_ sender: Any?)
}

/// The Select menu (006 contracts/selection-ui.md), handled by the active pane. Select all is the
/// standard `selectAll:` (the list answers it; a text field keeps selecting its text).
@MainActor
@objc protocol SelectionCommands {
    func deselectAllCommand(_ sender: Any?)
    func selectSameKindCommand(_ sender: Any?)
    func invertSelectionCommand(_ sender: Any?)
    func selectFilesCommand(_ sender: Any?)
    func deselectFilesCommand(_ sender: Any?)
}

@MainActor
@objc protocol WindowCommands {
    func toggleHiddenFiles(_ sender: Any?)
    /// View › Show File Extensions (025): full names in the Name column; mirrors Settings › General.
    func toggleFileExtensions(_ sender: Any?)
    /// View › Show Function Key Bar (008), and the bar's own Hide item.
    func toggleFunctionKeyBar(_ sender: Any?)
    func hideFunctionKeyBar(_ sender: Any?)
    /// View › Show Thumbnails (033): the active pane's shown tab.
    func toggleThumbnailsCommand(_ sender: Any?)
    /// View › Show as Tree (035): the active pane's shown tab.
    func toggleTreeCommand(_ sender: Any?)
    /// View › Ribbon Mode (039): the active pane's shown tab.
    func toggleRibbonCommand(_ sender: Any?)
    /// View › Ribbon Full Screen (039): the active pane's ribbon on the whole screen.
    func ribbonFullScreenCommand(_ sender: Any?)
}

/// 050: archives (File › Archive, the item menu, View › Name Encoding); handled by the window controller.
@MainActor
@objc protocol ArchiveCommands {
    func archiveCommand(_ sender: Any?)
    func quickArchiveCommand(_ sender: Any?)
    func archiveEachCommand(_ sender: Any?)
    func extractCommand(_ sender: Any?)
    func testArchiveCommand(_ sender: Any?)
    func addPasswordCommand(_ sender: Any?)
    func changePasswordCommand(_ sender: Any?)
    func removePasswordCommand(_ sender: Any?)
    func openInPaneCommand(_ sender: Any?)
    func nameEncodingCommand(_ sender: Any?)
}

/// 035: a tree's commands on the pane whose list has the keyboard (View › Expand All Inside / Collapse All).
@MainActor
@objc protocol TreeCommands {
    func expandAllInsideCommand(_ sender: Any?)
    func collapseAllCommand(_ sender: Any?)
}

/// The viewer's and editor's commands (009, 010), handled by the viewer that has taken over the
/// main window's content.
@MainActor
@objc protocol ViewerCommands {
    func goToLineCommand(_ sender: Any?)
    func toggleWrapCommand(_ sender: Any?)
    /// F3 / F10 / Escape: back to the panes.
    func quitViewerCommand(_ sender: Any?)
    /// F4 in the viewer: Hex, and back to Text or Media.
    func toggleHexCommand(_ sender: Any?)
    /// F2 / ⌘S in the editor (010).
    func saveFileCommand(_ sender: Any?)
    /// F6: viewer → editor, editor → viewer, same file and place (011, Far Manager).
    func switchViewEditCommand(_ sender: Any?)
}

/// The command line and terminal under the panes (012 contracts/command-line-ui.md); handled by the
/// window controller. The ⌃ keys are live only while a pane's list has the keyboard, so a program in
/// the terminal (vim) gets them otherwise.
@MainActor
@objc protocol CommandLineCommands {
    func togglePanelsCommand(_ sender: Any?)
    func toggleOtherPaneCommand(_ sender: Any?)
    func shiftPanelsUpCommand(_ sender: Any?)
    func shiftPanelsDownCommand(_ sender: Any?)
    func moveDividerLeftCommand(_ sender: Any?)
    func moveDividerRightCommand(_ sender: Any?)
    func insertNameCommand(_ sender: Any?)
    func insertPathCommand(_ sender: Any?)
    func insertFolderCommand(_ sender: Any?)
    func previousCommandCommand(_ sender: Any?)
    func nextCommandCommand(_ sender: Any?)
    func searchHistoryCommand(_ sender: Any?)
    func interruptCommand(_ sender: Any?)
    func clearTerminalCommand(_ sender: Any?)
    func restartShellCommand(_ sender: Any?)
}

/// Far Manager's Info and Quick View panels (013 contracts/panels-ui.md); handled by the window
/// controller. The ⌃ keys are live only while a list or the panel has the keyboard.
@MainActor
@objc protocol PanelCommands {
    func infoPanelCommand(_ sender: Any?)
    func quickViewPanelCommand(_ sender: Any?)
    func calculateSizeCommand(_ sender: Any?)
}

/// Favourites (017 contracts/header-favorites-ui.md); handled by the window controller for the active
/// pane. ⌃D is live only while a pane's list has the keyboard, so the terminal keeps its ⌃D.
@MainActor
@objc protocol FavoriteCommands {
    func toggleFavoriteCommand(_ sender: Any?)
    func showFavoritesCommand(_ sender: Any?)
    func openFavoriteFromMenu(_ sender: Any?)
    /// 019: Go › Cloud Storage › ‹drive›.
    func openCloudDriveFromMenu(_ sender: Any?)
}

/// 020: Far's Change drive (⌥F1 / ⌥F2): a pane's location menu under its tab strip's location button.
/// Handled by the window controller; live only while a pane's list or a side panel has the keyboard.
@MainActor
@objc protocol LocationCommands {
    func showLeftLocationMenu(_ sender: Any?)
    func showRightLocationMenu(_ sender: Any?)
}

/// 024: Go › Go to Folder… (⇧⌘G, Finder's key): type a path into the active pane's path field.
/// Handled by the window controller.
@MainActor
@objc protocol GoToFolderCommands {
    func goToFolderCommand(_ sender: Any?)
}

/// 029: Edit › Find File… (⌥F7, Far's Alt+F7); handled by the window controller, live while a pane's list
/// has the keyboard (the terminal keeps the key).
@MainActor
@objc protocol FindCommands {
    func findFileCommand(_ sender: Any?)
}

/// 030: File › New Connection… (no key; ⇧F4 is the Connections list's and the location menu's), File › Edit
/// Connection… (⌥⌘E, FR-067), Go › Connections (⇧⌘K) and the Connections tab's function key cells; handled by
/// the window controller for the active pane.
@MainActor
@objc protocol ConnectionCommands {
    func newConnectionCommand(_ sender: Any?)
    func editConnectionCommand(_ sender: Any?)
    func goConnectionsCommand(_ sender: Any?)
    /// A Connections tab cell: the sender's tag is the `ConnectionsKey`'s index.
    func connectionsKeyCommand(_ sender: Any?)
}

/// 047: Go › Network (⌥⌘K): the active pane shows the Network list; handled by the window controller.
@MainActor
@objc protocol NetworkCommands {
    func goNetworkCommand(_ sender: Any?)
    /// 048: a function key cell of the Network list (its tag is the key).
    func networkKeyCommand(_ sender: Any?)
}

/// 031: the server tab commands of the File and Edit menus (contracts/server-menu-ui.md "Keys"), handled by the
/// active pane; enabled only on a connected server tab. A server right-click menu sends the same selectors with its
/// targets.
@MainActor
@objc protocol ServerItemCommands {
    func duplicateOnServerCommand(_ sender: Any?)
    func newFolderCommand(_ sender: Any?)
    func newFileCommand(_ sender: Any?)
    func newLinkCommand(_ sender: Any?)
    func downloadToCommand(_ sender: Any?)
    func copyAddressCommand(_ sender: Any?)
    func openInNewTabCommand(_ sender: Any?)
}

/// 031: Command › Open SSH Terminal Here (⌥⌘T) and the folder menu's Disconnect, handled by the window controller.
@MainActor
@objc protocol ServerWindowCommands {
    func openSSHTerminalCommand(_ sender: Any?)
    func disconnectCommand(_ sender: Any?)
}

/// The Tab menu (004 contracts/tabs-ui.md); handled by the window controller for the active pane.
@MainActor
@objc protocol TabCommands {
    func newTab(_ sender: Any?)
    func closeTab(_ sender: Any?)
    func reopenClosedTab(_ sender: Any?)
    func nextTab(_ sender: Any?)
    func previousTab(_ sender: Any?)
    func togglePinTab(_ sender: Any?)
    func closeOtherTabs(_ sender: Any?)
    func moveTabLeft(_ sender: Any?)
    func moveTabRight(_ sender: Any?)
    func moveTabToOtherPane(_ sender: Any?)
}

/// The menu bar, built in code. The file-changing commands are Copy (003), Move (007), Rename
/// (a Move in place, 008) and Move to Trash / Delete Permanently (022), which always ask first. No web links, no update checks.
@MainActor
enum MainMenu {
    static func make() -> NSMenu {
        let main = NSMenu()
        main.addItem(submenuItem(appMenu()))
        main.addItem(submenuItem(fileMenu()))
        main.addItem(submenuItem(editMenu()))
        main.addItem(submenuItem(selectMenu()))
        main.addItem(submenuItem(viewMenu()))
        main.addItem(submenuItem(goMenu()))
        main.addItem(submenuItem(commandMenu()))
        main.addItem(submenuItem(tabMenu()))
        let window = windowMenu()
        main.addItem(submenuItem(window))
        NSApp.windowsMenu = window
        return main
    }

    private static func submenuItem(_ menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: menu.title, action: nil, keyEquivalent: "")
        item.submenu = menu
        return item
    }

    private static func item(_ title: String, _ action: Selector?, _ key: String,
                             _ modifiers: NSEvent.ModifierFlags = .command) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        return item
    }

    private static func appMenu() -> NSMenu {
        let menu = NSMenu(title: "AFile Manager")
        menu.addItem(item(L10n.tr("menu.aboutAFileManager"), #selector(NSApplication.orderFrontStandardAboutPanel(_:)), ""))
        menu.addItem(.separator())
        // 014: the app delegate opens the Settings window (⌘, as in every macOS app).
        menu.addItem(item(L10n.tr("menu.settingsEllipsis"), #selector(AppDelegate.showSettings(_:)), ","))
        menu.addItem(.separator())
        menu.addItem(item(L10n.tr("menu.hideAFileManager"), #selector(NSApplication.hide(_:)), "h"))
        menu.addItem(item(L10n.tr("menu.hideOthers"), #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]))
        menu.addItem(item(L10n.tr("menu.showAll"), #selector(NSApplication.unhideAllApplications(_:)), ""))
        menu.addItem(.separator())
        menu.addItem(item(L10n.tr("menu.quitAFileManager"), #selector(NSApplication.terminate(_:)), "q"))
        return menu
    }

    private static func shortcutItem(_ title: String, _ action: Selector, _ shortcut: Shortcut?) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        if let shortcut { KeyEquivalents.apply(shortcut, to: item) }
        return item
    }

    /// FileManager's File menu items (002 FR-021) plus Copy… (003 FR-001). Open's key is Return,
    /// handled by the table, so the item shows none.
    private static func fileMenu() -> NSMenu {
        let menu = NSMenu(title: L10n.tr("menu.title.file"))
        menu.addItem(shortcutItem(L10n.tr("menu.open"), #selector(ItemCommands.openItem(_:)), nil))
        // F3 opens the file in the app's own viewer (009), never in another app.
        menu.addItem(shortcutItem(L10n.tr("menu.view"), #selector(ItemCommands.viewCommand(_:)), .view))
        // F4 edits it in the app's own editor (010); ⌘S saves there.
        menu.addItem(shortcutItem(L10n.tr("menu.edit"), #selector(ItemCommands.editCommand(_:)), .edit))
        menu.addItem(item(L10n.tr("menu.save"), #selector(ViewerCommands.saveFileCommand(_:)), "s"))
        menu.addItem(.separator())
        menu.addItem(shortcutItem(RemoteText.menuNew, #selector(ConnectionCommands.newConnectionCommand(_:)), nil))
        // FR-067: the active server tab's connection (or the Connections tab's cursor connection).
        menu.addItem(shortcutItem(RemoteText.menuEdit, #selector(ConnectionCommands.editConnectionCommand(_:)),
                                  .editConnection))
        menu.addItem(.separator())
        menu.addItem(shortcutItem(L10n.tr("menu.copyEllipsis"), #selector(ItemCommands.copyCommand(_:)), .copy))
        menu.addItem(shortcutItem(L10n.tr("menu.moveEllipsis"), #selector(ItemCommands.moveCommand(_:)), .move))
        menu.addItem(shortcutItem(L10n.tr("menu.renameEllipsis"), #selector(ItemCommands.renameCommand(_:)), .rename))
        // 031: server tabs only (dimmed elsewhere, so F7 / ⇧F4 / ⌥F6 / ⇧F5 reach the Connections list and the viewer).
        menu.addItem(shortcutItem(L10n.tr("srv.menu.duplicate"), #selector(ServerItemCommands.duplicateOnServerCommand(_:)),
                                  .duplicateOnServer))
        menu.addItem(shortcutItem(L10n.tr("srv.menu.newFolder"), #selector(ServerItemCommands.newFolderCommand(_:)), .newFolder))
        menu.addItem(shortcutItem(L10n.tr("srv.menu.newFile"), #selector(ServerItemCommands.newFileCommand(_:)), .newFile))
        menu.addItem(shortcutItem(L10n.tr("srv.menu.newLink"), #selector(ServerItemCommands.newLinkCommand(_:)), .newLink))
        menu.addItem(shortcutItem(L10n.tr("srv.menu.downloadChoose"), #selector(ServerItemCommands.downloadToCommand(_:)), nil))
        // 022: Finder's keys here; F8 / ⇧F8 (and ⌦ / ⇧⌦) are handled by the list itself.
        menu.addItem(shortcutItem(DeleteText.moveToTrashMenu, #selector(ItemCommands.moveToTrashCommand(_:)),
                                  .moveToTrashMenu))
        menu.addItem(shortcutItem(DeleteText.deletePermanentlyMenu,
                                  #selector(ItemCommands.deletePermanentlyCommand(_:)), .deletePermanentlyMenu))
        // F6 between the viewer and the editor (011). After Move… (also F6): with the panes shown,
        // Move… matches first; with a file view shown, Move… is dimmed and F6 reaches this item
        // or the viewer's own key handling. Retitled by the viewer's validation.
        let switchItem = item(FileViewMode.viewer.switchTitle, #selector(ViewerCommands.switchViewEditCommand(_:)),
                              String(Character(UnicodeScalar(NSF6FunctionKey)!)), [])
        menu.addItem(switchItem)
        menu.addItem(.separator())
        menu.addItem(submenuItem(archiveMenu()))
        menu.addItem(.separator())
        menu.addItem(shortcutItem(L10n.tr("menu.showInFinder"), #selector(ItemCommands.showInFinderCommand(_:)), .showInFinder))
        menu.addItem(shortcutItem(L10n.tr("menu.openTerminalHere"), #selector(ItemCommands.openTerminalHereCommand(_:)), .openTerminalHere))
        menu.addItem(.separator())
        menu.addItem(shortcutItem(L10n.tr("menu.getInfo"), #selector(ItemCommands.getInfoCommand(_:)), .getInfo))
        menu.addItem(shortcutItem(L10n.tr("menu.quickLook"), #selector(ItemCommands.quickLookCommand(_:)), .quickLook))
        return menu
    }

    /// 050 FR-122: File › Archive, each item enabled by the same rule as its key. ⇧F1 / ⇧F2 are second keys for
    /// Archive… and Extract… (hidden alternates, as Far's).
    static func archiveMenu() -> NSMenu {
        let menu = NSMenu(title: ArchiveText.menuSubmenu)
        menu.addItem(shortcutItem(ArchiveText.menuArchive, #selector(ArchiveCommands.archiveCommand(_:)), .archive))
        let archiveAlt = shortcutItem(ArchiveText.menuArchive, #selector(ArchiveCommands.archiveCommand(_:)), .archiveAlt)
        archiveAlt.isAlternate = false
        archiveAlt.isHidden = true
        archiveAlt.allowsKeyEquivalentWhenHidden = true
        menu.addItem(archiveAlt)
        menu.addItem(shortcutItem(ArchiveText.menuQuick, #selector(ArchiveCommands.quickArchiveCommand(_:)), .quickArchive))
        menu.addItem(shortcutItem(ArchiveText.menuEachOwn, #selector(ArchiveCommands.archiveEachCommand(_:)), nil))
        menu.addItem(.separator())
        menu.addItem(shortcutItem(ArchiveText.menuExtract, #selector(ArchiveCommands.extractCommand(_:)), .extract))
        let extractAlt = shortcutItem(ArchiveText.menuExtract, #selector(ArchiveCommands.extractCommand(_:)), .extractAlt)
        extractAlt.isHidden = true
        extractAlt.allowsKeyEquivalentWhenHidden = true
        menu.addItem(extractAlt)
        menu.addItem(shortcutItem(ArchiveText.menuTest, #selector(ArchiveCommands.testArchiveCommand(_:)), nil))
        menu.addItem(shortcutItem(ArchiveText.menuOpenInPane, #selector(ArchiveCommands.openInPaneCommand(_:)), .openInPane))
        menu.addItem(.separator())
        menu.addItem(shortcutItem(ArchiveText.menuAddPassword, #selector(ArchiveCommands.addPasswordCommand(_:)), nil))
        menu.addItem(shortcutItem(ArchiveText.menuChangePassword, #selector(ArchiveCommands.changePasswordCommand(_:)), nil))
        menu.addItem(shortcutItem(ArchiveText.menuRemovePassword, #selector(ArchiveCommands.removePasswordCommand(_:)), nil))
        return menu
    }

    /// 050 FR-005: View › Name Encoding (an open archive's legacy names).
    static func nameEncodingItem() -> NSMenuItem {
        let encoding = NSMenuItem(title: ArchiveText.nameEncodingMenu, action: nil, keyEquivalent: "")
        let encodings = NSMenu(title: ArchiveText.nameEncodingMenu)
        let auto = NSMenuItem(title: ArchiveText.nameEncodingAuto, action: #selector(ArchiveCommands.nameEncodingCommand(_:)),
                              keyEquivalent: "")
        encodings.addItem(auto)
        for value in NameEncoding.allCases {
            let item = NSMenuItem(title: value.label, action: #selector(ArchiveCommands.nameEncodingCommand(_:)), keyEquivalent: "")
            item.representedObject = value.rawValue
            encodings.addItem(item)
        }
        encoding.submenu = encodings
        return encoding
    }

    private static func editMenu() -> NSMenu {
        let menu = NSMenu(title: L10n.tr("menu.title.edit"))
        // The viewer's text (009): copy and the system find bar.
        menu.addItem(item(L10n.tr("menu.copy"), #selector(NSText.copy(_:)), "c"))
        // 012: into the command line from the panes; the terminal and text views paste natively.
        menu.addItem(item(L10n.tr("menu.paste"), #selector(NSText.paste(_:)), "v"))
        menu.addItem(.separator())
        menu.addItem(findItem(L10n.tr("menu.findEllipsis"), .showFindInterface, "f"))
        menu.addItem(findItem(L10n.tr("menu.findNext"), .nextMatch, "g"))
        menu.addItem(findItem(L10n.tr("menu.findPrevious"), .previousMatch, "g", [.command, .shift]))
        menu.addItem(shortcutItem(FindText.menu, #selector(FindCommands.findFileCommand(_:)), .findFile))
        menu.addItem(.separator())
        menu.addItem(shortcutItem(L10n.tr("menu.copyPath"), #selector(ItemCommands.copyPathCommand(_:)), .copyPath))
        menu.addItem(shortcutItem(L10n.tr("menu.copyFilename"), #selector(ItemCommands.copyFilenameCommand(_:)), nil))
        menu.addItem(shortcutItem(L10n.tr("srv.menu.copyAddress"), #selector(ServerItemCommands.copyAddressCommand(_:)), nil))
        return menu
    }

    private static func findItem(_ title: String, _ action: NSTextFinder.Action, _ key: String,
                                 _ modifiers: NSEvent.ModifierFlags = .command) -> NSMenuItem {
        let item = item(title, #selector(NSResponder.performTextFinderAction(_:)), key, modifiers)
        item.tag = action.rawValue
        return item
    }

    /// FileManager's Select menu (between Edit and View). The bare keys are live only while a
    /// pane's list has the keyboard (the pane validates them).
    private static func selectMenu() -> NSMenu {
        let menu = NSMenu(title: L10n.tr("menu.title.select"))
        menu.addItem(shortcutItem(SelectionText.selectAll, #selector(NSResponder.selectAll(_:)), .selectAll))
        menu.addItem(shortcutItem(SelectionText.deselectAll, #selector(SelectionCommands.deselectAllCommand(_:)), .deselectAll))
        menu.addItem(shortcutItem(SelectionText.sameKindLabel(nil), #selector(SelectionCommands.selectSameKindCommand(_:)),
                                  .selectSameKind))
        menu.addItem(shortcutItem(SelectionText.invert, #selector(SelectionCommands.invertSelectionCommand(_:)), .invertSelection))
        menu.addItem(.separator())
        menu.addItem(shortcutItem(SelectionText.selectFiles, #selector(SelectionCommands.selectFilesCommand(_:)), .selectFiles))
        menu.addItem(shortcutItem(SelectionText.deselectFiles, #selector(SelectionCommands.deselectFilesCommand(_:)), .deselectFiles))
        return menu
    }

    private static func viewMenu() -> NSMenu {
        let menu = NSMenu(title: L10n.tr("menu.title.view"))
        menu.addItem(item(L10n.tr("menu.sortByName"), #selector(PaneCommands.sortByName(_:)), "1"))
        menu.addItem(item(L10n.tr("menu.sortByExt"), #selector(PaneCommands.sortByExt(_:)), "2"))
        menu.addItem(item(L10n.tr("menu.sortBySize"), #selector(PaneCommands.sortBySize(_:)), "3"))
        menu.addItem(item(L10n.tr("menu.sortByModified"), #selector(PaneCommands.sortByModified(_:)), "4"))
        menu.addItem(.separator())
        menu.addItem(item(L10n.tr("menu.showHiddenFiles"), #selector(WindowCommands.toggleHiddenFiles(_:)), ".", [.command, .shift]))
        // 033: per tab, right after Show Hidden Files (Board 2); ⌃⇧⌘T because ⌃⌘T is Add to Favorites (research R1).
        menu.addItem(shortcutItem(ThumbnailText.menuTitle, #selector(WindowCommands.toggleThumbnailsCommand(_:)),
                                  .showThumbnails))
        // 035: per tab, right after Show Thumbnails (Menus board); ⌥→ / ⌥← act on the tree with the keyboard.
        menu.addItem(shortcutItem(TreeText.menuTitle, #selector(WindowCommands.toggleTreeCommand(_:)), .showTree))
        menu.addItem(shortcutItem(TreeText.expandAllInside, #selector(TreeCommands.expandAllInsideCommand(_:)),
                                  .treeExpandAll))
        menu.addItem(shortcutItem(TreeText.collapseAll, #selector(TreeCommands.collapseAllCommand(_:)), .treeCollapseAll))
        // 039: per tab, after Show as Tree and its commands; its full screen only in ribbon mode.
        menu.addItem(shortcutItem(RibbonText.menuTitle, #selector(WindowCommands.toggleRibbonCommand(_:)), .ribbonMode))
        menu.addItem(shortcutItem(RibbonText.fullScreenMenuTitle, #selector(WindowCommands.ribbonFullScreenCommand(_:)),
                                  .ribbonFullScreen))
        menu.addItem(item(L10n.tr("menu.showFileExtensions"), #selector(WindowCommands.toggleFileExtensions(_:)), ""))
        menu.addItem(item(L10n.tr("menu.showFunctionKeyBar"), #selector(WindowCommands.toggleFunctionKeyBar(_:)), ""))
        menu.addItem(item(L10n.tr("menu.wrapLines"), #selector(ViewerCommands.toggleWrapCommand(_:)), "w", [.command, .option]))
        menu.addItem(.separator())
        // 012 (Far Ctrl+O, Ctrl+Up / Ctrl+Down, Ctrl+P). Far's Ctrl+Up makes the panels shorter, so it
        // grows the terminal; ⌃↑ / ⌃↓ also work from the list (Mission Control takes them by default).
        let up = String(Character(UnicodeScalar(NSUpArrowFunctionKey)!))
        let down = String(Character(UnicodeScalar(NSDownArrowFunctionKey)!))
        menu.addItem(item(CommandLineText.panelsMenuTitle, #selector(CommandLineCommands.togglePanelsCommand(_:)), "o", [.control]))
        menu.addItem(item(CommandLineText.growTerminal, #selector(CommandLineCommands.shiftPanelsUpCommand(_:)), up, [.command, .option]))
        menu.addItem(item(CommandLineText.shrinkTerminal, #selector(CommandLineCommands.shiftPanelsDownCommand(_:)), down, [.command, .option]))
        // 032: the same keys sideways move the divider between the panels.
        let left = String(Character(UnicodeScalar(NSLeftArrowFunctionKey)!))
        let right = String(Character(UnicodeScalar(NSRightArrowFunctionKey)!))
        menu.addItem(item(CommandLineText.moveDividerLeft, #selector(CommandLineCommands.moveDividerLeftCommand(_:)), left, [.command, .option]))
        menu.addItem(item(CommandLineText.moveDividerRight, #selector(CommandLineCommands.moveDividerRightCommand(_:)), right, [.command, .option]))
        menu.addItem(item(L10n.tr("menu.hideOtherPane"), #selector(CommandLineCommands.toggleOtherPaneCommand(_:)), "p", [.control]))
        menu.addItem(.separator())
        // 013 (Far Ctrl+L / Ctrl+Q): the side opposite the active pane shows information about it.
        menu.addItem(shortcutItem(PanelText.menuTitle(.info), #selector(PanelCommands.infoPanelCommand(_:)), .infoPanel))
        menu.addItem(shortcutItem(PanelText.menuTitle(.quickView), #selector(PanelCommands.quickViewPanelCommand(_:)),
                                  .quickViewPanel))
        menu.addItem(shortcutItem(PanelText.calculateSize, #selector(PanelCommands.calculateSizeCommand(_:)), .calculateSize))
        menu.addItem(.separator())
        menu.addItem(item(L10n.tr("menu.refresh"), #selector(PaneCommands.refresh(_:)), "r"))
        menu.addItem(nameEncodingItem())
        menu.addItem(.separator())
        menu.addItem(shortcutItem(L10n.tr("menu.swapPanes"), #selector(ItemCommands.swapPanesCommand(_:)), .swapPanes))
        menu.addItem(shortcutItem(L10n.tr("menu.clonePane"), #selector(ItemCommands.clonePaneCommand(_:)), .clonePane))
        return menu
    }

    private static func goMenu() -> NSMenu {
        let menu = NSMenu(title: L10n.tr("menu.title.go"))
        let up = String(Character(UnicodeScalar(NSUpArrowFunctionKey)!))
        menu.addItem(item(L10n.tr("menu.enclosingFolder"), #selector(PaneCommands.goToEnclosingFolder(_:)), up))
        // 024: Finder's Go to Folder key; the viewer's Find Previous (⇧⌘G) is enabled only in the viewer.
        menu.addItem(item(PathEditText.goToFolder, #selector(GoToFolderCommands.goToFolderCommand(_:)), "g",
                          [.command, .shift]))
        // Tab itself is handled by the pane's table; this item documents it and works from the menu.
        menu.addItem(item(L10n.tr("menu.switchPane"), #selector(PaneCommands.switchPane(_:)), "\t", []))
        menu.addItem(.separator())
        // 017: retitled "Remove from Favorites" by validation when the active folder is one.
        menu.addItem(shortcutItem(FavoriteText.add, #selector(FavoriteCommands.toggleFavoriteCommand(_:)), .toggleFavorite))
        menu.addItem(shortcutItem(FavoriteText.show, #selector(FavoriteCommands.showFavoritesCommand(_:)), .showFavorites))
        let favorites = NSMenuItem(title: FavoriteText.submenu, action: nil, keyEquivalent: "")
        let submenu = NSMenu(title: FavoriteText.submenu)
        submenu.delegate = FavoriteMenus.goMenuFiller
        favorites.submenu = submenu
        menu.addItem(favorites)
        // 019: the cloud drives on this Mac, found when the submenu opens.
        let cloud = NSMenuItem(title: CloudText.section, action: nil, keyEquivalent: "")
        let cloudMenu = NSMenu(title: CloudText.section)
        cloudMenu.delegate = FavoriteMenus.cloudMenuFiller
        cloud.submenu = cloudMenu
        menu.addItem(cloud)
        // 030 FR-027: the active pane's Connections tab.
        menu.addItem(shortcutItem(RemoteText.goConnections, #selector(ConnectionCommands.goConnectionsCommand(_:)),
                                  .goConnections))
        // 047: the active pane's Network list.
        menu.addItem(shortcutItem(NetworkText.network, #selector(NetworkCommands.goNetworkCommand(_:)), .goNetwork))
        menu.addItem(.separator())
        menu.addItem(item(L10n.tr("menu.goToLineEllipsis"), #selector(ViewerCommands.goToLineCommand(_:)), "l"))
        return menu
    }

    /// The command line (012, Far Manager's command-line keys).
    private static func commandMenu() -> NSMenu {
        let menu = NSMenu(title: L10n.tr("menu.title.command"))
        let f8 = String(Character(UnicodeScalar(NSF8FunctionKey)!))
        menu.addItem(item(CommandInsertion.activeName.title, #selector(CommandLineCommands.insertNameCommand(_:)), "\r", [.control]))
        menu.addItem(item(CommandInsertion.activeFullPath.title, #selector(CommandLineCommands.insertPathCommand(_:)), "f", [.control]))
        menu.addItem(item(CommandInsertion.activeFolder.title, #selector(CommandLineCommands.insertFolderCommand(_:)), ""))
        menu.addItem(.separator())
        menu.addItem(item(L10n.tr("menu.previousCommand"), #selector(CommandLineCommands.previousCommandCommand(_:)), "e", [.control]))
        menu.addItem(item(L10n.tr("menu.nextCommand"), #selector(CommandLineCommands.nextCommandCommand(_:)), "x", [.control]))
        menu.addItem(item(L10n.tr("menu.searchHistory"), #selector(CommandLineCommands.searchHistoryCommand(_:)), f8, [.option]))
        menu.addItem(.separator())
        menu.addItem(item(L10n.tr("menu.interrupt"), #selector(CommandLineCommands.interruptCommand(_:)), "c", [.control]))
        menu.addItem(item(L10n.tr("menu.clearTerminal"), #selector(CommandLineCommands.clearTerminalCommand(_:)), "k"))
        menu.addItem(item(L10n.tr("menu.restartShell"), #selector(CommandLineCommands.restartShellCommand(_:)), ""))
        menu.addItem(.separator())
        // 031: a shell on the server in its own window (research R9).
        menu.addItem(shortcutItem(L10n.tr("sftp.term.open"), #selector(ServerWindowCommands.openSSHTerminalCommand(_:)),
                                  .openSSHTerminal))
        return menu
    }

    /// FileManager's Tab menu with its macOS keys, plus the moves (spec Clarifications).
    private static func tabMenu() -> NSMenu {
        let menu = NSMenu(title: L10n.tr("menu.title.tab"))
        let left = String(Character(UnicodeScalar(NSLeftArrowFunctionKey)!))
        let right = String(Character(UnicodeScalar(NSRightArrowFunctionKey)!))
        menu.addItem(item(L10n.tr("menu.newTab"), #selector(TabCommands.newTab(_:)), "t"))
        menu.addItem(item(L10n.tr("menu.closeTab"), #selector(TabCommands.closeTab(_:)), "w"))
        menu.addItem(item(L10n.tr("menu.reopenClosedTab"), #selector(TabCommands.reopenClosedTab(_:)), "t", [.command, .shift]))
        menu.addItem(.separator())
        // ⌃Tab / ⌃⇧Tab are also handled by the list itself (research R9). ⌥⌘← / ⌥⌘→ move the panel divider (032).
        menu.addItem(item(L10n.tr("menu.nextTab"), #selector(TabCommands.nextTab(_:)), "\t", [.control]))
        menu.addItem(item(L10n.tr("menu.previousTab"), #selector(TabCommands.previousTab(_:)), "\t", [.control, .shift]))
        menu.addItem(.separator())
        menu.addItem(item(L10n.tr("menu.pinTab"), #selector(TabCommands.togglePinTab(_:)), ""))
        menu.addItem(item(L10n.tr("menu.closeOtherTabs"), #selector(TabCommands.closeOtherTabs(_:)), ""))
        menu.addItem(.separator())
        menu.addItem(item(L10n.tr("menu.moveTabLeft"), #selector(TabCommands.moveTabLeft(_:)), left, [.control, .shift, .command]))
        menu.addItem(item(L10n.tr("menu.moveTabRight"), #selector(TabCommands.moveTabRight(_:)), right, [.control, .shift, .command]))
        menu.addItem(item(L10n.tr("menu.moveTabToOtherPane"), #selector(TabCommands.moveTabToOtherPane(_:)), ""))
        // 020: each pane's location menu (Far Alt+F1 / Alt+F2, cmdr ⌥F1 / ⌥F2).
        menu.addItem(.separator())
        menu.addItem(shortcutItem(LocationText.menuTitle(.left), #selector(LocationCommands.showLeftLocationMenu(_:)),
                                  .leftLocation))
        menu.addItem(shortcutItem(LocationText.menuTitle(.right), #selector(LocationCommands.showRightLocationMenu(_:)),
                                  .rightLocation))
        return menu
    }

    private static func windowMenu() -> NSMenu {
        let menu = NSMenu(title: L10n.tr("menu.title.window"))
        menu.addItem(item(L10n.tr("menu.minimize"), #selector(NSWindow.performMiniaturize(_:)), "m"))
        menu.addItem(item(L10n.tr("menu.zoom"), #selector(NSWindow.performZoom(_:)), ""))
        return menu
    }
}

/// Favourite menu items shared by the ★▾ menu and Go › Favorites (017).
@MainActor
enum FavoriteMenus {
    /// Fills Go › Favorites each time it opens (its items go to the window controller).
    static let goMenuFiller = GoFavoritesFiller()
    /// 019: fills Go › Cloud Storage each time it opens.
    static let cloudMenuFiller = GoCloudFiller()

    /// 019: one item per cloud drive on this Mac (a cheap look at ~/Library/CloudStorage's names, made
    /// now, when a menu opens: no watching). Empty when there is none, so nothing is shown.
    static func cloudItems(action: Selector, target: AnyObject?) -> [NSMenuItem] {
        let drives = CloudDrives.discover()
        return zip(drives, CloudDrives.menuTitles(drives)).map { drive, title in
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = target
            item.representedObject = drive.path
            item.toolTip = drive.path
            item.image = NSImage(systemSymbolName: "icloud", accessibilityDescription: nil)
            return item
        }
    }

    /// One favourite: its name, its path as the tooltip; a folder that isn't there is dimmed (but still
    /// enabled, so picking it explains why, FR-019).
    static func item(for favorite: Favorite, action: Selector, target: AnyObject?) -> NSMenuItem {
        let item = NSMenuItem(title: favorite.name, action: action, keyEquivalent: "")
        item.target = target
        item.representedObject = favorite.path
        let status = FavoriteStatus.of(path: favorite.path)
        item.toolTip = FavoriteText.chipTooltip(path: favorite.path, status: status)
        if !status.isAvailable {
            item.attributedTitle = NSAttributedString(string: favorite.name, attributes: [
                .foregroundColor: NSColor.tertiaryLabelColor,
                .font: NSFont.menuFont(ofSize: 0),
            ])
        }
        let icon = NSImage(systemSymbolName: status.isAvailable ? "folder" : "folder.badge.questionmark",
                           accessibilityDescription: nil)
        item.image = icon
        return item
    }
}

/// Go › Favorites, rebuilt when it opens: no observer, nothing kept up to date in the background.
@MainActor
final class GoFavoritesFiller: NSObject, NSMenuDelegate {
    weak var book: FavoritesBook?

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let items = book?.items ?? []
        if items.isEmpty {
            let none = NSMenuItem(title: FavoriteText.none, action: nil, keyEquivalent: "")
            none.isEnabled = false
            menu.addItem(none)
        }
        for favorite in items {
            menu.addItem(FavoriteMenus.item(for: favorite, action: #selector(FavoriteCommands.openFavoriteFromMenu(_:)),
                                            target: nil))
        }
    }
}

/// 019: Go › Cloud Storage, rebuilt when it opens. With no drive it says so, disabled.
@MainActor
final class GoCloudFiller: NSObject, NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let items = FavoriteMenus.cloudItems(action: #selector(FavoriteCommands.openCloudDriveFromMenu(_:)), target: nil)
        if items.isEmpty {
            let none = NSMenuItem(title: CloudText.noneFound, action: nil, keyEquivalent: "")
            none.isEnabled = false
            none.toolTip = CloudText.noneFoundTooltip
            menu.addItem(none)
        }
        for item in items { menu.addItem(item) }
    }
}
