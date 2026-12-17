import AppKit
import BrowserCore
@preconcurrency import SwiftTerm

/// The app's Settings window (014): a standard toolbar-style settings window with the General pane
/// (015) first, then Appearance (043), then Terminal (contracts/settings-ui.md). Created when Settings… is chosen and
/// released when closed, so its preview terminal exists only while it is open. Its position is not
/// saved. The window's title follows the selected pane.
@MainActor
final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    /// The window closed; the owner drops this controller.
    var onClose: (() -> Void)?
    /// 015 extension: the user picked another pane (saved with the session, shown next time).
    var onPaneChange: ((SettingsPane) -> Void)? {
        get { (contentViewController as? SettingsTabsController)?.onPaneChange }
        set { (contentViewController as? SettingsTabsController)?.onPaneChange = newValue }
    }

    init(saver: SessionSaver, favorites: FavoritesBook, pane: SettingsPane = .general) {
        let tabs = SettingsTabsController()
        tabs.tabStyle = .toolbar
        tabs.canPropagateSelectedChildViewControllerTitle = true
        let general = NSTabViewItem(viewController: GeneralSettingsViewController(saver: saver, favorites: favorites))
        general.label = L10n.tr("settings.general")
        general.toolTip = L10n.tr("tip.settings.general")
        general.image = NSImage(systemSymbolName: "gearshape", accessibilityDescription: L10n.tr("settings.general"))
        tabs.addTabViewItem(general)
        // 043: Appearance, between General and Terminal.
        let appearance = NSTabViewItem(viewController: AppearanceSettingsViewController())
        appearance.label = L10n.tr("settings.appearance")
        appearance.toolTip = L10n.tr("tip.settings.appearance")
        appearance.image = NSImage(systemSymbolName: "paintpalette", accessibilityDescription: L10n.tr("settings.appearance"))
        tabs.addTabViewItem(appearance)
        let terminal = NSTabViewItem(viewController: TerminalSettingsViewController())
        terminal.label = L10n.tr("keys.terminal")
        terminal.toolTip = L10n.tr("tip.settings.terminal")
        terminal.image = NSImage(systemSymbolName: "terminal", accessibilityDescription: L10n.tr("keys.terminal"))
        tabs.addTabViewItem(terminal)
        // 050: Archives, after Terminal.
        let archives = NSTabViewItem(viewController: ArchiveSettingsViewController())
        archives.label = ArchiveText.settingsTab
        archives.toolTip = ArchiveText.settingsTab
        archives.image = NSImage(systemSymbolName: "archivebox", accessibilityDescription: ArchiveText.settingsTab)
        tabs.addTabViewItem(archives)
        tabs.selectedTabViewItemIndex = SettingsPane.allCases.firstIndex(of: pane) ?? 0
        tabs.useOneSize()

        let window = SettingsWindow(contentViewController: tabs)
        window.styleMask = [.titled, .closable]
        window.toolbarStyle = .preference
        window.isRestorable = false
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.setContentSize(tabs.paneSize)
        super.init(window: window)
        window.delegate = self
        window.center()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    func windowWillClose(_ notification: Notification) {
        onClose?()
    }

    #if DEBUG
    var terminalPane: TerminalSettingsViewController? {
        guard let tabs = contentViewController as? NSTabViewController,
              let index = tabs.tabViewItems.firstIndex(where: { $0.viewController is TerminalSettingsViewController })
        else { return nil }
        // 015: General is first; the 014 debug hook drives the Terminal pane, so it is shown.
        tabs.selectedTabViewItemIndex = index
        return tabs.tabViewItems[index].viewController as? TerminalSettingsViewController
    }
    #endif
}

/// The Settings panes (015 extension): reports the user's pick so the next Settings opens on it.
@MainActor
final class SettingsTabsController: NSTabViewController {
    var onPaneChange: ((SettingsPane) -> Void)?

    /// The one content size every pane gets (`useOneSize`).
    private(set) var paneSize: NSSize = .zero

    /// One window size for every pane, so switching panes never resizes the window: the largest pane's own size in
    /// this language, measured once when the window is made. A narrower or shorter pane sits at the top, centred. (Before, each
    /// pane asked for its own size and Archives asked for none, so the window kept whatever the last pane left.)
    func useOneSize() {
        var hosts: [(NSViewController, NSView)] = []
        for item in tabViewItems {
            guard let pane = item.viewController else { continue }
            let content = pane.view
            content.translatesAutoresizingMaskIntoConstraints = false
            let host = NSView()
            host.addSubview(content)
            NSLayoutConstraint.activate([
                content.topAnchor.constraint(equalTo: host.topAnchor),
                content.centerXAnchor.constraint(equalTo: host.centerXAnchor),
                content.leadingAnchor.constraint(greaterThanOrEqualTo: host.leadingAnchor),
                content.bottomAnchor.constraint(lessThanOrEqualTo: host.bottomAnchor),
            ])
            let size = content.fittingSize
            paneSize = NSSize(width: max(paneSize.width, ceil(size.width)), height: max(paneSize.height, ceil(size.height)))
            hosts.append((pane, host))
        }
        for (pane, host) in hosts {
            host.setFrameSize(paneSize)
            pane.view = host
            pane.preferredContentSize = paneSize
        }
        preferredContentSize = paneSize
    }

    override func tabView(_ tabView: NSTabView, didSelect tabViewItem: NSTabViewItem?) {
        super.tabView(tabView, didSelect: tabViewItem)
        guard let item = tabViewItem else { return }
        let pane: SettingsPane = item.viewController is ArchiveSettingsViewController ? .archives
            : item.viewController is TerminalSettingsViewController ? .terminal
            : item.viewController is AppearanceSettingsViewController ? .appearance : .general
        onPaneChange?(pane)
    }
}

/// Settings › General (015, contracts/session-ui.md): whether the session is restored at launch, and
/// a way to forget it now. The checkbox's only key is `RestoreSession` (saved only when off).
@MainActor
final class GeneralSettingsViewController: NSViewController {
    private let saver: SessionSaver
    private let store: PreferenceStore = UserDefaults.standard
    private let restoreCheckbox = NSButton(checkboxWithTitle: L10n.tr("settings.restore"), target: nil, action: nil)
    private let clearButton = NSButton(title: L10n.tr("settings.clearSession"), target: nil, action: nil)
    /// 025: Panels › Show file extensions in names (key `ShowFileExtensions`, saved only when on).
    private let extensionsCheckbox = NSButton(checkboxWithTitle: L10n.tr("settings.showExtensions"), target: nil, action: nil)
    /// 026: Language: System default or one shipped language (the app's own `AppleLanguages`).
    private let languagePopup = NSPopUpButton()
    private let languageNote = NSTextField(wrappingLabelWithString: "")
    private let relaunchButton = NSButton(title: L10n.tr("settings.language.relaunch"), target: nil, action: nil)
    /// 017: favourites are kept apart from the session; this pane can only remove them all.
    private let favorites: FavoritesBook
    private let removeFavoritesButton = NSButton(title: FavoriteText.removeAllSettings, target: nil, action: nil)
    private var favoritesToken: Int?

    init(saver: SessionSaver, favorites: FavoritesBook) {
        self.saver = saver
        self.favorites = favorites
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    deinit {
        // The book outlives this pane; the token is dropped on the main actor.
        if let token = favoritesToken {
            let book = favorites
            Task { @MainActor in book.removeObserver(token) }
        }
    }

    override func loadView() {
        title = L10n.tr("settings.general")
        restoreCheckbox.target = self
        restoreCheckbox.action = #selector(restoreToggled(_:))
        restoreCheckbox.setAccessibilityLabel(L10n.tr("settings.restore"))
        restoreCheckbox.toolTip = L10n.tr("tip.settings.restore")
        clearButton.target = self
        clearButton.action = #selector(clearSession(_:))
        clearButton.bezelStyle = .push
        clearButton.setAccessibilityLabel(L10n.tr("settings.clearSession"))
        clearButton.toolTip = L10n.tr("tip.settings.clear")

        let note = NSTextField(wrappingLabelWithString: L10n.tr("settings.restoreNote"))
        note.textColor = .secondaryLabelColor
        note.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        note.preferredMaxLayoutWidth = 440

        // The note and the button line up with the checkbox's title, as in the system's own settings.
        let detail = NSStackView(views: [note, clearButton])
        detail.orientation = .vertical
        detail.alignment = .leading
        detail.spacing = 16
        detail.edgeInsets = NSEdgeInsets(top: 0, left: 20, bottom: 0, right: 0)

        // 025: Panels. The View menu's Show File Extensions flips the same key; both stay in sync
        // through the defaults notification.
        let panelsTitle = NSTextField(labelWithString: L10n.tr("settings.panels"))
        panelsTitle.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        extensionsCheckbox.target = self
        extensionsCheckbox.action = #selector(extensionsToggled(_:))
        extensionsCheckbox.setAccessibilityLabel(L10n.tr("settings.showExtensions"))
        extensionsCheckbox.toolTip = L10n.tr("tip.settings.extensions")
        let extensionsNote = NSTextField(wrappingLabelWithString: L10n.tr("settings.showExtensionsNote"))
        extensionsNote.textColor = .secondaryLabelColor
        extensionsNote.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        extensionsNote.preferredMaxLayoutWidth = 440
        let extensionsDetail = NSStackView(views: [extensionsNote])
        extensionsDetail.orientation = .vertical
        extensionsDetail.alignment = .leading
        extensionsDetail.edgeInsets = NSEdgeInsets(top: 0, left: 20, bottom: 0, right: 0)
        NotificationCenter.default.addObserver(self, selector: #selector(defaultsChanged(_:)),
                                               name: UserDefaults.didChangeNotification, object: nil)

        // 017: Favorites, separate from the session (FR-023).
        let favoritesTitle = NSTextField(labelWithString: FavoriteText.submenu)
        favoritesTitle.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        let favoritesNote = NSTextField(wrappingLabelWithString: FavoriteText.settingsNote)
        favoritesNote.textColor = .secondaryLabelColor
        favoritesNote.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        favoritesNote.preferredMaxLayoutWidth = 440
        removeFavoritesButton.target = self
        removeFavoritesButton.action = #selector(removeAllFavorites(_:))
        removeFavoritesButton.bezelStyle = .push
        removeFavoritesButton.setAccessibilityLabel(L10n.tr("settings.removeFavoritesLabel"))
        removeFavoritesButton.toolTip = L10n.tr("tip.fav.removeAll")
        let favoritesDetail = NSStackView(views: [favoritesNote, removeFavoritesButton])
        favoritesDetail.orientation = .vertical
        favoritesDetail.alignment = .leading
        favoritesDetail.spacing = 12
        favoritesDetail.edgeInsets = NSEdgeInsets(top: 0, left: 20, bottom: 0, right: 0)
        favoritesToken = favorites.addObserver { [weak self] in self?.sync() }

        let language = makeLanguageSection()
        let stack = NSStackView(views: [language, restoreCheckbox, detail, panelsTitle, extensionsCheckbox, extensionsDetail,
                                        favoritesTitle, favoritesDetail])
        stack.setCustomSpacing(24, after: language)
        stack.setCustomSpacing(24, after: detail)
        stack.setCustomSpacing(24, after: extensionsDetail)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 24, bottom: 24, right: 24)
        stack.translatesAutoresizingMaskIntoConstraints = false

        let root = NSView()
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: root.topAnchor),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            root.widthAnchor.constraint(equalToConstant: 520),
        ])
        root.setFrameSize(root.fittingSize)
        preferredContentSize = root.fittingSize
        view = root
        sync()
    }

    /// 026: Language. The popup lists System default, then every shipped language in its own name. A
    /// change is saved at once and applies after a relaunch, which the note and button offer.
    private func makeLanguageSection() -> NSView {
        let title = NSTextField(labelWithString: L10n.tr("settings.language"))
        title.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        languagePopup.removeAllItems()
        languagePopup.addItem(withTitle: L10n.tr("settings.language.system"))
        languagePopup.menu?.addItem(.separator())
        for language in LanguageSettings.all {
            let item = NSMenuItem(title: language.name, action: nil, keyEquivalent: "")
            item.representedObject = language.id
            languagePopup.menu?.addItem(item)
        }
        languagePopup.target = self
        languagePopup.action = #selector(languageChosen(_:))
        languagePopup.setAccessibilityLabel(L10n.tr("settings.language"))
        languagePopup.toolTip = L10n.tr("tip.settings.language")
        languageNote.textColor = .secondaryLabelColor
        languageNote.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        languageNote.preferredMaxLayoutWidth = 440
        relaunchButton.target = self
        relaunchButton.action = #selector(relaunchNow(_:))
        relaunchButton.bezelStyle = .push
        relaunchButton.toolTip = L10n.tr("tip.settings.relaunch")
        let detail = NSStackView(views: [languageNote, relaunchButton])
        detail.orientation = .vertical
        detail.alignment = .leading
        detail.spacing = 8
        detail.edgeInsets = NSEdgeInsets(top: 0, left: 20, bottom: 0, right: 0)
        let stack = NSStackView(views: [title, languagePopup, detail])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        return stack
    }

    private var appDomain: [String: Any]? {
        UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier ?? FileSessionStore.fallbackBundleID)
    }

    private func syncLanguage() {
        let chosen = LanguageSettings.chosen(appDomain: appDomain)
        if let chosen, let item = languagePopup.itemArray.first(where: { $0.representedObject as? String == chosen }) {
            languagePopup.select(item)
        } else {
            languagePopup.selectItem(at: 0)
        }
        // The note and Relaunch Now show only while the saved choice differs from the one in use.
        let pending = chosen != AppDelegate.languageAtLaunch
        languageNote.stringValue = L10n.tr(pending ? "settings.language.pending" : "settings.language.note")
        relaunchButton.isHidden = !pending
    }

    @objc private func languageChosen(_ sender: NSPopUpButton) {
        let id = sender.selectedItem?.representedObject as? String
        let changed = LanguageSettings.choose(id, appDomain: appDomain, in: store)
        syncLanguage()
        if changed, !relaunchButton.isHidden {
            NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [
                .announcement: L10n.tr("settings.language.pending"),
                .priority: NSAccessibilityPriorityLevel.medium.rawValue,
            ])
        }
    }

    /// Quits through the usual path (unsaved edits, a running command and copies are asked about; the
    /// session is saved) and opens the app again once it has quit.
    @objc private func relaunchNow(_ sender: Any?) {
        (NSApp.delegate as? AppDelegate)?.relaunch()
    }

    private func sync() {
        let on = GeneralSettingsStore.restoreSession(in: store)
        restoreCheckbox.state = on ? .on : .off
        clearButton.isEnabled = on
        extensionsCheckbox.state = GeneralSettingsStore.showFileExtensions(in: store) ? .on : .off
        removeFavoritesButton.isEnabled = !favorites.items.isEmpty
        syncLanguage()
    }

    /// Remove All Favorites… (FR-023): asks first; the seed does not come back.
    @objc private func removeAllFavorites(_ sender: Any?) {
        guard let window = view.window, window.attachedSheet == nil, !favorites.items.isEmpty else { return }
        let alert = NSAlert()
        alert.messageText = FavoriteText.removeAllTitle(favorites.items.count)
        alert.informativeText = FavoriteText.removeAllDetail
        alert.addButton(withTitle: FavoriteText.cancel)
        alert.addButton(withTitle: FavoriteText.removeAllButton)
        alert.setTips(nil, L10n.tr("tip.fav.removeAll"))
        alert.beginSheetModal(for: window) { [weak self] response in
            MainActor.assumeIsolated {
                guard response == .alertSecondButtonReturn, let self else { return }
                self.favorites.removeAll()
                NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [
                    .announcement: L10n.tr("settings.favoritesRemoved"),
                    .priority: NSAccessibilityPriorityLevel.medium.rawValue,
                ])
            }
        }
    }

    /// Off: the saved session is deleted at once and nothing is saved; on: saved again shortly.
    @objc private func restoreToggled(_ sender: NSButton) {
        let on = sender.state == .on
        GeneralSettingsStore.setRestoreSession(on, in: store)
        saver.setEnabled(on)
        sync()
    }

    /// 025: saved at once; the main window hears the defaults notification and redraws both panes.
    @objc private func extensionsToggled(_ sender: NSButton) {
        GeneralSettingsStore.setShowFileExtensions(sender.state == .on, in: store)
        sync()
    }

    /// 025: the View menu changed the same preference while Settings is open.
    @objc private nonisolated func defaultsChanged(_ notification: Notification) {
        Task { @MainActor [weak self] in self?.sync() }
    }

    /// Deletes the saved session now; the app writes nothing until something changes.
    @objc private func clearSession(_ sender: Any?) {
        saver.clear()
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [
            .announcement: L10n.tr("settings.sessionCleared"),
            .priority: NSAccessibilityPriorityLevel.medium.rawValue,
        ])
    }
}

private extension CursorShape {
    var index: Int { Self.allCases.firstIndex(of: self) ?? 0 }
}

/// ⌘W (the File menu's "Close Tab", sent along the responder chain) and Esc close Settings.
private final class SettingsWindow: NSWindow {
    override func cancelOperation(_ sender: Any?) {
        performClose(sender)
    }

    @objc func closeTab(_ sender: Any?) {
        performClose(sender)
    }

    override func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(closeTab(_:)) { return true }
        return super.validateMenuItem(menuItem)
    }
}

/// The Terminal pane: theme(s), font, size, caret, bold, a live preview and Restore Defaults. Every
/// change is saved at once (`TerminalSettingsStore`, six listed keys); the main window hears it
/// through `UserDefaults.didChangeNotification` and updates its terminal.
@MainActor
final class TerminalSettingsViewController: NSViewController {
    private static let width: CGFloat = 640
    private static var systemFontTitle: String { L10n.tr("settings.term.systemFont") }
    private var settings = TerminalSettingsStore.load(from: UserDefaults.standard)
    private let store: PreferenceStore = UserDefaults.standard

    private let themePopup = NSPopUpButton()
    private let darkCheckbox = NSButton(checkboxWithTitle: L10n.tr("settings.term.darkCheckbox"), target: nil, action: nil)
    private let darkPopup = NSPopUpButton()
    private let fontPopup = NSPopUpButton()
    private let sizeField = NSTextField()
    private let sizeStepper = NSStepper()
    private let cursorButtons = CursorShape.allCases.map { shape in
        NSButton(radioButtonWithTitle: L10n.tr("settings.term.cursor.\(shape.rawValue)"), target: nil, action: nil)
    }
    private let boldCheckbox = NSButton(checkboxWithTitle: L10n.tr("settings.term.bold"), target: nil, action: nil)
    private let preview = PreviewTerminal()
    private let restoreButton = NSButton(title: L10n.tr("settings.term.restoreDefaults"), target: nil, action: nil)

    override func loadView() {
        title = L10n.tr("keys.terminal")
        configureControls()
        let fontRow = NSStackView(views: [fontPopup, label(L10n.tr("settings.term.size")), sizeField, sizeStepper,
                                          label(L10n.tr("settings.term.pt"))])
        fontRow.spacing = 6
        let cursorRow = NSStackView(views: cursorButtons)
        cursorRow.spacing = 16
        cursorRow.setAccessibilityElement(true)
        cursorRow.setAccessibilityRole(.radioGroup)
        cursorRow.setAccessibilityLabel(L10n.tr("settings.term.cursorLabel"))

        let grid = NSGridView(views: [
            [label(L10n.tr("settings.term.theme")), themePopup],
            [NSGridCell.emptyContentView, darkCheckbox],
            [label(L10n.tr("settings.term.darkMode")), darkPopup],
            [label(L10n.tr("settings.term.font")), fontRow],
            [label(L10n.tr("settings.term.cursor")), cursorRow],
            [label(L10n.tr("settings.term.boldText")), boldCheckbox],
        ])
        grid.rowSpacing = 10
        grid.columnSpacing = 8
        grid.column(at: 0).xPlacement = .trailing
        for row in 0..<grid.numberOfRows { grid.row(at: row).rowAlignment = .firstBaseline }

        let previewLabel = label(L10n.tr("settings.term.preview"))
        previewLabel.alignment = .left
        let frame = NSBox()
        frame.boxType = .custom
        frame.borderColor = .separatorColor
        frame.borderWidth = 1
        frame.cornerRadius = 4
        frame.contentViewMargins = NSSize(width: 1, height: 1)
        frame.contentView = preview.container

        let buttons = NSStackView(views: [restoreButton])
        buttons.alignment = .trailing

        let stack = NSStackView(views: [grid, previewLabel, frame, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.setCustomSpacing(4, after: previewLabel)
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 24, bottom: 20, right: 24)
        stack.translatesAutoresizingMaskIntoConstraints = false

        let root = NSView()
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: root.topAnchor),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            root.widthAnchor.constraint(equalToConstant: Self.width),
            frame.leadingAnchor.constraint(equalTo: stack.leadingAnchor, constant: 24),
            frame.trailingAnchor.constraint(equalTo: stack.trailingAnchor, constant: -24),
            frame.heightAnchor.constraint(equalToConstant: 176),
            buttons.trailingAnchor.constraint(equalTo: stack.trailingAnchor, constant: -24),
        ])
        root.setFrameSize(root.fittingSize)
        preferredContentSize = root.fittingSize
        view = root

        preview.onAppearanceChange = { [weak self] in self?.updatePreview(refeed: false) }
        syncControls()
        updatePreview(refeed: true)
    }

    // MARK: Controls

    private func label(_ text: String) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.alignment = .right
        return field
    }

    private func configureControls() {
        fillThemeMenu(themePopup)
        fillThemeMenu(darkPopup)
        themePopup.setAccessibilityLabel(L10n.tr("settings.term.themeLabel"))
        darkPopup.setAccessibilityLabel(L10n.tr("settings.term.darkThemeLabel"))
        fontPopup.setAccessibilityLabel(L10n.tr("settings.term.fontLabel"))
        themePopup.toolTip = L10n.tr("tip.term.theme")
        darkPopup.toolTip = L10n.tr("tip.term.darkTheme")
        fontPopup.toolTip = L10n.tr("tip.term.font")
        for (control, action) in [(themePopup, #selector(themeChosen(_:))), (darkPopup, #selector(darkThemeChosen(_:))),
                                  (fontPopup, #selector(fontChosen(_:)))] {
            control.target = self
            control.action = action
        }
        darkCheckbox.target = self
        darkCheckbox.action = #selector(darkToggled(_:))
        darkCheckbox.toolTip = L10n.tr("tip.term.dark")

        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.maximumFractionDigits = 0
        formatter.minimum = NSNumber(value: TerminalSettings.fontSizeRange.lowerBound)
        formatter.maximum = NSNumber(value: TerminalSettings.fontSizeRange.upperBound)
        sizeField.formatter = formatter
        sizeField.alignment = .right
        sizeField.widthAnchor.constraint(equalToConstant: 44).isActive = true
        sizeField.target = self
        sizeField.action = #selector(sizeTyped(_:))
        sizeField.setAccessibilityLabel(L10n.tr("settings.term.fontSizeLabel"))
        sizeField.toolTip = L10n.tr("tip.term.size")
        sizeStepper.minValue = TerminalSettings.fontSizeRange.lowerBound
        sizeStepper.maxValue = TerminalSettings.fontSizeRange.upperBound
        sizeStepper.increment = 1
        sizeStepper.valueWraps = false
        sizeStepper.target = self
        sizeStepper.action = #selector(sizeStepped(_:))
        sizeStepper.setAccessibilityLabel(L10n.tr("settings.term.fontSizeLabel"))
        sizeStepper.toolTip = L10n.tr("tip.term.size")

        for (index, button) in cursorButtons.enumerated() {
            button.tag = index
            button.target = self
            button.action = #selector(cursorChosen(_:))
            button.setAccessibilityLabel(L10n.tr("settings.term.cursorShapeLabel.\(CursorShape.allCases[index].rawValue)"))
            button.toolTip = L10n.tr("tip.term.cursor")
        }
        boldCheckbox.target = self
        boldCheckbox.action = #selector(boldToggled(_:))
        boldCheckbox.toolTip = L10n.tr("tip.term.bold")
        restoreButton.target = self
        restoreButton.action = #selector(restoreDefaults(_:))
        restoreButton.bezelStyle = .push
        restoreButton.toolTip = L10n.tr("tip.term.restore")
    }

    /// System, then the light themes, then the dark ones, with separators (contracts/settings-ui.md).
    private func fillThemeMenu(_ popup: NSPopUpButton) {
        popup.removeAllItems()
        var lastKind: TerminalTheme.Kind?
        for theme in TerminalThemes.all {
            if let lastKind, lastKind != theme.kind { popup.menu?.addItem(.separator()) }
            lastKind = theme.kind
            let item = NSMenuItem(title: theme.name, action: nil, keyEquivalent: "")
            item.representedObject = theme.id
            popup.menu?.addItem(item)
        }
    }

    /// System Monospaced, the installed monospaced families, and a saved family that is missing.
    private func fillFontMenu() {
        fontPopup.removeAllItems()
        let menu = fontPopup.menu
        if let family = settings.fontFamily, !TerminalLook.isInstalled(family: family) {
            let missing = NSMenuItem(title: L10n.tr("panel.missing", family), action: nil, keyEquivalent: "")
            missing.representedObject = family
            menu?.addItem(missing)
        }
        let system = NSMenuItem(title: Self.systemFontTitle, action: nil, keyEquivalent: "")
        menu?.addItem(system)
        menu?.addItem(.separator())
        for family in TerminalLook.monospacedFamilies() {
            let item = NSMenuItem(title: family, action: nil, keyEquivalent: "")
            item.representedObject = family
            menu?.addItem(item)
        }
    }

    private func select(_ id: String, in popup: NSPopUpButton) {
        if let item = popup.itemArray.first(where: { $0.representedObject as? String == id }) { popup.select(item) }
    }

    /// Shows `settings` in every control.
    private func syncControls() {
        select(settings.themeID, in: themePopup)
        darkCheckbox.state = settings.darkThemeID == nil ? .off : .on
        darkPopup.isEnabled = settings.darkThemeID != nil
        select(settings.darkThemeID ?? settings.themeID, in: darkPopup)
        fillFontMenu()
        if let family = settings.fontFamily, let item = fontPopup.itemArray.first(where: { $0.representedObject as? String == family }) {
            fontPopup.select(item)
        } else {
            fontPopup.selectItem(withTitle: Self.systemFontTitle)
        }
        sizeField.doubleValue = settings.fontSize
        sizeStepper.doubleValue = settings.fontSize
        for (index, button) in cursorButtons.enumerated() {
            button.state = CursorShape.allCases[index] == settings.cursor ? .on : .off
        }
        boldCheckbox.state = settings.boldAsBright ? .on : .off
    }

    // MARK: Changes

    /// Applies a change: normalized, saved (the main window hears it), previewed.
    private func change(_ mutate: (inout TerminalSettings) -> Void) {
        let before = settings
        mutate(&settings)
        settings = settings.normalized()
        TerminalSettingsStore.save(settings, to: store)
        syncControls()
        updatePreview(refeed: before.fontFamily != settings.fontFamily || before.fontSize != settings.fontSize)
    }

    @objc private func themeChosen(_ sender: NSPopUpButton) {
        guard let id = sender.selectedItem?.representedObject as? String else { return }
        change { $0.themeID = id }
    }

    @objc private func darkThemeChosen(_ sender: NSPopUpButton) {
        guard let id = sender.selectedItem?.representedObject as? String else { return }
        change { $0.darkThemeID = id }
    }

    @objc private func darkToggled(_ sender: NSButton) {
        change { $0.darkThemeID = sender.state == .on ? $0.themeID : nil }
    }

    @objc private func fontChosen(_ sender: NSPopUpButton) {
        let family = sender.selectedItem?.representedObject as? String
        change { $0.fontFamily = family }
    }

    @objc private func sizeTyped(_ sender: NSTextField) {
        let value = sender.doubleValue
        change { $0.fontSize = value }
    }

    @objc private func sizeStepped(_ sender: NSStepper) {
        let value = sender.doubleValue
        change { $0.fontSize = value }
    }

    @objc private func cursorChosen(_ sender: NSButton) {
        let shape = CursorShape.allCases[sender.tag]
        change { $0.cursor = shape }
    }

    @objc private func boldToggled(_ sender: NSButton) {
        let on = sender.state == .on
        change { $0.boldAsBright = on }
    }

    /// Removes every saved key; the controls, the preview and the terminal return to the defaults.
    @objc private func restoreDefaults(_ sender: Any?) {
        let before = settings
        TerminalSettingsStore.restoreDefaults(in: store)
        settings = .defaults
        syncControls()
        updatePreview(refeed: before.fontFamily != settings.fontFamily || before.fontSize != settings.fontSize)
    }

    #if DEBUG
    /// Debug builds only (specs/014 quickstart): drives the pane's own controls from a list such as
    /// `theme=nord,dark=dracula,font=Menlo,size=16,cursor=bar,bold=0` or `restore`, so verification
    /// needs no keystrokes or clicks.
    func debugApply(_ script: String) {
        for step in script.split(separator: ",") {
            let parts = step.split(separator: "=", maxSplits: 1).map(String.init)
            let value = parts.count > 1 ? parts[1] : ""
            switch parts[0] {
            case "theme": select(value, in: themePopup); themeChosen(themePopup)
            case "dark": darkCheckbox.state = .on; darkToggled(darkCheckbox); select(value, in: darkPopup); darkThemeChosen(darkPopup)
            case "font": fontPopup.selectItem(withTitle: value); fontChosen(fontPopup)
            case "size": sizeField.stringValue = value; sizeTyped(sizeField)
            case "cursor": if let shape = CursorShape(rawValue: value) { cursorChosen(cursorButtons[shape.index]) }
            case "bold": boldCheckbox.state = value == "1" ? .on : .off; boldToggled(boldCheckbox)
            case "restore": restoreDefaults(nil)
            default: break
            }
        }
    }
    #endif

    // MARK: Preview

    private func updatePreview(refeed: Bool) {
        preview.show(settings, refeed: refeed)
    }
}

/// The preview: a SwiftTerm view with no process, showing `ThemePreview.sample()` with the same look
/// as the real terminal (research R7). It never takes the keyboard; a transparent view over it takes
/// the clicks.
@MainActor
private final class PreviewTerminal: TerminalView {
    /// The view placed in the pane: the terminal plus its click shield.
    let container = NSView()
    var onAppearanceChange: (() -> Void)?

    init() {
        var options = TerminalOptions.default
        options.cursorStyle = .steadyBlock
        super.init(frame: NSRect(x: 0, y: 0, width: 560, height: 170), font: nil, options: options)
        linkReporting = .none
        setAccessibilityLabel(L10n.tr("settings.term.previewLabel"))
        let shield = ClickShield()
        for view in [self, shield] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(view)
            NSLayoutConstraint.activate([
                view.topAnchor.constraint(equalTo: container.topAnchor, constant: 4),
                view.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 6),
                view.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -4),
                view.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -4),
            ])
        }
        // 045 FR-006: a layer for the preview's background colour (Settings window only).
        container.wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var canBecomeKeyView: Bool { false }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onAppearanceChange?()
    }

    func show(_ settings: TerminalSettings, refeed: Bool) {
        let dark = TerminalLook.isDark(effectiveAppearance)
        TerminalLook.apply(settings, dark: dark, to: self)
        setCursorStyle(TerminalLook.steadyStyle(settings.cursor))
        // The margin around the terminal takes the theme's background too.
        effectiveAppearance.performAsCurrentDrawingAppearance {
            container.layer?.backgroundColor = nativeBackgroundColor.cgColor
        }
        if refeed {
            // Clear screen and scroll-back, home, then the sample.
            feed(text: "\u{1B}[2J\u{1B}[3J\u{1B}[H" + ThemePreview.sample())
        }
    }
}

/// Takes clicks meant for the preview, so it never becomes first responder.
private final class ClickShield: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? {
        frame.contains(point) ? self : nil
    }

    override func mouseDown(with event: NSEvent) {}

    override func isAccessibilityElement() -> Bool { false }
}
