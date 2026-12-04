import Foundation
import Testing
@testable import BrowserCore

/// 030 T064: the Connections tab as data (rows, groups and `..`, sorting, the cursor kept by identity, the keys of
/// FR-023, the info line), plus the keychain rules of US3-6/US3-7 and FR-018.
@Suite struct ConnectionsBrowserTests {
    static let work = ConnectionGroup(name: "Work")
    static let home = ConnectionGroup(name: "Home")

    func conn(_ name: String, host: String = "prod.example.com", port: Int? = nil, user: String? = "deploy",
              auth: ConnectionAuth = .agent, group: GroupID? = nil, lastUsed: TimeInterval? = nil) -> Connection {
        Connection(name: name, host: host, port: port, user: user, auth: auth, group: group,
                   lastUsed: lastUsed.map { Date(timeIntervalSince1970: $0) })
    }

    func sample() -> ConnectionList {
        ConnectionList(groups: [Self.work, Self.home], connections: [
            conn("zeta", lastUsed: 100),
            conn("alpha"),
            conn("Beta", lastUsed: 300),
            conn("db", group: Self.work.id, lastUsed: 200),
            conn("app", group: Self.work.id),
        ])
    }

    func names(_ browser: ConnectionsBrowser) -> [String] { browser.rows.map(\.name) }

    @Test func groupsFirstThenConnectionsByName() {
        var browser = ConnectionsBrowser()
        browser.show(sample())
        #expect(names(browser) == ["Home", "Work", "alpha", "Beta", "zeta"])
        #expect(browser.rows[1] == .group(Self.work, count: 2))
        #expect(browser.rows[0] == .group(Self.home, count: 0))
        #expect(browser.cursor == 0)
    }

    @Test func insideAGroupUpComesFirst() {
        let list = sample()
        var browser = ConnectionsBrowser()
        browser.show(list)
        browser.moveCursor(to: 1)
        #expect(browser.action(for: .open) == .enterGroup(Self.work.id))
        browser.enter(Self.work.id, list: list)
        #expect(names(browser) == ["..", "app", "db"])
        #expect(browser.rows[0] == .up(Self.work))
        #expect(browser.cursor == 0)
        #expect(browser.rows[0].searchName == nil)
        #expect(browser.action(for: .open) == .leaveGroup)
        #expect(browser.infoLine() == "Work")
        browser.leave(list: list)
        #expect(browser.group == nil)
        // Back on the group that was left.
        #expect(browser.cursorRow?.id == .group(Self.work.id))
    }

    @Test func sortByLastUsedKeepsGroupsFirstAndNeverLast() {
        let list = sample()
        var browser = ConnectionsBrowser()
        browser.show(list)
        browser.moveCursor(to: 4) // zeta
        browser.setSort(.lastUsed, list: list)
        #expect(names(browser) == ["Home", "Work", "Beta", "zeta", "alpha"])
        #expect(browser.cursorRow?.name == "zeta")
        browser.setSort(.name, list: list)
        #expect(browser.cursorRow?.name == "zeta")
    }

    @Test func cursorStaysOnTheSameConnectionWhenTheListChanges() {
        var list = sample()
        var browser = ConnectionsBrowser()
        browser.show(list)
        let beta = list.connections[2]
        let found = browser.select(.connection(beta.id))
        #expect(found)
        list.rename(beta.id, to: "omega", group: nil)
        browser.show(list)
        #expect(browser.cursorRow?.connection?.id == beta.id)
        #expect(names(browser) == ["Home", "Work", "alpha", "omega", "zeta"])
        // Gone: the cursor stays at the same place.
        let index = browser.cursor
        list.delete(beta.id)
        browser.show(list)
        #expect(browser.cursor == min(index, browser.rows.count - 1))
        // A shown group that was deleted: back to the top.
        browser.enter(Self.work.id, list: list)
        list.deleteGroup(Self.work.id)
        browser.show(list)
        #expect(browser.group == nil)
        #expect(!names(browser).contains(".."))
    }

    @Test func emptyListHasNoRowsAndOnlyNewAndGroupKeys() {
        var browser = ConnectionsBrowser()
        browser.show(ConnectionList())
        #expect(browser.rows.isEmpty)
        #expect(browser.cursorRow == nil)
        #expect(browser.availableKeys == [.new, .newGroup, .reload, .close])
        #expect(browser.infoLine() == "")
    }

    /// The key → action table of FR-023 for each kind of row.
    @Test func keysActOnTheCursorRow() {
        let list = sample()
        var browser = ConnectionsBrowser()
        browser.show(list)
        let alpha = list.connections[1]
        browser.select(.connection(alpha.id))
        #expect(browser.action(for: .open) == .connect(alpha.id, newTab: false))
        #expect(browser.action(for: .openInNewTab) == .connect(alpha.id, newTab: true))
        #expect(browser.action(for: .edit) == .edit(alpha.id))
        #expect(browser.action(for: .new) == .new(group: nil))
        #expect(browser.action(for: .duplicate) == .duplicate(alpha.id))
        #expect(browser.action(for: .rename) == .rename(alpha.id))
        #expect(browser.action(for: .newGroup) == .newGroup)
        #expect(browser.action(for: .delete) == .delete(alpha.id))
        #expect(browser.action(for: .reload) == .reload)
        #expect(browser.action(for: .close) == .close)
        #expect(browser.availableKeys == Set(ConnectionsKey.allCases))

        browser.select(.group(Self.work.id))
        #expect(browser.action(for: .open) == .enterGroup(Self.work.id))
        #expect(browser.action(for: .openInNewTab) == .enterGroup(Self.work.id))
        #expect(browser.action(for: .edit) == .renameGroup(Self.work.id))
        #expect(browser.action(for: .rename) == .renameGroup(Self.work.id))
        #expect(browser.action(for: .duplicate) == nil)
        #expect(browser.action(for: .delete) == .deleteGroup(Self.work.id))

        browser.enter(Self.work.id, list: list)
        #expect(browser.action(for: .new) == .new(group: Self.work.id))
        #expect(browser.action(for: .edit) == nil)
        #expect(browser.action(for: .duplicate) == nil)
        #expect(browser.action(for: .rename) == nil)
        #expect(browser.action(for: .delete) == nil)
        #expect(!browser.availableKeys.contains(.edit))
    }

    @Test func keyPressesMapToKeys() {
        func key(_ code: UInt16, _ mods: KeyModifiers = []) -> ConnectionsKey? {
            ConnectionsKey.from(KeyPress(keyCode: code, characters: "", modifiers: mods))
        }
        #expect(key(36) == .open)
        #expect(key(76) == .open)
        #expect(key(36, [.command]) == .openInNewTab)
        #expect(key(36, [.option]) == nil)
        #expect(key(118) == .edit)
        #expect(key(118, [.shift]) == .new)
        #expect(key(118, [.option]) == nil)
        #expect(key(96) == .duplicate)
        #expect(key(97) == .rename)
        #expect(key(97, [.shift]) == .rename)
        #expect(key(98) == .newGroup)
        #expect(key(98, [.option]) == nil) // ⌥F7 is Find File's
        #expect(key(100) == .delete)
        #expect(key(100, [.shift]) == .delete)
        #expect(key(15, [.command]) == .reload)
        #expect(key(13, [.command]) == .close)
        #expect(key(15) == nil) // a plain R is quick search's or the command line's
        #expect(key(126) == nil)
    }

    @Test func infoLineSumsUpTheCursorRow() {
        let list = sample()
        var browser = ConnectionsBrowser()
        browser.show(list)
        #expect(browser.infoLine() == "0 connections")
        browser.moveCursor(to: 1)
        #expect(browser.infoLine() == "2 connections")
        let keyed = Connection(name: "deploy", host: "prod.example.com", port: 2222, user: "deploy",
                               auth: .keyFile(path: "/Users/u/.ssh/id_ed25519", savePassphrase: false),
                               startFolder: "/var/www")
        var withKey = list
        withKey.save(keyed)
        browser.show(withKey)
        browser.select(.connection(keyed.id))
        #expect(browser.infoLine(timeZone: TimeZone(identifier: "UTC")!, home: "/Users/u")
            == "deploy@prod.example.com:2222 · Key file ~/.ssh/id_ed25519 · Start in /var/www")
    }

    // MARK: Keychain (US3-6, US3-7, FR-018)

    @Test func removableSecretsSkipKeysOthersStillUse() {
        let sharedKey = ConnectionAuth.keyFile(path: "/k/shared", savePassphrase: true)
        let a = conn("a", auth: sharedKey)
        let b = conn("b", auth: sharedKey)
        let c = conn("c", auth: .keyFile(path: "/k/own", savePassphrase: true))
        let p = conn("p", host: "h.example.com", auth: .password(storage: .keychain))
        let q = conn("q", host: "h.example.com", auth: .password(storage: .keychain))
        let r = conn("r", host: "other.example.com", port: 2222, user: nil, auth: .password(storage: .keychain))
        let list = ConnectionList(connections: [a, b, c, p, q, r, conn("agent")])
        #expect(list.removableSecrets(deleting: [a.id]) == [])
        #expect(list.removableSecrets(deleting: [a.id, b.id]) == [.passphrase(keyPath: "/k/shared")])
        #expect(list.removableSecrets(deleting: [c.id]) == [.passphrase(keyPath: "/k/own")])
        #expect(list.removableSecrets(deleting: [p.id]) == [])
        #expect(list.removableSecrets(deleting: [p.id, q.id]) == [.password(host: "h.example.com", user: "deploy", port: 22)])
        #expect(list.removableSecrets(deleting: [r.id]) == [.password(host: "other.example.com", user: "", port: 2222)])
        #expect(list.removableSecrets(deleting: [list.connections[6].id]) == [])
    }

    @Test func savingMovesAPasswordWhenHostUserOrPortChange() {
        let old = conn("p", host: "old.example.com", auth: .password(storage: .keychain))
        var moved = old
        moved.host = "new.example.com"
        moved.port = 2222
        let oldKey = SecretKey.password(host: "old.example.com", user: "deploy", port: 22)
        let newKey = SecretKey.password(host: "new.example.com", user: "deploy", port: 2222)
        #expect(SecretMove.plan(old: old, new: moved, typedPassword: false, others: [old])
            == [.copy(from: oldKey, to: newKey), .delete(oldKey)])
        // A typed password replaces it: nothing is copied, the old item still goes.
        #expect(SecretMove.plan(old: old, new: moved, typedPassword: true, others: [old]) == [.delete(oldKey)])
        // Another connection still uses the old item: it stays.
        let twin = conn("twin", host: "old.example.com", auth: .password(storage: .keychain))
        #expect(SecretMove.plan(old: old, new: moved, typedPassword: false, others: [old, twin])
            == [.copy(from: oldKey, to: newKey)])
        // Name only: nothing.
        var renamed = old
        renamed.name = "q"
        #expect(SecretMove.plan(old: old, new: renamed, typedPassword: false, others: [old]) == [])
        // "Ask every time" removes it; a key file or the agent leave it; a new connection has nothing to move.
        var ask = old
        ask.auth = .password(storage: .ask)
        #expect(SecretMove.plan(old: old, new: ask, typedPassword: false, others: [old]) == [.delete(oldKey)])
        #expect(SecretMove.plan(old: old, new: ask, typedPassword: false, others: [old, twin]) == [])
        var agent = old
        agent.auth = .agent
        #expect(SecretMove.plan(old: old, new: agent, typedPassword: false, others: [old]) == [])
        #expect(SecretMove.plan(old: nil, new: moved, typedPassword: true, others: []) == [])
    }

    @MainActor
    @Test func applyingTheStepsMovesTheItem() throws {
        let store = InMemorySecretStore()
        let oldKey = SecretKey.password(host: "old.example.com", user: "deploy", port: 22)
        let newKey = SecretKey.password(host: "new.example.com", user: "deploy", port: 22)
        try store.write(Data("secret".utf8), for: oldKey)
        #expect(store.contains(oldKey) && !store.contains(newKey))
        store.apply([.copy(from: oldKey, to: newKey), .delete(oldKey)])
        #expect(store.items == [newKey: Data("secret".utf8)])
        // Nothing to copy: the new key stays empty.
        store.apply([.copy(from: oldKey, to: SecretKey.passphrase(keyPath: "/k"))])
        #expect(store.items.count == 1)
    }

    @Test func groupNamesAreNumberedAndChecked() {
        var list = ConnectionList()
        #expect(list.uniqueGroupName(for: "New group") == "New group")
        let first = list.addGroup(named: "New group")
        #expect(list.uniqueGroupName(for: "New group") == "New group (1)")
        #expect(!list.isGroupNameFree("new GROUP", for: nil))
        #expect(list.isGroupNameFree("new group", for: first.id))
        list.save(conn("prod"))
        #expect(!list.isConnectionNameFree("PROD", for: nil))
        #expect(list.isConnectionNameFree("PROD", for: list.connections[0].id))
    }
}
