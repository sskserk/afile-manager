import Foundation

/// Every 030 sentence (contracts' key lists), looked up by internal keys (026): never built from translated
/// text. Counts come in as counted phrases (`CopyText.count`).
public enum RemoteText {
    public static let separator = " · "

    // MARK: Errors (research R13)

    /// The plain-language text of an error, with the host, user and path from the app's own data.
    public static func message(_ error: RemoteError, _ context: RemoteErrorContext) -> String {
        let host = context.host
        let path = context.path ?? "/"
        switch error {
        case .unknownHost: return L10n.tr("sftp.error.unknownHost", host)
        case .refused: return L10n.tr("sftp.error.refused", host, String(context.port))
        case .timeout: return L10n.tr("sftp.error.timeout", host, L10n.number(context.timeout))
        case .noRoute: return L10n.tr("sftp.error.noRoute", host)
        case .signInRefused: return L10n.tr("sftp.error.signInRefused", context.name, context.user.isEmpty ? host : context.user)
        case .hostKeyChanged(let change): return L10n.tr("sftp.hostKeyChanged.title", change.host.isEmpty ? host : change.host)
        case .hostKeyNotTrusted: return L10n.tr("sftp.error.hostKeyNotTrusted")
        case .noSFTP: return L10n.tr("sftp.error.noSFTP", context.name)
        case .keyUnreadable(let key): return L10n.tr("sftp.error.keyUnreadable", DisplayHome.abbreviate(key.isEmpty ? path : key))
        case .keychainUnreadable: return L10n.tr("sftp.error.keychainUnreadable")
        case .noAgent: return L10n.tr("sftp.error.noAgent")
        case .connectionLost: return L10n.tr("sftp.error.connectionLost", context.name)
        case .notFound(let p): return L10n.tr("sftp.error.notFound", p.isEmpty ? path : p)
        case .permissionDenied(let p): return L10n.tr("sftp.error.permissionDenied", p.isEmpty ? path : p)
        case .noSpace(let p): return L10n.tr("sftp.error.noSpace", RemotePath.lastComponent(p.isEmpty ? path : p))
        case .notADirectory(let p): return L10n.tr("sftp.error.notADirectory", p.isEmpty ? path : p)
        case .exists(let p): return L10n.tr("sftp.error.exists", RemotePath.lastComponent(p.isEmpty ? path : p))
        case .startFolderNotFound(let p): return L10n.tr("sftp.error.startFolderNotFound", p)
        case .unusableName(let p): return L10n.tr("sftp.error.unusableName", p)
        case .noShell: return L10n.tr("sftp.term.noShell")
        case .cancelled: return L10n.tr("sftp.error.cancelled")
        case .failed(let p): return L10n.tr("sftp.error.failed", p.isEmpty ? path : p)
        case .connection(let line):
            return line.isEmpty ? L10n.tr("sftp.error.connectionLost", context.name) : L10n.tr("sftp.error.connection", host, line)
        }
    }

    /// "3 items in this folder couldn't be read."
    public static func unreadableLines(_ count: Int) -> String {
        L10n.tr("sftp.error.unreadableLines", CopyText.count(count, .item))
    }

    public static func connectionGone(_ name: String) -> String { L10n.tr("sftp.error.connectionGone", name) }

    // MARK: States (FR-028)

    public static let connected = L10n.tr("sftp.state.connected")
    public static let connecting = L10n.tr("sftp.state.connecting")
    /// "Not connected · Connect".
    public static let notConnected = L10n.tr("sftp.state.notConnected") + separator + L10n.tr("sftp.state.connect")
    /// "Disconnected · Reconnect".
    public static let disconnected = L10n.tr("sftp.state.disconnected") + separator + L10n.tr("sftp.state.reconnect")
    public static let connectButton = L10n.tr("sftp.state.connect")
    public static let reconnectButton = L10n.tr("sftp.state.reconnect")

    public static func connectingTo(_ name: String) -> String { L10n.tr("sftp.notice.connecting", name) }
    public static let cancelledNotice = L10n.tr("sftp.notice.cancelled")
    public static let notOnServer = L10n.tr("sftp.notice.notOnServer")
    /// 030 follow-up (FR-112): the pane notice of a refused drop, or nil for a silent refusal.
    public static func dropNotice(_ refusal: RemoteDropRefusal, context: (ConnectionID) -> RemoteErrorContext) -> String? {
        switch refusal {
        case .notConnected(let id): message(.connectionLost, context(id))
        case .copyOnServer: L10n.tr("sftp.drop.copyOnServer")
        case .betweenServers(let operation):
            operation == .move ? L10n.tr("sftp.move.acrossConnections") : L10n.tr("sftp.copy.betweenServers")
        default: nil
        }
    }
    public static func placeholder(_ name: String) -> String { L10n.tr("sftp.placeholder", name) }
    public static func loading(_ path: String) -> String { L10n.tr("sftp.loading", path) }
    public static let quickViewUnavailable = L10n.tr("sftp.quickView.unavailable")

    // MARK: Addresses, titles, header

    /// `user@host:/path` (the header, dialogs); `user@` only when known.
    public static func headerText(_ connection: Connection, path: String, resolvedUser: String? = nil) -> String {
        let user = connection.user ?? resolvedUser
        return (user.map { "\($0)@" } ?? "") + SFTPAddress.hostText(connection.host) + ":" + RemotePath.normalize(path)
    }

    /// The header's tooltip: the address, the port and the connection's name.
    public static func headerTooltip(_ connection: Connection, path: String, resolvedUser: String? = nil) -> String {
        L10n.tr("sftp.header.tooltip", headerText(connection, path: path, resolvedUser: resolvedUser),
                String(connection.port ?? 22), connection.name)
    }

    /// "‹folder› · ‹connection›" (`/` at the root).
    public static func tabTitle(path: String, connection: String) -> String {
        L10n.tr("sftp.tab.title", RemotePath.lastComponent(path), connection)
    }

    public static func tabAccessibilityLabel(path: String, connection: String) -> String {
        L10n.tr("sftp.tab.ax", RemotePath.lastComponent(path), connection)
    }

    public static let connectionsTab = L10n.tr("sftp.tab.connections")
    public static let connectionsTabLabel = L10n.tr("sftp.tab.connectionsAx")
    public static let badge = L10n.tr("sftp.badge")
    public static let badgeLabel = L10n.tr("sftp.badge.ax")
    public static let rightsColumn = L10n.tr("sftp.column.rights")

    // MARK: Connections

    /// Password · saved / Password · ask / Key file / SSH agent.
    public static func signInSummary(_ auth: ConnectionAuth) -> String {
        switch auth {
        case .password(.keychain): L10n.tr("sftp.signIn.passwordSaved")
        case .password(.ask): L10n.tr("sftp.signIn.passwordAsk")
        case .keyFile: L10n.tr("sftp.signIn.key")
        case .agent: L10n.tr("sftp.signIn.agent")
        }
    }

    /// `yyyy-MM-dd HH:mm`, or "Never".
    public static func lastUsed(_ date: Date?, timeZone: TimeZone = .current) -> String {
        guard let date else { return L10n.tr("sftp.lastUsed.never") }
        return DateText.string(date, timeZone: timeZone)
    }

    /// "deploy@prod:2222 · Key file ~/.ssh/id_ed25519 · Start in /var/www · Last used 2026-12-01 14:03" (only
    /// the parts that apply).
    public static func infoLine(_ connection: Connection, timeZone: TimeZone = .current,
                                home: String = NSHomeDirectory()) -> String {
        var parts = [connection.address()]
        var signIn = signInSummary(connection.auth)
        if let key = connection.auth.keyPath { signIn += " " + DisplayHome.abbreviate(key, home: home) }
        parts.append(signIn)
        if let start = connection.startFolder { parts.append(L10n.tr("sftp.info.startIn", start)) }
        if let date = connection.lastUsed { parts.append(L10n.tr("sftp.info.lastUsed", DateText.string(date, timeZone: timeZone))) }
        return parts.joined(separator: separator)
    }

    /// The Connections tab's status: "2 connections, 1 group".
    public static func statusCount(connections: Int, groups: Int) -> String {
        L10n.tr("sftp.status.count", CopyText.count(connections, .connection), CopyText.count(groups, .group))
    }

    public static func groupRowLabel(_ name: String, count: Int) -> String {
        L10n.tr("sftp.ax.groupRow", name, CopyText.count(count, .connection))
    }

    public static func rowLabel(_ connection: Connection, timeZone: TimeZone = .current) -> String {
        L10n.tr("sftp.ax.row", connection.name, connection.address(), signInSummary(connection.auth),
                lastUsed(connection.lastUsed, timeZone: timeZone))
    }

    public static func deleteGroupQuestion(_ name: String, count: Int) -> String {
        count == 0 ? L10n.tr("sftp.deleteGroup.title", name)
            : L10n.tr("sftp.deleteGroup.withConnections", name, CopyText.count(count, .connection))
    }

    public static let empty = L10n.tr("sftp.empty")
    public static let menuSection = L10n.tr("sftp.menu.section")
    public static let menuAll = L10n.tr("sftp.menu.all")
    public static let menuNew = L10n.tr("sftp.menu.new")
    public static let goConnections = L10n.tr("sftp.menu.goConnections")
    /// FR-067: File › Edit Connection… and a server tab's right-click menu.
    public static let menuEdit = L10n.tr("sftp.menu.edit")

    // MARK: Managing connections (US3)

    /// The Address column of a group row: "3 connections".
    public static func groupCount(_ count: Int) -> String { CopyText.count(count, .connection) }

    public static func deleteTitle(_ name: String) -> String { L10n.tr("sftp.delete.title", name) }
    public static func inUseQuestion(_ name: String) -> String { L10n.tr("sftp.delete.inUse", name) }
    public static let disconnectAndDelete = L10n.tr("sftp.delete.disconnectAndDelete")

    /// The delete question's keychain box for the items that exist: one password, one passphrase, or several.
    public static func deleteKeychainBox(_ keys: [SecretKey]) -> String {
        if keys.count == 1, case .passphrase = keys[0] { return L10n.tr("sftp.delete.keychainPassphrase") }
        if keys.count == 1 { return L10n.tr("sftp.delete.keychain") }
        return L10n.tr("sftp.delete.keychainSeveral")
    }

    public static let renameTitle = L10n.tr("sftp.rename.title")
    public static let renameGroupTitle = L10n.tr("sftp.group.rename")
    public static let newGroupTitle = L10n.tr("sftp.group.new")
    public static let defaultGroupName = L10n.tr("sftp.group.defaultName")
    public static let groupLabel = L10n.tr("sftp.rename.group")
    public static let noGroup = L10n.tr("sftp.rename.noGroup")
    public static let duplicateGroupIssue = L10n.tr("sftp.issue.duplicateGroup")

    /// Import from ~/.ssh/config.
    public static let importTitle = L10n.tr("sftp.sheet.import")
    public static let importNone = L10n.tr("sftp.sheet.importNone")
    public static func importFailed(_ alias: String) -> String { L10n.tr("sftp.sheet.importFailed", alias) }
    public static let testButton = L10n.tr("sftp.sheet.test")
    public static let testing = L10n.tr("sftp.sheet.testing")

    // MARK: Sheet and prompts

    public static func issue(_ issue: ConnectionIssue) -> String {
        switch issue {
        case .emptyName: L10n.tr("sftp.issue.emptyName")
        case .duplicateName: L10n.tr("sftp.issue.duplicateName")
        case .emptyHost: L10n.tr("sftp.issue.emptyHost")
        case .invalidHost: L10n.tr("sftp.issue.invalidHost")
        case .invalidPort: L10n.tr("sftp.issue.invalidPort")
        case .invalidUser: L10n.tr("sftp.issue.invalidUser")
        case .emptyKeyPath: L10n.tr("sftp.issue.emptyKeyPath")
        case .invalidStartFolder: L10n.tr("sftp.issue.invalidStartFolder")
        case .invalidTimeout: L10n.tr("sftp.issue.invalidTimeout")
        }
    }

    public static func testOK(home: String) -> String { L10n.tr("sftp.sheet.testOK", home) }

    public static func hostKeyTitle(_ question: HostKeyQuestion) -> String {
        L10n.tr("sftp.hostKey.title", question.hostText)
    }

    public static func hostKeyLine(_ question: HostKeyQuestion) -> String {
        L10n.tr("sftp.hostKey.keyLine", question.keyType, question.fingerprint)
    }

    public static func passwordTitle(user: String?, host: String) -> String {
        L10n.tr("sftp.password.title", (user.map { "\($0)@" } ?? "") + host)
    }

    public static func passphraseTitle(_ path: String, home: String = NSHomeDirectory()) -> String {
        L10n.tr("sftp.passphrase.title", DisplayHome.abbreviate(path, home: home))
    }

    public static func questionTitle(_ host: String) -> String { L10n.tr("sftp.question.title", host) }

    /// FR-072: "The key ‹host› sent doesn't match the one in ‹~ file› (line ‹n›). …"
    public static func hostKeyChangedBody(_ change: HostKeyChange, fallbackHost: String = "",
                                          home: String = NSHomeDirectory()) -> String {
        L10n.tr("sftp.hostKeyChanged.body", change.host.isEmpty ? fallbackHost : change.host,
                DisplayHome.abbreviate(change.file ?? "~/.ssh/known_hosts", home: home),
                change.line.map { L10n.number($0) } ?? "?")
    }

    /// FR-072: "‹name›'s identity has changed".
    public static func hostKeyChangedTitle(_ name: String) -> String { L10n.tr("sftp.hostKeyChanged.title", name) }

    /// FR-072: "Not connected. If the change is expected, remove the old line with ‹command› and connect again."
    public static func hostKeyChangedFix(_ command: String) -> String { L10n.tr("sftp.hostKeyChanged.fix", command) }

    // MARK: VoiceOver

    public static func connectingAnnouncement(_ name: String) -> String { L10n.tr("sftp.ax.connecting", name) }
    public static func connectedAnnouncement(_ name: String) -> String { L10n.tr("sftp.ax.connected", name) }
    public static func disconnectedAnnouncement(_ name: String) -> String { L10n.tr("sftp.ax.disconnected", name) }

    // MARK: Files

    public static func fileSubtitle(name: String, place: String) -> String { L10n.tr("sftp.file.subtitle", name, place) }
    public static func downloading(_ name: String) -> String { L10n.tr("sftp.progress.downloading", name) }
}

extension RemoteText {
    /// 030 FR-030 / T055: the Info panel's facts for a server item, from the listing alone (nothing is read).
    public static func infoSection(_ entry: Entry, connection: Connection?, timeZone: TimeZone = .current) -> PanelSection {
        var rows = [PanelRow(L10n.tr("panel.row.name"), entry.name)]
        let kind: String = switch entry.kind {
        case .folder, .package, .linkToFolder: L10n.tr("panel.kind.folder")
        case .linkToFile: L10n.tr("panel.kind.linkTo", L10n.tr("panel.kind.document").lowercased())
        default: L10n.tr("panel.kind.document")
        }
        rows.append(PanelRow(L10n.tr("panel.row.kind"), kind))
        if let size = entry.size { rows.append(PanelRow(L10n.tr("panel.row.size"), SizeText.string(bytes: size))) }
        if let date = entry.modified {
            rows.append(PanelRow(L10n.tr("panel.row.modified"),
                                 DateText.string(date, precision: entry.modifiedPrecision, timeZone: timeZone)))
        }
        if let rights = entry.remoteRights { rows.append(PanelRow(L10n.tr("sftp.info.rights"), rights)) }
        if let connection, let ref = RemoteURL.ref(of: entry.url) {
            rows.append(PanelRow(L10n.tr("sftp.info.address"), connection.sftpAddress(path: ref.path).url))
            rows.append(PanelRow(L10n.tr("sftp.info.connection"), connection.name))
        }
        return PanelSection(L10n.tr("panel.section.item"), rows)
    }
}

// MARK: - Approved mockups (2026-12-03)

extension RemoteText {
    /// `user@host` (just `host` without a user).
    public static func userAtHost(user: String?, host: String) -> String {
        (user.flatMap { $0.isEmpty ? nil : "\($0)@" } ?? "") + host
    }

    // MARK: Connecting (FR-068)

    public static func connectingHost(_ host: String) -> String { L10n.tr("sftp.connecting.host", host) }

    /// "Signing in as deploy with ~/.ssh/id_ed25519" / "Signing in as deploy".
    public static func signingIn(_ connection: Connection, resolvedUser: String? = nil,
                                 home: String = NSHomeDirectory()) -> String {
        let user = connection.user.flatMap { $0.isEmpty ? nil : $0 } ?? resolvedUser ?? NSUserName()
        if case .keyFile(let path, _) = connection.auth {
            return L10n.tr("sftp.connecting.signingInKey", user, DisplayHome.abbreviate(path, home: home))
        }
        return L10n.tr("sftp.connecting.signingIn", user)
    }

    // MARK: Lost connection (FR-076)

    /// "Connection lost 2 min ago. The list shows what was there.", counted when drawn (no timer).
    public static func lostBar(since: Date, now: Date) -> String {
        let minutes = Int(max(now.timeIntervalSince(since), 0) / 60)
        return minutes < 1 ? L10n.tr("sftp.lost.justNow") : L10n.plural("sftp.lost.minutes", minutes)
    }

    // MARK: Transfers (FR-080–FR-085)

    /// ‹what› of the dialog's title: "3 files", "2 files and 1 folder", "3 files (24.6 MB)".
    public static func transferWhat(files: Int, folders: Int, bytes: Int64?) -> String {
        let phrase = CopyText.phrase(files: files, folders: folders) ?? CopyText.count(0, .item)
        guard folders == 0, let bytes else { return phrase }
        return L10n.tr("sftp.transfer.withSize", phrase, SizeText.string(bytes: bytes))
    }

    /// "Upload 3 files (24.6 MB) to Build server", "Move 1 folder from Build server".
    public static func transferTitle(_ direction: TransferDirection, move: Bool, what: String, connection: String) -> String {
        switch (direction, move) {
        case (.upload, false): L10n.tr("sftp.transfer.upload", what, connection)
        case (.download, false): L10n.tr("sftp.transfer.download", what, connection)
        case (.upload, true): L10n.tr("sftp.transfer.moveUp", what, connection)
        case (.download, true): L10n.tr("sftp.transfer.moveDown", what, connection)
        }
    }

    public static func existsLabel(_ policy: ExistsPolicy) -> String {
        switch policy {
        case .ask: L10n.tr("sftp.transfer.ask")
        case .replace: L10n.tr("sftp.transfer.replace")
        case .replaceIfNewer: L10n.tr("sftp.transfer.replaceIfNewer")
        case .skip: L10n.tr("sftp.transfer.skip")
        }
    }

    /// The dialog's default button.
    public static func transferButton(_ direction: TransferDirection, move: Bool) -> String {
        if move { return L10n.tr("keys.move") }
        return direction == .upload ? L10n.tr("sftp.edit.upload") : L10n.tr("keys.download")
    }

    /// "Uploading to Build server", "Moving from Build server".
    public static func progressTitle(_ direction: TransferDirection, move: Bool, connection: String) -> String {
        switch (direction, move) {
        case (.upload, false): L10n.tr("sftp.progress.uploadingTo", connection)
        case (.download, false): L10n.tr("sftp.progress.downloadingFrom", connection)
        case (.upload, true): L10n.tr("sftp.progress.movingTo", connection)
        case (.download, true): L10n.tr("sftp.progress.movingFrom", connection)
        }
    }

    /// "2 of 3 files · 14.1 MB of 24.6 MB".
    public static func progressCounts(_ progress: TransferProgress) -> String {
        CopyText.filesOf(done: progress.filesDone, total: progress.filesTotal) + separator
            + CopyText.bytesOf(done: progress.bytesDone, total: progress.bytesTotal)
    }

    /// "3.2 MB/s · about 4 s left".
    public static func rateLine(perSecond: Double, secondsLeft: Double) -> String {
        var text = L10n.tr("copy.progress.rate", SizeText.string(bytes: Int64(perSecond)))
        if secondsLeft > 0 { text += separator + L10n.tr("sftp.progress.timeLeft", CopyText.duration(seconds: secondsLeft)) }
        return text
    }

    /// The source pane's line while the transfer runs in the background.
    public static func backgroundNotice(_ direction: TransferDirection, _ progress: TransferProgress) -> String {
        L10n.tr(direction == .upload ? "sftp.progress.bgUpload" : "sftp.progress.bgDownload",
                CopyText.filesOf(done: progress.filesDone, total: progress.filesTotal))
    }

    public static let preparing = L10n.tr("sftp.progress.preparing")
    public static let inBackground = L10n.tr("sftp.progress.background")
    public static let transferBusy = L10n.tr("sftp.transfer.busy")
    public static let keepDates = L10n.tr("sftp.transfer.keepDates")
    public static let keepPermissions = L10n.tr("sftp.transfer.keepPermissions")
    public static let ifExists = L10n.tr("sftp.transfer.ifExists")
    public static let fromLabel = L10n.tr("sftp.transfer.from")
    public static let toLabel = L10n.tr("sftp.transfer.to")

    /// "“config.yaml” already exists on Build server" / "… already exists in ~/Downloads".
    public static func clashTitle(_ name: String, direction: TransferDirection, connection: String, localFolder: String,
                                  home: String = NSHomeDirectory()) -> String {
        direction == .upload ? L10n.tr("sftp.clash.titleServer", name, connection)
            : L10n.tr("sftp.clash.titleLocal", name, DisplayHome.abbreviate(localFolder, home: home))
    }

    /// The two columns' labels: (existing, incoming).
    public static func clashLabels(_ direction: TransferDirection) -> (existing: String, incoming: String) {
        direction == .upload ? (L10n.tr("sftp.clash.onServer"), L10n.tr("sftp.clash.yours"))
            : (L10n.tr("sftp.clash.onMac"), L10n.tr("sftp.clash.onServer"))
    }

    /// "1.34 kB · 2026-12-03 09:41 (newer)"; a folder: "folder".
    public static func clashFacts(isFolder: Bool, size: Int64?, modified: Date?, precision: DatePrecision, newer: Bool,
                                  timeZone: TimeZone = .current) -> String {
        var parts: [String] = []
        if isFolder { parts.append(L10n.tr("copy.prompt.folder")) } else if let size { parts.append(SizeText.string(bytes: size)) }
        if let modified {
            var date = DateText.string(modified, precision: precision, timeZone: timeZone)
            if newer { date += " " + L10n.tr("copy.prompt.newer") }
            parts.append(date)
        }
        return parts.joined(separator: separator)
    }

    /// "Do this for the other 4 conflicts".
    public static func forOthers(_ count: Int) -> String { L10n.plural("sftp.clash.forOthers", count) }
    public static func keepBothNote(_ name: String) -> String { L10n.tr("sftp.clash.keepBothNote", name) }
    public static let keepBoth = L10n.tr("sftp.clash.keepBoth")

    /// A move kept originals (they changed, or their copy couldn't be checked).
    public static func keptOriginals(_ count: Int) -> String { L10n.plural("sftp.summary.keptOriginals", count) }
    public static func appeared(_ name: String) -> String { L10n.tr("sftp.transfer.appeared", name) }
    public static func sizeMismatch(_ name: String) -> String { L10n.tr("sftp.transfer.sizeMismatch", name) }

    /// FR-091: "Opening access.log from Build server".
    public static func opening(_ name: String, connection: String) -> String { L10n.tr("sftp.opening", name, connection) }

    // MARK: Tab menu (FR-079)

    public static let disconnectItem = L10n.tr("sftp.tabMenu.disconnect")
    public static let duplicateTabItem = L10n.tr("sftp.tabMenu.duplicate")
}
