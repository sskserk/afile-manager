import Foundation

/// Every user-visible string of the location menu (020 contracts/location-menu-ui.md).
public enum LocationText {
    public static let places = L10n.tr("location.places")
    public static let volumes = L10n.tr("location.volumes")

    public static let home = L10n.tr("location.home")
    public static let desktop = L10n.tr("location.desktop")
    public static let documents = L10n.tr("location.documents")
    public static let downloads = L10n.tr("location.downloads")
    public static let applications = L10n.tr("location.applications")

    /// The tab right-click menu's submenu.
    public static let switchLocation = L10n.tr("location.switch")

    /// The Tab menu's commands.
    public static func menuTitle(_ side: Side) -> String {
        L10n.tr(side == .left ? "location.menu.left" : "location.menu.right")
    }

    /// The key that opens a pane's menu (Far Alt+F1 / Alt+F2).
    public static func keyText(_ side: Side) -> String { side == .left ? "⌥F1" : "⌥F2" }

    /// An ejectable volume's row.
    public static func ejectable(_ name: String) -> String { "\(name) ⏏" }

    public static func networkTooltip(_ path: String) -> String { L10n.tr("location.network", path) }

    /// The tab strip button's tooltip.
    public static func buttonTooltip(_ name: String, side: Side) -> String {
        L10n.tr("location.buttonTooltip", name, keyText(side))
    }

    /// The button's VoiceOver label.
    public static func buttonLabel(_ name: String) -> String { L10n.tr("location.buttonLabel", name) }

    /// A row picked after its folder went away.
    public static func gone(_ name: String) -> String { L10n.tr("common.notAvailableNow", name) }
}
