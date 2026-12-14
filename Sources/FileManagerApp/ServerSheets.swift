import AppKit
import BrowserCore

// 031: the sheets behind the server menu and its keys (contracts/server-menu-ui.md "Prompts", board 7.4).

/// A name sheet (New Folder, New File, Rename, Duplicate): a field whose problem shows under it and dims the
/// button (`ServerNames.problem`).
@MainActor
final class NamePrompt: NSObject, NSTextFieldDelegate {
    private let alert = NSAlert()
    private let field = NSTextField(string: "")
    private let problemLabel = NSTextField(labelWithString: "")
    private let validate: (String) -> NameProblem?
    private let selection: NSRange?

    /// `label` goes above the field (nil: none); `note` under it.
    init(title: String, detail: String, label: String? = nil, name: String, button: String, note: String? = nil,
         selection: NSRange? = nil, validate: @escaping (String) -> NameProblem?) {
        self.validate = validate
        self.selection = selection
        super.init()
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: button)
        let cancel = alert.addButton(withTitle: L10n.tr("common.cancel"))
        cancel.keyEquivalent = "\u{1b}"
        alert.setTips(L10n.tr("tip.name.ok"))
        field.stringValue = name
        field.delegate = self
        field.setAccessibilityLabel(label ?? title)
        field.toolTip = L10n.tr("tip.name.field")
        problemLabel.textColor = .systemRed
        problemLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        var views: [NSView] = []
        if let label { views.append(NSTextField(labelWithString: label)) }
        views += [field, problemLabel]
        if let note {
            let text = NSTextField(wrappingLabelWithString: note)
            text.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            text.textColor = .secondaryLabelColor
            views.append(text)
        }
        alert.accessoryView = Self.stack(views, width: 320)
        alert.window.initialFirstResponder = field
        check()
    }

    static func stack(_ views: [NSView], width: CGFloat) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        for view in views { view.widthAnchor.constraint(equalToConstant: width).isActive = true }
        stack.frame = NSRect(x: 0, y: 0, width: width, height: stack.fittingSize.height)
        return stack
    }

    func present(on window: NSWindow, done: @escaping (String?) -> Void) {
        alert.beginSheetModal(for: window) { [self] response in
            MainActor.assumeIsolated {
                done(response == .alertFirstButtonReturn && validate(field.stringValue) == nil ? field.stringValue : nil)
            }
        }
        if let selection, let editor = field.currentEditor() { editor.selectedRange = selection }
    }

    func controlTextDidChange(_ obj: Notification) { check() }

    private func check() {
        let problem = validate(field.stringValue)
        // An empty field just dims the button; the other problems are said.
        problemLabel.stringValue = problem == .empty ? "" : problem?.message ?? ""
        alert.buttons.first?.isEnabled = problem == nil
    }
}

/// New Link (⌥F6, board 7.4): the link's name in its folder, a relative target, and Replace.
@MainActor
final class LinkPrompt: NSObject, NSTextFieldDelegate {
    struct Answer {
        let name: String
        let relative: Bool
        let replace: Bool
    }

    private let alert = NSAlert()
    private let field = NSTextField(string: "")
    private let problemLabel = NSTextField(labelWithString: "")
    private let relative: NSButton
    private let replace: NSButton
    /// The folder's items: name → is a link.
    private let existing: [String: Bool]

    init(shownTarget: String, folder: String, name: String, relativeTarget: String, existing: [String: Bool]) {
        self.existing = existing
        relative = NSButton(checkboxWithTitle: L10n.tr("srv.link.relative", relativeTarget), target: nil, action: nil)
        replace = NSButton(checkboxWithTitle: L10n.tr("srv.link.replace"), target: nil, action: nil)
        super.init()
        alert.messageText = L10n.tr("srv.link.title", shownTarget)
        alert.addButton(withTitle: L10n.tr("srv.link.button"))
        let cancel = alert.addButton(withTitle: L10n.tr("common.cancel"))
        cancel.keyEquivalent = "\u{1b}"
        alert.setTips(L10n.tr("tip.link.create"))
        relative.toolTip = L10n.tr("tip.link.relative")
        replace.toolTip = L10n.tr("tip.link.replace")
        relative.state = .on
        replace.state = .off
        replace.target = self
        replace.action = #selector(optionChanged(_:))
        field.stringValue = name
        field.delegate = self
        let label = NSTextField(labelWithString: L10n.tr("srv.link.name", folder))
        field.setAccessibilityLabel(label.stringValue)
        field.toolTip = L10n.tr("tip.name.field")
        problemLabel.textColor = .systemRed
        problemLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        let note = NSTextField(wrappingLabelWithString: L10n.tr("srv.link.note"))
        note.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        note.textColor = .secondaryLabelColor
        alert.accessoryView = NamePrompt.stack([label, field, problemLabel, relative, replace, note], width: 340)
        alert.window.initialFirstResponder = field
        check()
    }

    func present(on window: NSWindow, done: @escaping (Answer?) -> Void) {
        alert.beginSheetModal(for: window) { [self] response in
            MainActor.assumeIsolated {
                guard response == .alertFirstButtonReturn, problem() == nil else { return done(nil) }
                done(Answer(name: field.stringValue, relative: relative.state == .on, replace: replace.state == .on))
            }
        }
    }

    func controlTextDidChange(_ obj: Notification) { check() }
    @objc private func optionChanged(_ sender: Any?) { check() }

    private func problem() -> NameProblem? {
        let name = field.stringValue
        let replacing = replace.state == .on && existing[name] == true
        return ServerNames.problem(name, existing: Set(existing.keys), allowed: replacing ? name : nil)
    }

    private func check() {
        let problem = problem()
        var text = problem == .empty ? "" : problem?.message ?? ""
        if case .exists(let name)? = problem, replace.state == .on, existing[name] == false {
            text = L10n.tr("srv.link.notALink", name)
        }
        problemLabel.stringValue = text
        alert.buttons.first?.isEnabled = problem == nil
    }
}

/// Download to… (board 7.4): a folder on this Mac, typed, chosen, or picked from the current places.
@MainActor
final class DownloadToSheet: NSObject, NSTextFieldDelegate {
    private let alert = NSAlert()
    private let field = NSTextField(string: "")
    private let problemLabel = NSTextField(labelWithString: "")
    private let home: String

    init(what: String, places: [String], start: String?, home: String) {
        self.home = home
        super.init()
        alert.messageText = L10n.tr("srv.downloadTo.title", what)
        alert.addButton(withTitle: L10n.tr("srv.downloadTo.button"))
        let cancel = alert.addButton(withTitle: L10n.tr("common.cancel"))
        cancel.keyEquivalent = "\u{1b}"
        alert.setTips(L10n.tr("tip.downloadTo.ok"))
        let label = NSTextField(labelWithString: L10n.tr("srv.downloadTo.folder"))
        field.stringValue = start.map { DisplayHome.abbreviate($0) } ?? ""
        field.delegate = self
        field.setAccessibilityLabel(label.stringValue)
        field.toolTip = L10n.tr("tip.downloadTo.field")
        let choose = NSButton(title: L10n.tr("srv.downloadTo.choose"), target: self, action: #selector(choose(_:)))
        choose.toolTip = L10n.tr("tip.downloadTo.choose")
        let row = NSStackView(views: [field, choose])
        row.spacing = 6
        field.widthAnchor.constraint(equalToConstant: 280).isActive = true
        problemLabel.textColor = .systemRed
        problemLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        var views: [NSView] = [label, row, problemLabel]
        if !places.isEmpty {
            let heading = NSTextField(labelWithString: L10n.tr("srv.downloadTo.places"))
            heading.font = .boldSystemFont(ofSize: NSFont.smallSystemFontSize)
            heading.textColor = .secondaryLabelColor
            views.append(heading)
            for place in places {
                let button = NSButton(title: DisplayHome.abbreviate(place), target: self, action: #selector(pick(_:)))
                button.isBordered = false
                button.alignment = .left
                button.contentTintColor = .linkColor
                button.identifier = NSUserInterfaceItemIdentifier(place)
                button.setAccessibilityLabel(DisplayHome.abbreviate(place))
                button.toolTip = L10n.tr("tip.downloadTo.place", place)
                views.append(button)
            }
        }
        let note = NSTextField(wrappingLabelWithString: L10n.tr("srv.downloadTo.note"))
        note.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        note.textColor = .secondaryLabelColor
        views.append(note)
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 5
        stack.frame = NSRect(x: 0, y: 0, width: 380, height: stack.fittingSize.height)
        alert.accessoryView = stack
        alert.window.initialFirstResponder = field
        check()
    }

    /// The chosen folder (an existing folder), or nil.
    func present(on window: NSWindow, done: @escaping (URL?) -> Void) {
        alert.beginSheetModal(for: window) { [self] response in
            MainActor.assumeIsolated {
                guard response == .alertFirstButtonReturn, let path = folder() else { return done(nil) }
                done(URL(filePath: path, directoryHint: .isDirectory))
            }
        }
    }

    func controlTextDidChange(_ obj: Notification) { check() }

    @objc private func pick(_ sender: NSButton) {
        guard let path = sender.identifier?.rawValue else { return }
        field.stringValue = DisplayHome.abbreviate(path)
        check()
    }

    /// Choose…: an open panel for folders, as a sheet of the alert; the panel's own defaults keys go after (015).
    @objc private func choose(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        if let path = folder() { panel.directoryURL = URL(filePath: path, directoryHint: .isDirectory) }
        panel.beginSheetModal(for: alert.window) { [weak self] response in
            MainActor.assumeIsolated {
                AppKitLeftovers.clean()
                guard let self, response == .OK, let url = panel.url else { return }
                self.field.stringValue = DisplayHome.abbreviate(url.path(percentEncoded: false))
                self.check()
            }
        }
    }

    private func folder() -> String? {
        guard let path = DownloadPlaces.resolve(field.stringValue, home: home) else { return nil }
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isFolder), isFolder.boolValue else { return nil }
        return path
    }

    private func check() {
        let ok = folder() != nil
        let typed = field.stringValue.trimmingCharacters(in: .whitespaces)
        problemLabel.stringValue = ok || typed.isEmpty ? "" : L10n.tr("srv.downloadTo.notAFolder", typed)
        alert.buttons.first?.isEnabled = ok
    }
}

/// A server operation's progress (delete, chmod, duplicate): a count, a bar and Stop.
@MainActor
final class OperationProgressSheet: NSObject {
    let panel: NSPanel
    var onStop: (() -> Void)?
    /// 049 FR-022: In Background.
    var onBackground: (() -> Void)? {
        didSet { backgroundButton.isHidden = onBackground == nil }
    }
    private let counts = NSTextField(labelWithString: "")
    private let bar = NSProgressIndicator()
    private let stopButton = NSButton(title: L10n.tr("common.stop"), target: nil, action: nil)
    private let backgroundButton = NSButton(title: ActivityText.inBackground, target: nil, action: nil)
    /// 049: what the activity line says.
    private(set) var lineText = ""
    private(set) var lineFraction: Double?

    init(title: String) {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 420, height: 130), styleMask: [.titled],
                        backing: .buffered, defer: true)
        super.init()
        panel.title = title
        let heading = NSTextField(labelWithString: title)
        heading.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        heading.lineBreakMode = .byTruncatingMiddle
        counts.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        counts.stringValue = L10n.tr("srv.progress.listing")
        bar.style = .bar
        bar.isIndeterminate = true
        bar.minValue = 0
        bar.maxValue = 1
        bar.setAccessibilityLabel(title)
        bar.startAnimation(nil)
        stopButton.target = self
        stopButton.action = #selector(stop(_:))
        stopButton.keyEquivalent = "\u{1b}"
        stopButton.setTip(L10n.tr("tip.stop"))
        backgroundButton.target = self
        backgroundButton.action = #selector(goBackground(_:))
        backgroundButton.toolTip = L10n.tr("tip.transfer.background")
        backgroundButton.isHidden = true
        lineText = title
        let buttons = NSStackView(views: [NSView(), backgroundButton, stopButton])
        let stack = NSStackView(views: [heading, counts, bar, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false
        for view in [heading, counts, bar, buttons] {
            view.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40).isActive = true
        }
        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            content.widthAnchor.constraint(equalToConstant: 420),
        ])
        panel.contentView = content
        panel.initialFirstResponder = stopButton
    }

    func present(on window: NSWindow) {
        window.beginSheet(panel, keeping: self)
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [
            .announcement: panel.title, .priority: NSAccessibilityPriorityLevel.medium.rawValue,
        ])
    }

    /// "12 of 340".
    func update(done: Int, total: Int) {
        guard total > 0 else { return }
        if bar.isIndeterminate {
            bar.stopAnimation(nil)
            bar.isIndeterminate = false
        }
        bar.doubleValue = Double(min(done, total)) / Double(total)
        counts.stringValue = L10n.tr("srv.progress.count", L10n.number(min(done, total)), L10n.number(total))
        bar.setAccessibilityValueDescription(counts.stringValue)
        lineText = "\(panel.title) · \(counts.stringValue)"
        lineFraction = bar.doubleValue
    }

    func setStopping() {
        stopButton.isEnabled = false
        backgroundButton.isEnabled = false
    }

    /// Tests: In Background.
    func pressBackground() { goBackground(nil) }

    @objc private func goBackground(_ sender: Any?) { onBackground?() }

    func close() { panel.sheetParent?.endSheet(panel) }

    @objc private func stop(_ sender: Any?) {
        setStopping()
        onStop?()
    }
}
