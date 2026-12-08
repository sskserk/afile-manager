import AppKit
import BrowserCore

/// 030 FR-010: the connection settings sheet (New / Edit Connection), an `NSPanel` sheet like `CopyDialog`.
/// Save and Connect stay disabled while a field is invalid, with the reason under it (FR-011). Connect saves,
/// then connects in the pane the sheet was opened for. Import fills the fields from a `~/.ssh/config` alias
/// (T070); Test connection tries the fields as they are and reports inline (T071).
@MainActor
final class ConnectionSheet: NSObject, NSTextFieldDelegate, NSMenuDelegate {
    enum Outcome {
        case saved(Connection)
        /// Connect: saved, then connect; `oneTimePassword` is the password typed for an "Ask every time"
        /// connection, used once for this connect and never stored.
        case connect(Connection, oneTimePassword: String?)
    }

    let panel: NSPanel
    /// Validates nothing: stores the draft (connections file and keychain) and returns the saved connection.
    var commit: ((ConnectionDraft) -> Connection?)?
    /// Test connection: connects with these values (and the password typed, if any) and returns the result
    /// line. Nil: no Test button.
    var test: ((Connection, _ oneTimePassword: String?) async -> (text: String, ok: Bool))?
    /// Stops a running test.
    var stopTest: (() -> Void)?
    /// Import: the `ssh -G` values of an alias (nil when it can't be read).
    var resolveAlias: ((String) async -> SSHResolvedConfig?)?
    /// The aliases Import offers (read when its menu opens).
    var configHosts: () -> [SSHConfigHost] = { SSHConfigHosts.load() }
    private var completion: ((Outcome?) -> Void)?
    private let list: ConnectionList
    private let editing: Connection?
    /// The group a new connection goes to (⇧F4 inside a group), or the edited one's.
    private let group: GroupID?
    private var testing = false
    private var hosts: [SSHConfigHost] = []
    private let hasSavedPassword: Bool
    private let hasSavedPassphrase: Bool

    private let nameField = NSTextField()
    private let hostField = NSTextField()
    private let portField = NSTextField()
    private let userField = NSTextField()
    private let method = NSSegmentedControl(labels: [L10n.tr("sftp.sheet.method.password"),
                                                     L10n.tr("sftp.sheet.method.key"),
                                                     L10n.tr("sftp.sheet.method.agent")],
                                            trackingMode: .selectOne, target: nil, action: nil)
    private let passwordField = NSSecureTextField()
    private let saveKeychain = NSButton(radioButtonWithTitle: L10n.tr("sftp.sheet.saveKeychain"), target: nil, action: nil)
    private let askEveryTime = NSButton(radioButtonWithTitle: L10n.tr("sftp.sheet.askEveryTime"), target: nil, action: nil)
    private let keyField = NSTextField()
    private let chooseButton = NSButton(title: L10n.tr("sftp.sheet.choose"), target: nil, action: nil)
    private let passphraseField = NSSecureTextField()
    private let savePassphrase = NSButton(checkboxWithTitle: L10n.tr("sftp.sheet.savePassphrase"), target: nil, action: nil)
    private let agentInfo = NSTextField(wrappingLabelWithString: L10n.tr("sftp.sheet.agentInfo"))
    private let startField = NSTextField()
    private let advancedButton = NSButton()
    private let keepAlive = NSButton(checkboxWithTitle: L10n.tr("sftp.sheet.keepAlive"), target: nil, action: nil)
    private let compression = NSButton(checkboxWithTitle: L10n.tr("sftp.sheet.compression"), target: nil, action: nil)
    private let timeoutField = NSTextField()
    private let useConfig = NSButton(checkboxWithTitle: L10n.tr("sftp.sheet.useConfig"), target: nil, action: nil)
    private let saveButton = NSButton(title: L10n.tr("sftp.sheet.save"), target: nil, action: nil)
    private let connectButton = NSButton(title: L10n.tr("sftp.sheet.connect"), target: nil, action: nil)
    private let cancelButton = NSButton(title: L10n.tr("common.cancel"), target: nil, action: nil)
    private let testButton = NSButton(title: RemoteText.testButton, target: nil, action: nil)
    private let importButton = NSPopUpButton(frame: .zero, pullsDown: true)
    private let resultLabel = NSTextField(wrappingLabelWithString: "")

    private var issueLabels: [ConnectionIssue: NSTextField] = [:]
    private var passwordRows: [NSView] = []
    private var keyRows: [NSView] = []
    private var agentRows: [NSView] = []
    private var advancedRows: [NSView] = []

    /// `editing`: the connection to edit (nil: a new one, `prefill` filling it). `inUse`: a tab uses it, so
    /// the sheet says edits apply at the next connect.
    init(editing: Connection?, list: ConnectionList, prefill: ConnectionDraft? = nil, inUse: Bool = false,
         hasSavedPassword: Bool = false, hasSavedPassphrase: Bool = false) {
        self.editing = editing
        self.group = editing?.group ?? prefill?.group
        self.list = list
        self.hasSavedPassword = hasSavedPassword
        self.hasSavedPassphrase = hasSavedPassphrase
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 520, height: 420), styleMask: [.titled],
                        backing: .buffered, defer: true)
        super.init()
        panel.title = L10n.tr(editing == nil ? "sftp.sheet.titleNew" : "sftp.sheet.titleEdit")
        build(inUse: inUse)
        fill(editing.map(ConnectionDraft.init) ?? prefill ?? Self.newDraft())
        validate()
    }

    /// A new connection: Password, Save in my keychain; the usual key file when it exists.
    static func newDraft(home: String = NSHomeDirectory()) -> ConnectionDraft {
        var draft = ConnectionDraft()
        let key = home + "/.ssh/id_ed25519"
        if FileManager.default.fileExists(atPath: key) { draft.keyPath = key }
        return draft
    }

    func present(on window: NSWindow, completion: @escaping (Outcome?) -> Void) {
        self.completion = completion
        // No gap between the rows (031 follow-up, T035); `validate` keeps it so as rows come and go.
        panel.fitToContent()
        window.beginSheet(panel, keeping: self)
        panel.makeFirstResponder(nameField)
    }

    private func finish(_ outcome: Outcome?) {
        if testing { stopTest?() }
        // Typed secrets leave the fields at once.
        passwordField.stringValue = ""
        passphraseField.stringValue = ""
        panel.sheetParent?.endSheet(panel)
        let done = completion
        completion = nil
        done?(outcome)
    }

    // MARK: Building

    private func build(inUse: Bool) {
        let titleLabel = NSTextField(labelWithString: panel.title)
        titleLabel.font = .boldSystemFont(ofSize: NSFont.systemFontSize + 2)
        // Header right: Import from ~/.ssh/config (filled when it opens).
        importButton.addItem(withTitle: RemoteText.importTitle)
        importButton.menu?.delegate = self
        importButton.setAccessibilityLabel(RemoteText.importTitle)
        importButton.toolTip = L10n.tr("tip.conn.import")
        let title = NSStackView(views: [titleLabel, NSView(), importButton])
        title.spacing = 8
        resultLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        resultLabel.textColor = .secondaryLabelColor
        resultLabel.isHidden = true
        resultLabel.isSelectable = true

        for field in [nameField, hostField, portField, userField, keyField, startField, timeoutField] {
            field.delegate = self
            field.usesSingleLineMode = true
            field.lineBreakMode = .byTruncatingMiddle
        }
        for field in [passwordField, passphraseField] { field.delegate = self }
        portField.placeholderString = "22"
        portField.widthAnchor.constraint(equalToConstant: 64).isActive = true
        userField.placeholderString = L10n.tr("sftp.sheet.userPlaceholder")
        startField.placeholderString = L10n.tr("sftp.sheet.startPlaceholder")
        passphraseField.placeholderString = L10n.tr("sftp.sheet.passphraseNone")
        timeoutField.widthAnchor.constraint(equalToConstant: 48).isActive = true
        agentInfo.textColor = .secondaryLabelColor
        agentInfo.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        method.target = self
        method.action = #selector(methodChanged(_:))
        method.setAccessibilityLabel(L10n.tr("sftp.sheet.signInWith"))
        for radio in [saveKeychain, askEveryTime] {
            radio.target = self
            radio.action = #selector(storageChanged(_:))
        }
        chooseButton.target = self
        chooseButton.action = #selector(chooseKey(_:))
        advancedButton.bezelStyle = .disclosure
        advancedButton.setButtonType(.pushOnPushOff)
        advancedButton.title = ""
        advancedButton.state = .off
        advancedButton.target = self
        advancedButton.action = #selector(toggleAdvanced(_:))
        advancedButton.setAccessibilityLabel(L10n.tr("sftp.sheet.advanced"))
        for box in [keepAlive, compression, useConfig, savePassphrase] {
            box.target = self
            box.action = #selector(changed(_:))
        }

        let portLabel = NSTextField(labelWithString: L10n.tr("sftp.sheet.port"))
        hostField.setAccessibilityLabel(L10n.tr("sftp.sheet.host"))
        // In a row of their own with a button or a unit, so `row` can't label them (VoiceOver read them unnamed).
        keyField.setAccessibilityLabel(L10n.tr("sftp.sheet.keyFile"))
        timeoutField.setAccessibilityLabel(L10n.tr("sftp.sheet.timeout"))
        portField.setAccessibilityLabel(L10n.tr("sftp.sheet.port"))
        let hostRow = NSStackView(views: [hostField, portLabel, portField])
        hostRow.spacing = 6
        let keyRow = NSStackView(views: [keyField, chooseButton])
        keyRow.spacing = 6
        let radios = NSStackView(views: [saveKeychain, askEveryTime])
        radios.orientation = .vertical
        radios.alignment = .leading
        radios.spacing = 4
        let seconds = NSTextField(labelWithString: L10n.tr("sftp.sheet.seconds"))
        let timeoutRow = NSStackView(views: [timeoutField, seconds])
        timeoutRow.spacing = 6
        let advancedLabel = NSTextField(labelWithString: L10n.tr("sftp.sheet.advanced"))
        let advancedRow = NSStackView(views: [advancedButton, advancedLabel])
        advancedRow.spacing = 4

        var rows: [NSView] = [title]
        rows += [row("sftp.sheet.name", nameField), issueRow(.emptyName, .duplicateName)]
        rows += [row("sftp.sheet.host", hostRow), issueRow(.emptyHost, .invalidHost, .invalidPort)]
        rows += [row("sftp.sheet.user", userField), issueRow(.invalidUser)]
        rows.append(row("sftp.sheet.signInWith", method))
        passwordRows = [row("sftp.sheet.password", passwordField), row(nil, radios)]
        keyRows = [row("sftp.sheet.keyFile", keyRow), issueRow(.emptyKeyPath), row("sftp.sheet.passphrase", passphraseField),
                   row(nil, savePassphrase)]
        agentRows = [row(nil, agentInfo)]
        rows += passwordRows + keyRows + agentRows
        rows += [row("sftp.sheet.startIn", startField), issueRow(.invalidStartFolder)]
        rows.append(advancedRow)
        advancedRows = [row(nil, keepAlive), row(nil, compression), row("sftp.sheet.timeout", timeoutRow),
                        issueRow(.invalidTimeout), row(nil, useConfig)]
        rows += advancedRows
        if inUse {
            let note = NSTextField(wrappingLabelWithString: L10n.tr("sftp.sheet.appliesNextConnect"))
            note.textColor = .secondaryLabelColor
            note.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            rows.append(note)
        }

        rows.append(resultLabel)

        cancelButton.target = self
        cancelButton.action = #selector(cancel(_:))
        testButton.target = self
        testButton.action = #selector(testConnection(_:))
        cancelButton.keyEquivalent = "\u{1b}"
        saveButton.target = self
        saveButton.action = #selector(save(_:))
        connectButton.target = self
        connectButton.action = #selector(connect(_:))
        connectButton.keyEquivalent = "\r"
        let tips: [(NSControl, String)] = [
            (nameField, L10n.tr("tip.conn.name")), (hostField, L10n.tr("tip.conn.host")), (portField, L10n.tr("tip.conn.port")),
            (userField, L10n.tr("tip.conn.user")), (method, L10n.tr("tip.conn.method")),
            (passwordField, L10n.tr("tip.conn.password")), (saveKeychain, L10n.tr("tip.conn.saveKeychain")),
            (askEveryTime, L10n.tr("tip.conn.askEveryTime")), (keyField, L10n.tr("tip.conn.keyFile")),
            (chooseButton, L10n.tr("tip.conn.chooseKey")), (passphraseField, L10n.tr("tip.conn.passphrase")),
            (savePassphrase, L10n.tr("tip.conn.savePassphrase")), (startField, L10n.tr("tip.conn.startIn")),
            (advancedButton, L10n.tr("tip.conn.advanced")), (keepAlive, L10n.tr("tip.conn.keepAlive")),
            (compression, L10n.tr("tip.conn.compression")), (timeoutField, L10n.tr("tip.conn.timeout")),
            (useConfig, L10n.tr("tip.conn.useConfig")), (testButton, L10n.tr("tip.conn.test")),
            (saveButton, L10n.tr("tip.conn.save")),
        ]
        for (control, tip) in tips { control.toolTip = tip }
        cancelButton.setStandardTip()
        connectButton.setTip(L10n.tr("tip.conn.saveConnect"))
        let buttons = NSStackView(views: [testButton, NSView(), cancelButton, saveButton, connectButton])
        buttons.spacing = 8
        rows.append(buttons)

        let stack = NSStackView(views: rows)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.setCustomSpacing(14, after: title)
        stack.setCustomSpacing(16, after: rows[rows.count - 2])
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false
        for view in rows {
            view.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40).isActive = true
        }
        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            content.widthAnchor.constraint(equalToConstant: 520),
        ])
        panel.contentView = content
        panel.initialFirstResponder = nameField
        for view in advancedRows { view.isHidden = true }
    }

    /// A label (fixed width) and its control.
    private func row(_ key: String?, _ control: NSView) -> NSView {
        let label = NSTextField(labelWithString: key.map { L10n.tr($0) } ?? "")
        label.alignment = .right
        label.widthAnchor.constraint(equalToConstant: 110).isActive = true
        if let key, let field = control as? NSControl { field.setAccessibilityLabel(L10n.tr(key)) }
        let row = NSStackView(views: [label, control])
        row.spacing = 8
        return row
    }

    /// The reasons for these issues, under their field (hidden while there is none).
    private func issueRow(_ issues: ConnectionIssue...) -> NSView {
        let label = NSTextField(wrappingLabelWithString: "")
        label.textColor = .systemRed
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        for issue in issues { issueLabels[issue] = label }
        let row = row(nil, label)
        row.isHidden = true
        return row
    }

    // MARK: Fields

    private func fill(_ draft: ConnectionDraft) {
        nameField.stringValue = draft.name
        hostField.stringValue = draft.host
        portField.stringValue = draft.port
        userField.stringValue = draft.user
        method.selectedSegment = switch draft.method {
        case .password: 0
        case .keyFile: 1
        case .agent: 2
        }
        saveKeychain.state = draft.passwordStorage == .keychain ? .on : .off
        askEveryTime.state = draft.passwordStorage == .ask ? .on : .off
        keyField.stringValue = DisplayHome.abbreviate(draft.keyPath)
        savePassphrase.state = draft.savePassphrase ? .on : .off
        startField.stringValue = draft.startFolder
        keepAlive.state = draft.options.keepAlive ? .on : .off
        compression.state = draft.options.compression ? .on : .off
        timeoutField.stringValue = String(draft.options.timeoutSeconds)
        useConfig.state = draft.options.useSSHConfig ? .on : .off
        // FR-012: a saved secret shows a placeholder and stays unless the user types.
        passwordField.placeholderString = hasSavedPassword ? L10n.tr("sftp.sheet.savedPlaceholder") : nil
        if hasSavedPassphrase { passphraseField.placeholderString = L10n.tr("sftp.sheet.savedPlaceholder") }
        showMethodRows()
    }

    private var draft: ConnectionDraft {
        var draft = ConnectionDraft(id: editing?.id, name: nameField.stringValue, host: hostField.stringValue,
                                    port: portField.stringValue, user: userField.stringValue,
                                    method: [.password, .keyFile, .agent][max(0, method.selectedSegment)],
                                    passwordStorage: askEveryTime.state == .on ? .ask : .keychain,
                                    keyPath: ConnectionDraft.expand(keyField.stringValue.trimmingCharacters(in: .whitespaces),
                                                                    home: NSHomeDirectory()),
                                    savePassphrase: savePassphrase.state == .on, startFolder: startField.stringValue,
                                    options: ConnectionOptions(keepAlive: keepAlive.state == .on,
                                                               compression: compression.state == .on,
                                                               timeoutSeconds: Int(timeoutField.stringValue
                                                                   .trimmingCharacters(in: .whitespaces)) ?? -1,
                                                               useSSHConfig: useConfig.state == .on),
                                    group: group)
        if !passwordField.stringValue.isEmpty { draft.password = passwordField.stringValue }
        if !passphraseField.stringValue.isEmpty { draft.passphrase = passphraseField.stringValue }
        return draft
    }

    private func showMethodRows() {
        let selected = method.selectedSegment
        for view in passwordRows { view.isHidden = selected != 0 }
        for view in keyRows { view.isHidden = selected != 1 }
        for view in agentRows { view.isHidden = selected != 2 }
        validate()
    }

    /// Shows each issue under its field; Save and Connect only with none (FR-011).
    @discardableResult
    private func validate() -> [ConnectionIssue] {
        let issues = list.validate(draft)
        var texts: [ObjectIdentifier: [String]] = [:]
        for (issue, label) in issueLabels where issues.contains(issue) {
            texts[ObjectIdentifier(label), default: []].append(RemoteText.issue(issue))
        }
        for label in Set(issueLabels.values.map(ObjectIdentifier.init)) {
            guard let field = issueLabels.values.first(where: { ObjectIdentifier($0) == label }) else { continue }
            let text = texts[label]?.joined(separator: " ") ?? ""
            field.stringValue = text
            field.superview?.isHidden = text.isEmpty || (field === issueLabels[.emptyKeyPath] && method.selectedSegment != 1)
        }
        saveButton.isEnabled = issues.isEmpty
        connectButton.isEnabled = issues.isEmpty
        testButton.isHidden = test == nil
        testButton.isEnabled = testing || issues.isEmpty
        panel.fitToContent()
        return issues
    }

    func controlTextDidChange(_ obj: Notification) { validate() }

    @objc private func changed(_ sender: Any?) { validate() }

    @objc private func methodChanged(_ sender: Any?) { showMethodRows() }

    @objc private func storageChanged(_ sender: NSButton) {
        saveKeychain.state = sender === saveKeychain ? .on : .off
        askEveryTime.state = sender === askEveryTime ? .on : .off
        validate()
    }

    @objc private func toggleAdvanced(_ sender: Any?) {
        let open = advancedButton.state == .on
        for view in advancedRows { view.isHidden = !open }
        validate()
    }

    /// Choose…: the open panel at `~/.ssh` with hidden files; AppKit's own keys are removed after (014).
    @objc private func chooseKey(_ sender: Any?) {
        let open = NSOpenPanel()
        open.directoryURL = URL(filePath: NSHomeDirectory() + "/.ssh", directoryHint: .isDirectory)
        open.showsHiddenFiles = true
        open.canChooseDirectories = false
        open.allowsMultipleSelection = false
        open.beginSheetModal(for: panel) { [weak self] response in
            AppKitLeftovers.clean()
            DispatchQueue.main.async { MainActor.assumeIsolated { AppKitLeftovers.clean() } }
            guard response == .OK, let url = open.url, let self else { return }
            self.keyField.stringValue = DisplayHome.abbreviate(url.path(percentEncoded: false))
            self.validate()
        }
    }

    // MARK: Import from ~/.ssh/config (T070)

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === importButton.menu else { return }
        while menu.items.count > 1 { menu.removeItem(at: 1) }
        hosts = configHosts()
        if hosts.isEmpty {
            let none = NSMenuItem(title: RemoteText.importNone, action: nil, keyEquivalent: "")
            none.isEnabled = false
            menu.addItem(none)
        }
        for (index, host) in hosts.enumerated() {
            let item = NSMenuItem(title: host.alias, action: #selector(importHost(_:)), keyEquivalent: "")
            item.target = self
            item.tag = index
            item.toolTip = DisplayHome.abbreviate(host.sourceFile)
            menu.addItem(item)
        }
    }

    /// Fills Name, Host, User, Port and the sign-in from the alias and `ssh -G` (US3-9).
    @objc private func importHost(_ sender: NSMenuItem) {
        guard hosts.indices.contains(sender.tag), let resolveAlias else { return }
        let host = hosts[sender.tag]
        Task { [weak self] in
            let resolved = await resolveAlias(host.alias)
            guard let self else { return }
            guard let resolved else {
                self.showResult(RemoteText.importFailed(host.alias), failed: true)
                return
            }
            let filled = SSHConfigImport.fill(self.draft, alias: host, resolved: resolved, list: self.list)
            self.passwordField.stringValue = ""
            self.passphraseField.stringValue = ""
            self.fill(filled)
            self.showResult(nil, failed: false)
            self.panel.makeFirstResponder(self.nameField)
        }
    }

    // MARK: Test connection (T071)

    @objc private func testConnection(_ sender: Any?) {
        if testing {
            stopTest?()
            return
        }
        let draft = self.draft
        guard validate().isEmpty, let test else { return }
        let connection = draft.connection(keeping: editing)
        testing = true
        testButton.title = L10n.tr("common.stop")
        testButton.toolTip = L10n.tr("tip.conn.stopTest")
        showResult(RemoteText.testing, failed: false)
        validate()
        Task { [weak self] in
            let result = await test(connection, draft.password)
            guard let self else { return }
            self.testing = false
            self.testButton.title = RemoteText.testButton
            self.testButton.toolTip = L10n.tr("tip.conn.test")
            self.showResult(result.text, failed: !result.ok)
            self.validate()
        }
    }

    /// The result line under the fields, announced (nil hides it).
    private func showResult(_ text: String?, failed: Bool) {
        resultLabel.stringValue = text ?? ""
        resultLabel.isHidden = text == nil
        resultLabel.textColor = failed ? .systemRed : .secondaryLabelColor
        panel.fitToContent()
        if let text {
            NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [
                .announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue,
            ])
        }
    }

    // MARK: Buttons

    @objc private func cancel(_ sender: Any?) { finish(nil) }

    @objc private func save(_ sender: Any?) {
        guard validate().isEmpty, let saved = commit?(draft) else { return }
        finish(.saved(saved))
    }

    @objc private func connect(_ sender: Any?) {
        let draft = self.draft
        guard validate().isEmpty, let saved = commit?(draft) else { return }
        let oneTime = draft.method == .password && draft.passwordStorage == .ask ? draft.password : nil
        finish(.connect(saved, oneTimePassword: oneTime))
    }
}
