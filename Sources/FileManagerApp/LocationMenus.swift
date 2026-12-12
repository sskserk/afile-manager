import AppKit
import BrowserCore

/// 020: the pane location menu's AppKit side. Reads its inputs only when a menu opens (the volume
/// table, 019's cloud drive names, the favourites) and turns `LocationMenu`'s groups into menu items.
@MainActor
enum LocationMenus {
    /// The browsable, non-hidden mounted volumes, from the mount table (no network access).
    static func mountedVolumes() -> [LocationVolume] {
        let keys: [URLResourceKey] = [.volumeLocalizedNameKey, .volumeNameKey, .volumeIsRootFileSystemKey,
                                      .volumeIsEjectableKey, .volumeIsRemovableKey, .volumeIsLocalKey,
                                      .volumeIsBrowsableKey]
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys,
                                                         options: [.skipHiddenVolumes]) ?? []
        return urls.compactMap { url in
            let values = try? url.resourceValues(forKeys: Set(keys))
            if values?.volumeIsBrowsable == false { return nil }
            let isStartup = values?.volumeIsRootFileSystem == true || url.standardizedFileURL.path == "/"
            return LocationVolume(name: values?.volumeLocalizedName ?? values?.volumeName ?? "", url: url,
                                  isStartup: isStartup,
                                  isEjectable: !isStartup && (values?.volumeIsEjectable == true
                                      || values?.volumeIsRemovable == true),
                                  isNetwork: values?.volumeIsLocal == false)
        }
    }

    /// The groups for a pane showing `current`.
    /// 030: `connections` adds the SFTP section (recent connections, All, New); `currentConnection` checks
    /// the pane's own.
    static func groups(current: URL?, favorites: [Favorite], connections: ConnectionList? = nil,
                       currentConnection: ConnectionID? = nil, pins: [NetworkPin] = []) -> [LocationGroup] {
        LocationMenu.build(current: current, home: CloudDrives.userHome, volumes: mountedVolumes(),
                           cloud: CloudDrives.discover(), favorites: favorites, connections: connections,
                           currentConnection: currentConnection, network: true, pins: pins,
                           mountedShares: pins.isEmpty ? [] : MountTable.networkShares(),
                           favoriteAvailable: { FavoriteStatus.of(path: $0).isAvailable })
    }

    /// Fills `menu` with section headers and rows. `hotkeys`: the digits 1–9 (off in a submenu, where
    /// they would clash with the context menu's own items).
    static func fill(_ menu: NSMenu, groups: [LocationGroup], hotkeys: Bool, action: Selector, target: AnyObject,
                     tab: TabID?) {
        for (index, group) in groups.enumerated() {
            if index > 0 { menu.addItem(.separator()) }
            menu.addItem(.sectionHeader(title: group.section.title))
            for row in group.items {
                let item = NSMenuItem(title: row.title, action: action, keyEquivalent: "")
                item.target = target
                item.representedObject = LocationPick(row: row, tab: tab)
                item.toolTip = row.tooltip
                item.state = row.isCurrent ? .on : .off
                item.image = NSImage(systemSymbolName: row.kind.symbolName, accessibilityDescription: nil)
                // macOS 27 hides menu item images unless asked (preferredImageVisibility = .visible);
                // set through KVC because this toolchain's Swift overlay doesn't expose the property yet.
                if item.responds(to: NSSelectorFromString("setPreferredImageVisibility:")) {
                    item.setValue(1, forKey: "preferredImageVisibility")
                }
                if case .favorite(false) = row.kind {
                    item.attributedTitle = NSAttributedString(string: row.title, attributes: [
                        .foregroundColor: NSColor.tertiaryLabelColor,
                        .font: NSFont.menuFont(ofSize: 0),
                    ])
                }
                // 030: New Connection… shows ⇧F4, which works while the menu is open (Clarifications).
                if row.kind == .newConnection {
                    KeyEquivalents.apply(.newConnection, to: item)
                }
                if hotkeys, let digit = row.hotkey, row.kind != .newConnection {
                    item.keyEquivalent = digit
                    item.keyEquivalentModifierMask = []
                }
                menu.addItem(item)
            }
        }
    }
}

/// What a location row carries to its action.
final class LocationPick: NSObject {
    let row: LocationItem
    /// The tab a right-click menu was opened on; nil: the pane's active tab.
    let tab: TabID?

    init(row: LocationItem, tab: TabID?) {
        self.row = row
        self.tab = tab
    }
}
