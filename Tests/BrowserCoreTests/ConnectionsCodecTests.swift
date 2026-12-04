import Foundation
import Testing
@testable import BrowserCore

/// 030 T008: the connections file (spec "Persisted state" 1), on temporary folders only.
@MainActor
@Suite struct ConnectionsCodecTests {
    static let allowedConnectionKeys: Set<String> = [
        "id", "name", "host", "port", "user", "auth", "passwordStorage", "keyPath", "savePassphrase", "startFolder",
        "keepAlive", "compression", "timeoutSeconds", "useSSHConfig", "group", "lastUsed",
    ]

    func sample() -> ConnectionList {
        var list = ConnectionList()
        let work = list.addGroup(named: "Work")
        list.save(Connection(name: "prod", host: "prod.example.com", port: 2222, user: "deploy",
                             auth: .keyFile(path: "/Users/u/.ssh/id_ed25519", savePassphrase: true),
                             startFolder: "/var/www", options: ConnectionOptions(keepAlive: false, compression: true,
                                                                                 timeoutSeconds: 30, useSSHConfig: false),
                             group: work.id, lastUsed: Date(timeIntervalSince1970: 1_764_597_780)))
        list.save(Connection(name: "pw", host: "::1", auth: .password(storage: .ask)))
        list.save(Connection(name: "agent", host: "alias", auth: .agent))
        return list
    }

    @Test func roundTrip() throws {
        let list = sample()
        let decoded = try #require(ConnectionsCodec.decode(ConnectionsCodec.encode(list)))
        #expect(decoded == list)
    }

    @Test func onlyTheSpecKeysAndNeverASecret() throws {
        var draft = ConnectionDraft(name: "secret-test", host: "h.example.com", method: .password)
        draft.password = "hunter2-very-secret"
        draft.passphrase = "passphrase-very-secret"
        var list = sample()
        list.save(draft.connection())
        let data = ConnectionsCodec.encode(list)
        let text = try #require(String(data: data, encoding: .utf8))
        #expect(!text.contains("hunter2"))
        #expect(!text.contains("passphrase-very-secret"))
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(Set(object.keys) == ["version", "groups", "connections"])
        #expect(object["version"] as? Int == 1)
        for item in try #require(object["connections"] as? [[String: Any]]) {
            #expect(Set(item.keys).isSubset(of: Self.allowedConnectionKeys), "\(item.keys)")
        }
        for item in try #require(object["groups"] as? [[String: Any]]) {
            #expect(Set(item.keys) == ["id", "name"])
        }
    }

    @Test func unknownVersionAndCorruptInput() {
        #expect(ConnectionsCodec.decode(Data("{\"version\": 2, \"connections\": []}".utf8)) == nil)
        #expect(ConnectionsCodec.decode(Data("not json".utf8)) == nil)
        #expect(ConnectionsCodec.decode(Data("[1,2]".utf8)) == nil)
        #expect(ConnectionsCodec.decode(Data(count: ConnectionsCodec.maxBytes + 1)) == nil)
        #expect(ConnectionsCodec.decode(Data("{\"version\": 1}".utf8)) == ConnectionList())
    }

    @Test func badEntriesDroppedDuplicatesFixed() throws {
        let id = UUID().uuidString
        let json = """
        {"version": 1, "groups": [{"id": "\(UUID().uuidString)", "name": "G"}, {"id": "bad", "name": "x"}],
         "connections": [
          {"id": "\(id)", "name": "prod", "host": "a", "auth": "agent"},
          {"id": "\(id)", "name": "copy", "host": "b", "auth": "agent"},
          {"id": "\(UUID().uuidString)", "name": "PROD", "host": "c", "auth": "agent", "extra": 1},
          {"id": "\(UUID().uuidString)", "name": "nohost", "host": "", "auth": "agent"},
          {"id": "\(UUID().uuidString)", "name": "badauth", "host": "d", "auth": "telnet"},
          {"id": "\(UUID().uuidString)", "name": "badport", "host": "e", "port": 70000, "auth": "agent"},
          {"id": "\(UUID().uuidString)", "name": "nokey", "host": "f", "auth": "keyFile"},
          {"id": "\(UUID().uuidString)", "name": "lost", "host": "g", "auth": "agent", "group": "\(UUID().uuidString)",
           "timeoutSeconds": 999, "startFolder": "relative"}
         ]}
        """
        let list = try #require(ConnectionsCodec.decode(Data(json.utf8)))
        #expect(list.groups.map(\.name) == ["G"])
        #expect(list.connections.map(\.name) == ["prod", "PROD (1)", "lost"])
        #expect(list.connections[2].group == nil)
        #expect(list.connections[2].options.timeoutSeconds == 15)
        #expect(list.connections[2].startFolder == nil)
    }

    @Test func bookKeepsABadFileAside() throws {
        let tree = try TempTree()
        let folder = tree.root.appending(path: "state", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: ConnectionsBook.fileName)
        try Data("garbage".utf8).write(to: file)
        let book = ConnectionsBook.load(folder: folder)
        #expect(book.list.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        let bad = folder.appending(path: "connections.json.bad")
        #expect(try String(contentsOf: bad, encoding: .utf8) == "garbage")
        // Nothing is written until a change; then the file is new and the .bad stays.
        book.change { $0.save(Connection(name: "a", host: "h")) }
        #expect(book.writeCount == 1)
        #expect(FileManager.default.fileExists(atPath: bad.path))
        let reloaded = ConnectionsBook.load(folder: folder)
        #expect(reloaded.list.connections.map(\.name) == ["a"])
    }

    @Test func overSizeFileIsRefused() throws {
        let tree = try TempTree()
        let file = tree.root.appending(path: ConnectionsBook.fileName)
        try Data(count: ConnectionsCodec.maxBytes + 10).write(to: file)
        let book = ConnectionsBook.load(folder: tree.root)
        #expect(book.list.isEmpty)
        #expect(FileManager.default.fileExists(atPath: tree.root.appending(path: "connections.json.bad").path))
    }

    @Test func permissionsAndObservers() throws {
        let tree = try TempTree()
        let folder = tree.root.appending(path: "AppSupport", directoryHint: .isDirectory)
        let book = ConnectionsBook.load(folder: folder)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
        var told = 0
        book.addObserver { told += 1 }
        book.change { _ in }
        #expect(told == 0 && book.writeCount == 0)
        book.change { $0.save(Connection(name: "a", host: "h")) }
        #expect(told == 1)
        let folderMode = try FileManager.default.attributesOfItem(atPath: folder.path)[.posixPermissions] as? Int
        let fileMode = try FileManager.default.attributesOfItem(
            atPath: folder.appending(path: ConnectionsBook.fileName).path)[.posixPermissions] as? Int
        #expect(folderMode == 0o700)
        #expect(fileMode == 0o600)
    }
}
