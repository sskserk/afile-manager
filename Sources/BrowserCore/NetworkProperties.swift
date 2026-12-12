import Foundation

/// 047 FR-053: what the Network list's properties popover shows for one row, and which buttons it offers. Built from
/// what the list knows (the row, where its computer answers, the mount table); the app only draws it.
public struct NetworkProperties: Sendable, Equatable {
    public enum Icon: Sendable, Equatable { case computer, computerNotFound, share, mountedShare }

    public enum Action: Sendable, Equatable {
        case copyAddress(String)
        /// Return on the row: list a computer's shares, open a mounted share.
        case open
        /// Return on a share not mounted: mount it and open it.
        case mount
        case eject
        case connectToServer
    }

    public struct Button: Sendable, Equatable {
        public let title: String
        public let action: Action
        public let enabled: Bool
        /// The default button (Return).
        public let isDefault: Bool
    }

    public let icon: Icon
    public let title: String
    public let subtitle: String
    /// Label / value rows; the address row is first when there is an address.
    public let rows: [PanelRow]
    /// The address the row's copy button copies; nil: no copy button (not looked up, not found).
    public let address: String?
    /// The address row reads "Not found" (drawn as a warning).
    public let notFound: Bool
    /// A line of advice under the rows.
    public let note: String?
    public let buttons: [Button]

    public var accessibilityLabel: String { NetworkText.propertiesLabel(title) }

    /// The popover for `row`; nil for `..` and Connect to Server. `computer`: the row's computer (a share's
    /// computer); `endpoint`: where it answers, if known; `resolving`: a lookup is under way; `mounted`: the mount
    /// table; `space`: the free and total bytes of a mounted share, once read.
    public static func make(_ row: NetworkRow, computer: NetworkComputer?, endpoint: NetworkEndpoint?, resolving: Bool,
                            mounted: [MountedShare] = [], space: (free: Int64, total: Int64)? = nil) -> NetworkProperties? {
        let address = L10n.tr("sftp.info.address")
        let copy = NetworkText.copyAddress
        switch row {
        case .up, .connectToServer:
            return nil
        case .computer(let computer, _):
            let subtitle = NetworkText.computerSubtitle(computer.kindTitle)
            if let endpoint {
                var rows = [PanelRow(address, endpoint.serverURL.absoluteString),
                            PanelRow(NetworkText.infoHost, endpoint.host),
                            PanelRow(NetworkText.infoPort, String(endpoint.port ?? endpoint.defaultPort))]
                let shares = mounted.filter { $0.isOn(endpoint) }.sorted { $0.share < $1.share }
                for (index, share) in shares.enumerated() {
                    rows.append(PanelRow(index == 0 ? NetworkText.mounted : "",
                                         "\(share.share) (\(Self.path(share.point)))"))
                }
                return NetworkProperties(
                    icon: .computer, title: computer.name, subtitle: subtitle, rows: rows,
                    address: endpoint.serverURL.absoluteString, notFound: false, note: nil,
                    buttons: [Button(title: copy, action: .copyAddress(endpoint.serverURL.absoluteString), enabled: true,
                                     isDefault: false),
                              Button(title: L10n.tr("common.open"), action: .open, enabled: true, isDefault: true)])
            }
            if resolving {
                return NetworkProperties(
                    icon: .computer, title: computer.name, subtitle: subtitle,
                    rows: [PanelRow(address, NetworkText.infoResolving), PanelRow(NetworkText.infoHost, "—"),
                           PanelRow(NetworkText.infoPort, "—")],
                    address: nil, notFound: false, note: nil,
                    buttons: [Button(title: copy, action: .copyAddress(""), enabled: false, isDefault: false),
                              Button(title: L10n.tr("common.open"), action: .open, enabled: true, isDefault: true)])
            }
            return NetworkProperties(
                icon: .computerNotFound, title: computer.name, subtitle: subtitle,
                rows: [PanelRow(address, NetworkText.infoNotFound)], address: nil, notFound: true,
                note: NetworkText.notFoundNote,
                buttons: [Button(title: NetworkText.connectToServer, action: .connectToServer, enabled: true,
                                 isDefault: true)])
        case .share(let share):
            var rows: [PanelRow] = []
            let url = endpoint?.url(share: share.name).absoluteString
            if let url { rows.append(PanelRow(address, url)) }
            rows.append(PanelRow(L10n.tr("panel.row.state"), share.isMounted ? NetworkText.mounted : NetworkText.notMounted))
            if let point = share.mountPoint {
                rows.append(PanelRow(L10n.tr("panel.row.mountedAt"), Self.path(point)))
                if let space {
                    rows.append(PanelRow(L10n.tr("panel.row.available"),
                                         NetworkText.availableOf(SizeText.string(bytes: space.free),
                                                                 SizeText.string(bytes: space.total))))
                }
            }
            let buttons: [Button] = share.isMounted
                ? [Button(title: NetworkText.eject, action: .eject, enabled: true, isDefault: false),
                   Button(title: L10n.tr("common.open"), action: .open, enabled: true, isDefault: true)]
                : [Button(title: copy, action: .copyAddress(url ?? ""), enabled: url != nil, isDefault: false),
                   Button(title: NetworkText.mount, action: .mount, enabled: true, isDefault: true)]
            return NetworkProperties(
                icon: share.isMounted ? .mountedShare : .share, title: share.name,
                subtitle: NetworkText.shareSubtitle(computer?.name ?? ""), rows: rows, address: url, notFound: false,
                note: nil, buttons: buttons)
        }
    }

    /// A folder's path without the trailing slash.
    static func path(_ url: URL) -> String {
        var path = url.path(percentEncoded: false)
        if path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return path
    }
}
