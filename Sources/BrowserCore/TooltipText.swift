import Foundation

// 038: the tooltips' shared wording (spec FR-003). An icon-only control shows what it does and its shortcut (037's
// "Show as Tree ⌃⇧⌘L"); a text control a short sentence beyond its label and its key ("Cancel Esc", "… ↩"). The
// one-off sentences are `tip.*` keys the app reads where it builds each control; the ones that follow a model live
// here.

public enum TooltipText {
    /// Return and Esc, as the tooltips name them.
    public static let returnKey = "↩"
    public static let escapeKey = "Esc"

    /// The key a button's key equivalent names: "↩", "Esc", "⌘N", a bare letter ("S"); nil for none.
    public static func keyName(_ keyEquivalent: String, command: Bool = false, shift: Bool = false,
                               option: Bool = false, control: Bool = false) -> String? {
        let key: String
        switch keyEquivalent {
        case "": return nil
        case "\r", "\u{3}": key = returnKey
        case "\u{1b}": key = escapeKey
        default: key = keyEquivalent.uppercased()
        }
        var text = ""
        if control { text += "⌃" }
        if option { text += "⌥" }
        if shift { text += "⇧" }
        if command { text += "⌘" }
        return text + key
    }

    /// `text`, then its key after a space when it has one.
    public static func with(_ text: String, key: String?) -> String {
        guard let key, !key.isEmpty else { return text }
        return text + " " + key
    }

    // MARK: Pane status bar (030's connection item)

    /// The connection item: what it does when it is a button (Connect, Reconnect ⌘R), else what it shows.
    public static func connection(_ status: ConnectionStatus) -> String {
        switch status.text {
        case RemoteText.connected: L10n.tr("tip.conn.connected")
        case RemoteText.connecting: L10n.tr("tip.conn.connecting")
        case RemoteText.disconnected: with(L10n.tr("tip.conn.reconnect"), key: reconnectKey)
        default: L10n.tr("tip.conn.connect")
        }
    }

    /// Refresh (⌘R) reconnects a lost server tab.
    public static let reconnectKey = "⌘R"

    // MARK: Git (028's branch badge)

    public static func git(_ head: GitHead) -> String {
        switch head {
        case .branch(let name): L10n.tr("tip.git.branch", name)
        case .detached(let hash): L10n.tr("tip.git.commit", hash)
        }
    }

    // MARK: Copy dialog and its conflicts

    /// The If-exists radios of the copy dialog.
    public static func policy(_ policy: ConflictPolicy) -> String {
        switch policy {
        case .skip: L10n.tr("tip.policy.skip")
        case .overwrite: L10n.tr("tip.policy.overwrite")
        case .overwriteSmaller: L10n.tr("tip.policy.overwriteSmaller")
        case .overwriteOlder: L10n.tr("tip.policy.overwriteOlder")
        case .ask: L10n.tr("tip.policy.ask")
        case .rename: L10n.tr("tip.policy.rename")
        }
    }

    /// A conflict prompt's answer and its letter ("Leave the existing item and go on S"); Cancel is "Cancel Esc".
    public static func conflict(_ answer: ConflictAnswer) -> String {
        let text: String = switch answer {
        case .skip: L10n.tr("tip.conflict.skip")
        case .skipAll: L10n.tr("tip.conflict.skipAll")
        case .rename: L10n.tr("tip.conflict.rename")
        case .renameAll: L10n.tr("tip.conflict.renameAll")
        case .overwrite: L10n.tr("tip.conflict.overwrite")
        case .overwriteAll: L10n.tr("tip.conflict.overwriteAll")
        case .overwriteAllSmaller: L10n.tr("tip.conflict.overwriteAllSmaller")
        case .overwriteAllOlder: L10n.tr("tip.conflict.overwriteAllOlder")
        case .cancel: answer.label
        }
        return with(text, key: answer.letter ?? escapeKey)
    }

    /// The delete sheet's ↩ button for its route.
    public static func delete(_ route: DeleteRoute) -> String {
        with(L10n.tr(route == .trash ? "tip.delete.trash" : "tip.delete.permanent"), key: returnKey)
    }

    // MARK: Permissions

    /// One rwx box: its row and column and the bit it sets ("Group Write (020)").
    public static func permissionBox(who: Int, what: Int) -> String {
        let whoKeys = ["srv.perm.ownerRow", "srv.perm.group", "srv.perm.others"]
        let whatKeys = ["srv.perm.read", "srv.perm.write", "srv.perm.execute"]
        guard whoKeys.indices.contains(who), whatKeys.indices.contains(what) else { return "" }
        let bit = (4 >> what) << (3 * (2 - who))
        let octal = String(bit, radix: 8)
        return L10n.tr(whoKeys[who]) + " " + L10n.tr(whatKeys[what]) + " (" + String(repeating: "0", count: max(0, 3 - octal.count)) + octal + ")"
    }
}

extension FunctionKeyCell {
    /// 038: the key's tooltip: why it is dimmed (035's note), what it does and its key ("Copy the selected items to the
    /// other pane F5"), or that the slot has nothing here.
    public var tooltip: String {
        if let note { return note }
        guard let action else { return L10n.tr("tip.key.empty", keyText) }
        if isPlaceholder { return TooltipText.with(L10n.tr("tip.key.notHere", label), key: keyText) }
        return TooltipText.with(description(action), key: keyText)
    }

    private func description(_ action: FunctionKeyAction) -> String {
        // `builtHere` is set on server tabs only.
        let onServer = builtHere != nil
        switch action {
        case .rename: return L10n.tr("tip.key.rename")
        case .view: return L10n.tr("tip.key.view")
        case .edit: return L10n.tr("tip.key.edit")
        case .copy:
            if labelOverride == L10n.tr("keys.download") { return L10n.tr("tip.key.download") }
            if labelOverride == L10n.tr("keys.upload") { return L10n.tr("tip.key.upload") }
            return L10n.tr("tip.key.copy")
        case .move: return L10n.tr("tip.key.move")
        case .newFolder: return L10n.tr("tip.key.newFolder")
        case .newFile: return L10n.tr("tip.key.newFile")
        case .delete: return L10n.tr(onServer ? "tip.key.deleteServer" : "tip.key.delete")
        case .deletePermanently: return L10n.tr(onServer ? "tip.key.deleteServer" : "tip.key.deletePermanently")
        case .openTerminal: return L10n.tr("tip.key.terminal")
        case .wrap: return L10n.tr("tip.key.wrap")
        case .unwrap: return L10n.tr("tip.key.unwrap")
        case .quit: return L10n.tr("tip.key.quit")
        case .hex: return L10n.tr("tip.key.hex")
        case .text: return L10n.tr("tip.key.text")
        case .media: return L10n.tr("tip.key.media")
        case .search: return L10n.tr("tip.key.search")
        case .save: return L10n.tr("tip.key.save")
        case .switchToEditor: return L10n.tr("tip.key.toEditor")
        case .switchToViewer: return L10n.tr("tip.key.toViewer")
        case .connectionEdit: return L10n.tr("tip.key.connectionEdit")
        case .connectionDuplicate: return L10n.tr("tip.key.connectionDuplicate")
        case .connectionRename: return L10n.tr("tip.key.connectionRename")
        case .connectionNewGroup: return L10n.tr("tip.key.connectionNewGroup")
        case .connectionDelete: return L10n.tr("tip.key.connectionDelete")
        case .connectionNew: return L10n.tr("tip.key.connectionNew")
        case .duplicateOnServer: return L10n.tr("tip.key.duplicateOnServer")
        case .networkInfo: return L10n.tr("tip.key.networkInfo")
        case .networkEdit: return L10n.tr("tip.key.networkEdit")
        case .networkDuplicate: return L10n.tr("tip.key.networkDuplicate")
        case .networkRename: return L10n.tr("tip.key.networkRename")
        case .networkAdd: return L10n.tr("tip.key.networkAdd")
        case .networkRemove: return L10n.tr("tip.key.networkRemove")
        }
    }
}
