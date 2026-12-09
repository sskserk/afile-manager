import AppKit
import BrowserCore

/// 043: Settings › Appearance (FR-010 – FR-016): the themes as cards in three groups, how the theme follows macOS's
/// light and dark, and a note that the terminal is styled on its own. Every change is saved at once and applied to
/// every window (`Theme.apply`).
@MainActor
final class AppearanceSettingsViewController: NSViewController {
    static let width: CGFloat = 820
    private static let columns = 7

    private let store: PreferenceStore
    private(set) var settings: AppearanceSettings
    private(set) var cards: [ThemeCardButton] = []
    let followRadio = NSButton(radioButtonWithTitle: L10n.tr("settings.appearance.follow"), target: nil, action: nil)
    let fixedRadio = NSButton(radioButtonWithTitle: L10n.tr("settings.appearance.fixed"), target: nil, action: nil)
    let lightPopup = NSPopUpButton()
    let darkPopup = NSPopUpButton()
    private var defaultsObserver: NSObjectProtocol?

    init(store: PreferenceStore = UserDefaults.standard) {
        self.store = store
        settings = AppearanceSettingsStore.load(from: store)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func loadView() {
        title = L10n.tr("settings.appearance")
        let themesTitle = Self.title(L10n.tr("settings.appearance.themes"))
        let themesNote = Self.note(L10n.tr("settings.appearance.themesNote"))

        var rows: [NSView] = [themesTitle, themesNote]
        for group in AppTheme.Group.allCases {
            let label = NSTextField(labelWithString: L10n.tr("settings.appearance.group.\(Self.groupKey(group))"))
            label.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
            label.textColor = .secondaryLabelColor
            rows.append(label)
            let themes = AppThemes.all.filter { $0.group == group }
            let groupCards = themes.map { theme in
                let card = ThemeCardButton(theme: theme)
                card.target = self
                card.action = #selector(cardClicked(_:))
                return card
            }
            cards += groupCards
            rows.append(Self.grid(groupCards))
        }

        let switchingTitle = Self.title(L10n.tr("settings.appearance.switching"))
        for radio in [followRadio, fixedRadio] {
            radio.target = self
            radio.action = #selector(modeChosen(_:))
        }
        for (popup, choices) in [(lightPopup, AppThemes.lightChoices), (darkPopup, AppThemes.darkChoices)] {
            popup.removeAllItems()
            for theme in choices {
                let item = NSMenuItem(title: theme.name, action: nil, keyEquivalent: "")
                item.representedObject = theme.id
                popup.menu?.addItem(item)
            }
            popup.target = self
            popup.action = #selector(slotChosen(_:))
        }
        followRadio.toolTip = L10n.tr("tip.appearance.follow")
        fixedRadio.toolTip = L10n.tr("tip.appearance.fixed")
        lightPopup.toolTip = L10n.tr("tip.appearance.light")
        darkPopup.toolTip = L10n.tr("tip.appearance.dark")
        lightPopup.setAccessibilityLabel(L10n.tr("settings.appearance.group.light"))
        darkPopup.setAccessibilityLabel(L10n.tr("settings.appearance.group.dark"))
        let slots = NSGridView(views: [
            [NSTextField(labelWithString: L10n.tr("settings.appearance.light")), lightPopup],
            [NSTextField(labelWithString: L10n.tr("settings.appearance.dark")), darkPopup],
        ])
        slots.column(at: 0).xPlacement = .trailing
        slots.rowSpacing = 8
        slots.columnSpacing = 8
        for row in 0..<slots.numberOfRows { slots.row(at: row).rowAlignment = .firstBaseline }
        let slotsIndent = NSStackView(views: [slots])
        slotsIndent.edgeInsets = NSEdgeInsets(top: 0, left: 20, bottom: 0, right: 0)

        let terminalNote = Self.note(L10n.tr("settings.appearance.terminalNote"))

        rows += [switchingTitle, followRadio, slotsIndent, fixedRadio, terminalNote]
        let stack = NSStackView(views: rows)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.setCustomSpacing(12, after: themesNote)
        if let lastGrid = rows.dropLast(5).last { stack.setCustomSpacing(24, after: lastGrid) }
        stack.setCustomSpacing(20, after: fixedRadio)
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 24, bottom: 24, right: 24)
        stack.translatesAutoresizingMaskIntoConstraints = false

        let root = NSView()
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: root.topAnchor),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            root.widthAnchor.constraint(equalToConstant: Self.width),
        ])
        root.setFrameSize(root.fittingSize)
        preferredContentSize = root.fittingSize
        view = root

        // The keys may change elsewhere (another Settings window, `defaults write`): the controls follow.
        defaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let loaded = AppearanceSettingsStore.load(from: self.store)
                if loaded != self.settings { self.settings = loaded; self.sync() }
            }
        }
        sync()
    }

    isolated deinit {
        if let defaultsObserver { NotificationCenter.default.removeObserver(defaultsObserver) }
    }

    private func sync() {
        for card in cards { card.chosen = settings.isChosen(card.theme.id) }
        followRadio.state = settings.followsSystem ? .on : .off
        fixedRadio.state = settings.followsSystem ? .off : .on
        select(settings.lightID, in: lightPopup)
        select(settings.darkID, in: darkPopup)
        lightPopup.isEnabled = settings.followsSystem
        darkPopup.isEnabled = settings.followsSystem
    }

    private func select(_ id: String, in popup: NSPopUpButton) {
        if let item = popup.itemArray.first(where: { $0.representedObject as? String == id }) { popup.select(item) }
    }

    private func change(_ mutate: (inout AppearanceSettings) -> Void) {
        var copy = settings
        mutate(&copy)
        copy = copy.normalized()
        guard copy != settings else { return sync() }
        settings = copy
        AppearanceSettingsStore.save(copy, to: store)
        sync()
        Theme.apply(from: store)
    }

    /// The system's own appearance: the app may force its own in Always (FR-012 needs macOS's).
    private var systemDark: Bool {
        UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark"
    }

    @objc func cardClicked(_ sender: ThemeCardButton) {
        let dark = systemDark
        change { $0.pick(sender.theme.id, systemDark: dark) }
    }

    @objc private func modeChosen(_ sender: NSButton) {
        let follow = sender === followRadio
        change { settings in
            // Always starts from the theme in use now, so the switch itself changes nothing on screen.
            if !follow && settings.followsSystem { settings.fixedID = settings.theme(systemDark: systemDark).id }
            settings.followsSystem = follow
        }
    }

    @objc private func slotChosen(_ sender: NSPopUpButton) {
        guard let id = sender.selectedItem?.representedObject as? String else { return }
        change { sender === lightPopup ? ($0.lightID = id) : ($0.darkID = id) }
    }

    // MARK: Building blocks

    private static func groupKey(_ group: AppTheme.Group) -> String {
        switch group {
        case .light: "light"
        case .dark: "dark"
        case .retro: "retro"
        }
    }

    private static func title(_ text: String) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        return field
    }

    private static func note(_ text: String) -> NSTextField {
        let field = NSTextField(wrappingLabelWithString: text)
        field.textColor = .secondaryLabelColor
        field.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        field.preferredMaxLayoutWidth = width - 48
        return field
    }

    /// Cards seven to a row; a short last row keeps the cards' width.
    private static func grid(_ cards: [ThemeCardButton]) -> NSView {
        var rows: [[NSView]] = []
        var index = 0
        while index < cards.count {
            var row: [NSView] = Array(cards[index..<min(index + columns, cards.count)])
            while row.count < columns { row.append(NSGridCell.emptyContentView) }
            rows.append(row)
            index += columns
        }
        let grid = NSGridView(views: rows)
        grid.rowSpacing = 10
        grid.columnSpacing = 10
        return grid
    }
}

/// 043 FR-015: one theme as a card: a small window drawn in the theme's colours, the name under it. A button, so it is
/// reachable with the keyboard; VoiceOver reads it as a radio button with the theme's name.
@MainActor
final class ThemeCardButton: NSButton {
    static let size = NSSize(width: 102, height: 84)
    let theme: AppTheme
    var chosen = false {
        didSet {
            guard chosen != oldValue else { return }
            setAccessibilityValue(chosen ? 1 : 0)
            needsDisplay = true
        }
    }

    init(theme: AppTheme) {
        self.theme = theme
        super.init(frame: NSRect(origin: .zero, size: Self.size))
        title = theme.name
        isBordered = false
        setButtonType(.momentaryChange)
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: Self.size.width).isActive = true
        heightAnchor.constraint(equalToConstant: Self.size.height).isActive = true
        setAccessibilityRole(.radioButton)
        setAccessibilityLabel(theme.name)
        setAccessibilityValue(0)
        toolTip = L10n.tr("tip.appearance.card", theme.name)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    /// The preview's colours: the theme's own, or macOS's look for System Light / Dark.
    private var preview: AppTheme.Colors {
        if let colors = theme.colors { return colors }
        let dark = theme.kind == .dark
        let ground: UInt32 = dark ? 0x1E1E1F : 0xFFFFFF
        return AppTheme.Colors(listBackground: ground, listZebra: dark ? 0x252527 : 0xF4F5F5,
                               listText: dark ? 0xECECEE : 0x1D1D1F, listSecondary: dark ? 0xA1A1A8 : 0x5F5F66,
                               marked: dark ? 0x64B0FF : 0x0A64D8, cursor: dark ? 0x2F6FDB : 0x0A64D8,
                               cursorText: 0xFFFFFF, bar: dark ? 0x2C2C2E : 0xECECEC, strip: dark ? 0x1B1B1D : 0xE6E6E9,
                               row: ground, field: ground, chip: ground, accent: dark ? 0x2F6FDB : 0x0A64D8)
    }

    override func draw(_ dirtyRect: NSRect) {
        let c = preview
        let frame = bounds.insetBy(dx: 1, dy: 1)
        let card = NSBezierPath(roundedRect: frame, xRadius: 8, yRadius: 8)
        NSColor.controlBackgroundColor.setFill()
        card.fill()
        (chosen ? NSColor.controlAccentColor : NSColor.separatorColor).setStroke()
        card.lineWidth = chosen ? 2.5 : 1
        card.stroke()

        // The small window: the bar on top, two lists, the cursor and a marked name in the left one.
        let window = NSRect(x: frame.minX + 6, y: frame.minY + 6, width: frame.width - 12, height: 46)
        let shape = NSBezierPath(roundedRect: window, xRadius: 4, yRadius: 4)
        NSGraphicsContext.saveGraphicsState()
        shape.addClip()
        Theme.hex(c.listBackground).setFill()
        window.fill()
        Theme.hex(c.bar).setFill()
        NSRect(x: window.minX, y: window.minY, width: window.width, height: 8).fill()
        Theme.hex(c.listSecondary).withAlphaComponent(0.4).setFill()
        NSRect(x: window.midX, y: window.minY + 8, width: 1, height: window.height - 8).fill()
        let half = window.width / 2
        for side in 0..<2 {
            let x = window.minX + CGFloat(side) * half + 5
            let lines: [(CGFloat, NSColor)] = side == 0
                ? [(0.6, Theme.hex(c.listText)), (1.0, Theme.hex(c.cursor)), (0.75, Theme.hex(c.listText)),
                   (0.5, Theme.hex(c.marked))]
                : [(0.45, Theme.hex(c.listText)), (0.8, Theme.hex(c.listText)), (0.65, Theme.hex(c.listText)),
                   (0.4, Theme.hex(c.listSecondary))]
            // 044: a marked row with its own background shows it behind the marked line.
            if side == 0, let markedRow = c.markedRow {
                Theme.hex(markedRow).setFill()
                NSRect(x: window.minX, y: window.minY + 12 + 3 * 8 - 2.5, width: half, height: 8).fill()
            }
            for (index, line) in lines.enumerated() {
                let height: CGFloat = line.1 == Theme.hex(c.cursor) ? 6 : 3
                let y = window.minY + 12 + CGFloat(index) * 8
                line.1.setFill()
                NSBezierPath(roundedRect: NSRect(x: x - (height > 3 ? 3 : 0), y: y, width: (half - 10) * line.0 + (height > 3 ? 6 : 0),
                                                 height: height), xRadius: 1.5, yRadius: 1.5).fill()
            }
        }
        NSGraphicsContext.restoreGraphicsState()
        Theme.hex(c.listSecondary).withAlphaComponent(0.5).setStroke()
        shape.lineWidth = 0.5
        shape.stroke()

        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize, weight: chosen ? .semibold : .regular),
            .foregroundColor: NSColor.labelColor,
        ]
        let name = NSAttributedString(string: theme.name, attributes: attributes)
        let box = NSRect(x: frame.minX + 4, y: window.maxY + 5, width: frame.width - 8, height: 16)
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.lineBreakMode = .byTruncatingTail
        let centered = NSMutableAttributedString(attributedString: name)
        centered.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: centered.length))
        centered.draw(with: box, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    override var isFlipped: Bool { true }
}
