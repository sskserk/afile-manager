import Foundation
import Testing
@testable import BrowserCore

// 031 (T012): the server right-click menus as data (boards 7.1, 7.2; contracts/server-menu-ui.md).

@Suite struct ServerMenuTests {
    typealias Item = ServerMenuItem

    func context(_ place: ServerMenuContext.Place, name: String = "release-2.4.tar.gz", size: Int64? = 18_200_000,
                 shell: ShellAvailability = .available, other: OtherPane = .localFolder("dist"),
                 connected: Bool = true, canChange: Bool = true, clipboard: Bool = false, hidden: Bool = false,
                 canClose: Bool = true) -> ServerMenuContext {
        ServerMenuContext(place: place, primaryName: name, primarySize: size, folderPath: "/var/www",
                          connectionName: "Build server", connected: connected, shell: shell, other: other,
                          canChange: canChange, clipboardHasFiles: clipboard, showsHidden: hidden, canCloseTab: canClose)
    }

    /// The items in order, with `nil` for a separator (the header left out).
    func layout(_ rows: [ServerMenuRow]) -> [Item?] {
        rows.compactMap { row in
            switch row {
            case .header: return Optional<Item?>.none
            case .separator: return .some(nil)
            case .item(let entry): return .some(entry.item)
            }
        }
    }

    func entry(_ rows: [ServerMenuRow], _ item: Item) -> ServerMenuEntry? {
        for row in rows { if case .item(let entry) = row, entry.item == item { return entry } }
        return nil
    }

    func header(_ rows: [ServerMenuRow]) -> String? {
        if case .header(let text)? = rows.first { return text }
        return nil
    }

    // MARK: Board 7.1: a file

    @Test func fileMenuMatchesTheBoard() {
        let rows = ServerMenus.rows(context(.items([.file])))
        #expect(header(rows) == "release-2.4.tar.gz · " + SizeText.string(bytes: 18_200_000))
        #expect(layout(rows) == [
            nil, .view, .edit, nil,
            .transfer, .downloadTo, .move, .duplicate, .rename, nil,
            .newFolder, .newFile, .newLink, nil,
            .permissions, .calculateSize, nil,
            .copyPath, .copyAddress, .copyName, nil,
            .insertPath, .openSSHTerminal, nil,
            .deletePermanently,
        ])
        #expect(entry(rows, .transfer)?.title == "Download to “dist”")
        #expect(entry(rows, .move)?.title == "Move to “dist”")
        #expect(entry(rows, .downloadTo)?.title == "Download to…")
        #expect(entry(rows, .duplicate)?.title == "Duplicate on Server")
        #expect(entry(rows, .permissions)?.title == "Permissions and Info…")
        #expect(entry(rows, .copyAddress)?.title == "Copy as user@host:/path")
        #expect(entry(rows, .deletePermanently)?.title == "Delete Permanently…")
        #expect(entry(rows, .insertPath)?.title == "Insert Path in Terminal")
        #expect(entry(rows, .openSSHTerminal)?.title == "Open SSH Terminal Here")
    }

    /// Every item shows the key it mirrors (board 7.1's column).
    @Test func keysShown() {
        let rows = ServerMenus.rows(context(.items([.file])))
        let keys: [Item: Shortcut?] = [
            .view: Shortcut(.f3), .edit: Shortcut(.f4), .transfer: Shortcut(.f5), .downloadTo: nil, .move: Shortcut(.f6),
            .duplicate: Shortcut(.f5, shift: true), .rename: Shortcut(.f6, shift: true), .newFolder: Shortcut(.f7),
            .newFile: Shortcut(.f4, shift: true), .newLink: Shortcut(.f6, option: true),
            .permissions: Shortcut(.character("i"), command: true), .calculateSize: Shortcut(.f3, option: true),
            .copyPath: Shortcut(.character("c"), command: true, option: true), .copyAddress: nil, .copyName: nil,
            .insertPath: Shortcut(.character("f"), control: true),
            .openSSHTerminal: Shortcut(.character("t"), command: true, option: true), .deletePermanently: Shortcut(.f8),
        ]
        for (item, key) in keys { #expect(entry(rows, item)?.shortcut == key, "\(item)") }
        for row in rows { if case .item(let e) = row { #expect(e.enabled, "\(e.item)") } }
    }

    @Test func linkIsLikeAFile() {
        #expect(layout(ServerMenus.rows(context(.items([.linkToFile])))) == layout(ServerMenus.rows(context(.items([.file])))))
    }

    // MARK: Board 7.2

    @Test func folderMenu() {
        let rows = ServerMenus.rows(context(.items([.folder]), name: "releases", size: nil))
        #expect(header(rows) == "releases")
        #expect(layout(rows) == [
            nil, .open, .openInNewTab, nil,
            .transfer, .downloadTo, .move, .duplicate, .rename, nil,
            .newFolder, .newFile, .newLink, nil,
            .permissions, .calculateSize, nil,
            .copyPath, .copyAddress, .copyName, nil,
            .openSSHTerminal, nil,
            .deletePermanently,
        ])
        #expect(entry(rows, .open)?.shortcut == Shortcut(.character("\r")))
        #expect(entry(rows, .openInNewTab)?.shortcut == Shortcut(.character("\r"), command: true))
        #expect(entry(rows, .open)?.title == "Open" && entry(rows, .openInNewTab)?.title == "Open in New Tab")
    }

    @Test func severalSelected() {
        let rows = ServerMenus.rows(context(.items([.folder, .folder, .file])))
        #expect(header(rows) == "3 items")
        #expect(layout(rows) == [
            nil, .transfer, .downloadTo, .move, .duplicate, nil,
            .permissions, .calculateSize, nil,
            .copyPath, .copyAddress, .copyName, nil,
            .deletePermanently,
        ])
        #expect(entry(rows, .transfer)?.title == "Download 3 Items to “dist”")
        #expect(entry(rows, .downloadTo)?.title == "Download 3 Items to…")
        #expect(entry(rows, .move)?.title == "Move 3 Items to “dist”")
        #expect(entry(rows, .copyPath)?.title == "Copy Paths")
        #expect(entry(rows, .copyName)?.title == "Copy Names")
        #expect(entry(rows, .deletePermanently)?.title == "Delete 3 Items Permanently…")
        // One-item actions leave.
        for item in [Item.edit, .rename, .newLink, .view, .insertPath, .openSSHTerminal] {
            #expect(entry(rows, item) == nil, "\(item)")
        }
    }

    @Test func emptySpace() {
        let rows = ServerMenus.rows(context(.emptySpace, hidden: true))
        #expect(header(rows) == "/var/www")
        #expect(layout(rows) == [
            nil, .newFolder, .newFile, .uploadFromClipboard, nil,
            .reload, .showHiddenFiles, .showThumbnails, .showTree, nil, // 033, 035: dimmed on servers
            .copyFolderPath, nil,
            .openSSHTerminal, .editConnection, .disconnect,
        ])
        #expect(entry(rows, .showHiddenFiles)?.checked == true)
        #expect(entry(rows, .showThumbnails)?.enabled == false)
        #expect(entry(rows, .uploadFromClipboard)?.enabled == false)
        #expect(entry(rows, .uploadFromClipboard)?.shortcut == Shortcut(.character("v"), command: true))
        #expect(entry(rows, .reload)?.shortcut == Shortcut(.character("r"), command: true))
        #expect(entry(rows, .showHiddenFiles)?.shortcut == Shortcut(.character("."), command: true, shift: true))
        #expect(entry(rows, .copyFolderPath)?.shortcut == Shortcut(.character("c"), command: true, option: true))
        #expect(entry(rows, .editConnection)?.shortcut == Shortcut(.character("e"), command: true, option: true))
        #expect(entry(rows, .disconnect)?.shortcut == nil)
        #expect(entry(rows, .copyFolderPath)?.title == "Copy Folder Path")
        let withFiles = ServerMenus.rows(context(.emptySpace, clipboard: true))
        #expect(entry(withFiles, .uploadFromClipboard)?.enabled == true)
        #expect(entry(withFiles, .showHiddenFiles)?.checked == false)
    }

    @Test func connectionLost() {
        let item = ServerMenus.rows(context(.items([.file]), connected: false))
        #expect(header(item) == "Build server · not connected")
        #expect(layout(item) == [nil, .reconnect, nil, .copyPath, .copyAddress, .copyName, nil, .editConnection, .closeTab])
        #expect(entry(item, .reconnect)?.shortcut == Shortcut(.character("r"), command: true))
        #expect(entry(item, .closeTab)?.shortcut == Shortcut(.character("w"), command: true))
        #expect(entry(item, .reconnect)?.title == "Reconnect")
        let space = ServerMenus.rows(context(.emptySpace, connected: false, canClose: false))
        #expect(layout(space) == [nil, .reconnect, nil, .copyFolderPath, nil, .editConnection, .closeTab])
        #expect(entry(space, .closeTab)?.enabled == false)
        // Shell items never appear there.
        #expect(entry(item, .openSSHTerminal) == nil && entry(item, .duplicate) == nil)
    }

    // MARK: Rules

    @Test func shellItemsAreHiddenNotGreyed() {
        for shell in [ShellAvailability.sftpOnly, .unknown] {
            let rows = ServerMenus.rows(context(.items([.file]), shell: shell))
            #expect(entry(rows, .duplicate) == nil, "\(shell)")
            #expect(entry(rows, .openSSHTerminal) == nil, "\(shell)")
            // Calculate Size walks over SFTP: no shell needed (research R2).
            #expect(entry(rows, .calculateSize)?.enabled == true)
            #expect(entry(rows, .transfer)?.title == "Download to “dist”")
            let space = ServerMenus.rows(context(.emptySpace, shell: shell))
            #expect(entry(space, .openSSHTerminal) == nil)
            // Same server: Copy to needs `cp -R`; Move to is a rename.
            let same = ServerMenus.rows(context(.items([.file]), shell: shell, other: .sameServer("releases")))
            #expect(entry(same, .transfer) == nil)
            #expect(entry(same, .move)?.title == "Move to “releases”")
        }
        #expect(ServerMenus.needsShell(.duplicate, other: .localFolder("x")))
        #expect(ServerMenus.needsShell(.transfer, other: .sameServer("x")))
        #expect(!ServerMenus.needsShell(.transfer, other: .localFolder("x")))
        #expect(!ServerMenus.needsShell(.calculateSize, other: .localFolder("x")))
    }

    @Test func otherPaneNamesTheTarget() {
        let same = ServerMenus.rows(context(.items([.file]), other: .sameServer("releases")))
        #expect(entry(same, .transfer)?.title == "Copy to “releases”")
        #expect(entry(same, .transfer)?.shortcut == Shortcut(.f5))
        let several = ServerMenus.rows(context(.items([.file, .file]), other: .sameServer("releases")))
        #expect(entry(several, .transfer)?.title == "Copy 2 Items to “releases”")
        #expect(entry(several, .move)?.title == "Move 2 Items to “releases”")
        // Another server or nothing usable: F5 / F6 leave; Download to… stays.
        let none = ServerMenus.rows(context(.items([.file]), other: .unavailable))
        #expect(entry(none, .transfer) == nil && entry(none, .move) == nil)
        #expect(entry(none, .downloadTo) != nil)
        // A long folder name is middle-truncated.
        let long = String(repeating: "x", count: 80)
        let title = entry(ServerMenus.rows(context(.items([.file]), other: .localFolder(long))), .transfer)?.title ?? ""
        #expect(title.contains("…") && title.count < 80)
    }

    @Test func busyDimsWhatChanges() {
        let rows = ServerMenus.rows(context(.items([.file]), canChange: false, clipboard: true))
        let dimmed: Set<Item> = [.edit, .transfer, .downloadTo, .move, .duplicate, .rename, .newFolder, .newFile, .newLink,
                                 .permissions, .deletePermanently]
        for row in rows {
            guard case .item(let e) = row else { continue }
            #expect(e.enabled == !dimmed.contains(e.item), "\(e.item)")
        }
        let space = ServerMenus.rows(context(.emptySpace, canChange: false, clipboard: true))
        #expect(entry(space, .uploadFromClipboard)?.enabled == false)
        #expect(entry(space, .reload)?.enabled == true)
    }

    @Test func neverOnAServer() {
        // The "can't do" list has no server item at all, in any case.
        let labels = Set(ServerMenus.neverOnServer.map { $0.label() })
        let contexts = [context(.items([.file])), context(.items([.folder])), context(.items([.file, .folder])),
                        context(.emptySpace), context(.items([.file]), connected: false)]
        for c in contexts {
            for row in ServerMenus.rows(c) {
                if case .item(let e) = row { #expect(!labels.contains(e.title), "\(e.title)") }
            }
        }
        #expect(ServerMenus.neverOnServer.contains(.getInfo) && ServerMenus.neverOnServer.contains(.moveToTrash))
    }

    @Test func separatorsAreTidy() {
        let cases: [ServerMenuContext] = [
            context(.items([.file]), shell: .sftpOnly, other: .unavailable),
            context(.emptySpace, shell: .sftpOnly),
            context(.items([.file, .file]), shell: .sftpOnly, other: .unavailable),
        ]
        for c in cases {
            let rows = ServerMenus.rows(c)
            #expect(rows.last != .separator)
            for (a, b) in zip(rows, rows.dropFirst()) { #expect(!(a == .separator && b == .separator)) }
        }
        // Several items, SFTP only, nowhere to send them: Download to… still leads its group.
        let rows = ServerMenus.rows(cases[2])
        #expect(layout(rows).prefix(3) == [nil, .downloadTo, nil])
    }

    /// Every selector-bearing item has a key or is one of the board's key-less items.
    @Test func keylessItemsAreTheBoardsOnes() {
        let keyless = Item.allCases.filter { $0.shortcut == nil }
        #expect(Set(keyless) == [.downloadTo, .copyAddress, .copyName, .disconnect])
    }

    // MARK: Keys

    /// 031 R10: no key clashes; ⇧F4 is shared with New Connection on purpose (never both live on one tab).
    @Test func newKeysDontClash() {
        var seen: [Shortcut: String] = [:]
        for (name, shortcut) in Shortcut.all {
            if let other = seen[shortcut] { Issue.record("\(name) collides with \(other)") }
            seen[shortcut] = name
        }
        #expect(Shortcut.duplicateOnServer == Shortcut(.f5, shift: true))
        #expect(Shortcut.newLink == Shortcut(.f6, option: true))
        #expect(Shortcut.newFile == Shortcut.newConnection)
        #expect(!Shortcut.all.contains { $0.name == "newFile" })
        // The F-key bar's ⇧F5 / ⌥F6 aren't taken by anything else of the panes.
        #expect(FunctionKeyBar.action(key: 5, shift: true) == nil)
        #expect(Shortcut.getInfo == Shortcut(.character("i"), command: true))
        // ⌃ keys stay the terminal's: Permissions is ⌘I, not Far's ⌃A.
        #expect(!Item.allCases.contains { $0.shortcut == Shortcut(.character("a"), control: true) })
    }

    @Test func labelsInEveryLanguageHaveNoRawKeys() {
        let raw = try! NSRegularExpression(pattern: #"\b(srv|count|menu|sftp|common|fav|tab)\.[A-Za-z.]+\b"#)
        for language in LanguageSettings.ids {
            L10n.$languageOverride.withValue(language) {
                for c in [context(.items([.file])), context(.items([.folder])), context(.items([.file, .file, .file])),
                          context(.emptySpace), context(.items([.file]), connected: false),
                          context(.items([.file, .file]), other: .sameServer("r"))] {
                    for row in ServerMenus.rows(c) {
                        let text: String
                        switch row {
                        case .header(let h): text = h
                        case .item(let e): text = e.title
                        case .separator: continue
                        }
                        let range = NSRange(text.startIndex..., in: text)
                        #expect(raw.firstMatch(in: text, range: range) == nil, "\(language): \(text)")
                        #expect(!text.isEmpty)
                    }
                }
            }
        }
    }
}
