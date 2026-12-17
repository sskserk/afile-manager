import AppKit
import BrowserCore

// 050 FR-021, FR-040, FR-080, FR-085: the archive sheets. Keyboard driven (FR-123): Return is the default button,
// Esc is Cancel, Tab walks the controls. Controls the capability table turns off are dimmed (never hidden) with the
// reason as tooltip and VoiceOver help (FR-125).

/// A sheet built from label + control rows and a button row.
@MainActor
class ArchiveFormSheet: NSObject {
    let panel: NSPanel
    let grid = NSGridView()
    private var completion: ((Bool) -> Void)?
    private(set) var okButton: NSButton!

    init(title: String) {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 520, height: 300), styleMask: [.titled], backing: .buffered,
                        defer: true)
        super.init()
        panel.title = title
        grid.rowSpacing = 8
        grid.columnSpacing = 8
        grid.translatesAutoresizingMaskIntoConstraints = false
    }

    func row(_ label: String?, _ views: NSView...) {
        let labelView: NSView = label.map { text in
            let l = NSTextField(labelWithString: text)
            l.alignment = .right
            return l
        } ?? NSGridCell.emptyContentView
        let content: NSView = views.count == 1 ? views[0] : {
            let stack = NSStackView(views: views)
            stack.orientation = .horizontal
            stack.spacing = 6
            return stack
        }()
        grid.addRow(with: [labelView, content])
    }

    func note(_ text: String, color: NSColor = .secondaryLabelColor) -> NSTextField {
        let field = NSTextField(wrappingLabelWithString: text)
        field.textColor = color
        field.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        field.preferredMaxLayoutWidth = 380
        return field
    }

    func check(_ title: String, _ on: Bool, action: Selector? = nil) -> NSButton {
        let box = NSButton(checkboxWithTitle: title, target: action == nil ? nil : self, action: action)
        box.state = on ? .on : .off
        return box
    }

    /// Dims `control` with `reason` (FR-125), or enables it.
    func set(_ control: NSControl, refused reason: String?) {
        control.isEnabled = reason == nil
        control.toolTip = reason
        control.setAccessibilityHelp(reason)
    }

    func finish(buttons: [(String, Selector)], okTitle: String) {
        let content = NSView()
        content.addSubview(grid)
        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.translatesAutoresizingMaskIntoConstraints = false
        for (title, action) in buttons {
            stack.addView(NSButton(title: title, target: self, action: action), in: .leading)
        }
        let cancel = NSButton(title: L10n.tr("common.cancel"), target: self, action: #selector(cancelPressed))
        cancel.keyEquivalent = "\u{1b}"
        let ok = NSButton(title: okTitle, target: self, action: #selector(okPressed))
        ok.keyEquivalent = "\r"
        okButton = ok
        stack.addView(cancel, in: .trailing)
        stack.addView(ok, in: .trailing)
        content.addSubview(stack)
        grid.column(at: 0).xPlacement = .trailing
        NSLayoutConstraint.activate([
            grid.topAnchor.constraint(equalTo: content.topAnchor, constant: 20),
            grid.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            grid.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            stack.topAnchor.constraint(equalTo: grid.bottomAnchor, constant: 20),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -20),
            content.widthAnchor.constraint(greaterThanOrEqualToConstant: 520),
        ])
        panel.contentView = content
        panel.fitToContent()
    }

    func presentForm(on window: NSWindow, completion: @escaping (Bool) -> Void) {
        self.completion = completion
        window.beginSheet(panel, keeping: self)
    }

    /// Whether OK may close the sheet (a subclass checks its fields).
    func validate() -> Bool { true }

    @objc func okPressed() {
        guard validate() else { return }
        end(true)
    }

    @objc func cancelPressed() { end(false) }

    func end(_ ok: Bool) {
        panel.sheetParent?.endSheet(panel)
        let completion = completion
        self.completion = nil
        completion?(ok)
    }
}

/// FR-021: the Extract sheet.
@MainActor
final class ExtractSheet: ArchiveFormSheet {
    struct Choice {
        var to: URL
        var into: ExtractInto
        var existing: ExistingRule
        var keepPaths: Bool
        var deleteAfter: Bool
        var testOnly = false
    }

    private let toField = NSTextField()
    private let intoPopup = NSPopUpButton()
    private let existingPopup = NSPopUpButton()
    private let keepPaths: NSButton
    private let deleteAfter: NSButton
    private var testOnly = false
    private var done: ((Choice?) -> Void)?

    init(archives: [URL], listing: ArchiveListing, to folder: URL) {
        keepPaths = NSButton(checkboxWithTitle: ArchiveText.keepPaths, target: nil, action: nil)
        deleteAfter = NSButton(checkboxWithTitle: ArchiveText.deleteAfter, target: nil, action: nil)
        super.init(title: ArchiveText.extractTitle)
        toField.stringValue = folder.path
        toField.setAccessibilityLabel(ArchiveText.toLabel)
        toField.widthAnchor.constraint(greaterThanOrEqualToConstant: 340).isActive = true
        intoPopup.addItems(withTitles: [ArchiveText.intoFolderNamed, ArchiveText.intoStraight])
        intoPopup.setAccessibilityLabel(ArchiveText.intoLabel)
        for rule in ExistingRule.allCases { existingPopup.addItem(withTitle: rule.label) }
        existingPopup.setAccessibilityLabel(ArchiveText.existingLabel)
        keepPaths.state = .on
        deleteAfter.state = .off
        row(ArchiveText.toLabel, toField)
        row(ArchiveText.intoLabel, intoPopup)
        row(ArchiveText.existingLabel, existingPopup)
        row(nil, keepPaths)
        row(nil, deleteAfter)
        let plan = ExtractPlan.whole(listing, destination: folder)
        row(nil, note(ArchiveText.expected(size: plan.expectedSize, items: plan.itemCount)))
        finish(buttons: [(ArchiveText.testOnly, #selector(testPressed))], okTitle: ArchiveText.extractButton)
        _ = archives
    }

    @objc private func testPressed() {
        testOnly = true
        okPressed()
    }

    func present(on window: NSWindow, done: @escaping (Choice?) -> Void) {
        self.done = done
        presentForm(on: window) { [weak self] ok in
            guard let self else { return }
            let choice = Choice(to: URL(filePath: (self.toField.stringValue as NSString).expandingTildeInPath, directoryHint: .isDirectory),
                                into: self.intoPopup.indexOfSelectedItem == 0 ? .namedFolder : .straight,
                                existing: ExistingRule.allCases[max(0, self.existingPopup.indexOfSelectedItem)],
                                keepPaths: self.keepPaths.state == .on, deleteAfter: self.deleteAfter.state == .on,
                                testOnly: self.testOnly)
            self.done?(ok ? choice : nil)
            self.done = nil
        }
    }
}

/// FR-040 / FR-080: the Archive sheet.
@MainActor
final class ArchiveSheet: ArchiveFormSheet {
    struct Choice {
        var target: URL
        var options: ArchiveWriteOptions
        var keepPaths: Bool
        var eachOwn: Bool
        var moveInto: Bool
        var leaveOut: String?
        var password: ArchiveSecret?
    }

    private let targetField = NSTextField()
    private let formatPopup = NSPopUpButton()
    private let levelPopup = NSPopUpButton()
    private let keepPaths: NSButton
    private let eachOwn: NSButton
    private let moveInto: NSButton
    private let leaveOut: NSButton
    private let split: NSButton
    private let splitSize = NSTextField()
    private let protect: NSButton
    private let password = NSSecureTextField()
    private let again = NSSecureTextField()
    private let matchNote: NSTextField
    private let encryptionPopup = NSPopUpButton()
    private let hideNames: NSButton
    /// Under the password rows: why the format takes no password, or, with one on, to keep it safe (FR-125).
    private var passwordNote: NSTextField!
    private var suggest: NSButton!
    private let leaveOutPatterns: String
    private var done: ((Choice?) -> Void)?
    private let formats = ArchiveFormat.creatable

    init(items: [URL], settings: ArchiveSettings, target: URL, hint: Bool) {
        keepPaths = NSButton(checkboxWithTitle: ArchiveText.keepPaths, target: nil, action: nil)
        eachOwn = NSButton(checkboxWithTitle: ArchiveText.eachOwn, target: nil, action: nil)
        moveInto = NSButton(checkboxWithTitle: ArchiveText.moveInto, target: nil, action: nil)
        leaveOut = NSButton(checkboxWithTitle: ArchiveText.leaveOutExtras, target: nil, action: nil)
        split = NSButton(checkboxWithTitle: ArchiveText.splitParts, target: nil, action: nil)
        protect = NSButton(checkboxWithTitle: ArchiveText.protect, target: nil, action: nil)
        hideNames = NSButton(checkboxWithTitle: ArchiveText.hideNames, target: nil, action: nil)
        matchNote = NSTextField(labelWithString: "")
        leaveOutPatterns = settings.leaveOut
        super.init(title: ArchiveText.sheetTitle)
        targetField.stringValue = target.path
        targetField.setAccessibilityLabel(ArchiveText.archiveLabel)
        targetField.widthAnchor.constraint(greaterThanOrEqualToConstant: 360).isActive = true
        for format in formats { formatPopup.addItem(withTitle: format.displayName) }
        formatPopup.selectItem(at: formats.firstIndex(of: settings.format) ?? 0)
        formatPopup.target = self
        formatPopup.action = #selector(formatChanged)
        formatPopup.setAccessibilityLabel(ArchiveText.formatLabel)
        for level in ArchiveLevel.allCases { levelPopup.addItem(withTitle: level.label) }
        levelPopup.selectItem(at: ArchiveLevel.allCases.firstIndex(of: settings.level) ?? 2)
        levelPopup.setAccessibilityLabel(ArchiveText.compressionLabel)
        keepPaths.state = .on
        leaveOut.state = .on
        splitSize.stringValue = "100"
        splitSize.widthAnchor.constraint(equalToConstant: 70).isActive = true
        splitSize.setAccessibilityLabel(ArchiveText.splitParts)
        for field in [password, again] {
            field.widthAnchor.constraint(greaterThanOrEqualToConstant: 220).isActive = true
            field.target = self
            field.action = #selector(passwordsChanged)
        }
        password.setAccessibilityLabel(ArchiveText.passwordLabel)
        again.setAccessibilityLabel(ArchiveText.againLabel)
        encryptionPopup.addItems(withTitles: [ArchiveText.encryptionAES, ArchiveText.encryptionZipCrypto])
        encryptionPopup.setAccessibilityLabel(ArchiveText.encryptionLabel)
        protect.target = self
        protect.action = #selector(formatChanged)
        split.target = self
        split.action = #selector(formatChanged)
        suggest = NSButton(title: ArchiveText.suggest, target: self, action: #selector(suggestPressed))

        row(ArchiveText.archiveLabel, targetField)
        row(ArchiveText.formatLabel, formatPopup)
        row(ArchiveText.compressionLabel, levelPopup)
        if hint { row(nil, note(ArchiveText.storeHint)) }
        row(nil, keepPaths)
        row(nil, eachOwn)
        row(nil, moveInto)
        row(nil, leaveOut)
        row(nil, split, splitSize, NSTextField(labelWithString: ArchiveText.splitUnit))
        row(nil, protect)
        row(ArchiveText.passwordLabel, password, suggest)
        row(ArchiveText.againLabel, again, matchNote)
        row(ArchiveText.encryptionLabel, encryptionPopup)
        row(nil, hideNames)
        passwordNote = note("")
        row(nil, passwordNote)
        finish(buttons: [], okTitle: ArchiveText.archiveButton)
        formatChanged()
        _ = items
    }

    private var format: ArchiveFormat { formats[max(0, formatPopup.indexOfSelectedItem)] }

    /// FR-125: what the format allows.
    @objc private func formatChanged() {
        let format = format
        let protectReason: String? = format.facts.encryptions.isEmpty ? ArchiveText.tarNoPassword : nil
        set(protect, refused: protectReason)
        if protectReason != nil { protect.state = .off }
        let on = protect.state == .on && protectReason == nil
        for control in [password, again, suggest] as [NSControl] { set(control, refused: on ? nil : protectReason ?? "") }
        // The reason shows in the sheet, not only as a tooltip: a dimmed checkbox alone doesn't say why.
        passwordNote.stringValue = protectReason ?? (on ? ArchiveText.keepSafe : "")
        passwordNote.textColor = protectReason == nil ? .systemOrange : .secondaryLabelColor
        set(encryptionPopup, refused: on && format == .zip ? nil : (format == .zip ? "" : ArchiveText.onlySevenZipHides))
        if case .refused(let reason) = ArchiveCapabilities.verdict(.hideNames, format: format) {
            set(hideNames, refused: reason)
            hideNames.state = .off
        } else {
            set(hideNames, refused: on ? nil : "")
        }
        if case .refused(let reason) = ArchiveCapabilities.verdict(.split, format: format) {
            set(split, refused: reason)
            split.state = .off
        } else {
            set(split, refused: nil)
        }
        set(splitSize, refused: split.state == .on ? nil : "")
        // The archive's name follows the format.
        let path = targetField.stringValue
        let url = URL(filePath: path)
        let name = ExtractPlan.folderName(for: url)
        targetField.stringValue = url.deletingLastPathComponent().appending(path: name + "." + format.fileExtension).path
        passwordsChanged()
    }

    @objc private func passwordsChanged() {
        guard protect.state == .on else { matchNote.stringValue = ""; return }
        let a = password.stringValue
        let b = again.stringValue
        if a.isEmpty { matchNote.stringValue = ""; return }
        let strength = PasswordRules.label(PasswordRules.strength(a))
        matchNote.stringValue = (a == b ? ArchiveText.passwordsMatch : ArchiveText.passwordsDiffer) + " · " + strength
    }

    /// FR-080: a strong random password, shown so it can be kept.
    @objc private func suggestPressed() {
        guard protect.state == .on else { return }
        let text = PasswordRules.suggest()
        password.stringValue = text
        again.stringValue = text
        matchNote.stringValue = text
        matchNote.isSelectable = true
        passwordsChanged()
        matchNote.stringValue = text + " · " + matchNote.stringValue
    }

    override func validate() -> Bool {
        if protect.state == .on {
            guard !password.stringValue.isEmpty, password.stringValue == again.stringValue else {
                NSSound.beep()
                return false
            }
        }
        return !targetField.stringValue.isEmpty
    }

    func present(on window: NSWindow, done: @escaping (Choice?) -> Void) {
        self.done = done
        presentForm(on: window) { [weak self] ok in
            guard let self else { return }
            defer {
                self.password.stringValue = ""
                self.again.stringValue = ""
                self.matchNote.stringValue = ""
            }
            guard ok else { self.done?(nil); self.done = nil; return }
            var options = ArchiveWriteOptions(format: self.format,
                                              level: ArchiveLevel.allCases[max(0, self.levelPopup.indexOfSelectedItem)])
            options.encryption = self.encryptionPopup.indexOfSelectedItem == 1 ? .zipCrypto : .aes256
            options.hideNames = self.hideNames.state == .on
            options.solid = ArchiveSettingsStore.load(from: UserDefaults.standard).solid7z
            if self.split.state == .on, let mb = Int64(self.splitSize.stringValue.trimmingCharacters(in: .whitespaces)), mb > 0 {
                options.splitBytes = mb * 1_000_000
            }
            let secret = self.protect.state == .on ? ArchiveSecret(self.password.stringValue) : nil
            let target = URL(filePath: (self.targetField.stringValue as NSString).expandingTildeInPath)
            let choice = Choice(target: target, options: options, keepPaths: self.keepPaths.state == .on,
                                eachOwn: self.eachOwn.state == .on, moveInto: self.moveInto.state == .on,
                                leaveOut: self.leaveOut.state == .on ? self.leaveOutPatterns : nil, password: secret)
            self.done?(choice)
            self.done = nil
        }
    }
}

/// FR-085: Add / Change password.
@MainActor
final class PasswordSheet: ArchiveFormSheet {
    struct Result {
        let password: ArchiveSecret
        let encryption: ArchiveEncryption
        let hideNames: Bool
    }

    private let password = NSSecureTextField()
    private let again = NSSecureTextField()
    private let encryptionPopup = NSPopUpButton()
    private let hideNames: NSButton
    private let format: ArchiveFormat
    private var done: ((Result?) -> Void)?

    init(format: ArchiveFormat, change: Bool) {
        self.format = format
        hideNames = NSButton(checkboxWithTitle: ArchiveText.hideNames, target: nil, action: nil)
        super.init(title: change ? ArchiveText.menuChangePassword : ArchiveText.menuAddPassword)
        for field in [password, again] { field.widthAnchor.constraint(greaterThanOrEqualToConstant: 240).isActive = true }
        password.setAccessibilityLabel(ArchiveText.newPassword)
        again.setAccessibilityLabel(ArchiveText.againLabel)
        encryptionPopup.addItems(withTitles: [ArchiveText.encryptionAES, ArchiveText.encryptionZipCrypto])
        row(ArchiveText.newPassword, password)
        row(ArchiveText.againLabel, again)
        row(ArchiveText.encryptionLabel, encryptionPopup)
        row(nil, hideNames)
        row(nil, note(ArchiveText.keepSafe, color: .systemOrange))
        finish(buttons: [], okTitle: change ? ArchiveText.changeButton : ArchiveText.addButton)
        set(encryptionPopup, refused: format == .zip ? nil : ArchiveText.onlySevenZipHides)
        if case .refused(let reason) = ArchiveCapabilities.verdict(.hideNames, format: format) { set(hideNames, refused: reason) }
    }

    override func validate() -> Bool {
        guard !password.stringValue.isEmpty, password.stringValue == again.stringValue else {
            NSSound.beep()
            return false
        }
        return true
    }

    func present(on window: NSWindow, done: @escaping (Result?) -> Void) {
        self.done = done
        presentForm(on: window) { [weak self] ok in
            guard let self else { return }
            let result = ok ? Result(password: ArchiveSecret(self.password.stringValue),
                                     encryption: self.encryptionPopup.indexOfSelectedItem == 1 ? .zipCrypto : .aes256,
                                     hideNames: self.hideNames.state == .on && self.format == .sevenZip) : nil
            self.password.stringValue = ""
            self.again.stringValue = ""
            self.done?(result)
            self.done = nil
        }
    }
}
