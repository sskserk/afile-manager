import AppKit
import BrowserCore

/// 030: the sheets that answer `ssh`'s questions (contracts/connections-ui.md "Prompts"): host key,
/// password, passphrase and the server's own questions, plus the changed-host-key warning. Each prompt
/// answers its askpass request exactly once; closing the window answers Cancel.
@MainActor
final class ConnectionPrompts: PromptPresenter {
    private weak var window: NSWindow?
    /// The answers still owed (a window closing cancels them).
    private var pending: [Int: () -> Void] = [:]
    private var nextID = 0

    init(window: NSWindow?) {
        self.window = window
    }

    /// Every open prompt answers Cancel (window close, quit).
    func cancelAll() {
        let all = pending
        pending = [:]
        for cancel in all.values { cancel() }
    }

    private func track(_ cancel: @escaping () -> Void) -> Int {
        nextID += 1
        pending[nextID] = cancel
        return nextID
    }

    /// `cancelAll` also closes `alert` (else its sheet stayed up, answering nothing: 030 follow-up).
    private func closeOnCancel(_ id: Int, _ alert: NSAlert) {
        guard let cancel = pending[id] else { return }
        pending[id] = { [weak alert] in
            cancel()
            if let sheet = alert?.window, let parent = sheet.sheetParent { parent.endSheet(sheet, returnCode: .cancel) }
        }
    }

    /// Runs `done` once: either from the sheet or from `cancelAll`.
    private func once<T>(_ done: @escaping (T) -> Void, cancelValue: T) -> (id: Int, call: (T) -> Void) {
        var called = false
        var id = 0
        let call: (T) -> Void = { [weak self] value in
            guard !called else { return }
            called = true
            self?.pending[id] = nil
            done(value)
        }
        id = track { call(cancelValue) }
        return (id, call)
    }

    private var host: NSWindow? { window?.attachedSheet ?? window }

    // MARK: Host key (FR-069)

    func askHostKey(_ question: HostKeyQuestion, done: @escaping (Bool, Bool) -> Void) {
        let (id, finish) = once({ (answer: (Bool, Bool)) in done(answer.0, answer.1) }, cancelValue: (false, false))
        guard let host else { return finish((false, false)) }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = RemoteText.hostKeyTitle(question)
        alert.informativeText = L10n.tr("sftp.hostKey.body")
        let rows = factRows([(L10n.tr("sftp.hostKey.keyType"), question.keyType),
                             (L10n.tr("sftp.hostKey.fingerprint"), question.fingerprint)])
        let remember = NSButton(checkboxWithTitle: L10n.tr("sftp.hostKey.remember"), target: nil, action: nil)
        remember.state = .on
        remember.toolTip = L10n.tr("tip.hostKey.remember")
        alert.accessoryView = stack([rows, remember], width: 380)
        alert.addButton(withTitle: L10n.tr("sftp.hostKey.trust"))
        let cancel = alert.addButton(withTitle: L10n.tr("common.cancel"))
        cancel.keyEquivalent = "\u{1b}"
        alert.setTips(L10n.tr("tip.hostKey.trust"))
        alert.beginSheetModal(for: host) { response in
            finish((response == .alertFirstButtonReturn, remember.state == .on))
        }
        closeOnCancel(id, alert)
    }

    // MARK: Secrets (FR-070, FR-071)

    func askSecret(_ prompt: SecretPrompt, done: @escaping (String?, Bool) -> Void) {
        let (id, finish) = once({ (answer: (String?, Bool)) in done(answer.0, answer.1) }, cancelValue: (nil, false))
        guard let host else { return finish((nil, false)) }
        let alert = NSAlert()
        alert.messageText = prompt.title
        if prompt.kind == .signInFailed { alert.alertStyle = .warning }
        // The server's question and the sign-in failed text go in the body; the field is labelled by them.
        if let detail = prompt.detail { alert.informativeText = detail }
        let field = NSSecureTextField()
        field.frame = NSRect(x: 0, y: 0, width: 300, height: 22)
        var views: [NSView] = []
        if let notice = prompt.notice {
            views.append(prompt.kind == .passphrase && notice == L10n.tr("sftp.passphrase.rejected")
                ? redLine(notice) : secondaryLine(notice))
        }
        if prompt.kind == .passphrase { field.placeholderString = L10n.tr("sftp.sheet.passphraseNone") }
        if prompt.kind != .question { views.append(NSTextField(labelWithString: prompt.kind == .passphrase
            ? L10n.tr("sftp.sheet.passphrase") : L10n.tr("sftp.sheet.password"))) }
        field.setAccessibilityLabel(prompt.kind == .question ? (prompt.detail ?? prompt.title) : prompt.title)
        field.toolTip = L10n.tr("tip.secret.field")
        views.append(field)
        var box: NSButton?
        if let kind = prompt.box {
            let button = NSButton(checkboxWithTitle: kind.title, target: nil, action: nil)
            button.state = kind.startsOn ? .on : .off
            button.toolTip = L10n.tr("tip.secret.save")
            box = button
            views.append(button)
        }
        alert.accessoryView = stack(views, width: 300)
        alert.addButton(withTitle: prompt.okTitle)
        let cancel = alert.addButton(withTitle: L10n.tr("common.cancel"))
        cancel.keyEquivalent = "\u{1b}"
        alert.setTips(L10n.tr("tip.secret.ok"))
        alert.layout()
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: host) { response in
            let accepted = response == .alertFirstButtonReturn
            let secret = accepted ? field.stringValue : nil
            // The field forgets it as soon as it is handed on.
            field.stringValue = ""
            finish((secret, accepted && box?.state == .on))
        }
        closeOnCancel(id, alert)
    }

    // MARK: Changed host key (FR-072)

    /// The refusal: the saved and the new fingerprints, the fix command and OK. No way to connect anyway, and
    /// nothing in known_hosts is touched.
    func showHostKeyChanged(_ change: HostKeyChange, connection: Connection) {
        guard let host else { return }
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = RemoteText.hostKeyChangedTitle(connection.name)
        alert.informativeText = RemoteText.hostKeyChangedBody(change, fallbackHost: connection.host)
        let saved = change.file.flatMap { file in change.line.flatMap { KnownHosts.fingerprint(file: file, line: $0) } }
        let fixHost = change.host.isEmpty ? HostKeyChange(host: connection.port.map { "[\(connection.host)]:\($0)" }
                                                              ?? connection.host,
                                                          keyType: change.keyType, fingerprint: change.fingerprint,
                                                          file: change.file, line: change.line) : change
        let columns = NSStackView(views: [
            fingerprintColumn(L10n.tr("sftp.hostKeyChanged.saved"), saved ?? L10n.tr("sftp.hostKeyChanged.unknown")),
            fingerprintColumn(L10n.tr("sftp.hostKeyChanged.now"),
                              change.fingerprint.isEmpty ? L10n.tr("sftp.hostKeyChanged.unknown") : change.fingerprint),
        ])
        columns.orientation = .horizontal
        columns.distribution = .fillEqually
        columns.alignment = .top
        columns.spacing = 12
        let fix = secondaryLine(RemoteText.hostKeyChangedFix(fixHost.fixCommand))
        alert.accessoryView = stack([columns, fix], width: 400)
        let ok = alert.addButton(withTitle: L10n.tr("common.ok"))
        ok.keyEquivalent = "\r"
        let copy = alert.addButton(withTitle: L10n.tr("sftp.hostKeyChanged.copyFix"))
        copy.keyEquivalent = ""
        alert.setTips(nil, L10n.tr("tip.hostKeyChanged.copy"))
        alert.beginSheetModal(for: host) { response in
            guard response == .alertSecondButtonReturn else { return }
            Clipboard.board.clearContents()
            Clipboard.board.setString(fixHost.fixCommand, forType: .string)
        }
    }

    private func fingerprintColumn(_ title: String, _ value: String) -> NSView {
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
        label.textColor = .secondaryLabelColor
        let text = NSTextField(wrappingLabelWithString: value)
        text.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        text.isSelectable = true
        text.setAccessibilityLabel(title + ", " + value)
        let column = NSStackView(views: [label, text])
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 2
        return column
    }

    /// "Key type  ED25519" / "Fingerprint  SHA256:…": labels on the left, monospaced selectable values.
    private func factRows(_ facts: [(String, String)]) -> NSView {
        let grid = NSGridView(views: facts.map { title, value in
            let label = NSTextField(labelWithString: title)
            label.textColor = .secondaryLabelColor
            let text = NSTextField(wrappingLabelWithString: value)
            text.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
            text.isSelectable = true
            text.setAccessibilityLabel(title + ", " + value)
            return [label, text]
        })
        grid.rowSpacing = 4
        grid.columnSpacing = 8
        grid.column(at: 0).xPlacement = .trailing
        return grid
    }

    // MARK: Parts

    private func stack(_ views: [NSView], width: CGFloat) -> NSView {
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        for view in views { view.widthAnchor.constraint(equalToConstant: width).isActive = true }
        stack.frame = NSRect(x: 0, y: 0, width: width, height: stack.fittingSize.height)
        return stack
    }

    private func redLine(_ text: String) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.textColor = .systemRed
        return label
    }

    private func secondaryLine(_ text: String) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.textColor = .secondaryLabelColor
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        return label
    }
}

/// 030 US3 (T068): the small name sheets of the Connections tab: Rename (F6, a connection's name and its group
/// pop-up, so it also moves a connection between groups), Rename Group, and New Group (F7). OK stays disabled
/// while the name is empty or taken, with the reason under the field.
@MainActor
final class ConnectionNameSheet: NSObject, NSTextFieldDelegate {
    private let alert = NSAlert()
    private let field = NSTextField()
    private let issueLabel = NSTextField(wrappingLabelWithString: "")
    private let groupPopUp: NSPopUpButton?
    private let groups: [ConnectionGroup]
    private let check: (String) -> String?

    /// `groups`: nil for a sheet without the Group pop-up. `check` gives the reason a name can't be used.
    init(title: String, name: String, okTitle: String, groups: [ConnectionGroup]? = nil, selectedGroup: GroupID? = nil,
         check: @escaping (String) -> String?) {
        self.groups = (groups ?? []).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        self.check = check
        if groups != nil {
            let popUp = NSPopUpButton(frame: .zero, pullsDown: false)
            popUp.addItem(withTitle: RemoteText.noGroup)
            for group in self.groups { popUp.addItem(withTitle: group.name) }
            if let selectedGroup, let index = self.groups.firstIndex(where: { $0.id == selectedGroup }) {
                popUp.selectItem(at: index + 1)
            }
            popUp.setAccessibilityLabel(RemoteText.groupLabel)
            popUp.toolTip = L10n.tr("tip.connName.group")
            groupPopUp = popUp
        } else {
            groupPopUp = nil
        }
        super.init()
        alert.messageText = title
        field.stringValue = name
        field.delegate = self
        field.setAccessibilityLabel(L10n.tr("sftp.sheet.name"))
        field.toolTip = L10n.tr("tip.connName.field")
        issueLabel.textColor = .systemRed
        issueLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        var views: [NSView] = [field, issueLabel]
        if let groupPopUp {
            let label = NSTextField(labelWithString: RemoteText.groupLabel)
            let row = NSStackView(views: [label, groupPopUp])
            row.spacing = 6
            views.append(row)
        }
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        for view in views { view.widthAnchor.constraint(equalToConstant: 280).isActive = true }
        stack.frame = NSRect(x: 0, y: 0, width: 280, height: stack.fittingSize.height + 20)
        alert.accessoryView = stack
        alert.addButton(withTitle: okTitle)
        let cancel = alert.addButton(withTitle: L10n.tr("common.cancel"))
        cancel.keyEquivalent = "\u{1b}"
        alert.setTips(L10n.tr("tip.connName.ok"))
        validate()
    }

    /// `done` gets the trimmed name and the chosen group (nil: none) after OK; nothing after Cancel.
    func present(on window: NSWindow, done: @escaping (String, GroupID?) -> Void) {
        alert.layout()
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { [self] response in
            guard response == .alertFirstButtonReturn, validate() else { return }
            let index = groupPopUp?.indexOfSelectedItem ?? 0
            let group = index > 0 && groups.indices.contains(index - 1) ? groups[index - 1].id : nil
            done(ConnectionList.cleanName(field.stringValue), group)
        }
        field.selectText(nil)
    }

    @discardableResult
    private func validate() -> Bool {
        let issue = check(field.stringValue)
        issueLabel.stringValue = issue ?? ""
        issueLabel.isHidden = issue == nil
        alert.buttons.first?.isEnabled = issue == nil
        return issue == nil
    }

    func controlTextDidChange(_ obj: Notification) { validate() }
}
