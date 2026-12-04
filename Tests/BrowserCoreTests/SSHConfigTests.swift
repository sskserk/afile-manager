import Foundation
import Testing
@testable import BrowserCore

/// 030 T011: Import's Host aliases and `ssh -G` output, from fixture texts (never the real ~/.ssh).
@Suite struct SSHConfigTests {
    @Test func hostAliasesSkipPatternsAndMatch() {
        let text = """
        # comment
        Host prod stage *.example.com !bad
          HostName 203.0.113.5
          IdentityFile ~/.ssh/id_prod
          IdentityFile ~/.ssh/second
        Host=web	  db  # trailing comment
          User deploy
        Match host foo exec "true"
          IdentityFile ~/.ssh/matched
        Host "quoted name"
        Host ?ingle
        Host PROD
        Host *
          ServerAliveInterval 30
        """
        let hosts = SSHConfigHosts.parse(text: text)
        #expect(hosts.map(\.alias) == ["prod", "stage", "web", "db", "quoted name"])
        #expect(hosts[0].identityFile == "~/.ssh/id_prod")
        #expect(hosts[1].identityFile == "~/.ssh/id_prod")
        #expect(hosts[2].identityFile == nil)
    }

    @Test func crlfAndEquals() {
        let hosts = SSHConfigHosts.parse(text: "Host a\r\n  IdentityFile=/k\r\nHost b\r\n")
        #expect(hosts.map(\.alias) == ["a", "b"])
        #expect(hosts[0].identityFile == "/k")
    }

    @Test func includesGlobsAndCycles() {
        let files = [
            "/h/.ssh/config.d/one": "Host one\nInclude config.d/*\n",
            "/h/.ssh/config.d/two": "Host two\nInclude ~/.ssh/config\n",
        ]
        let main = "Host first\nInclude config.d/*\nHost last\n"
        var includeCalls = 0
        let hosts = SSHConfigHosts.parse(
            text: main, source: "/h/.ssh/config",
            includes: { pattern in
                includeCalls += 1
                if pattern == "config.d/*" { return ["/h/.ssh/config.d/one", "/h/.ssh/config.d/two"] }
                if pattern == "~/.ssh/config" { return ["/h/.ssh/config"] }
                return []
            },
            read: { files[$0] })
        #expect(hosts.map(\.alias) == ["first", "one", "two", "last"])
        #expect(hosts[1].sourceFile == "/h/.ssh/config.d/one")
        #expect(includeCalls >= 2)
    }

    @Test func includeDepthIsBounded() {
        // A file that includes a fresh file each time stops at the depth limit.
        var counter = 0
        let hosts = SSHConfigHosts.parse(
            text: "Include next\n",
            includes: { _ in counter += 1; return ["/f\(counter)"] },
            read: { "Host h\($0.dropFirst(2))\nInclude next\n" })
        #expect(hosts.count == SSHConfigHosts.maxDepth)
    }

    @Test func resolvedConfig() {
        let text = """
        user deploy
        hostname 203.0.113.5
        port 2222
        identityfile ~/.ssh/id_rsa
        identityfile ~/.ssh/id_ed25519
        userknownhostsfile ~/.ssh/known_hosts ~/.ssh/known_hosts2
        proxyjump none
        hashknownhosts yes
        forwardagent no
        """
        let config = SSHResolvedConfig.parse(text, home: "/Users/u")
        #expect(config.user == "deploy")
        #expect(config.hostName == "203.0.113.5")
        #expect(config.port == 2222)
        #expect(config.identityFiles == ["/Users/u/.ssh/id_rsa", "/Users/u/.ssh/id_ed25519"])
        #expect(config.userKnownHostsFiles == ["/Users/u/.ssh/known_hosts", "/Users/u/.ssh/known_hosts2"])
        #expect(config.proxyJump == nil)
        #expect(config.hashKnownHosts)
        #expect(SSHResolvedConfig.parse("proxyjump bastion").proxyJump == "bastion")
    }
}

// MARK: - 030 US3: Import from ~/.ssh/config (T070), on a throwaway home folder

@Suite struct SSHConfigImportTests {
    @Test func loadReadsTheConfigAndItsIncludes() throws {
        let tree = try TempTree()
        let home = tree.root.path(percentEncoded: false).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let homePath = "/" + home
        try tree.folder(".ssh/conf.d")
        try Data("""
        Host first
          IdentityFile ~/.ssh/id_first
        Include conf.d/*.conf ~/other.conf
        Host last
        """.utf8).write(to: tree.root.appending(path: ".ssh/config"))
        try Data("Host b-server\n".utf8).write(to: tree.root.appending(path: ".ssh/conf.d/b.conf"))
        try Data("Host a-server *.wild\n".utf8).write(to: tree.root.appending(path: ".ssh/conf.d/a.conf"))
        try Data("Host other\n".utf8).write(to: tree.root.appending(path: "other.conf"))
        let hosts = SSHConfigHosts.load(home: homePath)
        #expect(hosts.map(\.alias) == ["first", "a-server", "b-server", "other", "last"])
        #expect(hosts[0].identityFile == "~/.ssh/id_first")
        #expect(hosts[1].sourceFile.hasSuffix("/.ssh/conf.d/a.conf"))
    }

    @Test func noConfigMeansNoHosts() throws {
        let tree = try TempTree()
        #expect(SSHConfigHosts.load(home: tree.root.path(percentEncoded: false)).isEmpty)
    }

    @Test func importFillsTheSheetFromTheAliasAndSSHG() {
        let list = ConnectionList(connections: [Connection(name: "web", host: "other.example.com")])
        var draft = ConnectionDraft(startFolder: "/var/www", password: "typed")
        draft.options.useSSHConfig = false
        draft.options.compression = true
        let keyed = SSHConfigHost(alias: "prod", identityFile: "~/.ssh/id_prod", sourceFile: "/Users/u/.ssh/config")
        let resolved = SSHResolvedConfig(hostName: "203.0.113.5", user: "deploy", port: 2222)
        let filled = SSHConfigImport.fill(draft, alias: keyed, resolved: resolved, list: list, home: "/Users/u")
        #expect(filled.name == "prod")
        #expect(filled.host == "prod")
        #expect(filled.user == "deploy")
        #expect(filled.port == "2222")
        #expect(filled.method == .keyFile)
        #expect(filled.keyPath == "/Users/u/.ssh/id_prod")
        #expect(filled.options.useSSHConfig)
        #expect(filled.options.compression)
        #expect(filled.startFolder == "/var/www")
        #expect(filled.password == nil)
        #expect(list.validate(filled).isEmpty)
        // No IdentityFile: the agent; port 22 left empty; a taken name numbered.
        let plain = SSHConfigHost(alias: "web", identityFile: nil, sourceFile: "/Users/u/.ssh/config")
        let agent = SSHConfigImport.fill(ConnectionDraft(), alias: plain,
                                         resolved: SSHResolvedConfig(user: "me", port: 22), list: list, home: "/Users/u")
        #expect(agent.method == .agent)
        #expect(agent.port == "")
        #expect(agent.name == "web (1)")
        #expect(agent.host == "web")
        // Editing the connection that already has the name keeps it.
        var editing = ConnectionDraft(list.connections[0])
        editing = SSHConfigImport.fill(editing, alias: plain, resolved: SSHResolvedConfig(), list: list, home: "/Users/u")
        #expect(editing.name == "web")
        #expect(editing.id == list.connections[0].id)
    }
}
