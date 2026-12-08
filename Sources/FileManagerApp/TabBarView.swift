import AppKit
import BrowserCore

/// One pane's tab strip (004 contracts/tabs-ui.md), drawn as 018's Finder-style strip: flat tabs that
/// share the width (`TabStripLayout`), the active one in the list's colour with a 2 pt accent top edge (only
/// when the pane has the keyboard), "» N" for tabs that don't fit and "+" at the right end. 004's mouse
/// behavior is unchanged. All rules live in `BrowserCore` (`TabList`, `TabDrop`, `TabText`,
/// `TabStripLayout`); this view only shows a `TabList` and reports gestures.
@MainActor
final class TabBarView: NSView {
    static let height = CGFloat(TabStripLayout.height)
    private static let plusWidth = CGFloat(TabStripLayout.plusWidth)
    private static let overflowWidth = CGFloat(TabStripLayout.overflowWidth)
    /// 020: the location button's width; the tabs start after it.
    static let locationWidth = CGFloat(TabStripLayout.locationWidth)
    private static let dragThreshold: CGFloat = 5

    let side: Side
    var onSelect: ((TabID) -> Void)?
    /// `middleClick`: closes a pinned tab without asking (FR-013).
    var onClose: ((TabID, _ middleClick: Bool) -> Void)?
    var onNewTab: (() -> Void)?
    /// 020: the location button was clicked (the pane pops up its location menu).
    var onLocation: (() -> Void)?
    var onActivatePane: (() -> Void)?
    var menuForTab: ((TabID) -> NSMenu?)?
    /// The bar under a window point (this one or the other pane's), for drags.
    var barAtWindowPoint: ((NSPoint) -> TabBarView?)?
    /// A drag released on `target` at `slot` (a slot of the target's whole list; moved by the window).
    var onDrop: ((TabID, _ target: TabBarView, _ slot: Int) -> Void)?
    /// A file drag hovers `tab` (nil: the empty strip or `+`), 005 FR-006: returns the tab to
    /// outline and the operation (007: Copy or Move) when the window accepts the drop, nil when it
    /// refuses.
    var fileDragOver: ((TabID?, NSDraggingInfo) -> (TabID, NSDragOperation)?)?
    /// A file drag released on `tab`: whether the window took it.
    var fileDrop: ((TabID?, NSDraggingInfo) -> Bool)?
    /// A file drag left the bar or ended.
    var fileDragLeft: (() -> Void)?
    /// 028: a folder's working copy, when known (the pane's `GitBranches` cache; never reads the disk).
    var gitLocation: ((URL) -> GitLocation?)?
    /// 030: a saved connection by id (remote tabs' titles and tooltips).
    var connectionInfo: ((ConnectionID) -> Connection?)?

    private(set) var list: TabList?
    private var paneActive = false
    private var items: [TabItemView] = []
    /// The shown items, in strip order (018: the rest are in the "» N" menu).
    private var shown: [TabItemView] = []
    private var fit = TabStripFit(visible: [], hidden: [], tabWidth: 0)
    private let plusButton: NSButton
    private let overflowButton = NSButton(title: "", target: nil, action: nil)
    /// 020: Far's Change drive / cmdr's volume chip: the current location's symbol and a chevron.
    private let locationButton = NSButton(title: "", target: nil, action: nil)
    private var locationSymbol = ""
    /// The insertion line while a tab is dragged over this bar.
    private var dropLineX: CGFloat? { didSet { needsDisplay = true } }

    init(side: Side) {
        self.side = side
        let image = NSImage(systemSymbolName: "plus", accessibilityDescription: TabText.newTab) ?? NSImage()
        plusButton = NSButton(image: image, target: nil, action: nil)
        super.init(frame: .zero)
        plusButton.isBordered = false
        plusButton.imageScaling = .scaleProportionallyDown
        plusButton.symbolConfiguration = .init(pointSize: 12, weight: .medium)
        plusButton.contentTintColor = .secondaryLabelColor
        plusButton.target = self
        plusButton.action = #selector(plusClicked(_:))
        plusButton.toolTip = L10n.tr("tab.newTooltip", TabText.newTab)
        plusButton.setAccessibilityLabel(TabText.newTab)
        plusButton.refusesFirstResponder = true
        addSubview(plusButton)

        overflowButton.isBordered = false
        overflowButton.font = .systemFont(ofSize: 11, weight: .medium)
        overflowButton.contentTintColor = .secondaryLabelColor
        overflowButton.target = self
        overflowButton.action = #selector(overflowClicked(_:))
        overflowButton.refusesFirstResponder = true
        overflowButton.isHidden = true
        addSubview(overflowButton)

        locationButton.isBordered = false
        locationButton.imagePosition = .imageOnly
        locationButton.target = self
        locationButton.action = #selector(locationClicked(_:))
        locationButton.refusesFirstResponder = true
        locationButton.setAccessibilityRole(.popUpButton)
        addSubview(locationButton)

        setAccessibilityElement(true)
        setAccessibilityRole(.tabGroup)
        setAccessibilityLabel(TabText.barLabel(side))
        // File drops (005); the bar's own tab dragging is a tracking loop, not a drag session.
        registerForDraggedTypes([.fileURL])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: Self.height) }

    // MARK: - State

    /// 020: the location button shows `kind`'s symbol; `name` goes to its tooltip and VoiceOver.
    func updateLocation(kind: LocationKind, name: String) {
        let tint: NSColor = paneActive ? .controlAccentColor : .secondaryLabelColor
        let key = kind.symbolName + (paneActive ? "+" : "-")
        if key != locationSymbol {
            locationSymbol = key
            locationButton.image = Self.locationImage(symbol: kind.symbolName, tint: tint)
        }
        locationButton.toolTip = LocationText.buttonTooltip(name, side: side)
        locationButton.setAccessibilityLabel(LocationText.buttonLabel(name))
    }

    /// The symbol and a small chevron, drawn side by side.
    private static func locationImage(symbol: String, tint: NSColor) -> NSImage? {
        let config = NSImage.SymbolConfiguration(pointSize: 11, weight: .regular).applying(.init(paletteColors: [tint]))
        let chevronConfig = NSImage.SymbolConfiguration(pointSize: 7, weight: .bold)
            .applying(.init(paletteColors: [.secondaryLabelColor]))
        guard let icon = (NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
                ?? NSImage(systemSymbolName: "folder", accessibilityDescription: nil))?.withSymbolConfiguration(config),
              let chevron = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)?
                .withSymbolConfiguration(chevronConfig) else { return nil }
        let gap: CGFloat = 3
        let size = NSSize(width: icon.size.width + gap + chevron.size.width, height: max(icon.size.height, chevron.size.height))
        return NSImage(size: size, flipped: false) { _ in
            icon.draw(in: NSRect(x: 0, y: (size.height - icon.size.height) / 2, width: icon.size.width,
                                 height: icon.size.height))
            chevron.draw(in: NSRect(x: icon.size.width + gap, y: (size.height - chevron.size.height) / 2,
                                    width: chevron.size.width, height: chevron.size.height))
            return true
        }
    }

    /// Pops `menu` up under the location button (a click, ⌥F1 / ⌥F2, or the Tab menu).
    func popUpLocationMenu(_ menu: NSMenu) {
        menu.popUp(positioning: nil, at: NSPoint(x: locationButton.frame.minX + 4, y: locationButton.frame.maxY + 2),
                   in: self)
    }

    /// 028: only local folder tabs have a working copy (030: never a server or the Connections list).
    static func hasGit(_ tab: TabState) -> Bool { !tab.isFound && !tab.isConnections && tab.folder.isFileURL }

    @objc private func locationClicked(_ sender: Any?) {
        onLocation?()
    }

    /// Shows `list`. `paneActive`: the pane has the keyboard (018: the active tab's accent edge).
    func update(_ list: TabList, paneActive: Bool) {
        self.list = list
        self.paneActive = paneActive
        let ids = list.tabs.map(\.id)
        if items.map(\.tab.id) != ids {
            let old = Dictionary(uniqueKeysWithValues: items.map { ($0.tab.id, $0) })
            items = list.tabs.map { tab in
                old[tab.id] ?? {
                    let item = TabItemView(tab: tab, bar: self)
                    addSubview(item)
                    return item
                }()
            }
            for view in old.values where !ids.contains(view.tab.id) { view.removeFromSuperview() }
        }
        for (item, tab) in zip(items, list.tabs) {
            item.configure(tab: tab, active: tab.id == list.activeID, paneActive: paneActive,
                           closable: list.count > 1, git: Self.hasGit(tab) ? gitLocation?(tab.folder) : nil,
                           connection: tab.remote.flatMap { connectionInfo?($0.connection) })
        }
        plusButton.isEnabled = !list.isFull
        needsLayout = true
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        // 020: the location button first; the tabs share the rest as before.
        locationButton.frame = NSRect(x: 0, y: 0, width: Self.locationWidth, height: bounds.height - 1)
        fit = TabStripLayout.fit(stripWidth: Double(max(bounds.width - Self.locationWidth, 0)), count: items.count,
                                 activeIndex: list?.activeIndex ?? 0)
        let width = CGFloat(fit.tabWidth)
        shown = fit.visible.map { items[$0] }
        let visibleIDs = Set(shown.map(\.tab.id))
        var x: CGFloat = Self.locationWidth
        for item in shown {
            item.isHidden = false
            item.frame = NSRect(x: x, y: 0, width: width, height: bounds.height)
            x += width
        }
        for item in items where !visibleIDs.contains(item.tab.id) { item.isHidden = true }

        let plusSize: CGFloat = 22
        plusButton.frame = NSRect(x: bounds.width - Self.plusWidth + (Self.plusWidth - plusSize) / 2,
                                  y: (bounds.height - plusSize) / 2, width: plusSize, height: plusSize)
        overflowButton.isHidden = !fit.overflows
        if fit.overflows {
            overflowButton.title = TabText.overflowTitle(fit.hidden.count)
            overflowButton.setAccessibilityLabel(TabText.overflowLabel(fit.hidden.count))
            overflowButton.toolTip = TabText.overflowLabel(fit.hidden.count)
            overflowButton.frame = NSRect(x: bounds.width - Self.plusWidth - Self.overflowWidth, y: (bounds.height - 22) / 2,
                                          width: Self.overflowWidth, height: 22)
        }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        HeaderColors.strip.setFill()
        bounds.fill()
        let active = shown.first { $0.isActive }
        // The bottom hairline, broken under the active tab so it joins the row below (Finder).
        NSColor.separatorColor.setFill()
        let line = NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1)
        if let active {
            NSRect(x: 0, y: line.minY, width: active.frame.minX, height: 1).fill()
            NSRect(x: active.frame.maxX, y: line.minY, width: max(bounds.width - active.frame.maxX, 0), height: 1).fill()
        } else {
            line.fill()
        }
        // 020: a divider after the location button, unless the first tab is the active one.
        if shown.first?.isActive != true {
            NSRect(x: Self.locationWidth - 0.5, y: 6, width: 1, height: bounds.height - 12).fill()
        }
        // 1 pt dividers between neighbours, none beside the active tab.
        for (left, right) in zip(shown, shown.dropFirst()) where !left.isActive && !right.isActive {
            NSRect(x: left.frame.maxX - 0.5, y: 6, width: 1, height: bounds.height - 12).fill()
        }
        if let last = shown.last, !last.isActive {
            NSRect(x: last.frame.maxX - 0.5, y: 6, width: 1, height: bounds.height - 12).fill()
        }
        if let x = dropLineX {
            NSColor.controlAccentColor.setFill()
            NSRect(x: x - 1, y: 3, width: 2, height: bounds.height - 6).fill()
        }
    }

    // MARK: - Mouse on the bar itself

    override func mouseDown(with event: NSEvent) {
        onActivatePane?()
        if event.clickCount == 2 { onNewTab?() } // double-click on empty space (FR-013)
    }

    @objc private func plusClicked(_ sender: Any?) {
        onActivatePane?()
        onNewTab?()
    }

    /// "» N": the tabs that don't fit; a pick makes the tab active (and so shown).
    @objc private func overflowClicked(_ sender: Any?) {
        onActivatePane?()
        guard let list else { return }
        let menu = NSMenu(title: TabText.overflowLabel(fit.hidden.count))
        menu.autoenablesItems = false
        for index in fit.hidden where list.tabs.indices.contains(index) {
            let tab = list.tabs[index]
            let git = Self.hasGit(tab) ? gitLocation?(tab.folder) : nil
            let connection = tab.remote.flatMap { connectionInfo?($0.connection) }
            let remoteTitle = tab.remote != nil || tab.isConnections
                ? TabText.title(for: tab, connectionName: { _ in connection?.name }) : nil
            let item = NSMenuItem(title: tab.found?.title ?? remoteTitle ?? TabText.overflowItemTitle(for: tab.folder, git: git),
                                  action: #selector(overflowPicked(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = tab.id
            item.toolTip = tab.found.map { FindText.tabTooltip($0) } ?? TabText.tooltip(for: tab.folder, git: git)
            // 029: a Found tab shows a magnifying glass.
            let symbol = tab.isFound ? "magnifyingglass" : tab.remote != nil || tab.isConnections ? "server.rack"
                : (tab.pinned ? "lock.fill" : "folder")
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            item.setAccessibilityLabel(TabText.accessibilityLabel(for: tab, git: git))
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: overflowButton.frame.minX, y: overflowButton.frame.maxY + 2), in: self)
    }

    @objc private func overflowPicked(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? TabID else { return }
        onSelect?(id)
    }

    // MARK: - Tab gestures (called by the items)

    func itemMouseDown(_ item: TabItemView, event: NSEvent) {
        onActivatePane?()
        guard let window, let list else { return }
        let id = item.tab.id
        let canDrag = !item.tab.pinned && list.count > 1
        let start = event.locationInWindow
        var dragging = false
        var target: TabBarView?
        var canceled = false
        var lastPoint = start

        // A plain event loop: the app sleeps until the next mouse or key event (no timers).
        tracking: while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp, .keyDown,
                                                                .appKitDefined]) {
            switch next.type {
            case .leftMouseDragged:
                let point = next.locationInWindow
                lastPoint = point
                if !dragging, canDrag, hypot(point.x - start.x, point.y - start.y) >= Self.dragThreshold {
                    dragging = true
                    item.dimmed = true
                }
                guard dragging else { continue }
                let bar = barAtWindowPoint?(point)
                if bar !== target { target?.dropLineX = nil }
                target = bar
                target?.previewDrop(of: id, from: self, at: point)
            case .leftMouseUp:
                lastPoint = next.locationInWindow
                break tracking
            case .keyDown where next.keyCode == 53: // Escape cancels a drag
                canceled = true
                break tracking
            case .appKitDefined where next.subtype == .applicationDeactivated:
                canceled = true
                break tracking
            default:
                continue
            }
        }
        item.dimmed = false
        target?.dropLineX = nil
        if !dragging {
            if !canceled { onSelect?(id) }
            return
        }
        // Released off both bars: canceled (FR-023).
        guard !canceled, let dropBar = barAtWindowPoint?(lastPoint),
              let slot = dropBar.slot(atWindowPoint: lastPoint) else { return }
        onDrop?(id, dropBar, slot)
    }

    func itemMiddleClick(_ item: TabItemView) {
        onClose?(item.tab.id, true)
    }

    func itemClose(_ item: TabItemView) {
        onActivatePane?()
        onClose?(item.tab.id, false)
    }

    func itemMenu(_ item: TabItemView) -> NSMenu? {
        onActivatePane?()
        return menuForTab?(item.tab.id)
    }

    func itemPress(_ item: TabItemView) {
        onActivatePane?()
        onSelect?(item.tab.id)
    }

    // MARK: - File drops (005 FR-006, research R7)

    /// The tab whose folder a file drop targets; outlined while hovered. No hover switching.
    private var fileDropTab: TabID? {
        didSet { for item in items { item.dropOutlined = item.tab.id == fileDropTab } }
    }

    private func tabID(at info: NSDraggingInfo) -> TabID? {
        let point = convert(info.draggingLocation, from: nil)
        return shown.first { $0.frame.contains(point) }?.tab.id
    }

    private func fileDragUpdate(_ info: NSDraggingInfo) -> NSDragOperation {
        let accepted = fileDragOver?(tabID(at: info), info)
        fileDropTab = accepted?.0
        return accepted?.1 ?? []
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        fileDragUpdate(sender)
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        fileDragUpdate(sender)
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        fileDropTab = nil
        fileDragLeft?()
    }

    override func draggingEnded(_ sender: any NSDraggingInfo) {
        fileDropTab = nil
        fileDragLeft?()
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let tab = tabID(at: sender)
        fileDropTab = nil
        return fileDrop?(tab, sender) ?? false
    }

    // MARK: - Drop slots

    private var spans: [TabSpan] {
        shown.map { TabSpan(minX: Double($0.frame.minX), maxX: Double($0.frame.maxX)) }
    }

    /// The slot among the shown tabs under a window point (nil: off this bar).
    private func visibleSlot(atWindowPoint point: NSPoint) -> Int? {
        let local = convert(point, from: nil)
        guard bounds.contains(local) else { return nil }
        return TabDrop.slot(at: Double(local.x), in: spans)
    }

    /// The slot of the whole list under a window point (018: hidden tabs are skipped).
    func slot(atWindowPoint point: NSPoint) -> Int? {
        visibleSlot(atWindowPoint: point).map {
            TabStripLayout.listIndex(forSlot: $0, visible: fit.visible, count: items.count)
        }
    }

    /// Shows the insertion line only where a release would move the tab (FileManager's honest
    /// preview); a full bar shows none.
    private func previewDrop(of id: TabID, from source: TabBarView, at point: NSPoint) {
        guard let visible = visibleSlot(atWindowPoint: point), let slot = slot(atWindowPoint: point), let list,
              let sourceIndex = source.list?.index(of: id) else {
            dropLineX = nil
            return
        }
        let resolution = TabDrop.resolve(slot: slot, sourceIndex: sourceIndex, targetCount: list.count,
                                         samePane: source === self)
        if case .move = resolution {
            dropLineX = CGFloat(TabDrop.lineX(slot: visible, in: spans, barMinX: Double(Self.locationWidth)))
        } else {
            dropLineX = nil
        }
    }
}

/// One tab (018): a hover-only ✕ at the left, a folder icon (a lock when pinned) and the name centred,
/// truncated in the middle. The active tab has the list's colour and a 2 pt top edge. 028: inside a git
/// working copy a grey branch badge follows the name on the same line; the name keeps priority.
@MainActor
final class TabItemView: NSView {
    /// Insets around the tab's content: room for the hover ✕ on the left, a small margin on the right
    /// (was 22 pt each side; tightened 2026-12-02 so names and branch badges get more room).
    /// Since 2026-12-02 (user: "plenty of space to the left of the icon") the hover ✕ takes the icon's
    /// place, as in Finder, so no extra room is kept for it.
    private static let leftInset: CGFloat = 6
    private static let rightInset: CGFloat = 6
    private static let iconWidth: CGFloat = 14
    private static let iconGap: CGFloat = 2

    private(set) var tab: TabState
    private weak var bar: TabBarView?
    private let label = NSTextField(labelWithString: "")
    private let icon = NSImageView()
    private let closeButton: NSButton
    /// 028: the branch badge, hidden outside a working copy or when the tab is too narrow.
    private let badge = GitBadgeView()
    private var git: GitLocation?
    /// 033: the "picture" mark after the name while Show Thumbnails applies (FR-014).
    let thumbnailMark = NSImageView()
    /// 035: the tree mark after it while Show as Tree applies (FR-020).
    let treeMark = NSImageView()
    /// 039 FR-005: the ribbon mark after the name.
    let ribbonMark = NSImageView()
    private static let markWidth: CGFloat = 12
    private static let markGap: CGFloat = 2
    private(set) var isActive = false
    private var paneActive = false
    private var closable = false
    private var hovered = false {
        didSet {
            updateClose()
            if hovered != oldValue { needsDisplay = true }
        }
    }
    var dimmed = false { didSet { alphaValue = dimmed ? 0.45 : 1 } }
    /// Outlined as a file drop target (005 FR-012).
    var dropOutlined = false { didSet { if dropOutlined != oldValue { needsDisplay = true } } }

    init(tab: TabState, bar: TabBarView) {
        self.tab = tab
        self.bar = bar
        let image = NSImage(systemSymbolName: "xmark", accessibilityDescription: TabText.closeTab) ?? NSImage()
        closeButton = NSButton(image: image, target: nil, action: nil)
        super.init(frame: .zero)
        label.lineBreakMode = .byTruncatingMiddle
        label.alignment = .center
        label.font = .systemFont(ofSize: 12)
        label.cell?.truncatesLastVisibleLine = true
        label.setAccessibilityElement(false)
        icon.imageScaling = .scaleNone
        icon.setAccessibilityElement(false)
        closeButton.isBordered = false
        closeButton.symbolConfiguration = .init(pointSize: 8, weight: .bold)
        closeButton.contentTintColor = .secondaryLabelColor
        closeButton.target = self
        closeButton.action = #selector(closeClicked(_:))
        closeButton.toolTip = TabText.closeTab
        closeButton.refusesFirstResponder = true
        closeButton.setAccessibilityElement(false)
        badge.isHidden = true
        thumbnailMark.imageScaling = .scaleNone
        thumbnailMark.isHidden = true
        thumbnailMark.setAccessibilityElement(false)
        treeMark.imageScaling = .scaleNone
        treeMark.isHidden = true
        treeMark.setAccessibilityElement(false)
        ribbonMark.imageScaling = .scaleNone
        ribbonMark.isHidden = true
        ribbonMark.setAccessibilityElement(false)
        for view in [icon, label, thumbnailMark, treeMark, ribbonMark, badge, closeButton] as [NSView] { addSubview(view) }

        setAccessibilityElement(true)
        setAccessibilityRole(.radioButton)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    /// The bar sets frames by hand; a new width re-centres the icon and the name.
    override func setFrameSize(_ newSize: NSSize) {
        let changed = newSize != frame.size
        super.setFrameSize(newSize)
        if changed { needsLayout = true }
    }

    func configure(tab: TabState, active: Bool, paneActive: Bool, closable: Bool, git: GitLocation? = nil,
                   connection: Connection? = nil) {
        self.tab = tab
        self.git = git
        badge.text = git?.head.name ?? ""
        badge.toolTip = git.map { TooltipText.git($0.head) }
        badge.strong = active
        self.isActive = active
        self.paneActive = paneActive
        self.closable = closable
        // 030: "‹folder› · ‹connection›" for a server folder, "Connections" for the list.
        let isRemote = tab.remote != nil || tab.isConnections
        label.stringValue = isRemote ? TabText.title(for: tab, connectionName: { _ in connection?.name }) : TabText.title(for: tab)
        label.textColor = active ? .labelColor : .secondaryLabelColor
        // 018: semibold in the focused pane, medium in the other; inactive tabs regular.
        label.font = .systemFont(ofSize: 12, weight: active ? (paneActive ? .semibold : .medium) : .regular)
        toolTip = tab.found.map { FindText.tabTooltip($0) }
            ?? tab.remote.map { TabText.remoteTooltip(for: $0, connection: connection) }
            ?? (tab.isConnections ? RemoteText.connectionsTabLabel : TabText.tooltip(for: tab.folder, git: git))
        let tint: NSColor = active ? (paneActive ? .controlAccentColor : .secondaryLabelColor) : .tertiaryLabelColor
        // 029: a Found tab shows a magnifying glass and is never pinned.
        let symbol = tab.isFound ? "magnifyingglass" : isRemote ? "server.rack" : (tab.pinned ? "lock.fill" : "folder.fill")
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: tab.pinned ? 9 : 10, weight: .regular)
                .applying(.init(paletteColors: [tint])))
        setAccessibilityLabel(isRemote ? TabText.accessibilityLabel(for: tab, connectionName: { _ in connection?.name })
            : TabText.accessibilityLabel(for: tab, git: git))
        // 033: the mark, a template symbol in the tab's tint; its tooltip says what it means.
        let marked = ThumbnailRules.isShown(tab)
        thumbnailMark.isHidden = !marked
        if marked {
            thumbnailMark.image = NSImage(systemSymbolName: "photo", accessibilityDescription: ThumbnailText.tabMarkTooltip)?
                .withSymbolConfiguration(.init(pointSize: 9, weight: .regular).applying(.init(paletteColors: [tint])))
            thumbnailMark.toolTip = ThumbnailText.tabMarkTooltip
        }
        // 035: the tree mark, the same way.
        let tree = TreeRules.isShown(tab)
        treeMark.isHidden = !tree
        if tree {
            treeMark.image = NSImage(systemSymbolName: "list.bullet.indent", accessibilityDescription: TreeText.tabMarkTooltip)?
                .withSymbolConfiguration(.init(pointSize: 9, weight: .regular).applying(.init(paletteColors: [tint])))
            treeMark.toolTip = TreeText.tabMarkTooltip
        }
        // 039: the ribbon mark, the same way.
        let ribbon = RibbonRules.isShown(tab)
        ribbonMark.isHidden = !ribbon
        if ribbon {
            ribbonMark.image = NSImage(systemSymbolName: PathBarView.ribbonSymbol, accessibilityDescription: RibbonText.tabMarkTooltip)?
                .withSymbolConfiguration(.init(pointSize: 9, weight: .regular).applying(.init(paletteColors: [tint])))
            ribbonMark.toolTip = RibbonText.tabMarkTooltip
        }
        setAccessibilityValue(NSNumber(value: active))
        updateClose()
        needsLayout = true
        needsDisplay = true
    }

    /// ✕ only with more than one tab, and only under the pointer (018, Finder).
    /// The icon fits in the tab (layout decides); the hover ✕ is drawn in its place.
    private var iconFits = true

    private func updateClose() {
        let showClose = closable && hovered
        closeButton.isHidden = !showClose
        icon.isHidden = !iconFits || showClose
    }

    override func layout() {
        super.layout()
        layoutContent()
        // The hover ✕ sits where the icon is (Finder), else at the content's left edge.
        let top: CGFloat = 1
        let anchor = iconFits ? icon.frame : NSRect(x: Self.leftInset, y: 0, width: 14, height: bounds.height)
        closeButton.frame = NSRect(x: (anchor.midX - 8).rounded(), y: (bounds.height - 16) / 2 + top, width: 16, height: 16)
        updateClose()
    }

    private func layoutContent() {
        let height = bounds.height
        let top: CGFloat = 1 // the 2 pt edge on top, the hairline below: centre a little lower
        let content = max(bounds.width - Self.leftInset - Self.rightInset, 0)
        let showIcon = content >= 48
        iconFits = showIcon
        let iconSpace = showIcon ? Self.iconWidth + Self.iconGap : 0
        // The label gets all the room right of the icon slot and centres its own text, so it truncates
        // only when the name really doesn't fit; the icon sits just left of the (measured) text.
        // 033: the thumbnail mark takes its room after the name.
        let marks = [thumbnailMark, treeMark, ribbonMark].filter { !$0.isHidden }.count
        let markSpace = CGFloat(marks) * (Self.markWidth + Self.markGap)
        let room = max(content - iconSpace - markSpace, 0)
        // Measured with the label's current font and its cell's own insets, so a semibold active name
        // gets its real width and is never cut short to make room for the badge.
        let nameWidth = ceil(label.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: 10_000, height: 100)).width
            ?? label.attributedStringValue.size().width + 4)
        // 028: the badge only in the room the whole name leaves (shortened, else hidden).
        if git != nil, let fitted = GitBadgeLayout.width(room: Double(room), nameWidth: Double(nameWidth),
                                                          badgeWidth: Double(badge.naturalWidth)) {
            layoutWithBadge(nameWidth: nameWidth, badgeWidth: CGFloat(fitted).rounded(.down), iconSpace: iconSpace,
                            markSpace: markSpace, showIcon: showIcon, top: top)
            return
        }
        badge.isHidden = true
        let textWidth = min(nameWidth, room)
        let groupWidth = iconSpace + textWidth + markSpace
        let groupX = (Self.leftInset + (content - groupWidth) / 2).rounded()
        if showIcon {
            icon.frame = NSRect(x: groupX, y: (height - 14) / 2 + top, width: Self.iconWidth, height: 14)
        }
        // The label is centred on the text's own centre, as wide as the room allows on both sides.
        let textCenter = groupX + iconSpace + textWidth / 2
        let half = min(textCenter - (Self.leftInset + iconSpace), bounds.width - Self.rightInset - textCenter)
        let labelWidth = max(max(half, textWidth / 2) * 2, 0)
        let labelHeight = label.intrinsicContentSize.height
        label.frame = NSRect(x: (textCenter - labelWidth / 2).rounded(), y: ((height - labelHeight) / 2).rounded() + top,
                             width: labelWidth.rounded(.down), height: labelHeight)
        if markSpace > 0 { placeMark(after: textCenter + textWidth / 2 - 2, top: top) }
    }

    /// 033: the marks just after the name's text (035: thumbnails, then tree).
    private func placeMark(after x: CGFloat, top: CGFloat) {
        var x = x
        for mark in [thumbnailMark, treeMark, ribbonMark] where !mark.isHidden {
            mark.frame = NSRect(x: (x + Self.markGap).rounded(), y: (bounds.height - 14) / 2 + top,
                                width: Self.markWidth, height: 14)
            x += Self.markGap + Self.markWidth
        }
    }

    /// 028: icon, name (whole) and badge as one centred group.
    private func layoutWithBadge(nameWidth: CGFloat, badgeWidth: CGFloat, iconSpace: CGFloat, markSpace: CGFloat,
                                 showIcon: Bool, top: CGFloat) {
        let height = bounds.height
        let gap = CGFloat(GitBadgeLayout.gap) - 2 // the label's own 2 pt inset on its right
        let content = max(bounds.width - Self.leftInset - Self.rightInset, 0)
        let groupX = (Self.leftInset + (content - (iconSpace + nameWidth + markSpace + gap + badgeWidth)) / 2).rounded()
        if showIcon {
            icon.frame = NSRect(x: groupX, y: (height - 14) / 2 + top, width: Self.iconWidth, height: 14)
        }
        let labelHeight = label.intrinsicContentSize.height
        label.frame = NSRect(x: groupX + iconSpace, y: ((height - labelHeight) / 2).rounded() + top,
                             width: nameWidth, height: labelHeight)
        if markSpace > 0 { placeMark(after: label.frame.maxX - 2, top: top) }
        let badgeHeight = CGFloat(GitBadgeLayout.height)
        badge.frame = NSRect(x: label.frame.maxX + markSpace + gap, y: ((height - badgeHeight) / 2).rounded() + top,
                             width: badgeWidth, height: badgeHeight)
        badge.isHidden = false
    }

    override func draw(_ dirtyRect: NSRect) {
        if isActive {
            // 018: the list's colour, joined to the row below; the top edge marks the focused pane.
            HeaderColors.row.setFill()
            bounds.fill()
            // 018 follow-up: only the focused pane's tab has the (accent) top edge; no grey edge in the other pane.
            if paneActive {
                NSColor.controlAccentColor.setFill()
                NSRect(x: 0, y: 0, width: bounds.width, height: 2).fill()
            }
            NSColor.separatorColor.setFill()
            NSRect(x: 0, y: 0, width: 1, height: bounds.height).fill()
            NSRect(x: bounds.width - 1, y: 0, width: 1, height: bounds.height).fill()
        } else if hovered {
            HeaderColors.tabHover.setFill()
            NSRect(x: 0, y: 0, width: bounds.width, height: bounds.height - 1).fill()
        }
        if dropOutlined {
            let box = bounds.insetBy(dx: 1, dy: 1)
            NSColor.controlAccentColor.withAlphaComponent(0.15).setFill()
            box.fill()
            NSColor.controlAccentColor.setStroke()
            let outline = NSBezierPath(roundedRect: box, xRadius: 4, yRadius: 4)
            outline.lineWidth = 2
            outline.stroke()
        }
    }

    // MARK: Hover (event-driven tracking area, no timers)

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }

    // MARK: Mouse

    override func mouseDown(with event: NSEvent) {
        bar?.itemMouseDown(self, event: event)
    }

    override func otherMouseDown(with event: NSEvent) {
        if event.buttonNumber == 2 { bar?.itemMiddleClick(self) } else { super.otherMouseDown(with: event) }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        bar?.itemMenu(self)
    }

    @objc private func closeClicked(_ sender: Any?) {
        bar?.itemClose(self)
    }

    // MARK: Accessibility

    override func accessibilityPerformPress() -> Bool {
        bar?.itemPress(self)
        return true
    }

    override func accessibilityChildren() -> [Any]? { [] }
}
