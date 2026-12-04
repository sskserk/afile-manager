import Foundation
import Testing
@testable import BrowserCore

/// 030 T007: the saved connections' rules.
@Suite struct ConnectionListTests {
    func conn(_ name: String, host: String = "prod.example.com", port: Int? = nil, user: String? = "deploy",
              auth: ConnectionAuth = .agent, group: GroupID? = nil, lastUsed: Date? = nil) -> Connection {
        Connection(name: name, host: host, port: port, user: user, auth: auth, group: group, lastUsed: lastUsed)
    }

    @Test func validationCoversEveryIssue() {
        let list = ConnectionList(connections: [conn("prod")])
        func issues(_ change: (inout ConnectionDraft) -> Void) -> [ConnectionIssue] {
            var draft = ConnectionDraft(name: "new", host: "h.example.com")
            change(&draft)
            return list.validate(draft)
        }
        #expect(issues { _ in } == [])
        #expect(issues { $0.name = "  " } == [.emptyName])
        #expect(issues { $0.name = String(repeating: "x", count: 101) } == [.emptyName])
        #expect(issues { $0.name = "a\nb" } == [.emptyName])
        #expect(issues { $0.name = "PROD" } == [.duplicateName])
        #expect(issues { $0.name = " Prod " } == [.duplicateName])
        #expect(issues { $0.host = "" } == [.emptyHost])
        #expect(issues { $0.host = "a b" } == [.invalidHost])
        #expect(issues { $0.host = "a/b" } == [.invalidHost])
        #expect(issues { $0.host = "-oProxyCommand=x" } == [.invalidHost])
        #expect(issues { $0.host = "::1" } == [])
        #expect(issues { $0.port = "0" } == [.invalidPort])
        #expect(issues { $0.port = "65536" } == [.invalidPort])
        #expect(issues { $0.port = "22a" } == [.invalidPort])
        #expect(issues { $0.port = "2222" } == [])
        #expect(issues { $0.user = "a b" } == [.invalidUser])
        #expect(issues { $0.user = "a@b" } == [.invalidUser])
        #expect(issues { $0.method = .keyFile } == [.emptyKeyPath])
        #expect(issues { $0.method = .keyFile; $0.keyPath = "~/.ssh/id_ed25519" } == [])
        #expect(issues { $0.startFolder = "var/www" } == [.invalidStartFolder])
        #expect(issues { $0.startFolder = "~/site" } == [])
        #expect(issues { $0.startFolder = "/var/www" } == [])
        #expect(issues { $0.options.timeoutSeconds = 4 } == [.invalidTimeout])
        #expect(issues { $0.options.timeoutSeconds = 121 } == [.invalidTimeout])
        // Editing keeps its own name.
        var edit = ConnectionDraft(list.connections[0])
        edit.name = "Prod"
        #expect(list.validate(edit) == [])
    }

    @Test func draftBecomesConnection() {
        var draft = ConnectionDraft(name: " prod ", host: "h", port: "2222", user: "", method: .keyFile,
                                    keyPath: "~/.ssh/id_ed25519", savePassphrase: true, startFolder: "")
        draft.password = "secret"
        let c = draft.connection(home: "/Users/u")
        #expect(c.name == "prod")
        #expect(c.port == 2222)
        #expect(c.user == nil)
        #expect(c.auth == .keyFile(path: "/Users/u/.ssh/id_ed25519", savePassphrase: true))
        #expect(c.startFolder == nil)
        #expect(ConnectionDraft(c).keyPath == "/Users/u/.ssh/id_ed25519")
    }

    @Test func addressAndSignIn() {
        #expect(conn("a").address() == "deploy@prod.example.com")
        #expect(conn("a", port: 22).address() == "deploy@prod.example.com")
        #expect(conn("a", port: 2222).address() == "deploy@prod.example.com:2222")
        #expect(conn("a", host: "::1", user: nil).address() == "[::1]")
        #expect(conn("a", user: nil).address(resolvedUser: "me") == "me@prod.example.com")
    }

    @Test func duplicateNumbersAndDropsLastUsed() throws {
        var list = ConnectionList(connections: [conn("prod", lastUsed: Date())])
        let firstCopy = list.duplicate(list.connections[0].id)
        let first = try #require(firstCopy)
        #expect(first.name == "prod (1)")
        #expect(first.lastUsed == nil)
        #expect(first.id != list.connections[0].id)
        #expect(first.host == "prod.example.com")
        let secondCopy = list.duplicate(list.connections[0].id)
        let second = try #require(secondCopy)
        #expect(second.name == "prod (2)")
        let thirdCopy = list.duplicate(first.id)
        let third = try #require(thirdCopy)
        #expect(third.name == "prod (3)")
    }

    @Test func renameAndMoveBetweenGroups() {
        var list = ConnectionList(connections: [conn("prod"), conn("stage")])
        let work = list.addGroup(named: "Work")
        let id = list.connections[0].id
        let r1 = list.rename(id, to: "live", group: work.id)
        #expect(r1)
        #expect(list.connection(id)?.name == "live")
        #expect(list.connection(id)?.group == work.id)
        let r2 = list.rename(id, to: "STAGE", group: nil)
        #expect(!r2)
        let r3 = list.rename(id, to: "  ", group: nil)
        #expect(!r3)
        let r4 = list.rename(id, to: "live", group: nil)
        #expect(r4)
        #expect(list.connection(id)?.group == nil)
        // A group that doesn't exist is none.
        let r5 = list.rename(id, to: "live", group: GroupID())
        #expect(r5)
        #expect(list.connection(id)?.group == nil)
        let numbered = list.addGroup(named: "work")
        #expect(numbered.name == "work (1)")
    }

    @Test func groupDeleteReturnsItsConnections() {
        var list = ConnectionList()
        let work = list.addGroup(named: "Work")
        list.save(conn("a", group: work.id))
        list.save(conn("b", group: work.id))
        list.save(conn("c"))
        let removed = list.deleteGroup(work.id)
        #expect(removed.map(\.name) == ["a", "b"])
        #expect(list.connections.map(\.name) == ["c"])
        #expect(list.groups.isEmpty)
        let deleted = list.delete(list.connections[0].id)
        #expect(deleted?.name == "c")
        #expect(list.isEmpty)
    }

    @Test func touchClearAndRecent() {
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        var list = ConnectionList()
        for (index, name) in ["a", "b", "c", "d", "e", "f", "g"].enumerated() {
            list.save(conn(name, lastUsed: index == 6 ? nil : base.addingTimeInterval(Double(index))))
        }
        #expect(list.recent().map(\.name) == ["f", "e", "d", "c", "b"])
        #expect(list.recent(limit: 2).map(\.name) == ["f", "e"])
        let g = list.connections[6].id
        list.touch(g, at: base.addingTimeInterval(100))
        #expect(list.recent().first?.name == "g")
        list.clearLastUsed()
        #expect(list.recent().isEmpty)
        #expect(list.connections.allSatisfy { $0.lastUsed == nil })
    }

    @Test func lookupsByAddressAndName() {
        let list = ConnectionList(connections: [
            conn("prod", host: "Prod.Example.com", port: nil, user: "deploy"),
            conn("alt", host: "prod.example.com", port: 2222, user: "root"),
        ])
        #expect(list.matching(address: SFTPAddress(host: "prod.example.com"))?.name == "prod")
        #expect(list.matching(address: SFTPAddress(host: "prod.example.com", port: 22))?.name == "prod")
        #expect(list.matching(address: SFTPAddress(user: "deploy", host: "prod.example.com"))?.name == "prod")
        #expect(list.matching(address: SFTPAddress(user: "nobody", host: "prod.example.com")) == nil)
        #expect(list.matching(address: SFTPAddress(host: "prod.example.com", port: 2222))?.name == "alt")
        #expect(list.matching(address: SFTPAddress(host: "other.example.com")) == nil)
        #expect(list.connection(named: "PROD")?.name == "prod")
        #expect(list.connection(named: " alt ")?.name == "alt")
        #expect(list.connection(named: "x") == nil)
    }

    @Test func keyPathUsers() {
        let key = ConnectionAuth.keyFile(path: "/k", savePassphrase: true)
        let list = ConnectionList(connections: [conn("a", auth: key), conn("b", auth: key), conn("c")])
        #expect(list.keyPathUsers("/k") == 2)
        #expect(list.keyPathUsers("/other") == 0)
        #expect(conn("x", auth: key).keychainKeys() == [.passphrase(keyPath: "/k")])
        #expect(conn("x", port: 2222, auth: .password(storage: .keychain)).keychainKeys()
            == [.password(host: "prod.example.com", user: "deploy", port: 2222)])
        #expect(conn("x").keychainKeys().isEmpty)
        #expect(SecretKey.passphrase(keyPath: "/Users/u/.ssh/id").label(home: "/Users/u") == "SSH key passphrase: ~/.ssh/id")
        #expect(SecretKey.password(host: "h", user: "u", port: 22).label() == "u@h")
    }
}
