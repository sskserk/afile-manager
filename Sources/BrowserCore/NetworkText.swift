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
            rows.append(PanelRow(L10n.tr("panel.row.name"), computer.title))
            rows.append(PanelRow(L10n.tr("panel.row.kind"), computer.kindTitle))
            addAddress(endpoint?.serverURL)
            if mounted > 0 { rows.append(PanelRow(L10n.tr("panel.row.state"), mountedCount(mounted))) }
        case .share(let share):
            rows.append(PanelRow(L10n.tr("panel.row.name"), share.title))
            rows.append(PanelRow(L10n.tr("panel.row.kind"), shareKind))
            if let computer { rows.append(PanelRow(L10n.tr("panel.row.computer"), computer.title)) }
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

    // MARK: 048

    /// The State column and the status line.
    public static let saved = L10n.tr("net.saved")
    public static let edited = L10n.tr("net.edited")
    public static let hidden = L10n.tr("net.hidden")
    public static func hiddenCount(_ count: Int) -> String { L10n.tr("net.hiddenCount", L10n.number(count)) }
    /// The popover's second line: how the computer is known, and its own name when the user gave it another.
    static func subtitle(of computer: NetworkComputer) -> String {
        guard let record = computer.record, record.isAdded || record.isEdited else {
            return computerSubtitle(computer.kindTitle)
        }
        return [record.name == nil ? nil : computer.name, computer.kindTitle, record.isAdded ? saved : edited]
            .compactMap(\.self).joined(separator: " · ")
    }
    /// The location menu's row of a pinned share.
    static func pinnedShare(_ share: String, computer: String) -> String { L10n.tr("net.pinnedShare", share, computer) }

    /// The right-click menu and the popover's two header buttons.
    public static let editMenu = L10n.tr("net.edit.edit")
    public static let duplicateMenu = L10n.tr("net.edit.duplicate")
    public static let addMenu = L10n.tr("net.edit.add")
    public static let removeMenu = L10n.tr("net.edit.remove")
    public static let forgetMenu = L10n.tr("net.edit.forget")
    public static let unhideMenu = L10n.tr("net.edit.unhide")
    public static func showHiddenMenu(_ count: Int) -> String { L10n.tr("net.edit.showHidden", L10n.number(count)) }
    public static let pinMenu = L10n.tr("net.edit.pin")
    public static let ejectAllMenu = L10n.tr("net.edit.ejectAll")
    public static let moreActions = L10n.tr("net.edit.more")

    /// The form.
    public static func formTitle(_ subject: NetworkEditForm.Subject) -> String {
        switch subject {
        case .newComputer: L10n.tr("net.form.add")
        case .computer(let computer): L10n.tr("net.form.edit", computer.title)
        case .share(let share, _): L10n.tr("net.form.edit", share.title)
        }
    }
    public static let formName = L10n.tr("net.form.name")
    public static let formProtocol = L10n.tr("net.form.protocol")
    public static let formUser = L10n.tr("net.form.user")
    public static let connectAs = L10n.tr("net.form.connectAs")
    public static let readOnly = L10n.tr("net.form.readOnly")
    public static let useFound = L10n.tr("net.form.useFound")
    public static let passwordNote = L10n.tr("net.form.passwordNote")
    public static let mountedNote = L10n.tr("net.form.mountedNote")
    public static let save = L10n.tr("sftp.sheet.save")
    public static func connect(_ choice: NetworkEditForm.Connect, computer: NetworkComputer?) -> String {
        switch choice {
        case .sameAsComputer:
            L10n.tr("net.form.same", computer?.title ?? "")
        case .guest: L10n.tr("net.form.guest")
        case .user: L10n.tr("net.form.otherUser")
        }
    }
    public static func problem(_ problem: NetworkEditForm.Problem) -> String {
        switch problem {
        case .host: L10n.tr("net.form.badHost")
        case .port: L10n.tr("net.form.badPort")
        case .user: L10n.tr("net.form.badUser")
        case .kind: L10n.tr("net.form.badProtocol")
        }
    }

    /// Questions and notices.
    public static func copyName(_ name: String) -> String { L10n.tr("net.copyName", name) }
    public static func removeTitle(_ name: String) -> String { L10n.tr("net.remove.title", name) }
    public static let removeText = L10n.tr("net.remove.text")
    /// A found computer or a share: how to get it back.
    public static let removeFoundText = L10n.tr("net.remove.foundText")
    public static let removeButton = L10n.tr("keys.remove")
    public static func forgetTitle(_ name: String) -> String { L10n.tr("net.forget.title", name) }
    public static let forgetText = L10n.tr("net.forget.text")
    public static let forgetButton = L10n.tr("net.forget.button")
    public static let full = L10n.tr("net.full")
    public static let saveFailed = L10n.tr("net.saveFailed")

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
