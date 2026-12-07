import AppKit
import BrowserCore

/// Receives a context-menu pick (implemented by the pane). `primary` is the right-clicked item (or
/// the folder); `targets` are the items the menu acts on: the selection when the right-click
/// landed in it, else `[primary]` (006 FR-016).
@MainActor
protocol ContextMenuHandler: AnyObject {
    func perform(_ item: MenuItem, primary: URL, targets: [URL], kind: MenuKind)
    func open(_ targets: [URL], with app: URL)
    func chooseApp(for targets: [URL])
}

/// Turns the core's `[MenuRow]` into an `NSMenu` (research R1, R3, R4, R10).
@MainActor
final class ContextMenuBuilder: NSObject, NSMenuDelegate {
    private weak var handler: ContextMenuHandler?
    private let target: URL
    private let targets: [URL]
    private let kind: MenuKind
    private let name: String
    private let sameKind: SameKind?
    /// 033: the folder menu's view group's states.
    private let view: FolderMenuView?
    /// 035: a tree folder row's states (Copy Here / Move Here).
    private let tree: TreeRowMenu?
    /// The share picker behind the system's Share… item, kept alive with the menu.
    private var sharePicker: NSSharingServicePicker?

    private init(handler: ContextMenuHandler, target: URL, targets: [URL], kind: MenuKind, name: String,
                 sameKind: SameKind?, view: FolderMenuView?, tree: TreeRowMenu?) {
        self.view = view
        self.tree = tree
        self.handler = handler
        self.target = target
        self.targets = targets.isEmpty ? [target] : targets
        self.kind = kind
        self.name = name
        self.sameKind = sameKind
    }

    /// `name` is what Copy “‹name›” shows; `sameKind` labels the Selection submenu's item.
    static func menu(_ rows: [MenuRow], kind: MenuKind, target: URL, targets: [URL] = [], name: String,
                     sameKind: SameKind? = nil, view: FolderMenuView? = nil, tree: TreeRowMenu? = nil,
                     handler: ContextMenuHandler) -> NSMenu {
        let builder = ContextMenuBuilder(handler: handler, target: target, targets: targets, kind: kind, name: name,
                                         sameKind: sameKind, view: view, tree: tree)
        let menu = BuiltMenu(builder: builder)
        menu.autoenablesItems = false
        builder.fill(menu, with: rows)
        return menu
    }

    private func fill(_ menu: NSMenu, with rows: [MenuRow]) {
        for row in rows {
            menu.addItem(item(for: row))
        }
    }

    private func item(for row: MenuRow) -> NSMenuItem {
        switch row {
        case .separator:
            return .separator()
        case .header(let text):
            let item = NSMenuItem(title: text, action: nil, keyEquivalent: "")
            item.isEnabled = false
            return item
        case .submenu(let title, let rows):
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let submenu = NSMenu(title: title)
            submenu.autoenablesItems = false
            fill(submenu, with: rows)
            item.submenu = submenu
            return item
        case .item(.share):
            let picker = NSSharingServicePicker(items: targets)
            sharePicker = picker
            return picker.standardShareMenuItem
        case .item(.openWith):
            let item = NSMenuItem(title: MenuItem.openWith.label(), action: nil, keyEquivalent: "")
            let submenu = NSMenu(title: MenuItem.openWith.label())
            submenu.autoenablesItems = false
            submenu.delegate = self
            item.submenu = submenu
            return item
        case .item(let menuItem):
            let title = menuItem == .selectSameKind ? SelectionText.sameKindLabel(sameKind) : menuItem.label(name: name)
            let item = NSMenuItem(title: title, action: #selector(picked(_:)), keyEquivalent: "")
            if menuItem == .selectSameKind { item.isEnabled = sameKind != nil }
            item.target = self
            item.representedObject = MenuItemBox(menuItem)
            if let hint = menuItem.shortcutHint(in: kind) { KeyEquivalents.apply(hint, to: item) }
            item.identifier = NSUserInterfaceItemIdentifier("ctx.\(menuItem)")
            if let state = ContextMenus.state(of: menuItem, view: view, tree: tree) {
                item.state = state.checked ? .on : .off
                item.isEnabled = state.enabled
                item.toolTip = state.note
            }
            return item
        }
    }

    @objc private func picked(_ sender: NSMenuItem) {
        guard let box = sender.representedObject as? MenuItemBox else { return }
        handler?.perform(box.item, primary: target, targets: targets, kind: kind)
    }

    // MARK: Open with (filled only when shown, FR-009)

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let apps = ItemActions.openWithApps(for: target)
        for app in apps {
            let title = app.isDefault ? L10n.tr("ctx.defaultApp", ItemActions.appName(app.url)) : ItemActions.appName(app.url)
            let item = NSMenuItem(title: title, action: #selector(openWithPicked(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = app.url
            let icon = NSWorkspace.shared.icon(forFile: app.url.path)
            icon.size = NSSize(width: 16, height: 16)
            item.image = icon
            menu.addItem(item)
        }
        if !apps.isEmpty { menu.addItem(.separator()) }
        let other = NSMenuItem(title: L10n.tr("ctx.otherApp"), action: #selector(otherPicked(_:)), keyEquivalent: "")
        other.target = self
        menu.addItem(other)
    }

    @objc private func openWithPicked(_ sender: NSMenuItem) {
        guard let app = sender.representedObject as? URL else { return }
        handler?.open(targets, with: app)
    }

    @objc private func otherPicked(_ sender: NSMenuItem) {
        handler?.chooseApp(for: targets)
    }
}

/// An `NSMenu` that owns its builder for as long as the menu lives.
@MainActor
private final class BuiltMenu: NSMenu {
    private let builder: ContextMenuBuilder

    init(builder: ContextMenuBuilder) {
        self.builder = builder
        super.init(title: "")
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("not used") }
}

/// `MenuItem` is a Swift enum; menu items carry it boxed.
private final class MenuItemBox: NSObject {
    let item: MenuItem
    init(_ item: MenuItem) { self.item = item }
}

/// Maps a core `Shortcut` to an AppKit key equivalent.
@MainActor
enum KeyEquivalents {
    static func apply(_ shortcut: Shortcut, to item: NSMenuItem) {
        switch shortcut.key {
        case .character(let text): item.keyEquivalent = text
        case .f1: item.keyEquivalent = String(Character(UnicodeScalar(NSF1FunctionKey)!))
        case .f2: item.keyEquivalent = String(Character(UnicodeScalar(NSF2FunctionKey)!))
        case .f3: item.keyEquivalent = String(Character(UnicodeScalar(NSF3FunctionKey)!))
        case .f4: item.keyEquivalent = String(Character(UnicodeScalar(NSF4FunctionKey)!))
        case .f5: item.keyEquivalent = String(Character(UnicodeScalar(NSF5FunctionKey)!))
        case .f6: item.keyEquivalent = String(Character(UnicodeScalar(NSF6FunctionKey)!))
        case .f7: item.keyEquivalent = String(Character(UnicodeScalar(NSF7FunctionKey)!))
        case .f8: item.keyEquivalent = String(Character(UnicodeScalar(NSF8FunctionKey)!))
        case .f9: item.keyEquivalent = String(Character(UnicodeScalar(NSF9FunctionKey)!))
        }
        var mask: NSEvent.ModifierFlags = []
        if shortcut.command { mask.insert(.command) }
        if shortcut.option { mask.insert(.option) }
        if shortcut.shift { mask.insert(.shift) }
        if shortcut.control { mask.insert(.control) }
        item.keyEquivalentModifierMask = mask
    }
}
