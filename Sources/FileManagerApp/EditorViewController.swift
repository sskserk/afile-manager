import AppKit
import BrowserCore

/// F4's editor (010): Norton Commander style, in the main window in place of the panes, on the
/// viewer's text view and highlighter. Editable only when the file can be saved back
/// byte-for-byte; saves are explicit and atomic (`AtomicSave`), never over a file changed on disk
/// without asking, and unsaved edits are never dropped without asking (constitution 1.3.0).
@MainActor
final class EditorViewController: ViewerViewController, NSTextStorageDelegate {
    /// Why the file is read-only, if it is.
    private(set) var refusal: EditRefusal?
    /// The editable text's encoding and line ending (from the check).
    private var editable: DecodedText?
    /// The file as last read or saved.
    private var stamp: FileStamp?
    private(set) var isDirty = false
    /// 031: after each successful save (a server file's copy is uploaded then).
    var onSaved: (() -> Void)?
    /// The lowest offset edited since the last change notification.
    private var pendingEdit: Int?

    override var isEditor: Bool { true }
    override var canEdit: Bool { loaded != nil && refusal == nil }

    override var functionKeyCells: [FunctionKeyCell] {
        canEdit ? FunctionKeyBar.editorCells(canSave: true) : super.functionKeyCells
    }

    override var statusSuffix: String? {
        if let refusal { return refusal.reason }
        return isDirty ? L10n.tr("editor.modified") : nil
    }

    override func loadView() {
        super.loadView()
        textView.textStorage?.delegate = self
        NotificationCenter.default.addObserver(self, selector: #selector(textChanged(_:)),
                                               name: NSText.didChangeNotification, object: textView)
        NotificationCenter.default.addObserver(self, selector: #selector(selectionChanged(_:)),
                                               name: NSTextView.didChangeSelectionNotification, object: textView)
    }

    /// After each (re)load: may this file be edited, and its stamp.
    override func didLoad() {
        guard let file = loaded else { return }
        let target = url.resolvingSymlinksInPath()
        let writable = FileManager.default.isWritableFile(atPath: target.path)
        switch EditableText.check(data: file.head.data, totalSize: file.head.totalSize, writable: writable) {
        case .success(let decoded):
            refusal = nil
            editable = decoded
        case .failure(let reason):
            refusal = reason
            editable = nil
        }
        // The stamp taken before the bytes were read (011 research R3), so a write in between makes
        // the save ask instead of overwriting it.
        stamp = file.stamp ?? FileStamp.read(target)
        isDirty = false
        pendingEdit = nil
    }

    // MARK: - Edits (research R5)

    nonisolated func textStorage(_ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorageEditActions,
                                 range editedRange: NSRange, changeInLength delta: Int) {
        guard editedMask.contains(.editedCharacters) else { return }
        let location = editedRange.location
        MainActor.assumeIsolated {
            guard textView.isEditable else { return }
            pendingEdit = min(pendingEdit ?? location, location)
        }
    }

    /// The text system's own change notification: recolor from the edited line on (no timers).
    @objc private func textChanged(_ notification: Notification) {
        guard let offset = pendingEdit, let highlighter else { return }
        pendingEdit = nil
        let text = textView.string as NSString
        highlighter.invalidate(from: offset, text: text)
        forgetColors(from: highlighter.lines.line(containing: min(offset, text.length)))
        colorVisible()
        if !isDirty {
            isDirty = true
            onStateChange?()
        }
        updateStatus()
    }

    @objc private func selectionChanged(_ notification: Notification) {
        updateStatus()
    }

    /// "Ln 12, Col 5": the caret.
    override func positionText() -> String? {
        guard mode == .text, canEdit, let highlighter else { return super.positionText() }
        let caret = min(textView.selectedRange().location, (textView.string as NSString).length)
        let line = highlighter.lines.line(containing: caret)
        return L10n.tr("editor.position", L10n.number(line + 1), L10n.number(caret - highlighter.lines.starts[line] + 1))
    }

    // MARK: - Save (FR-003, FR-004)

    @objc override func saveFileCommand(_ sender: Any?) {
        save(force: false, then: nil)
    }

    /// Saves; `then` gets whether the text is now on disk.
    private func save(force: Bool, then: ((Bool) -> Void)?) {
        guard canEdit, let editable else {
            then?(false)
            return
        }
        let data = EditableText.encode(textView.string, encoding: editable.encoding, lineEnding: editable.lineEnding)
        do {
            stamp = try AtomicSave.save(data, to: url, expected: stamp, force: force)
            isDirty = false
            if let file = loaded {
                loaded = LoadedFile(head: FileHead(data: data, totalSize: Int64(data.count)), mode: file.mode,
                                    media: file.media, decoded: file.decoded, language: file.language)
            }
            updateStatus()
            onStateChange?()
            onSaved?()
            then?(true)
        } catch SaveError.changedOnDisk {
            ask(L10n.tr("editor.changed.title", url.lastPathComponent), L10n.tr("editor.changed.text"),
                [L10n.tr("conflict.overwrite"), L10n.tr("editor.reload"), L10n.tr("common.cancel")],
                tips: [L10n.tr("tip.editor.overwrite"), L10n.tr("tip.editor.reload")]) { [weak self] choice in
                switch choice {
                case 0: self?.save(force: true, then: then)
                case 1:
                    self?.isDirty = false
                    self?.load()
                    then?(false)
                default: then?(false)
                }
            }
        } catch SaveError.missing {
            ask(L10n.tr("editor.missing.title", url.lastPathComponent), L10n.tr("editor.missing.text"), [L10n.tr("editor.saveAnyway"), L10n.tr("common.cancel")],
                tips: [L10n.tr("tip.editor.saveAnyway")]) { [weak self] choice in
                if choice == 0 { self?.save(force: true, then: then) } else { then?(false) }
            }
        } catch {
            let reason = (error as? SaveError)?.message ?? error.localizedDescription
            ask(L10n.tr("editor.saveFailed.title", url.lastPathComponent), L10n.tr("editor.saveFailed.text", reason),
                [L10n.tr("common.ok")]) { _ in then?(false) }
        }
    }

    // MARK: - Leaving (FR-005)

    /// Asks Save / Don't Save / Cancel when there are unsaved edits; `done(true)` means go ahead.
    func confirmDiscard(_ done: @escaping (Bool) -> Void) {
        guard isDirty else { return done(true) }
        ask(L10n.tr("editor.discard.title", url.lastPathComponent), L10n.tr("editor.discard.text"),
            [L10n.tr("keys.save"), L10n.tr("editor.dontSave"), L10n.tr("common.cancel")],
            tips: [L10n.tr("tip.editor.save"), L10n.tr("tip.editor.dontSave")]) { [weak self] choice in
            switch choice {
            case 0: self?.save(force: false, then: done) ?? done(false)
            case 1: done(true)
            default: done(false)
            }
        }
    }

    override func closeRequested() {
        confirmDiscard { [weak self] proceed in
            guard proceed, let self else { return }
            self.isDirty = false
            self.onClose?()
        }
    }

    /// F6 (011): back to the viewer on the same file and place, asking about unsaved changes first
    /// (Save switches only after a successful save; Cancel stays). The viewer reads the disk, so
    /// it never shows unsaved text.
    @objc override func switchViewEditCommand(_ sender: Any?) {
        guard !switching, view.window?.attachedSheet == nil else { return }
        switching = true
        confirmDiscard { [weak self] proceed in
            guard let self else { return }
            self.switching = false
            guard proceed, self.view.window != nil else { return }
            self.isDirty = false
            let place = self.currentPlace()
            let viewerMode: ViewerMode = self.canEdit ? .text : self.mode
            self.onSwitch?(ViewerViewController(url: self.url, start: FileViewStart(mode: viewerMode, place: place,
                                                                                     wrap: self.wrap)))
        }
    }

    /// ⌘R: reload from disk, asking first when there are unsaved edits.
    @objc override func refresh(_ sender: Any?) {
        confirmDiscard { [weak self] proceed in
            if proceed { self?.load() }
        }
    }

    override func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(saveFileCommand(_:)) { return canEdit }
        return super.validateMenuItem(menuItem)
    }

    // MARK: - Sheets

    /// `tips`: the buttons' tooltips in order (038); the rest (Cancel, OK) keep their title and key.
    private func ask(_ title: String, _ text: String, _ buttons: [String], tips: [String] = [],
                     answer: @escaping (Int) -> Void) {
        guard let window = view.window else { return answer(buttons.count - 1) }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        for button in buttons { alert.addButton(withTitle: button) }
        if buttons.count == 3 { alert.buttons[2].keyEquivalent = "\u{1b}" }
        for (index, button) in alert.buttons.enumerated() {
            if index < tips.count { button.setTip(tips[index]) } else { button.setStandardTip() }
        }
        alert.beginSheetModal(for: window) { response in
            MainActor.assumeIsolated { answer(response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue) }
        }
    }
}
