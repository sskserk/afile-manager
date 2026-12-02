import Foundation

/// Every user-visible cloud drive string (019 contracts/cloud-ui.md). The hints follow cmdr's
/// provider-aware friendly errors: say what happened, then what to try.
public enum CloudText {
    /// The section and submenu title in the ★▾ menu and the Go menu.
    public static let section = L10n.tr("cloud.section")
    /// Shown, disabled, in Go › Cloud Storage when this Mac has no cloud drive.
    public static let noneFound = L10n.tr("cloud.noneFound")
    public static let noneFoundTooltip =
        L10n.tr("cloud.noneFoundTooltip")

    /// The list's badge, Info / Quick View and VoiceOver word for an online-only file.
    public static let onlineOnly = L10n.tr("cloud.onlineOnly")

    /// Info / Quick View's "Cloud" row.
    public static func stateLine(_ drive: CloudDrive, state: CloudFileState?) -> String {
        switch state {
        case .onlineOnly: L10n.tr("cloud.state.onlineOnly", drive.name)
        case .downloaded: L10n.tr("cloud.state.downloaded", drive.name)
        case nil: drive.name
        }
    }

    /// The name cell's tooltip for an online-only file.
    public static func onlineOnlyTooltip(_ name: String) -> String { L10n.tr("cloud.onlineOnlyTooltip", name) }

    /// Quick View for an online-only file: nothing is read, so nothing is downloaded.
    public static func quickViewOnlineOnly(name: String, drive: String) -> String {
        L10n.tr("cloud.quickViewOnlineOnly", name, drive)
    }

    /// A drive that was picked from a menu but is no longer there.
    public static func driveGone(_ name: String) -> String { L10n.tr("common.notAvailableNow", name) }

    /// The pane's message when a folder in a drive can't be opened.
    public static func listingFailed(folderName: String, drive: String, app: String?, problem: CloudProblem) -> String {
        L10n.tr("cloud.listingFailed", folderName, reason(drive: drive, app: app, problem: problem))
    }

    /// The viewer's / Quick View's message when a file in a drive can't be read.
    public static func readFailed(name: String, drive: String, app: String?, problem: CloudProblem) -> String {
        L10n.tr("cloud.readFailed", name, reason(drive: drive, app: app, problem: problem))
    }

    static func reason(drive: String, app: String?, problem: CloudProblem) -> String {
        let app = app ?? drive
        switch problem {
        case .accessNotGranted:
            return L10n.tr("cloud.reason.access", drive)
        case .signedOut:
            return L10n.tr("cloud.reason.signedOut", app)
        case .offline:
            return L10n.tr("cloud.reason.offline", drive, app)
        case .providerUnavailable:
            return L10n.tr("cloud.reason.unavailable", drive, app)
        }
    }
}
