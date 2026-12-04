import Foundation
import Testing
@testable import BrowserCore

/// 030 T010: quoting for `sftp`'s argument splitter and batch scripts (research R6).
@Suite struct SFTPBatchTests {
    /// A reference splitter following `sftp`'s `makeargv` rules for unquoted text, as checked against a real
    /// server (SFTPServerListingTests.oddNames): whitespace separates, and `\x` is a literal `x` (a glob character
    /// keeps its `\` for the server-side glob, which then reads it as a literal, so it is unescaped here too).
    static func split(_ line: String) -> [String] {
        var args: [String] = []
        var current = ""
        var inArg = false
        let characters = Array(line)
        var index = 0
        while index < characters.count {
            let c = characters[index]
            if c == "\\", index + 1 < characters.count {
                current.append(characters[index + 1])
                inArg = true
                index += 2
                continue
            }
            if c == " " || c == "\t" {
                if inArg { args.append(current) }
                current = ""
                inArg = false
            } else {
                current.append(c)
                inArg = true
            }
            index += 1
        }
        if inArg { args.append(current) }
        return args
    }

    @Test(arguments: [
        "/srv/my site/a b.txt", "/a \"b\" *[c]?.txt", "/x/$HOME#not-a-comment", "/x/-rf", "/tab\there",
        "/back\\slash", "/it's", "/café/NFD-cafe\u{301}", String(repeating: "/long", count: 200),
    ])
    func quotedPathsRoundTrip(_ path: String) throws {
        let quoted = try SFTPQuote.path(path)
        #expect(!quoted.contains("\""+"\"") || path.contains("\""))
        #expect(Self.split("get -p " + quoted + " " + quoted) == ["get", "-p", path, path])
    }

    @Test func globCharactersAreEscaped() throws {
        #expect(try SFTPQuote.path("/a*b?c[d]") == "/a\\*b\\?c\\[d\\]")
        #expect(try SFTPQuote.path("/x\"y z") == "/x\\\"y\\ z")
        #expect(try SFTPQuote.path("/plain/a_b-c.d/é") == "/plain/a_b-c.d/é")
    }

    @Test func unusablePathsAreRefused() {
        for bad in ["/a\nb", "/a\rb", "/a\0b", "/a\u{FFFD}b"] {
            #expect(throws: SFTPQuoteError.unusable(bad)) { try SFTPQuote.path(bad) }
        }
        #expect(throws: SFTPQuoteError.self) { try SFTPBatch.script([.cd("/ok"), .rm("/bad\nname")]) }
    }

    @Test func scriptLines() throws {
        let script = try SFTPBatch.script([
            .cd("/srv/site"), .ls(nil), .pwd, .lsItem("/a b"), .mkdir("/srv/site/assets", ignoreExisting: true),
            .mkdir("/n", ignoreExisting: false), .put("/Users/u/a.css", "/srv/.a.css.afm-7Qx2"),
            .rename("/srv/.a.css.afm-7Qx2", "/srv/a.css", replace: false), .rename("/a", "/b", replace: true),
            .get("/srv/x", "/tmp/x"), .link("/t", "/r"), .rm("/t"), .rmdir("/d"), .version,
            .ignoringErrors(.cd("start")),
        ])
        #expect(script == """
        cd /srv/site
        ls -lnaf
        pwd
        ls -lna /a\\ b
        -mkdir /srv/site/assets
        mkdir /n
        put -p /Users/u/a.css /srv/.a.css.afm-7Qx2
        rename -l /srv/.a.css.afm-7Qx2 /srv/a.css
        rename /a /b
        get -p /srv/x /tmp/x
        ln /t /r
        rm /t
        rmdir /d
        version
        -cd start

        """)
    }

    @Test func sectionsSplitOnEchoes() {
        let output = """
        Connected to prod.
        sftp> pwd
        Remote working directory: /home/deploy
        sftp> -cd "/srv"
        sftp> ls -lnaf
        drwxr-xr-x    ? 0 0 4096 Dec  1 14:03 a
        -rw-r--r--    ? 0 0 1 Dec  1 14:03 sftp> tricky
        """
        let sections = SFTPBatch.sections(output)
        #expect(sections.map(\.command) == ["pwd", "cd \"/srv\"", "ls -lnaf"])
        #expect(sections[0].lines == ["Remote working directory: /home/deploy"])
        #expect(sections[1].lines.isEmpty)
        #expect(sections[2].lines.count == 2)
    }
}
