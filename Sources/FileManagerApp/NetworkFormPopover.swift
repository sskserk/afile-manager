import AppKit
import BrowserCore

/// 048 FR-030: the edit form of a Network list row, in a popover at the same place as the row's properties (design
/// canvas SGXEhuKaoQEcKUsW6rUxGp, "Edit"). It draws a `NetworkEditForm` and gives it back on Save. A click outside
/// doesn't close it (FR-033): only Save, Cancel and Esc do.
@MainActor
final class NetworkFormPopover: NSObject, NSTextFieldDelegate {
    let popover = NSPopover()
    private let controller = NSViewController()
    private(set) var form: NetworkEditForm
    var onSave: ((NetworkEditForm) -> Void)?
    var onCancel: (() -> Void)?

    static let width: CGFloat = 360

    let nameField = NSTextField()
    let hostField = NSTextField()
    let portField = NSTextField()
    let userField = NSTextField()
    let protocolControl = NSSegmentedControl(labels: NetworkKind.formOrder.map(\.title), trackingMode: .selectOne,
                                             target: nil, action: nil)
    let connectPopUp = NSPopUpButton()
    let readOnlyBox = NSButton(checkboxWithTitle: NetworkText.readOnly, target: nil, action: nil)
    let pinBox = NSButton(checkboxWithTitle: NetworkText.pinMenu, target: nil, action: nil)
    let problemLabel = NSTextField(wrappingLabelWithString: "")
    let useFoundButton = NSButton(title: NetworkText.useFound, target: nil, action: nil)
    let cancelButton = NSButton(title: L10n.tr("common.cancel"), target: nil, action: nil)
    let saveButton = NSButton(title: NetworkText.save, target: nil, action: nil)
    private let stack = NSStackView()
    private var userRow: NSGridRow?
    private let passwordNote = NSTextField(wrappingLabelWithString: NetworkText.passwordNote)
    /// A new computer starts without a host: that is said only once something was typed.
    private var touched = false

    init(_ form: NetworkEditForm) {
        self.form = form
        super.init()
        popover.behavior = .applicationDefined
        popover.animates = false
        controller.view = NSView(frame: NSRect(x: 0, y: 0, width: Self.width, height: 100))
        popover.contentViewController = controller
        build()
        show()
    }

    func close() { popover.close() }

    // MARK: Drawing

    private func build() {
        let root = controller.view
        let inner = Self.width - 32
        let title = NSTextField(labelWithString: NetworkText.formTitle(form.subject))
        title.font = .boldSystemFont(ofSize: 14)
        title.lineBreakMode = .byTruncatingMiddle
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let grid = NSGridView(numberOfColumns: 2, rows: 0)
        grid.rowSpacing = 8
        grid.columnSpacing = 10
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        func add(_ label: String, _ view: NSView) -> NSGridRow {
            let text = NSTextField(labelWithString: label)
            text.textColor = .secondaryLabelColor
            view.setAccessibilityLabel(label)
            return grid.addRow(with: [text, view])
        }
        _ = add(NetworkText.formName, nameField)
        var computer: NetworkComputer?
        switch form.subject {
        case .share(let share, let owner):
            computer = owner
            if let found = form.found {
                let address = NSTextField(labelWithString: found.url(share: share.name).absoluteString)
                address.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
                address.lineBreakMode = .byTruncatingMiddle
                address.isSelectable = true
                address.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
                _ = add(L10n.tr("sftp.info.address"), address)
            }
        case .computer, .newComputer:
            if !form.isFound { hostField.placeholderString = "nas.local" }
            _ = add(NetworkText.infoHost, hostField)
            _ = add(NetworkText.infoPort, portField)
            portField.widthAnchor.constraint(equalToConstant: 80).isActive = true
            _ = add(NetworkText.formProtocol, protocolControl)
            // Below the values it puts back: next to Cancel and Save long translations were cut off.
            if form.isFound { grid.addRow(with: [NSGridCell.emptyContentView, useFoundButton]) }
        }
        for choice in form.choices { connectPopUp.addItem(withTitle: NetworkText.connect(choice, computer: computer)) }
        _ = add(NetworkText.connectAs, connectPopUp)
        userRow = add(NetworkText.formUser, userField)
        if form.isShare { grid.addRow(with: [NSGridCell.emptyContentView, readOnlyBox]) }
        grid.addRow(with: [NSGridCell.emptyContentView, pinBox])
        grid.widthAnchor.constraint(equalToConstant: inner).isActive = true

        var views: [NSView] = [title, grid]
        func note(_ label: NSTextField, _ color: NSColor = .secondaryLabelColor) {
            label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            label.textColor = color
            label.preferredMaxLayoutWidth = inner
            views.append(label)
        }
        note(passwordNote)
        if form.isMounted { note(NSTextField(wrappingLabelWithString: NetworkText.mountedNote)) }
        note(problemLabel, .systemRed)

        cancelButton.keyEquivalent = "\u{1b}"
        saveButton.keyEquivalent = "\r"
        let buttons = NSStackView(views: [NSView(), cancelButton, saveButton])
        buttons.widthAnchor.constraint(equalToConstant: inner).isActive = true
        views.append(buttons)

        for view in views { stack.addArrangedSubview(view) }
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 14, left: 16, bottom: 12, right: 16)
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: root.topAnchor),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            root.widthAnchor.constraint(equalToConstant: Self.width),
        ])
        root.setAccessibilityLabel(NetworkText.formTitle(form.subject))

        for field in [nameField, hostField, portField, userField] { field.delegate = self }
        for control in [protocolControl, connectPopUp, readOnlyBox, pinBox] as [NSControl] {
            control.target = self
            control.action = #selector(changed(_:))
        }
        useFoundButton.target = self
        useFoundButton.action = #selector(useFoundPressed(_:))
        cancelButton.target = self
        cancelButton.action = #selector(cancelPressed(_:))
        saveButton.target = self
        saveButton.action = #selector(savePressed(_:))
        controller.view.nextResponder = controller
    }

    /// The fields show the form.
    private func show() {
        nameField.stringValue = form.name
        hostField.stringValue = form.host
        portField.stringValue = form.port
        userField.stringValue = form.user
        protocolControl.selectedSegment = NetworkKind.formOrder.firstIndex(of: form.kind) ?? 0
        connectPopUp.selectItem(at: form.choices.firstIndex(of: form.connect) ?? 0)
        readOnlyBox.state = form.readOnly ? .on : .off
        pinBox.state = form.pinned ? .on : .off
        refresh()
    }

    /// What follows from the form: the user's row, the protocols on offer, the problem, Save.
    private func refresh() {
        userRow?.isHidden = form.connect != .user
        passwordNote.isHidden = form.connect != .user
        for (index, kind) in NetworkKind.formOrder.enumerated() {
            protocolControl.setEnabled(form.kinds.contains(kind) || form.kind == kind, forSegment: index)
        }
        let problem = form.problem
        problemLabel.stringValue = touched ? problem.map(NetworkText.problem) ?? "" : ""
        problemLabel.isHidden = problemLabel.stringValue.isEmpty
        saveButton.isEnabled = problem == nil
        useFoundButton.isEnabled = form.hasOwnAddress
        controller.view.layoutSubtreeIfNeeded()
        popover.contentSize = NSSize(width: Self.width, height: stack.fittingSize.height)
    }

    /// The computer was looked up: its empty fields fill in.
    func lookedUp(_ endpoint: NetworkEndpoint) {
        form.lookedUp(endpoint)
        // Only what changed: a field being typed in keeps its cursor.
        if hostField.stringValue != form.host { hostField.stringValue = form.host }
        if portField.stringValue != form.port { portField.stringValue = form.port }
        refresh()
    }

    /// The form reads the fields.
    func read() {
        touched = true
        form.name = nameField.stringValue
        form.host = hostField.stringValue
        form.port = portField.stringValue
        form.user = userField.stringValue
        form.choose(NetworkKind.formOrder[max(protocolControl.selectedSegment, 0)])
        if portField.stringValue != form.port { portField.stringValue = form.port }
        form.connect = form.choices[max(connectPopUp.indexOfSelectedItem, 0)]
        form.readOnly = readOnlyBox.state == .on
        form.pinned = pinBox.state == .on
        refresh()
    }

    // MARK: Actions

    func controlTextDidChange(_ notification: Notification) { read() }

    @objc private func changed(_ sender: Any?) { read() }

    @objc private func useFoundPressed(_ sender: Any?) {
        form.useFoundValues()
        show()
    }

    @objc private func cancelPressed(_ sender: Any?) { onCancel?() }

    @objc private func savePressed(_ sender: Any?) {
        read()
        guard form.problem == nil else { return }
        onSave?(form)
    }
}

extension NetworkKind {
    /// The form's order: SMB first.
    static let formOrder: [NetworkKind] = [.smb, .afp]
}
