import AppKit
import BrowserCore
import Synchronization

/// A cancel flag shared with a background walk.
final class CancelFlag: Sendable {
    private let flag = Atomic<Bool>(false)
    func set() { flag.store(true, ordering: .relaxed) }
    var isSet: Bool { flag.load(ordering: .relaxed) }
}

/// The sheet's window. 021: reports ⌥ changes and ⌥↩ (event-driven: modifier-change events while the
/// sheet is key, a reset when it stops being key, one read when it becomes key; no timers, no polling).
final class TransferPanel: NSPanel {
    /// Told the modifier state whenever it may have changed.
    var onModifiers: ((NSEvent.ModifierFlags) -> Void)?
    /// Told of ⌥↩ (or ⌥ Enter); returns true when it handled it.
    var onOptionReturn: (() -> Bool)?

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .flagsChanged:
            onModifiers?(event.modifierFlags)
        case .keyDown:
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if event.keyCode == 36 || event.keyCode == 76, flags.contains(.option),
               flags.isDisjoint(with: [.command, .control]), onOptionReturn?() == true {
                return
            }
        default:
            break
        }
        super.sendEvent(event)
    }

    override func becomeKey() {
        super.becomeKey()
        onModifiers?(NSEvent.modifierFlags)
    }

    override func resignKey() {
        super.resignKey()
        onModifiers?([])
    }
}

/// 029 FR-026: what a copy or move from a Found tab adds to the dialog: the From line for sources in many
/// folders, the note about sources left out (inside selected folders), and numbering of same names.
struct FoundTransferContext {
    /// "5 items from 3 folders in ~/dev/wheel/school"; nil when the sources share one folder.
    var fromLine: String?
    /// "Left out because their folder is selected too: 2 items"; nil when none.
    var nestedNote: String?
    /// Same-named sources get `name (N).ext` targets (FoundTransfer.targets).
    var numbering: Bool
}

/// 035 FR-013: what a copy or move from a tree adds to the dialog: each source's folder relative to the tree's root
/// (for "Keep their folders") and the From line when the sources come from more than one folder.
struct TreeTransferContext {
    var relativeFolders: [String]
    var fromLine: String?

    /// The choice is offered when some item is not directly in the root (both choices would be the same otherwise).
    var offersChoice: Bool { relativeFolders.contains { !$0.isEmpty } }
}

/// The confirmation sheet (spec FR-003–FR-009, contracts/copy-dialogs.md), for one item or several
/// (006). It reads the disk only to check the typed target and to count the sources; it never
/// writes.
@MainActor
final class CopyDialog: NSObject, NSTextFieldDelegate {
    struct Choice {
        let items: [CopyItem]
        let policy: ConflictPolicy
        /// 021: Copy when the user chose Copy in the move-or-copy form; otherwise the dialog's kind.
        let kind: TransferKind
    }

    /// What the clash card shows: its lines, and whether it offers the policy choices.
    private struct Card: Equatable {
        var lines: [String] = []
        var choices = false
        var merge = false
    }

    let panel: TransferPanel
    /// Copy (003) or Move (007): the same sheet, worded for its operation.
    private let kind: TransferKind
    private var moving: Bool { kind == .move }
    /// 021: F6's form, "Move or copy", with a Copy button next to Move and ⌥ swapping the default.
    private let offersCopy: Bool
    private var optionHeld = false
    /// 021: the paths as shown (cloud drive names, `~`) and typed text read back.
    private let paths: DisplayPaths
    /// 008: a one-item Move in its own folder, worded Rename (⇧F6).
    private let renaming: Bool
    private let sources: [(url: URL, kind: ItemKind)]
    private let sourceFolder: URL
    /// 029: sources from a Found tab.
    private let found: FoundTransferContext?
    private let foundNote = NSTextField(wrappingLabelWithString: "")
    /// 035: sources from a tree, and the "Put them side by side" / "Keep their folders" choice.
    private let tree: TreeTransferContext?
    private(set) var keepFolders = false
    private let sideBySideRadio = NSButton(radioButtonWithTitle: "", target: nil, action: nil)
    private let keepFoldersRadio = NSButton(radioButtonWithTitle: "", target: nil, action: nil)
    /// The destination's names, read once per folder typed (numbering avoids them).
    private var existingNames: (folder: String, names: Set<String>)?
    private let completion: (Choice?) -> Void
    private var isSingle: Bool { sources.count == 1 }
    private var source: URL { sources[0].url }
    private var sourceKind: ItemKind { sources[0].kind }

    private let field = NSTextField()
    private let message = NSTextField(wrappingLabelWithString: "")
    private let spaceLabel = NSTextField(labelWithString: "")
    private let scanLabel = NSTextField(labelWithString: "")
    private let spinner = NSProgressIndicator()
    private let scanNote = NSTextField(wrappingLabelWithString: "")
    private let clashBox = NSStackView()
    /// The rightmost, default button (↩).
    private let copyButton = NSButton(title: L10n.tr("keys.copy"), target: nil, action: nil)
    /// 021: the second action, left of the default (move-or-copy form only).
    private let otherButton = NSButton(title: L10n.tr("keys.copy"), target: nil, action: nil)
    private let hintLabel = NSTextField(labelWithString: "")
    private let cancelButton = NSButton(title: L10n.tr("common.cancel"), target: nil, action: nil)
    private let content = NSView()

    /// One target per source, once the box reads as a usable path.
    private var targets: [URL]?
    /// Each offered action's verdict on the targets (021: Move and Copy are checked separately).
    private var checks: [TransferKind: TargetCheck] = [:]
    /// True while To still names the item itself in the Rename form (008).
    private var unchangedRename = false
    private var card = Card()
    private var radios: [(ConflictPolicy, NSButton)] = []
    private var plans: [CopyPlan]?
    private let scanCancel = CancelFlag()
    private var finished = false

    init(sources: [(url: URL, kind: ItemKind)], sourceFolder: URL, destinationFolder: URL, kind: TransferKind = .copy,
         renaming: Bool = false, offersCopy: Bool = false, found: FoundTransferContext? = nil,
         tree: TreeTransferContext? = nil, completion: @escaping (Choice?) -> Void) {
        precondition(!sources.isEmpty)
        self.found = found
        self.tree = sources.count > 1 ? tree : nil
        self.kind = kind
        self.renaming = renaming && kind == .move && sources.count == 1
        self.offersCopy = offersCopy && kind == .move && !self.renaming
        paths = DisplayPaths.current(including: [sourceFolder, destinationFolder])
        self.sources = sources
        self.sourceFolder = sourceFolder
        self.completion = completion
        panel = TransferPanel(contentRect: NSRect(x: 0, y: 0, width: 540, height: 300),
                        styleMask: [.titled], backing: .buffered, defer: true)
        super.init()
        let prefill = sources.count == 1
            ? CopyTarget.prefill(destinationFolder: destinationFolder, name: sources[0].url.lastPathComponent)
            : destinationFolder.standardizedFileURL.path
        build(prefill: paths.display(prefill))
    }

    /// FileManager's title: one item names its kind, several count files and folders.
    private var titleText: String {
        let folders = sources.count(where: { $0.kind == .folder })
        if offersCopy { return MoveOrCopyText.dialogTitle(files: sources.count - folders, folders: folders) }
        return CopyText.dialogTitle(files: sources.count - folders, folders: folders, verb: renaming ? .rename : (moving ? .move : .copy))
    }

    // MARK: - Layout

    private func build(prefill: String) {
        let title = NSTextField(labelWithString: titleText)
        title.font = .boldSystemFont(ofSize: NSFont.systemFontSize + 2)
        panel.title = title.stringValue

        // Several items: the folder they are in (FileManager's From card).
        let fromText = isSingle ? source.path : sourceFolder.standardizedFileURL.path
        let fromPath = NSTextField(labelWithString: (isSingle ? nil : found?.fromLine ?? tree?.fromLine)
            ?? paths.display(fromText))
        fromPath.lineBreakMode = .byTruncatingMiddle
        fromPath.isSelectable = true
        fromPath.toolTip = isSingle ? paths.display(fromText) : sources.map(\.url.lastPathComponent).joined(separator: "\n")
        fromPath.setAccessibilityLabel(L10n.tr("dialog.from"))
        fromPath.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        field.stringValue = prefill
        field.delegate = self
        field.target = self
        field.action = #selector(confirm(_:))
        field.lineBreakMode = .byTruncatingHead
        field.setAccessibilityLabel(L10n.tr(isSingle ? "dialog.destinationPath" : "dialog.destinationFolder"))
        field.toolTip = L10n.tr("tip.copy.field")
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        message.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        message.isHidden = true
        message.preferredMaxLayoutWidth = Self.width - 40
        spaceLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        spaceLabel.textColor = .secondaryLabelColor

        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        spinner.setAccessibilityLabel(L10n.tr("dialog.scanning"))
        scanLabel.stringValue = CopyText.scanLine(ScanTotals())
        let scanRow = NSStackView(views: [scanLabel, spinner])
        scanRow.spacing = 6
        scanNote.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        scanNote.textColor = .systemOrange
        scanNote.isHidden = true
        scanNote.preferredMaxLayoutWidth = Self.width - 40

        foundNote.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        foundNote.textColor = .secondaryLabelColor
        foundNote.preferredMaxLayoutWidth = Self.width - 40
        foundNote.isHidden = true

        clashBox.orientation = .vertical
        clashBox.alignment = .leading
        clashBox.spacing = 4
        clashBox.isHidden = true
        clashBox.setAccessibilityElement(true)
        clashBox.setAccessibilityRole(.group)
        clashBox.setAccessibilityLabel(L10n.tr("dialog.ifExists"))

        cancelButton.target = self
        cancelButton.action = #selector(cancel(_:))
        cancelButton.keyEquivalent = "\u{1b}"
        copyButton.title = L10n.tr(renaming ? "common.rename" : (moving ? "keys.move" : "keys.copy"))
        copyButton.target = self
        copyButton.action = #selector(confirm(_:))
        copyButton.keyEquivalent = "\r"
        cancelButton.setStandardTip()
        // 021's Move-or-Copy form sets its pair's tooltips as ⌥ changes them (`render`).
        if !offersCopy {
            copyButton.setTip(renaming ? L10n.tr("tip.copy.rename") : moving ? L10n.tr("tip.copy.move") : L10n.tr("tip.copy.copy"))
        }
        otherButton.target = self
        otherButton.action = #selector(confirmOther(_:))
        hintLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        hintLabel.textColor = .secondaryLabelColor
        hintLabel.lineBreakMode = .byTruncatingTail
        hintLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let buttons = NSStackView(views: offersCopy ? [hintLabel, spacer, cancelButton, otherButton, copyButton]
                                                    : [spacer, cancelButton, copyButton])
        buttons.spacing = 8
        if offersCopy {
            buttons.setCustomSpacing(12, after: hintLabel)
            // The pair swaps titles under ⌥; equal widths keep the footer still.
            otherButton.widthAnchor.constraint(equalTo: copyButton.widthAnchor).isActive = true
            copyButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 76).isActive = true
            panel.onModifiers = { [weak self] flags in self?.setOption(flags.contains(.option)) }
            panel.onOptionReturn = { [weak self] in self?.choose(.copy); return true }
        }

        // 035: the tree's choice, under From (default: side by side).
        var choice: [NSView] = []
        if let tree, tree.offersChoice {
            sideBySideRadio.title = TreeText.sideBySide
            keepFoldersRadio.title = TreeText.keepFolders(TreeRules.folderList(tree.relativeFolders))
            for radio in [sideBySideRadio, keepFoldersRadio] {
                radio.target = self
                radio.action = #selector(treeChoicePicked(_:))
                radio.lineBreakMode = .byTruncatingTail
                radio.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            }
            sideBySideRadio.toolTip = L10n.tr("tip.tree.sideBySide")
            keepFoldersRadio.toolTip = L10n.tr("tip.tree.keepFolders")
            sideBySideRadio.state = .on
            keepFoldersRadio.state = .off
            choice = [sideBySideRadio, keepFoldersRadio]
        }
        let stack = NSStackView(views: [
            title,
            sectionLabel(L10n.tr("dialog.from")), fromPath,
        ] + choice + [
            sectionLabel(L10n.tr("dialog.to")), field, message, spaceLabel,
            scanRow, scanNote, foundNote,
            clashBox,
            buttons,
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.setCustomSpacing(12, after: title)
        stack.setCustomSpacing(choice.isEmpty ? 12 : 4, after: fromPath)
        if let last = choice.last { stack.setCustomSpacing(12, after: last) }
        stack.setCustomSpacing(12, after: scanNote)
        stack.setCustomSpacing(16, after: clashBox)
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false
        // 021: no empty band under the buttons; the sheet is as tall as its content (see fitToContent).
        stack.setHuggingPriority(.defaultHigh, for: .vertical)
        for view in [fromPath, field, message, scanNote, foundNote, buttons, clashBox] {
            view.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40).isActive = true
        }
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            content.widthAnchor.constraint(equalToConstant: Self.width),
        ])
        panel.contentView = content
        panel.initialFirstResponder = field
        panel.autorecalculatesKeyViewLoop = true
        optionHeld = offersCopy && NSEvent.modifierFlags.contains(.option)
        revalidate()
    }

    private static let width: CGFloat = 540

    /// Sizes the sheet to its content, keeping its top edge where it is (021 FR-012).
    private func fitToContent() {
        content.layoutSubtreeIfNeeded()
        let size = content.fittingSize
        let wanted = panel.frameRect(forContentRect: NSRect(origin: .zero, size: size)).size
        var frame = panel.frame
        guard abs(frame.height - wanted.height) > 0.5 || abs(frame.width - wanted.width) > 0.5 else { return }
        frame.origin.y += frame.height - wanted.height
        frame.size = wanted
        panel.setFrame(frame, display: true, animate: false)
    }

    private func sectionLabel(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
        label.textColor = .secondaryLabelColor
        return label
    }

    // MARK: - Showing

    func present(on window: NSWindow) {
        window.beginSheet(panel, keeping: self)
        panel.makeFirstResponder(field)
        if renaming, let editor = field.currentEditor() {
            // The name before its extension, so typing replaces it (008 FR-013).
            let range = RenameField.selection(path: field.stringValue, isFolder: sourceKind == .folder)
            editor.selectedRange = NSRange(location: range.location, length: range.length)
        }
        startScan()
    }

    private func close(with choice: Choice?) {
        guard !finished else { return }
        finished = true
        if plans == nil { scanCancel.set() }
        panel.sheetParent?.endSheet(panel)
        completion(choice)
    }

    @objc private func cancel(_ sender: Any?) {
        close(with: nil)
    }

    /// The default button, or Return in the box.
    @objc private func confirm(_ sender: Any?) {
        // Return in the box sends the field's action; only a Return counts, not focus loss.
        if sender as AnyObject? === field, NSApp.currentEvent?.type != .keyDown { return }
        choose(defaultKind)
    }

    /// 021: the second button (Copy, or Move while ⌥ is held).
    @objc private func confirmOther(_ sender: Any?) {
        choose(MoveOrCopyFooter(optionHeld: optionHeld).secondary)
    }

    /// The action the default button stands for.
    private var defaultKind: TransferKind {
        offersCopy ? MoveOrCopyFooter(optionHeld: optionHeld).primary : kind
    }

    /// Runs `action` when its own checks pass; returns whether the sheet closed.
    @discardableResult
    private func choose(_ action: TransferKind) -> Bool {
        guard !finished, isAllowed(action), let targets, targets.count == sources.count else { return false }
        let policy = radios.first { $0.1.state == .on }?.0 ?? .ask
        let items = sources.indices.map { i in
            CopyItem(source: sources[i].url, target: targets[i], plan: plans?[i])
        }
        close(with: Choice(items: items, policy: policy, kind: action))
        return true
    }

    private func isAllowed(_ action: TransferKind) -> Bool {
        guard targets != nil, !unchangedRename, let check = checks[action] else { return false }
        return check.refusal == nil
    }

    /// 035: "Put them side by side" / "Keep their folders".
    @objc private func treeChoicePicked(_ sender: NSButton) {
        setKeepFolders(sender === keepFoldersRadio)
    }

    /// 035: picks the choice (the radios, and tests).
    func setKeepFolders(_ keep: Bool) {
        guard tree?.offersChoice == true, !finished else { return }
        keepFolders = keep
        sideBySideRadio.state = keep ? .off : .on
        keepFoldersRadio.state = keep ? .on : .off
        revalidate()
    }

    /// The targets the dialog would copy to now (tests).
    var currentTargets: [URL]? { targets }

    /// Presses the default button (tests).
    func confirmForTesting() { choose(defaultKind) }

    /// ⌥ went down or up (021 FR-004).
    private func setOption(_ held: Bool) {
        guard offersCopy, held != optionHeld, !finished else { return }
        optionHeld = held
        render()
    }

    // MARK: - Checks

    func controlTextDidChange(_ obj: Notification) {
        revalidate()
    }

    private func revalidate() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let text = paths.expand(field.stringValue)
        let actions: [TransferKind] = offersCopy ? [.move, .copy] : [kind]
        checks = [:]
        var issue: String?
        if isSingle {
            switch CopyTarget.resolve(text, sourceFolder: sourceFolder, sourceName: source.lastPathComponent,
                                      sourceIsFolder: sourceKind == .folder, home: home) {
            case .failure(let failure):
                targets = nil
                issue = failure.message
            case .success(let url):
                targets = [url]
                for action in actions {
                    checks[action] = CopyTarget.check(target: url, source: source, sourceKind: sourceKind,
                                                      moving: action == .move)
                }
            }
        } else {
            switch CopyTarget.resolveFolder(text, sourceFolder: sourceFolder, home: home) {
            case .failure(let failure):
                targets = nil
                issue = failure.message
            case .success(let folder) where tree != nil:
                // 035 FR-013: side by side, or under their folders relative to the tree's root.
                let urls = sources.map(\.url)
                targets = TreeRules.transferTargets(sources: urls, relativeFolders: tree?.relativeFolders ?? [],
                                                    into: folder, keepFolders: keepFolders)
                for action in actions {
                    checks[action] = keepFolders
                        ? TreeRules.checkTargets(sources: urls, targets: targets ?? [], into: folder, moving: action == .move)
                        : CopyTarget.check(folder: folder, sources: urls, moving: action == .move)
                }
            case .success(let folder):
                if found?.numbering == true {
                    // 029: same names from different folders never overwrite each other (FR-026).
                    targets = FoundTransfer.targets(for: sources.map { ($0.url, $0.kind == .folder) }, into: folder,
                                                    existing: names(in: folder))
                } else {
                    targets = sources.map { folder.appending(path: $0.url.lastPathComponent, directoryHint: .notDirectory) }
                }
                for action in actions {
                    checks[action] = CopyTarget.check(folder: folder, sources: sources.map(\.url), moving: action == .move)
                }
            }
        }
        if let issue { for action in actions { checks[action] = TargetCheck(refusal: issue) } }
        let target = targets?.first
        // Rename (008): To still naming the item itself is the starting point, not an error; the
        // button stays disabled until the name changes.
        unchangedRename = renaming && checks[kind]?.refusal != nil
            && target?.standardizedFileURL.path == source.standardizedFileURL.path

        if !unchangedRename, let target, let free = FileCopier.availableSpace(at: target.deletingLastPathComponent()),
           let total = FileCopier.totalSpace(at: target.deletingLastPathComponent()) {
            spaceLabel.stringValue = CopyText.spaceLine(free: free, total: total)
            spaceLabel.isHidden = false
        } else {
            spaceLabel.isHidden = true
        }
        renderFoundNote()
        let newCard = unchangedRename ? Card() : makeCard()
        if newCard != card || clashBox.arrangedSubviews.isEmpty != newCard.lines.isEmpty {
            card = newCard
            rebuildClashBox()
        }
        render()
    }

    /// The message line, the buttons and the hint, for the current checks and ⌥ state.
    private func render() {
        let check = checks[defaultKind]
        let refusal = check?.refusal
        let warning = check?.warning
        message.stringValue = refusal ?? warning ?? ""
        message.textColor = refusal != nil ? .systemRed : .systemOrange
        message.isHidden = unchangedRename || (refusal == nil && warning == nil)
        field.setAccessibilityHelp(message.isHidden ? nil : message.stringValue)
        copyButton.isEnabled = isAllowed(defaultKind)
        if offersCopy {
            let footer = MoveOrCopyFooter(optionHeld: optionHeld)
            copyButton.title = MoveOrCopyText.buttonTitle(footer.primary)
            copyButton.toolTip = MoveOrCopyText.buttonHelp(footer.primary, isDefault: true)
            copyButton.setAccessibilityHelp(copyButton.toolTip)
            otherButton.title = MoveOrCopyText.buttonTitle(footer.secondary)
            otherButton.toolTip = MoveOrCopyText.buttonHelp(footer.secondary, isDefault: false)
            otherButton.setAccessibilityHelp(otherButton.toolTip)
            otherButton.isEnabled = isAllowed(footer.secondary)
            hintLabel.stringValue = footer.hint
            hintLabel.setAccessibilityLabel(footer.hintAccessibility)
        }
        fitToContent()
    }

    /// 029: the nested and numbered notes under the scan line.
    private func renderFoundNote() {
        guard let found else { return }
        var lines: [String] = []
        if let nested = found.nestedNote { lines.append(nested) }
        if found.numbering, let targets {
            let urls = sources.map(\.url)
            let renamed = FoundTransfer.renamedCount(sources: urls, targets: targets)
            if renamed > 0, let example = zip(urls, targets).first(where: { $0.lastPathComponent != $1.lastPathComponent }) {
                lines.append(FindText.transferNumbered(renamed, example: example.1.lastPathComponent))
            }
        }
        foundNote.stringValue = lines.joined(separator: "\n")
        foundNote.isHidden = lines.isEmpty
    }

    /// The names in `folder` now (read once per folder; empty when it does not exist yet).
    private func names(in folder: URL) -> Set<String> {
        let path = folder.standardizedFileURL.path
        if let existingNames, existingNames.folder == path { return existingNames.names }
        let names = Set((try? FileManager.default.contentsOfDirectory(atPath: path)) ?? [])
        existingNames = (path, names)
        return names
    }

    /// What the destination already holds (FR-009): one item's clash, or several counted (006).
    private func makeCard() -> Card {
        guard let targets, let first = targets.first else { return Card() }
        if isSingle {
            let preview = CopyTarget.preview(target: first, incoming: sourceKind)
            let lines = CopyText.clashLines(preview, name: first.lastPathComponent)
            switch preview {
            case .sameKind: return Card(lines: lines, choices: true, merge: false)
            case .merge: return Card(lines: lines, choices: true, merge: true)
            case .none, .crossKind: return Card(lines: lines) // a cross-kind clash is asked during the copy
            }
        }
        var counts = CopyTarget.preview(folder: first.deletingLastPathComponent(), sources: sources.map(\.url))
        if found?.numbering == true || keepFolders {
            // Numbered targets are fresh names: count the clashes of the targets themselves.
            counts = ClashCounts()
            for (source, target) in zip(sources, targets) {
                switch CopyTarget.preview(target: target, incoming: source.kind) {
                case .none: break
                case .sameKind: counts.sameKind += 1
                case .merge: counts.merge += 1
                case .crossKind: counts.crossKind += 1
                }
            }
        }
        return Card(lines: CopyText.clashLines(counts), choices: counts.sameKind > 0 || counts.merge > 0,
                    merge: counts.sameKind == 0 && counts.merge > 0)
    }

    private func rebuildClashBox() {
        for view in clashBox.arrangedSubviews { clashBox.removeArrangedSubview(view); view.removeFromSuperview() }
        radios = []
        clashBox.isHidden = card.lines.isEmpty
        for line in card.lines {
            let label = NSTextField(wrappingLabelWithString: line)
            label.preferredMaxLayoutWidth = Self.width - 40
            clashBox.addArrangedSubview(label)
            label.widthAnchor.constraint(equalTo: clashBox.widthAnchor).isActive = true
        }
        guard card.choices else { return }
        let merge = card.merge
        for policy in CopyText.dialogPolicies {
            let radio = NSButton(radioButtonWithTitle: CopyText.policyLabel(policy, merge: merge),
                                 target: self, action: #selector(radioPicked(_:)))
            radio.state = policy == .ask ? .on : .off
            radio.toolTip = TooltipText.policy(policy)
            radios.append((policy, radio))
            clashBox.addArrangedSubview(radio)
        }
        NSAccessibility.post(element: clashBox, notification: .layoutChanged)
    }

    @objc private func radioPicked(_ sender: NSButton) {
        for (_, radio) in radios { radio.state = radio === sender ? .on : .off }
    }

    // MARK: - Counting the source (FR-007)

    /// Counts every source, one after another, showing the running total.
    private func startScan() {
        spinner.startAnimation(nil)
        let urls = sources.map(\.url)
        let flag = scanCancel
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result: Result<[CopyPlan], Error>
            do {
                var plans: [CopyPlan] = []
                var done = ScanTotals()
                for url in urls {
                    let base = done
                    let plan = try CopyScanner.scan(url, isCancelled: { flag.isSet }, progress: { totals in
                        let sum = ScanTotals(bytes: base.bytes + totals.bytes, files: base.files + totals.files,
                                             folders: base.folders + totals.folders)
                        DispatchQueue.main.async { MainActor.assumeIsolated { self?.show(sum) } }
                    })
                    plans.append(plan)
                    done = ScanTotals(bytes: done.bytes + plan.totalBytes, files: done.files + plan.fileCount,
                                      folders: done.folders + plan.folderCount)
                }
                result = .success(plans)
            } catch {
                result = .failure(error)
            }
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.scanEnded(result) } }
        }
    }

    private func show(_ totals: ScanTotals) {
        guard !finished else { return }
        scanLabel.stringValue = CopyText.scanLine(totals)
    }

    private func scanEnded(_ result: Result<[CopyPlan], Error>) {
        spinner.stopAnimation(nil)
        guard !finished else { return }
        switch result {
        case .success(let plans):
            self.plans = plans
            show(ScanTotals(bytes: plans.reduce(0) { $0 + $1.totalBytes }, files: plans.reduce(0) { $0 + $1.fileCount },
                            folders: plans.reduce(0) { $0 + $1.folderCount }))
        case .failure:
            scanNote.stringValue = CopyText.scanStopped
            scanNote.isHidden = false
            fitToContent()
        }
    }
}
