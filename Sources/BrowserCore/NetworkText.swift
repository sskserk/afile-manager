import Foundation

/// 047: every user-visible string of the Network list and the location menu's Network section.
public enum NetworkText {
    /// The location menu's section and its row; the tab's location button while the list shows.
    public static let section = L10n.tr("net.section")
    public static let network = L10n.tr("net.network")
    /// VoiceOver label of the list.
    public static let listLabel = L10n.tr("net.listLabel")

    public static let columnKind = L10n.tr("net.column.kind")
    public static let columnState = L10n.tr("net.column.state")
    public static let shareKind = L10n.tr("net.shareKind")
    public static let mounted = L10n.tr("net.mounted")
    public static let notMounted = L10n.tr("net.notMounted")
    public static func mountedCount(_ count: Int) -> String { L10n.tr("net.mountedCount", L10n.number(count)) }

    public static let connectToServer = L10n.tr("net.connectToServer")
    public static let searching = L10n.tr("net.searching")
    public static let empty = L10n.tr("net.empty")
    public static func sharesOf(_ name: String, address: String) -> String { L10n.tr("net.sharesOf", name, address) }
    public static func computerCount(_ count: Int) -> String { L10n.tr("net.computerCount", L10n.number(count)) }
    public static func shareCount(_ count: Int, mounted: Int) -> String { L10n.tr("net.shareCount", L10n.number(count), L10n.number(mounted)) }

    /// Notices (046: they go after 5 s).
    public static func listing(_ name: String) -> String { L10n.tr("net.listing", name) }
    public static func mounting(_ name: String) -> String { L10n.tr("net.mounting", name) }
    public static func unreachable(_ name: String) -> String { L10n.tr("net.unreachable", name) }
    public static func notFound(_ name: String) -> String { L10n.tr("net.notFound", name) }
    public static func signInRefused(_ name: String) -> String { L10n.tr("net.signInRefused", name) }
    public static func failed(_ name: String, code: Int32) -> String { L10n.tr("net.failed", name, String(code)) }
    public static func noShares(_ name: String) -> String { L10n.tr("net.noShares", name) }
    public static func ejectFailed(_ name: String) -> String { L10n.tr("net.ejectFailed", name) }

    /// FR-050: the Info panel. `endpoint` nil: not resolved yet (`resolving`) or it didn't answer.
    public static let infoHost = L10n.tr("net.info.host")
    public static let infoPort = L10n.tr("net.info.port")
    public static let infoResolving = L10n.tr("net.info.resolving")
    public static let infoNotFound = L10n.tr("net.info.notFound")
    public static let quickViewUnavailable = L10n.tr("net.quickView")

    public static func infoSection(_ row: NetworkRow, computer: NetworkComputer?, endpoint: NetworkEndpoint?,
                                   resolving: Bool = false) -> PanelSection? {
        var rows: [PanelRow] = []
        func addAddress(_ url: URL?) {
            guard let endpoint, let url else {
                rows.append(PanelRow(L10n.tr("sftp.info.address"), resolving ? infoResolving : infoNotFound))
                return
            }
            rows.append(PanelRow(L10n.tr("sftp.info.address"), url.absoluteString))
            rows.append(PanelRow(infoHost, endpoint.host))
            rows.append(PanelRow(infoPort, L10n.number(endpoint.port ?? endpoint.defaultPort)))
        }
        switch row {
        case .up, .connectToServer:
            return nil
        case .computer(let computer, let mounted):
            rows.append(PanelRow(L10n.tr("panel.row.name"), computer.name))
            rows.append(PanelRow(L10n.tr("panel.row.kind"), computer.kindTitle))
            addAddress(endpoint?.serverURL)
            if mounted > 0 { rows.append(PanelRow(L10n.tr("panel.row.state"), mountedCount(mounted))) }
        case .share(let share):
            rows.append(PanelRow(L10n.tr("panel.row.name"), share.name))
            rows.append(PanelRow(L10n.tr("panel.row.kind"), shareKind))
            if let computer { rows.append(PanelRow(L10n.tr("panel.row.computer"), computer.name)) }
            addAddress(endpoint?.url(share: share.name))
            rows.append(PanelRow(L10n.tr("panel.row.state"), share.isMounted ? mounted : notMounted))
            if let point = share.mountPoint {
                var path = point.path(percentEncoded: false)
                if path.count > 1, path.hasSuffix("/") { path.removeLast() }
                rows.append(PanelRow(L10n.tr("panel.row.mountedAt"), path))
            }
        }
        return PanelSection(L10n.tr("panel.section.item"), rows)
    }

    /// FR-053: the properties popover.
    public static func propertiesLabel(_ name: String) -> String { L10n.tr("net.props.label", name) }
    public static let propertiesMenu = L10n.tr("net.props.menu")
    public static func computerSubtitle(_ kind: String) -> String { L10n.tr("net.props.computer", kind) }
    public static func shareSubtitle(_ computer: String) -> String { L10n.tr("net.props.share", computer) }
    public static let copyAddress = L10n.tr("net.props.copyAddress")
    public static let mount = L10n.tr("net.props.mount")
    public static let eject = L10n.tr("net.eject")
    public static func availableOf(_ free: String, _ total: String) -> String { L10n.tr("net.props.availableOf", free, total) }
    public static let notFoundNote = L10n.tr("net.props.notFoundNote")

    /// Connect to Server.
    public static let connectTitle = L10n.tr("net.connect.title")
    public static let connectMessage = L10n.tr("net.connect.message")
    public static let connectButton = L10n.tr("net.connect.button")
    public static func addressProblem(_ problem: ServerAddress.Problem) -> String {
        switch problem {
        case .empty, .noHost: L10n.tr("net.address.noHost")
        case .unsupportedScheme(let scheme): L10n.tr("net.address.scheme", scheme)
        case .hasPassword: L10n.tr("net.address.password")
        }
    }

    /// The text of a failure about `name` (a computer or a share); nil for a cancel (nothing to say).
    public static func failure(_ failure: NetworkFailure, name: String) -> String? {
        switch failure {
        case .signInNeeded: signInRefused(name)
        case .unreachable: unreachable(name)
        case .notFound: notFound(name)
        case .cancelled: nil
        case .other(let code): failed(name, code: code)
        }
    }
}
