import Foundation
import Testing
@testable import BrowserCore

/// 030 T006: server path rules and the internal remote URL.
@Suite struct RemotePathTests {
    @Test func normalizeCollapsesAndStaysUnderRoot() {
        #expect(RemotePath.normalize("/") == "/")
        #expect(RemotePath.normalize("") == "/")
        #expect(RemotePath.normalize("//var///www/") == "/var/www")
        #expect(RemotePath.normalize("/var/./www/../log") == "/var/log")
        #expect(RemotePath.normalize("/../../etc") == "/etc")
        #expect(RemotePath.normalize("/a/b/../../..") == "/")
        #expect(RemotePath.normalize("/my site/a b") == "/my site/a b")
    }

    @Test func parentAndAppending() {
        #expect(RemotePath.parent(of: "/") == nil)
        #expect(RemotePath.parent(of: "/var") == "/")
        #expect(RemotePath.parent(of: "/var/www/site/") == "/var/www")
        #expect(RemotePath.appending("a b.txt", to: "/") == "/a b.txt")
        #expect(RemotePath.appending("x", to: "/srv/") == "/srv/x")
        #expect(RemotePath.lastComponent("/") == "/")
        #expect(RemotePath.lastComponent("/srv/site") == "site")
    }

    @Test func resolveTypedPaths() {
        let home = "/home/deploy"
        #expect(RemotePath.resolve(typed: "/etc", current: "/srv", home: home) == "/etc")
        #expect(RemotePath.resolve(typed: "logs", current: "/srv", home: home) == "/srv/logs")
        #expect(RemotePath.resolve(typed: "..", current: "/srv/site", home: home) == "/srv")
        #expect(RemotePath.resolve(typed: "../../..", current: "/srv", home: home) == "/")
        #expect(RemotePath.resolve(typed: "~", current: "/srv", home: home) == home)
        #expect(RemotePath.resolve(typed: "~/x/y", current: "/srv", home: home) == "/home/deploy/x/y")
        #expect(RemotePath.resolve(typed: "  ", current: "/srv", home: home) == "/srv")
        #expect(RemotePath.isInside("/srv/a", folder: "/srv"))
        #expect(!RemotePath.isInside("/srvx", folder: "/srv"))
        #expect(RemotePath.isInside("/anything", folder: "/"))
    }

    @Test func remoteURLRoundTrips() throws {
        let id = ConnectionID()
        for path in ["/", "/var/www", "/a b/ç é/文件", "/odd?name#x%20", "/x/[y]*.txt"] {
            let ref = RemoteRef(connection: id, path: path)
            let url = RemoteURL.make(ref)
            #expect(url.scheme == "x-afm-sftp")
            #expect(!url.isFileURL)
            #expect(RemoteURL.isRemote(url))
            #expect(RemoteURL.ref(of: url) == ref, "\(path)")
        }
        #expect(RemoteURL.ref(of: URL(filePath: "/tmp")) == nil)
        #expect(!RemoteURL.isRemote(URL(filePath: "/tmp")))
        #expect(RemoteURL.isConnectionsList(RemoteURL.connectionsList))
        #expect(RemoteURL.ref(of: RemoteURL.connectionsList) == nil)
    }
}

/// 030 T006: typed and copied `sftp://` addresses.
@Suite struct SFTPAddressTests {
    @Test func everyForm() throws {
        #expect(try SFTPAddress.parse("sftp://prod.example.com").get() == SFTPAddress(host: "prod.example.com"))
        #expect(try SFTPAddress.parse("sftp://deploy@prod.example.com").get()
            == SFTPAddress(user: "deploy", host: "prod.example.com"))
        #expect(try SFTPAddress.parse("sftp://deploy@prod.example.com:2222/var/log").get()
            == SFTPAddress(user: "deploy", host: "prod.example.com", port: 2222, path: "/var/log"))
        #expect(try SFTPAddress.parse("SFTP://h/").get() == SFTPAddress(host: "h", path: "/"))
        #expect(try SFTPAddress.parse("sftp://h/var/log/").get().path == "/var/log")
        #expect(try SFTPAddress.parse("  sftp://h:22  ").get() == SFTPAddress(host: "h", port: 22))
    }

    @Test func ipv6AndPercentEscapes() throws {
        #expect(try SFTPAddress.parse("sftp://[::1]:2222/tmp").get() == SFTPAddress(host: "::1", port: 2222, path: "/tmp"))
        #expect(try SFTPAddress.parse("sftp://[::1]").get() == SFTPAddress(host: "::1"))
        #expect(try SFTPAddress.parse("sftp://user%40corp@h/my%20site").get()
            == SFTPAddress(user: "user@corp", host: "h", path: "/my site"))
        #expect(SFTPAddress(host: "::1", port: 22).display == "[::1]:/")
        #expect(SFTPAddress(user: "u", host: "::1", port: 2222, path: "/a b").url == "sftp://u@[::1]:2222/a%20b")
    }

    @Test func refusals() {
        #expect(SFTPAddress.parse("sftp://u:secret@h/") == .failure(.refusedPassword))
        #expect(SFTPAddress.parse("sftp://u:@h/") == .failure(.refusedPassword))
        #expect(SFTPAddress.parse("ftp://h") == .failure(.notSFTP))
        #expect(SFTPAddress.parse("/var/log") == .failure(.notSFTP))
        #expect(SFTPAddress.parse("sftp://") == .failure(.noHost))
        #expect(SFTPAddress.parse("sftp:///x") == .failure(.noHost))
        #expect(SFTPAddress.parse("sftp://h:99999") == .failure(.invalidPort))
        #expect(SFTPAddress.parse("sftp://h:abc") == .failure(.invalidPort))
    }

    @Test func displayAndURL() {
        let address = SFTPAddress(user: "deploy", host: "prod.example.com", port: 2222, path: "/srv/my site")
        #expect(address.display == "deploy@prod.example.com:/srv/my site")
        #expect(address.url == "sftp://deploy@prod.example.com:2222/srv/my%20site")
        #expect(SFTPAddress(host: "h").url == "sftp://h/")
        #expect(SFTPAddress(user: "", host: "h").user == nil)
    }
}
