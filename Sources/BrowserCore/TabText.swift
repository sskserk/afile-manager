import Foundation

/// Every user-visible tab string (FileManager's English; contracts/tabs-ui.md).
public enum TabText {
    /// The tab title: the folder's name, `/` for the root (FR-008).
    /// 019: a cloud drive's root shows the drive's name ("Google Drive").
    public static func title(for folder: URL, home: URL = CloudDrives.userHome) -> String {
        let path = folder.standardizedFileURL.path
        if path == "/" || path.isEmpty { return "/" }
        return CloudDrives.rootName(folder, home: home) ?? folder.standardizedFileURL.lastPathComponent
    }

    /// The tab tooltip: the full path.
    public static func tooltip(for folder: URL) -> String {
        folder.standardizedFileURL.path
    }

    /// 029: a tab's title: a Found tab's "Found: <masks>", else its folder's.
    public static func title(for tab: TabState, home: URL = CloudDrives.userHome) -> String {
        if let found = tab.found { return found.title }
        return title(for: tab.folder, home: home)
    }

    /// 030: a tab's title with the names the app knows: "‹folder› · ‹connection›" for a server folder,
    /// "Connections" for the Connections list, else as above. `connectionName` is nil for a deleted one.
    public static func title(for tab: TabState, connectionName: (ConnectionID) -> String?,
                             home: URL = CloudDrives.userHome) -> String {
        if tab.isConnections { return RemoteText.connectionsTab }
        if let ref = tab.remote {
            return RemoteText.tabTitle(path: ref.path, connection: connectionName(ref.connection) ?? "?")
        }
        return title(for: tab, home: home)
    }

    /// 030: the screen reader's label with the connection's name.
    public static func accessibilityLabel(for tab: TabState, connectionName: (ConnectionID) -> String?) -> String {
        if tab.isConnections { return RemoteText.connectionsTabLabel }
        if let ref = tab.remote {
            let label = RemoteText.tabAccessibilityLabel(path: ref.path, connection: connectionName(ref.connection) ?? "?")
            return tab.pinned ? L10n.tr("tab.pinnedLabel", label) : label
        }
        return accessibilityLabel(for: tab)
    }

    /// 030: a server tab's tooltip: `user@host:/path`.
    public static func remoteTooltip(for ref: RemoteRef, connection: Connection?) -> String {
        guard let connection else { return ref.path }
        return RemoteText.headerText(connection, path: ref.path)
    }

    /// What a screen reader says for a tab (FR-035).
    /// 033: ", thumbnails shown" while Show Thumbnails applies (FR-014).
    public static func accessibilityLabel(for tab: TabState) -> String {
        let label: String
        if let found = tab.found {
            label = FindText.tabLabel(FileMask(parsing: found.query.masks).displayText)
        } else {
            label = tab.pinned ? L10n.tr("tab.pinnedLabel", title(for: tab.folder)) : title(for: tab.folder)
        }
        let thumbnails = ThumbnailRules.isShown(tab) ? ThumbnailText.tabLabel(label) : label
        // 035 FR-020: ", shown as a tree".
        let tree = TreeRules.isShown(tab) ? TreeText.tabLabel(thumbnails) : thumbnails
        // 039 FR-005: ", shown as a ribbon".
        return RibbonRules.isShown(tab) ? RibbonText.tabLabel(tree) : tree
    }

    /// 028: the tooltip with the working copy's branch and root; the plain path outside one.
    public static func tooltip(for folder: URL, git: GitLocation?, home: URL = CloudDrives.userHome) -> String {
        guard let git else { return tooltip(for: folder) }
        return GitText.tooltip(folder: folder, location: git, home: home)
    }

    /// 028: the screen reader's label with "git branch <name>" added inside a working copy.
    public static func accessibilityLabel(for tab: TabState, git: GitLocation?) -> String {
        let label = accessibilityLabel(for: tab)
        guard let git else { return label }
        return GitText.accessibilityLabel(label, head: git.head)
    }

    /// 028: the "» N" menu item's title: `name — branch` inside a working copy.
    public static func overflowItemTitle(for folder: URL, git: GitLocation?, home: URL = CloudDrives.userHome) -> String {
        let name = title(for: folder, home: home)
        guard let git else { return name }
        return GitText.menuTitle(name, head: git.head)
    }

    public static func barLabel(_ side: Side) -> String {
        L10n.tr(side == .left ? "tab.bar.left" : "tab.bar.right")
    }

    public static let newTab = L10n.tr("tab.new")
    public static let closeTab = L10n.tr("tab.close")
    public static let closeOtherTabs = L10n.tr("tab.closeOthers")
    public static func pinLabel(pinned: Bool) -> String { L10n.tr(pinned ? "tab.unpin" : "tab.pin") }

    /// 018: the "» N" button's title and VoiceOver label.
    public static func overflowTitle(_ hidden: Int) -> String { "» \(hidden)" }
    public static func overflowLabel(_ hidden: Int) -> String {
        L10n.plural("tab.overflow", hidden)
    }

    public static let limitReached = L10n.tr("tab.limitReached")
    public static let movePinnedRefused = L10n.tr("tab.movePinnedRefused")
    public static let moveOnlyTabRefused = L10n.tr("tab.moveOnlyTabRefused")
    public static let noClosedTabs = L10n.tr("tab.noClosedTabs")
    public static let closePinnedTitle = L10n.tr("tab.closePinned.title")
    public static let closePinnedMessage = L10n.tr("tab.closePinned.message")

    /// The notice for a refused move (FR-025); `nil` when nothing should be said.
    public static func refusal(_ refusal: TabRefusal) -> String? {
        switch refusal {
        case .pinned: movePinnedRefused
        case .onlyTab: moveOnlyTabRefused
        case .full: limitReached
        case .notFound, .foundTab, .connectionsTab: nil
        }
    }
}
