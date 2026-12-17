import Foundation

/// Every user-visible favourites string (017 contracts/header-favorites-ui.md). macOS / cmdr en-US
/// spelling: L10n.tr("fav.submenu").
public enum FavoriteText {
    public static var add: String { L10n.tr("fav.add") }
    public static var remove: String { L10n.tr("fav.remove") }
    public static var show: String { L10n.tr("fav.show") }
    public static var submenu: String { L10n.tr("fav.submenu") }
    public static var none: String { L10n.tr("fav.none") }
    public static var open: String { L10n.tr("common.open") }
    public static var openInNewTab: String { L10n.tr("fav.openInNewTab") }
    public static var openInOtherPane: String { L10n.tr("fav.openInOtherPane") }
    public static var rename: String { L10n.tr("common.renameEllipsis") }
    public static var moveLeft: String { L10n.tr("fav.moveLeft") }
    public static var moveRight: String { L10n.tr("fav.moveRight") }
    public static var allFavorites: String { L10n.tr("fav.all") }
    public static var pathLabel: String { L10n.tr("fav.pathLabel") }
    public static var notAvailable: String { L10n.tr("fav.notAvailable") }

    // MARK: 018: the window-wide bar and the path row's star

    /// The bar's hint, right of the chips.
    public static var barHint: String { L10n.tr("fav.barHint") }
    /// The hint when there are no favourites.
    public static var barEmptyHint: String { L10n.tr("fav.barEmptyHint") }
    public static var barLabel: String { L10n.tr("fav.submenu") }

    /// The path row's ☆ / ★ toggle: its tooltip (with ⌃⌘T) and VoiceOver label.
    public static func starTooltip(isFavorite: Bool) -> String {
        L10n.tr("fav.withShortcut", isFavorite ? remove : add)
    }

    public static func starLabel(isFavorite: Bool) -> String { isFavorite ? remove : add }

    /// A chip's tooltip in the shared bar: the path (and why it is dimmed), then the clicks.
    public static func barChipTooltip(path: String, status: FavoriteStatus) -> String {
        chipTooltip(path: path, status: status) + "\n" + L10n.tr("fav.barChipClicks")
    }

    public static func addNamed(_ name: String) -> String { L10n.tr("fav.addNamed", MenuTargets.middleTruncate(name)) }
    public static func removeNamed(_ name: String) -> String { L10n.tr("fav.removeNamed", MenuTargets.middleTruncate(name)) }

    public static var full: String { L10n.tr("fav.full", L10n.number(FavoriteList.maxCount)) }
    public static var saveFailed: String { L10n.tr("fav.saveFailed") }

    /// 034: VoiceOver after a move (drag, Move Left / Right); `position` counts from 1.
    public static func movedTo(_ name: String, position: Int, count: Int) -> String {
        L10n.tr("fav.movedTo", name, L10n.number(position), L10n.number(count))
    }

    public static func added(_ name: String) -> String { L10n.tr("fav.added", name) }
    public static func removed(_ name: String) -> String { L10n.tr("fav.removed", name) }

    /// The chip's VoiceOver label (FR-025).
    public static func chipLabel(_ name: String, current: Bool, available: Bool) -> String {
        L10n.tr("fav.chip", name) + (current ? L10n.tr("fav.chip.current") : "") + (available ? "" : L10n.tr("fav.chip.notAvailable"))
    }

    /// The chip's tooltip: the path, and why it is dimmed.
    public static func chipTooltip(path: String, status: FavoriteStatus) -> String {
        switch status {
        case .available: path
        case .missing, .volumeNotConnected: L10n.tr("fav.dimmed", path, notAvailable)
        }
    }

    // MARK: Sheets

    public static func missingTitle(_ name: String) -> String { L10n.tr("fav.missing.title", name) }

    public static func missingDetail(path: String, status: FavoriteStatus) -> String {
        switch status {
        case .volumeNotConnected(let volume): L10n.tr("fav.missing.volume", volume)
        case .missing, .available: L10n.tr("fav.missing.folder", path)
        }
    }

    public static var keep: String { L10n.tr("fav.keep") }
    public static var renameTitle: String { L10n.tr("fav.rename.title") }
    public static var renameDetail: String { L10n.tr("fav.rename.detail") }
    public static var renameButton: String { L10n.tr("common.rename") }
    public static var cancel: String { L10n.tr("common.cancel") }

    public static func removeAllTitle(_ count: Int) -> String {
        L10n.plural("fav.removeAll.title", count)
    }

    public static var removeAllDetail: String { L10n.tr("fav.removeAll.detail") }
    public static var removeAllButton: String { L10n.tr("fav.removeAll.button") }
    public static var removeAllSettings: String { L10n.tr("fav.removeAll.settings") }
    public static var settingsNote: String { L10n.tr("fav.settingsNote") }
}
