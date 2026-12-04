import AppKit
import Testing

/// Finds and drives the sheets on an `OffscreenWindow` (see OffscreenWindow.swift for the rules).
@MainActor
struct SheetDriver {
    let host: NSWindow

    init(host: NSWindow = OffscreenWindow()) {
        self.host = host
    }

    /// The sheets attached to the host, oldest first (an unshown host's `attachedSheet` stays nil), and the sheets
    /// on those sheets (a question on a progress sheet).
    var sheets: [NSWindow] {
        NSApp.windows.filter { window in
            guard window.isVisible else { return false }
            var parent = window.sheetParent
            while let current = parent {
                if current === host { return true }
                parent = current.sheetParent
            }
            return false
        }
    }

    /// The sheet the user answers now: the newest one that has no sheet of its own.
    var sheet: NSWindow? {
        let all = sheets
        return all.last { candidate in !all.contains { $0.sheetParent === candidate } }
    }

    var isShowingSheet: Bool { sheet != nil }

    func requireSheet(sourceLocation: SourceLocation = #_sourceLocation) throws -> NSWindow {
        try #require(sheet, "no sheet on the host", sourceLocation: sourceLocation)
    }

    // MARK: Finding controls

    static func views<T: NSView>(_ type: T.Type, in root: NSView?) -> [T] {
        guard let root else { return [] }
        var found: [T] = []
        var stack = [root]
        while let view = stack.popLast() {
            if let match = view as? T { found.append(match) }
            stack.append(contentsOf: view.subviews.reversed())
        }
        return found
    }

    /// Every button of `window` (or the newest sheet), in view order.
    func buttons(in window: NSWindow? = nil) -> [NSButton] {
        Self.views(NSButton.self, in: (window ?? sheet)?.contentView)
    }

    /// Push buttons, by title.
    func button(_ title: String, in window: NSWindow? = nil) -> NSButton? {
        buttons(in: window).first { $0.title == title }
    }

    /// A control by its accessibility label (check boxes without a title, fields).
    func control(labelled label: String, in window: NSWindow? = nil) -> NSControl? {
        Self.views(NSControl.self, in: (window ?? sheet)?.contentView).first { $0.accessibilityLabel() == label }
    }

    /// Editable text fields (secure ones included).
    func fields(in window: NSWindow? = nil) -> [NSTextField] {
        Self.views(NSTextField.self, in: (window ?? sheet)?.contentView).filter(\.isEditable)
    }

    /// Labels' texts (non-editable text fields), for checking what a sheet says.
    func labels(in window: NSWindow? = nil) -> [String] {
        Self.views(NSTextField.self, in: (window ?? sheet)?.contentView).filter { !$0.isEditable }.map(\.stringValue)
    }

    // MARK: Driving

    /// Clicks `title` (a push button of the newest sheet). Fails the test when it isn't there.
    func click(_ title: String, sourceLocation: SourceLocation = #_sourceLocation) {
        guard let button = button(title) else {
            Issue.record("no button “\(title)”; have \(buttons().map(\.title))", sourceLocation: sourceLocation)
            return
        }
        Self.press(button)
    }

    /// A click without `performClick`: that one waits for mouse events in a nested run loop, and the window
    /// server's wake-up for it can then stop the test runner's own main run loop (the test process ends with exit 0
    /// and no summary). So: what a click changes (a check box's or radio's next state), then the action, as the cell
    /// sends it. Disabled buttons do nothing, as with a click.
    static func press(_ button: NSButton) {
        guard button.isEnabled, !button.isHidden else { return }
        // Drained here: AppKit autoreleases the target while it sends the action, and tests have no run loop of
        // their own between steps.
        autoreleasepool {
            if let cell = button.cell as? NSButtonCell, !cell.showsStateBy.isEmpty { button.setNextState() }
            if let action = button.action { NSApp.sendAction(action, to: button.target, from: button) }
        }
    }

    /// Types into a field the way the field editor reports it: the text, then the delegate's text-changed message.
    static func type(_ text: String, into field: NSTextField) {
        field.stringValue = text
        let note = Notification(name: NSControl.textDidChangeNotification, object: field)
        field.delegate?.controlTextDidChange?(note)
        NotificationCenter.default.post(note)
    }

    /// Esc on the sheet: the button whose key equivalent is Esc (what NSWindow's key handling presses), else
    /// `cancelOperation`. No `NSEvent` and no `performKeyEquivalent` (it would click with `performClick`).
    func pressEscape(sourceLocation: SourceLocation = #_sourceLocation) {
        guard let sheet else {
            Issue.record("no sheet", sourceLocation: sourceLocation)
            return
        }
        if let button = buttons(in: sheet).first(where: { $0.keyEquivalent == "\u{1b}" && $0.keyEquivalentModifierMask.isEmpty }) {
            Self.press(button)
        } else {
            autoreleasepool { sheet.cancelOperation(nil) }
        }
    }

    /// Return on the sheet: the button whose key equivalent is Return, else the window's default button.
    func pressReturn() {
        guard let sheet else { return }
        if let button = buttons(in: sheet).first(where: { $0.keyEquivalent == "\r" }) ?? defaultButton {
            Self.press(button)
        }
    }

    /// The newest sheet's default button (the one Return presses).
    var defaultButton: NSButton? { sheet?.defaultButtonCell?.controlView as? NSButton }

    /// Ends the newest sheet the way AppKit does for an NSAlert button (`returnCode`).
    func end(_ returnCode: NSApplication.ModalResponse = .cancel) {
        guard let sheet else { return }
        (sheet.sheetParent ?? host).endSheet(sheet, returnCode: returnCode)
    }

    /// Ends every sheet still up (test cleanup), the nested ones first.
    func endAll() {
        var rounds = 0
        while let sheet, rounds < 20 {
            (sheet.sheetParent ?? host).endSheet(sheet, returnCode: .cancel)
            rounds += 1
        }
    }

    // MARK: Checks

    /// Controls with an action whose target is gone: a sheet object that died while its sheet is up (031 T027).
    /// Items meant for the responder chain (nil target on purpose) are listed in `chainActions`.
    func deadTargets(in window: NSWindow? = nil, chainActions: Set<Selector> = []) -> [String] {
        Self.views(NSControl.self, in: (window ?? sheet)?.contentView).compactMap { (control: NSControl) -> String? in
            guard let action = control.action, control.target == nil, !chainActions.contains(action) else { return nil }
            return "\(Swift.type(of: control)) “\((control as? NSButton)?.title ?? control.stringValue)” → \(action)"
        }
    }

    /// Editable fields whose delegate went away (a delegate is weak too).
    func fieldsWithoutDelegate(in window: NSWindow? = nil) -> [String] {
        fields(in: window).filter { $0.delegate == nil }.map { "field “\($0.stringValue)”" }
    }

    /// A custom panel is as tall as its content wants (no gap between rows; 031 T028). Returns the two heights.
    static func heights(of panel: NSWindow) -> (content: CGFloat, fitting: CGFloat) {
        let content = panel.contentView!
        content.layoutSubtreeIfNeeded()
        return (panel.contentRect(forFrameRect: panel.frame).height, content.fittingSize.height)
    }
}

/// Keeps a weak reference: "is it still alive?" after the presenter's own reference is gone.
final class Weak<T: AnyObject> {
    weak var value: T?
    init(_ value: T?) { self.value = value }
}

extension SheetDriver {
    /// Builds and presents a sheet object the way the app does (a local that goes out of scope), and returns only a
    /// weak reference to it: the app's sheets must keep themselves alive while they are up (031 T027).
    func presentDropping<T: AnyObject>(_ make: () -> T, _ present: (T, NSWindow) -> Void) -> Weak<T> {
        autoreleasepool {
            let object = make()
            present(object, host)
            return Weak(object)
        }
    }
}
