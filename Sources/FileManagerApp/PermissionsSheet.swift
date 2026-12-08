import AppKit
import BrowserCore

/// 031 US3: Permissions and Info (⌘I on a server tab, board 7.3). Facts, the rwx grid (a bit that differs
/// between the items shows "–" and stays as each item has it unless changed), the octal field kept in sync,
/// and for folders "Apply to everything inside" and "Execute only on folders (X)". The math is
/// `PermissionEdit`'s; Apply hands the edit back.
@MainActor
final class PermissionsSheet: NSObject, NSTextFieldDelegate {
    struct Facts {
        var title: String
        var place: String
        /// A file's size text, or nil for the Calculate button.
        var size: String?
        var modified: String?
        var owner: String
        var hasFolders: Bool
        var hasLinks: Bool
        var several: Bool
        var count: Int
    }

    struct Answer {
        let edit: PermissionEdit
        let recursive: Bool
        let onlyFoldersX: Bool
    }

    let panel: NSPanel
    /// "Calculate (⌥F3)": runs Calculate Size; the result fills the Size row.
    var onCalculate: ((@escaping (String) -> Void) -> Void)?
    private let original: PermissionEdit
    private var edit: PermissionEdit
    private var boxes: [[NSButton]] = []
    private let octal = NSTextField(string: "")
    private let octalNote = NSTextField(labelWithString: "")
    private let recursive = NSButton(checkboxWithTitle: L10n.tr("srv.perm.recursive"), target: nil, action: nil)
    private let onlyX = NSButton(checkboxWithTitle: L10n.tr("srv.perm.onlyFoldersX"), target: nil, action: nil)
    private let applyButton: NSButton
    private let sizeValue = NSTextField(labelWithString: "")
    private var calculateButton: NSButton?
    private var done: ((Answer?) -> Void)?

    init(facts: Facts, modes: [UInt16]) {
        original = PermissionEdit(modes: modes)
        edit = original
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 460, height: 420), styleMask: [.titled],
                        backing: .buffered, defer: true)
        applyButton = NSButton(title: facts.several ? L10n.tr("srv.perm.applyItems", CopyText.count(facts.count, .menuItem))
                                   : L10n.tr("srv.perm.apply"), target: nil, action: nil)
        super.init()
        panel.title = facts.title
        let heading = NSTextField(labelWithString: facts.title)
        heading.font = .boldSystemFont(ofSize: NSFont.systemFontSize + 1)
        heading.lineBreakMode = .byTruncatingMiddle

        // Facts.
        var factRows: [[NSView]] = []
        func fact(_ key: String, _ value: NSView) {
            let label = NSTextField(labelWithString: key)
            label.textColor = .secondaryLabelColor
            label.alignment = .right
            factRows.append([label, value])
        }
        let place = NSTextField(labelWithString: facts.place)
        place.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        place.lineBreakMode = .byTruncatingMiddle
        place.isSelectable = true
        fact(L10n.tr("srv.perm.where"), place)
        if let size = facts.size {
            sizeValue.stringValue = size
            fact(L10n.tr("srv.perm.size"), sizeValue)
        } else {
            let button = NSButton(title: L10n.tr("srv.perm.calculate"), target: nil, action: nil)
            button.bezelStyle = .inline
            button.controlSize = .small
            button.toolTip = TooltipText.with(L10n.tr("tip.perm.calculate"), key: "⌥F3")
            calculateButton = button
            let row = NSStackView(views: [button, sizeValue])
            fact(L10n.tr("srv.perm.size"), row)
        }
        if let modified = facts.modified { fact(L10n.tr("srv.perm.modified"), NSTextField(labelWithString: modified)) }
        let owner = NSTextField(labelWithString: facts.owner)
        owner.lineBreakMode = .byTruncatingTail
        fact(L10n.tr("srv.perm.owner"), owner)
        let factGrid = NSGridView(views: factRows)
        factGrid.column(at: 0).xPlacement = .trailing
        factGrid.rowSpacing = 4
        factGrid.columnSpacing = 8
        factGrid.setContentHuggingPriority(.required, for: .vertical)

        // The rwx grid.
        var gridRows: [[NSView]] = [[NSGridCell.emptyContentView] + ["srv.perm.read", "srv.perm.write", "srv.perm.execute"].map {
            let label = NSTextField(labelWithString: L10n.tr($0))
            label.alignment = .center
            return label
        }]
        let whoKeys = ["srv.perm.ownerRow", "srv.perm.group", "srv.perm.others"]
        let whatKeys = ["srv.perm.read", "srv.perm.write", "srv.perm.execute"]
        for who in 0..<3 {
            var row: [NSView] = [NSTextField(labelWithString: L10n.tr(whoKeys[who]))]
            var buttons: [NSButton] = []
            for what in 0..<3 {
                let box = NSButton(checkboxWithTitle: "", target: nil, action: nil)
                box.allowsMixedState = original.grid(who, what) == .mixed
                box.tag = who * 3 + what
                box.setAccessibilityLabel(L10n.tr(whoKeys[who]) + " " + L10n.tr(whatKeys[what]))
                box.toolTip = TooltipText.permissionBox(who: who, what: what)
                buttons.append(box)
                row.append(box)
            }
            boxes.append(buttons)
            gridRows.append(row)
        }
        let rwx = NSGridView(views: gridRows)
        rwx.columnSpacing = 18
        rwx.rowSpacing = 6
        rwx.setContentHuggingPriority(.required, for: .vertical)
        for column in 1..<4 { rwx.column(at: column).xPlacement = .center }

        octal.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        octal.delegate = self
        octal.setAccessibilityLabel(L10n.tr("srv.perm.octal"))
        octal.toolTip = L10n.tr("tip.perm.octal")
        recursive.toolTip = L10n.tr("tip.perm.recursive")
        onlyX.toolTip = L10n.tr("tip.perm.onlyX")
        octal.widthAnchor.constraint(equalToConstant: 70).isActive = true
        octalNote.textColor = .secondaryLabelColor
        octalNote.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        let octalRow = NSStackView(views: [NSTextField(labelWithString: L10n.tr("srv.perm.octal")), octal, octalNote])
        octalRow.spacing = 8

        var views: [NSView] = [heading, factGrid, rwx, octalRow]
        if facts.hasFolders {
            recursive.state = .off
            onlyX.state = .on
            views += [recursive, onlyX]
        }
        if facts.hasLinks {
            let note = NSTextField(labelWithString: L10n.tr("srv.perm.links"))
            note.textColor = .secondaryLabelColor
            note.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            views.append(note)
        }
        let foot = NSTextField(wrappingLabelWithString: L10n.tr(facts.several ? "srv.perm.footMixed" : "srv.perm.footSingle"))
        foot.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        foot.textColor = .secondaryLabelColor
        views.append(foot)
        let cancel = NSButton(title: L10n.tr("common.cancel"), target: self, action: #selector(cancelPressed(_:)))
        cancel.keyEquivalent = "\u{1b}"
        applyButton.target = self
        applyButton.action = #selector(applyPressed(_:))
        applyButton.keyEquivalent = "\r"
        cancel.setStandardTip()
        applyButton.setTip(L10n.tr("tip.perm.apply"))
        views.append(NSStackView(views: [NSView(), cancel, applyButton]))

        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false
        for view in [heading, foot, views.last!] {
            view.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40).isActive = true
        }
        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            content.widthAnchor.constraint(equalToConstant: 460),
        ])
        panel.contentView = content
        for row in boxes { for box in row { box.target = self; box.action = #selector(boxClicked(_:)) } }
        recursive.target = self
        recursive.action = #selector(optionChanged(_:))
        onlyX.target = self
        onlyX.action = #selector(optionChanged(_:))
        calculateButton?.target = self
        calculateButton?.action = #selector(calculatePressed(_:))
        panel.initialFirstResponder = boxes[0][0]
        render(updateOctal: true)
    }

    func present(on window: NSWindow, done: @escaping (Answer?) -> Void) {
        self.done = done
        // 031 T028: as tall as its content, so no gap opens between the fact rows.
        panel.fitToContent()
        // 031 T027: nothing else holds this sheet, and its controls' targets are weak; it is kept until it ends.
        window.beginSheet(panel, keeping: self)
    }

    // MARK: Editing

    @objc private func boxClicked(_ sender: NSButton) {
        let who = sender.tag / 3, what = sender.tag % 3
        // From "–": ticked, cleared, then back to "–" (as each item is); otherwise on and off.
        let next: Tri = switch (edit.grid(who, what), original.grid(who, what)) {
        case (.mixed, _): .on
        case (.on, _): .off
        case (.off, .mixed): .mixed
        case (.off, _): .on
        }
        edit.set(who, what, next)
        render(updateOctal: true)
    }

    func controlTextDidChange(_ obj: Notification) {
        guard let parsed = PermissionEdit(octal: octal.stringValue, base: edit) else { return }
        edit = parsed
        render(updateOctal: false)
    }

    @objc private func optionChanged(_ sender: Any?) { render(updateOctal: false) }

    private func render(updateOctal: Bool) {
        for who in 0..<3 {
            for what in 0..<3 {
                let box = boxes[who][what]
                switch edit.grid(who, what) {
                case .on: box.state = .on
                case .off: box.state = .off
                case .mixed: box.state = .mixed
                }
            }
        }
        if updateOctal { octal.stringValue = edit.octalText }
        octalNote.stringValue = edit.rwxText ?? L10n.tr("srv.perm.mixed")
        applyButton.isEnabled = edit.differs(from: original) || recursive.state == .on
    }

    // MARK: Buttons

    @objc private func calculatePressed(_ sender: NSButton) {
        sender.isEnabled = false
        sizeValue.stringValue = L10n.tr("srv.size.calculatingShort")
        onCalculate? { [weak self, weak sender] text in
            self?.sizeValue.stringValue = text
            sender?.isHidden = true
        }
    }

    @objc private func cancelPressed(_ sender: Any?) { finish(nil) }

    @objc private func applyPressed(_ sender: Any?) {
        guard applyButton.isEnabled else { return }
        finish(Answer(edit: edit, recursive: recursive.state == .on, onlyFoldersX: onlyX.state == .on))
    }

    private func finish(_ answer: Answer?) {
        panel.sheetParent?.endSheet(panel)
        let callback = done
        done = nil
        callback?(answer)
    }
}
