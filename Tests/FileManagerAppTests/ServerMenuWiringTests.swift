import AppKit
@testable import BrowserCore
import Testing
@testable import FileManagerApp

// 031 follow-up FT-006 (T033): the server right-click menu as AppKit gets it. The composition (rows, labels, keys,
// enabled) is BrowserCore's and tested there; here: the NSMenu says the same, every item reaches code that runs
// it, and that code agrees the item can run.

@Suite("Server right-click menu wiring", .serialized) @MainActor
struct ServerMenuWiringTests {
    init() { TestApp.start() }

    /// The independent reading of a shortcut as a key equivalent.
    static func combo(_ shortcut: Shortcut) -> (key: String, mask: NSEvent.ModifierFlags) {
        let functionKeys: [Shortcut.Key: Int] = [.f1: NSF1FunctionKey, .f2: NSF2FunctionKey, .f3: NSF3FunctionKey,
                                                 .f4: NSF4FunctionKey, .f5: NSF5FunctionKey, .f6: NSF6FunctionKey,
                                                 .f7: NSF7FunctionKey, .f8: NSF8FunctionKey, .f9: NSF9FunctionKey]
        let key: String
        if case .character(let text) = shortcut.key { key = text } else {
            key = String(Character(UnicodeScalar(functionKeys[shortcut.key]!)!))
        }
        var mask: NSEvent.ModifierFlags = []
        if shortcut.command { mask.insert(.command) }
        if shortcut.option { mask.insert(.option) }
        if shortcut.shift { mask.insert(.shift) }
        if shortcut.control { mask.insert(.control) }
        return (key, mask)
    }

    static let places: [ServerMenuContext.Place] = [.items([.file]), .items([.folder]), .items([.linkToFile]),
                                                    .items([.file, .folder]), .emptySpace]
    static let shells: [ShellAvailability] = [.unknown, .available, .sftpOnly]
    static let others: [OtherPane] = [.localFolder("Downloads"), .sameServer("www"), .unavailable]

    static var contexts: [ServerMenuContext] {
        var list: [ServerMenuContext] = []
        for place in places {
            for connected in [true, false] {
                for shell in shells {
                    for other in others {
                        for canChange in [true, false] {
                            list.append(ServerMenuContext(place: place, primaryName: "a.txt", primarySize: 12,
                                                          folderPath: "/srv", connectionName: "Test", connected: connected,
                                                          shell: shell, other: other, canChange: canChange,
                                                          clipboardHasFiles: canChange, showsHidden: !canChange,
                                                          canCloseTab: connected))
                        }
                    }
                }
            }
        }
        return list
    }

    @Test func theMenuSaysWhatTheCompositionSays() async {
        let targets = [AppRig.file("a.txt")]
        for context in Self.contexts {
            // Short main-actor turns: other suites' timing tests share the main actor.
            await Task.yield()
            let rows = ServerMenus.rows(context)
            let menu = ServerMenuBuilder.menu(rows, targets: targets)
            #expect(menu.autoenablesItems == false, "the composition decides what is enabled")
            #expect(menu.items.count == rows.count)
            for (row, item) in zip(rows, menu.items) {
                switch row {
                case .separator:
                    #expect(item.isSeparatorItem)
                case .header(let text):
                    #expect(item.title == text && !item.isEnabled && item.action == nil)
                case .item(let entry):
                    #expect(item.title == entry.title)
                    #expect(item.isEnabled == entry.enabled, "\(entry.item) in \(context)")
                    #expect(item.state == (entry.checked ? .on : .off))
                    #expect(item.action == ServerMenuBuilder.selector(entry.item))
                    #expect(item.target == nil, "sent through the responder chain (research R11)")
                    #expect(ServerMenuTargets.of(item)?.map(\.name) == ["a.txt"])
                    if let shortcut = entry.shortcut {
                        let combo = Self.combo(shortcut)
                        #expect(item.keyEquivalent == combo.key, "\(entry.item)")
                        #expect(item.keyEquivalentModifierMask == combo.mask, "\(entry.item)")
                    } else {
                        #expect(item.keyEquivalent.isEmpty)
                    }
                }
            }
        }
    }

    /// Every item's selector is implemented by the class the window's responder chain gives it to.
    @Test(arguments: ServerMenuItem.allCases)
    func everyItemHasAnImplementer(item: ServerMenuItem) {
        let selector = ServerMenuBuilder.selector(item)
        #expect(!Responders.implementers(of: selector).isEmpty, "\(item): nobody implements \(selector)")
    }

    /// The key a server item shows is the key that runs the same selector from the menu bar (when the menu bar has
    /// that command), so the menu never teaches a key that does something else.
    @Test func keysAgreeWithTheMenuBar() async {
        let bar = allItems(MainMenu.make())
        for context in Self.contexts.prefix(40) {
            await Task.yield()
            for case .item(let entry) in ServerMenus.rows(context) {
                // Spec 031 "[Defaulted] F8 and ⇧F8 on a server": the menu shows the list's F8, which deletes
                // permanently on a server; the menu bar's Delete Permanently keeps ⌥⌘⌫.
                guard let shortcut = entry.shortcut, entry.item != .deletePermanently else { continue }
                let selector = ServerMenuBuilder.selector(entry.item)
                let barItems = bar.filter { $0.item.action == selector && !$0.item.keyEquivalent.isEmpty }
                guard !barItems.isEmpty else { continue }
                let combo = Self.combo(shortcut)
                let shown = KeyCombo(NSMenuItem(title: "", action: nil, keyEquivalent: combo.key)
                    .with(mask: combo.mask))
                #expect(barItems.contains { KeyCombo($0.item) == shown },
                        "\(entry.item) shows \(shown!) but the menu bar has \(barItems.map { "\($0.path) \(KeyCombo($0.item)!)" })")
            }
        }
    }

    // MARK: In the window

    /// The real menus of a server tab (right-click on a file, a folder, empty space), connected and lost: every
    /// item reaches a handler through the window's responder chain, and an enabled item is one its handler lets run.
    @Test(arguments: [true, false])
    func theWindowRunsEveryItem(connected: Bool) async throws {
        let rig = try AppRig()
        defer { rig.close() }
        let pane = rig.controller.left
        await rig.serverTab(in: pane, entries: [AppRig.file("a.txt"), AppRig.folder("docs")], connected: connected)
        pane.activate()
        #expect(pane.model.showsRemote)
        let rows = pane.model.rows.count
        var problems: [String] = []
        for row in [-1] + Array(0..<rows) {
            await Task.yield()
            let menu = try #require(pane.table.menuForRow?(row), "no menu for row \(row)")
            #expect(menu.items.contains { $0.action != nil })
            for item in menu.items where item.action != nil {
                guard let handler = Responders.handler(for: item, in: rig.window) else {
                    problems.append("row \(row) “\(item.title)”: nobody in the chain answers \(item.action!)")
                    continue
                }
                // The rig's "connected" is the pane's state only (no session in the ConnectionManager), and
                // Disconnect asks the manager.
                if item.isEnabled, item.action != #selector(ServerWindowCommands.disconnectCommand(_:)),
                   !Responders.validates(item, handler: handler) {
                    problems.append("row \(row) “\(item.title)”: enabled, but \(type(of: handler)) refuses \(item.action!)")
                }
            }
        }
        #expect(problems == [])
        ScreenGuard.expectNothingOnScreen()
    }
}

extension NSMenuItem {
    func with(mask: NSEvent.ModifierFlags) -> NSMenuItem {
        keyEquivalentModifierMask = mask
        return self
    }
}
