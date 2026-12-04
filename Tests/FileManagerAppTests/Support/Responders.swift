import AppKit
@testable import FileManagerApp

/// Who answers a nil-targeted action, the way AppKit looks (responder chain from the window's first responder, the
/// window, its delegate and controller, the application, its delegate).
@MainActor
enum Responders {
    static func chain(in window: NSWindow) -> [NSObject] {
        var list: [NSObject] = []
        var responder: NSResponder? = window.firstResponder
        while let current = responder {
            list.append(current)
            responder = current.nextResponder
        }
        if !list.contains(where: { $0 === window }) { list.append(window) }
        if let delegate = window.delegate as? NSObject { list.append(delegate) }
        if let controller = window.windowController { list.append(controller) }
        list.append(NSApp)
        if let delegate = NSApp.delegate as? NSObject { list.append(delegate) }
        return list
    }

    /// The object that would get `item`'s action: its target, else the first in the chain that implements it.
    static func handler(for item: NSMenuItem, in window: NSWindow) -> NSObject? {
        guard let action = item.action else { return nil }
        if let target = item.target as? NSObject { return target.responds(to: action) ? target : nil }
        return chain(in: window).first { $0.responds(to: action) }
    }

    /// Whether the handler lets the item run (`validateMenuItem` / `validateUserInterfaceItem`, as AppKit asks).
    static func validates(_ item: NSMenuItem, handler: NSObject) -> Bool {
        if let validation = handler as? NSMenuItemValidation { return validation.validateMenuItem(item) }
        if let validation = handler as? NSUserInterfaceValidations { return validation.validateUserInterfaceItem(item) }
        return true
    }

    /// The classes that are ever in the app's responder chain (or targets), for "someone implements this".
    static let appClasses: [AnyClass] = [
        AppDelegate.self, MainWindowController.self, PaneViewController.self, PaneTableView.self, PaneRootView.self,
        ViewerViewController.self, EditorViewController.self, ViewerTextView.self, TerminalPane.self,
        SettingsWindowController.self, NSApplication.self, NSWindow.self, NSTextView.self,
    ]

    static func implementers(of action: Selector) -> [String] {
        appClasses.filter { $0.instancesRespond(to: action) }.map { String(describing: $0) }
    }
}

/// Every item of a menu tree, depth first, with its path of titles.
@MainActor
func allItems(_ menu: NSMenu, path: String = "") -> [(path: String, item: NSMenuItem)] {
    menu.items.flatMap { item -> [(path: String, item: NSMenuItem)] in
        let here = path.isEmpty ? item.title : path + " › " + item.title
        var list = [(path: here, item: item)]
        if let submenu = item.submenu {
            submenu.delegate?.menuNeedsUpdate?(submenu)
            list += allItems(submenu, path: here)
        }
        return list
    }
}

/// A key equivalent as AppKit matches it: lower-case key, an upper-case letter meaning ⇧.
struct KeyCombo: Hashable, CustomStringConvertible {
    let key: String
    let modifiers: UInt

    init?(_ item: NSMenuItem) {
        guard !item.keyEquivalent.isEmpty else { return nil }
        var key = item.keyEquivalent
        var mask = item.keyEquivalentModifierMask.intersection([.command, .option, .shift, .control, .function])
        if key.count == 1, key != key.lowercased() {
            key = key.lowercased()
            mask.insert(.shift)
        }
        self.key = key
        modifiers = mask.rawValue
    }

    var description: String {
        let mask = NSEvent.ModifierFlags(rawValue: modifiers)
        var text = ""
        if mask.contains(.control) { text += "⌃" }
        if mask.contains(.option) { text += "⌥" }
        if mask.contains(.shift) { text += "⇧" }
        if mask.contains(.command) { text += "⌘" }
        let scalar = key.unicodeScalars.first.map { Int($0.value) } ?? 0
        if (NSF1FunctionKey...NSF35FunctionKey).contains(scalar) { return text + "F\(scalar - NSF1FunctionKey + 1)" }
        return text + key.debugDescription
    }
}
