import Foundation

// 037: the pane commands in each pane's address row (Show as Tree, Get Info; FR-H01: no Show Hidden Files) and the title bar's
// Settings button: their state and texts. Existing strings only (spec FR-006).

extension Shortcut {
    /// The key as a menu shows it: ⌃⌥⇧⌘ then the key ("⇧⌘.", "⌃⇧⌘L", "⌘I").
    public var displayText: String {
        var text = ""
        if control { text += "⌃" }
        if option { text += "⌥" }
        if shift { text += "⇧" }
        if command { text += "⌘" }
        switch key {
        case .character(let character): text += character.uppercased()
        case .f1: text += "F1"
        case .f2: text += "F2"
        case .f3: text += "F3"
        case .f4: text += "F4"
        case .f5: text += "F5"
        case .f6: text += "F6"
        case .f7: text += "F7"
        case .f8: text += "F8"
        case .f9: text += "F9"
        }
        return text
    }

    /// Settings… (the app menu's standard ⌘,).
    public static let settings = Shortcut(.character(","), command: true)
}

/// What the address row's buttons show for a pane's shown tab (FR-001 – FR-005).
public struct PaneCommandsState: Sendable, Equatable {
    /// False on the Connections list: the buttons are hidden (FR-005).
    public var visible: Bool
    /// FR-H03: Show Thumbnails for the shown tab.
    public var thumbnailsOn: Bool
    public var thumbnailsEnabled: Bool
    public var treeOn: Bool
    public var treeEnabled: Bool
    public var infoEnabled: Bool
    /// A server tab's Get Info is Permissions and Info (FR-006).
    public var onServer: Bool
    /// 039 FR-002: Ribbon Mode for the shown tab; `ribbonNote` says why it is dimmed (FR-003).
    public var ribbonOn: Bool
    public var ribbonEnabled: Bool
    public var ribbonNote: String?
    /// 039 FR-004: the thumbnails and tree buttons are dimmed because the ribbon is shown.
    public var offInRibbon: Bool

    public init(visible: Bool, thumbnailsOn: Bool = false, thumbnailsEnabled: Bool = false, treeOn: Bool,
                treeEnabled: Bool, infoEnabled: Bool, onServer: Bool, ribbonOn: Bool = false,
                ribbonEnabled: Bool = false, ribbonNote: String? = nil, offInRibbon: Bool = false) {
        self.visible = visible
        self.thumbnailsOn = thumbnailsOn
        self.thumbnailsEnabled = thumbnailsEnabled
        self.treeOn = treeOn
        self.treeEnabled = treeEnabled
        self.infoEnabled = infoEnabled
        self.onServer = onServer
        self.ribbonOn = ribbonOn
        self.ribbonEnabled = ribbonEnabled
        self.ribbonNote = ribbonNote
        self.offInRibbon = offInRibbon
    }

    /// The buttons for `tab`; `infoEnabled`: whether Get Info (⌘I) can act in that pane now.
    public static func make(for tab: TabState, infoEnabled: Bool) -> PaneCommandsState {
        let tree = TreeRules.menuState(for: tab)
        let thumbnails = ThumbnailRules.menuState(for: tab)
        let ribbon = RibbonRules.menuState(for: tab)
        return PaneCommandsState(visible: !tab.isConnections, thumbnailsOn: thumbnails.checked,
                                 thumbnailsEnabled: thumbnails.enabled, treeOn: tree.checked, treeEnabled: tree.enabled,
                                 infoEnabled: infoEnabled && !tab.isConnections, onServer: tab.remote != nil,
                                 ribbonOn: ribbon.checked, ribbonEnabled: ribbon.enabled, ribbonNote: ribbon.note,
                                 offInRibbon: RibbonRules.dimsOtherViews(tab))
    }
}

/// The buttons' labels (the menu titles) and tooltips (the title and its key).
public enum PaneCommandText {
    public static var thumbnailsLabel: String { ThumbnailText.menuTitle }
    public static var treeLabel: String { TreeText.menuTitle }
    public static func infoLabel(onServer: Bool) -> String {
        onServer ? L10n.tr("srv.menu.permissions") : L10n.tr("menu.getInfo")
    }

    public static var thumbnailsTooltip: String { thumbnailsLabel + " " + Shortcut.showThumbnails.displayText }
    public static var treeTooltip: String { treeLabel + " " + Shortcut.showTree.displayText }
    /// 039: Ribbon Mode's button.
    public static var ribbonLabel: String { RibbonText.menuTitle }
    public static var ribbonTooltip: String { ribbonLabel + " " + Shortcut.ribbonMode.displayText }

    /// A dimmed button's tooltip: its own, then why it is dimmed (039 FR-003, FR-004).
    public static func tooltip(_ tooltip: String, note: String?) -> String {
        guard let note, !note.isEmpty else { return tooltip }
        return tooltip + " — " + note
    }
    public static func infoTooltip(onServer: Bool) -> String {
        infoLabel(onServer: onServer) + " " + Shortcut.getInfo.displayText
    }

    /// The title bar's gear (FR-030).
    public static var settingsLabel: String { L10n.tr("menu.settingsEllipsis") }
    public static var settingsTooltip: String { settingsLabel + " " + Shortcut.settings.displayText }
}
