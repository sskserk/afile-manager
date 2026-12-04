import Foundation
import Testing
@testable import BrowserCore

/// 030 US2 (T057): the transfer plan, its questions, temporary names, scripts and the local landing. No network:
/// server listings are text, destinations are dictionaries or temporary folders.
@Suite struct RemoteTransferTests {
    let day = Date(timeIntervalSince1970: 1_764_000_000)

    func file(_ relative: [String], size: Int64 = 10, modified: Date? = nil, precision: DatePrecision = .exact) -> WalkedItem {
        WalkedItem(source: "/src/" + relative.joined(separator: "/"), relative: relative, isFolder: false, size: size,
                   modified: modified ?? day, precision: precision, mode: 0o640)
    }

    func folder(_ relative: [String]) -> WalkedItem {
        WalkedItem(source: "/src/" + relative.joined(separator: "/"), relative: relative, isFolder: true, size: nil,
                   modified: day, mode: 0o750)
    }

    func planner(_ items: [WalkedItem], existing: [String: ExistingFacts] = [:], exists: ExistsPolicy = .ask,
                 direction: TransferDirection = .upload) -> TransferPlanner {
        TransferPlanner(direction: direction, items: items, destination: "/srv", options: TransferOptions(exists: exists),
                        calendar: Calendar(identifier: .gregorian), existing: { existing[$0] })
    }

    // MARK: Where the cursor lands (FR-041; 030 follow-up, full SFTP test coverage)

    /// The first selected item's name at the destination, never a file inside a selected folder (it was the first
    /// planned file: `deep.txt` of `dir/inner/`, not in the destination's list, so the cursor stayed on `..`).
    @Test func landedNameIsTheFirstSelectedItem() {
        let items = [folder(["dir"]), folder(["dir", "inner"]), file(["dir", "inner", "deep.txt"]), file(["one.txt"])]
        #expect(planner(items).plan(answers: [:]).landedName(items) == "dir")
        // A skipped first item: the next one; a Keep both name: the new name.
        let clash = [file(["a.txt"]), file(["b.txt"])]
        let existing = ["/srv/a.txt": ExistingFacts(isFolder: false, size: 1, modified: day),
                        "/srv/b.txt": ExistingFacts(isFolder: false, size: 1, modified: day)]
        let p = planner(clash, existing: existing)
        #expect(p.plan(answers: [0: .skip, 1: .keepBoth]).landedName(clash) == "b (1).txt")
        #expect(p.plan(answers: [0: .skip, 1: .skip]).landedName(clash) == nil)
    }

    // MARK: Keep both always (030 follow-up FR-109: file promises)

    @Test func keepBothAlwaysNeverAsksReplacesOrMerges() {
        let items = [file(["a.txt"]), folder(["site"]), file(["site", "i.html"]), file(["new.txt"]), file(["b.txt"])]
        let existing = [
            "/srv/a.txt": ExistingFacts(isFolder: false, size: 1, modified: day),
            "/srv/a (1).txt": ExistingFacts(isFolder: false, size: 1, modified: day),
            "/srv/site": ExistingFacts(isFolder: true, size: nil, modified: day),
            "/srv/b.txt": ExistingFacts(isFolder: true, size: nil, modified: day),
        ]
        for policy in ExistsPolicy.allCases {
            let p = TransferPlanner(direction: .download, items: items, destination: "/srv",
                                    options: TransferOptions(exists: policy, keepBothAlways: true),
                                    calendar: Calendar(identifier: .gregorian), existing: { existing[$0] })
            #expect(p.clashes().isEmpty, "\(policy)")
            let plan = p.plan(answers: [:])
            #expect(plan.files.map(\.target) == ["/srv/a (2).txt", "/srv/site (1)/i.html", "/srv/new.txt", "/srv/b (1).txt"])
            #expect(plan.files.allSatisfy { !$0.replace })
            #expect(plan.folders.map(\.target) == ["/srv/site (1)"])
            #expect(plan.folders.map(\.merged) == [false])
            #expect(plan.skippedFiles == 0 && plan.skippedFolders == 0)
            #expect(plan.completeTops.count == 4)
        }
    }

    @Test func keepBothAlwaysOffByDefault() {
        #expect(TransferOptions().keepBothAlways == false)
        let existing = ["/srv/site": ExistingFacts(isFolder: true, size: nil, modified: day)]
        let plan = planner([folder(["site"])], existing: existing).plan(answers: [:])
        #expect(plan.folders.map(\.merged) == [true])
    }

    // MARK: Plan

    @Test func targetsFoldersFirstAndMerges() {
        let items = [folder(["site"]), file(["site", "a.css"]), folder(["site", "img"]), file(["site", "img", "b.png"]),
                     file(["readme.txt"])]
        let existing = ["/srv/site": ExistingFacts(isFolder: true, size: nil, modified: day)]
        let p = planner(items, existing: existing)
        #expect(p.clashes().isEmpty)
        let plan = p.plan(answers: [:])
        #expect(plan.folders.map(\.target) == ["/srv/site", "/srv/site/img"])
        #expect(plan.folders.map(\.merged) == [true, false])
        #expect(plan.files.map(\.target) == ["/srv/site/a.css", "/srv/site/img/b.png", "/srv/readme.txt"])
        #expect(plan.totalBytes == 30)
        #expect(plan.completeTops == ["/src/site", "/src/readme.txt"])
        #expect(TransferScript.makeFolders(plan.folders) == [.mkdir("/srv/site/img", ignoreExisting: true)])
        #expect(TransferPlanner.mergeFolders(items: items, destination: "/srv") == [["/srv/site"], ["/srv/site/img"]])
    }

    @Test func clashesAreAskedBeforeAnythingAndAnswersApply() {
        let items = [file(["a.txt"]), file(["b.txt"]), file(["c.txt"])]
        let existing = [
            "/srv/a.txt": ExistingFacts(isFolder: false, size: 1, modified: day),
            "/srv/b.txt": ExistingFacts(isFolder: false, size: 1, modified: day),
            "/srv/c.txt": ExistingFacts(isFolder: false, size: 1, modified: day),
            "/srv/b (1).txt": ExistingFacts(isFolder: false, size: 1, modified: day),
        ]
        let p = planner(items, existing: existing)
        let clashes = p.clashes()
        #expect(clashes.map(\.index) == [0, 1, 2])
        #expect(clashes.map(\.keepBothName) == ["a (1).txt", "b (2).txt", "c (1).txt"])
        #expect(clashes.allSatisfy { $0.canReplace })
        let plan = p.plan(answers: [0: .replace, 1: .keepBoth, 2: .skip])
        #expect(plan.files.map(\.target) == ["/srv/a.txt", "/srv/b (2).txt"])
        #expect(plan.files.map(\.replace) == [true, false])
        #expect(plan.skippedFiles == 1)
        #expect(!plan.completeTops.contains("/src/c.txt"))
    }

    @Test func policiesSettleClashesWithoutQuestions() {
        let old = day.addingTimeInterval(-86_400 * 3)
        let items = [file(["new.txt"], modified: day), file(["old.txt"], modified: old)]
        let existing = [
            "/srv/new.txt": ExistingFacts(isFolder: false, size: 1, modified: old),
            "/srv/old.txt": ExistingFacts(isFolder: false, size: 1, modified: day),
        ]
        let newer = planner(items, existing: existing, exists: .replaceIfNewer)
        #expect(newer.clashes().isEmpty)
        let plan = newer.plan(answers: [:])
        #expect(plan.files.map(\.target) == ["/srv/new.txt"])
        #expect(plan.files.first?.replace == true)
        #expect(plan.skippedFiles == 1)
        #expect(planner(items, existing: existing, exists: .replace).plan(answers: [:]).files.allSatisfy { $0.replace })
        #expect(planner(items, existing: existing, exists: .skip).plan(answers: [:]).files.isEmpty)
    }

    @Test func newerComparesAtTheCoarserPrecision() {
        let cal = Calendar(identifier: .gregorian)
        let morning = cal.date(from: DateComponents(year: 2024, month: 3, day: 1, hour: 8))!
        let evening = cal.date(from: DateComponents(year: 2024, month: 3, day: 1, hour: 20))!
        // A day-precision server date: the same day is not newer.
        #expect(!TransferPlanner.isNewer((evening, .exact), than: (morning, .day), calendar: cal))
        #expect(TransferPlanner.isNewer((evening, .exact), than: (morning, .minute), calendar: cal))
        #expect(!TransferPlanner.isNewer((nil, .exact), than: (morning, .exact), calendar: cal))
    }

    @Test func fileAndFolderNeverReplaceEachOther() {
        let items = [folder(["x"]), file(["x", "inner.txt"]), file(["y"])]
        let existing = [
            "/srv/x": ExistingFacts(isFolder: false, size: 3, modified: day),
            "/srv/y": ExistingFacts(isFolder: true, size: nil, modified: day),
        ]
        let p = planner(items, existing: existing, exists: .replace)
        #expect(p.clashes().isEmpty)
        let plan = p.plan(answers: [:])
        #expect(plan.files.isEmpty)
        #expect(plan.skippedFolders == 1)
        #expect(plan.skippedFiles == 2)
        // Asked, Replace isn't offered; Keep both keeps the folder apart with its contents.
        let asked = planner(items, existing: existing)
        let clashes = asked.clashes()
        #expect(clashes.map(\.index) == [0, 2])
        #expect(!clashes[0].canReplace)
        let kept = asked.plan(answers: [0: .keepBoth, 2: .skip])
        #expect(kept.folders.map(\.target) == ["/srv/x (1)"])
        #expect(kept.files.map(\.target) == ["/srv/x (1)/inner.txt"])
    }

    @Test func keepBothNames() {
        #expect(KeepBothName.make("config.yaml", number: 1, isFolder: false) == "config (1).yaml")
        #expect(KeepBothName.make("archive.tar.gz", number: 2, isFolder: false) == "archive.tar (2).gz")
        #expect(KeepBothName.make(".env", number: 1, isFolder: false) == ".env (1)")
        #expect(KeepBothName.make("v1.2", number: 1, isFolder: true) == "v1.2 (1)")
        #expect(KeepBothName.mine("config.yaml", label: "mine") == "config (mine).yaml")
    }

    // MARK: Names and scripts

    @Test func temporaryNamesStayHiddenAndShort() {
        let temp = RemoteTempName.make(for: "/srv/a b.txt", tag: "Ab12Cd")
        #expect(temp == "/srv/.a b.txt.afm-Ab12Cd")
        #expect(RemoteTempName.isTemporary(TransferPath.name(temp)))
        let long = String(repeating: "é", count: 127) // 254 bytes
        let made = TransferPath.name(RemoteTempName.make(for: "/srv/" + long, tag: "Ab12Cd"))
        #expect(made.utf8.count <= 255)
        #expect(made.hasPrefix(".é") && made.hasSuffix(".afm-Ab12Cd"))
    }

    @Test func uploadScripts() throws {
        let files = [PlannedFile(item: file(["a.txt"]), target: "/srv/a.txt", replace: false),
                     PlannedFile(item: file(["b.txt"]), target: "/srv/b.txt", replace: true)]
        let temps = ["/srv/.a.txt.afm-1", "/srv/.b.txt.afm-2"]
        #expect(try SFTPBatch.script(TransferScript.uploadPut(files, temps: temps, keepDates: true)) == """
            put -p /src/a.txt /srv/.a.txt.afm-1
            ls -lna /srv/.a.txt.afm-1
            put -p /src/b.txt /srv/.b.txt.afm-2
            ls -lna /srv/.b.txt.afm-2

            """)
        #expect(try SFTPBatch.script(TransferScript.uploadPut([files[0]], temps: [temps[0]], keepDates: false))
            .hasPrefix("put /src/a.txt"))
        // A new name never replaces; Replace only after the answer, posix-rename or rm + rename -l.
        let posix = TransferScript.uploadLand(files, temps: temps, capabilities: ServerCapabilities(posixRename: true),
                                              keepPermissions: true)
        #expect(posix == [[.rename(temps[0], "/srv/a.txt", replace: false)], [.rename(temps[1], "/srv/b.txt", replace: true)]])
        let plain = TransferScript.uploadLand(files, temps: temps, capabilities: ServerCapabilities(), keepPermissions: false)
        #expect(plain == [[.rename(temps[0], "/srv/a.txt", replace: false), .chmod(0o644, "/srv/a.txt")],
                          [.rm("/srv/b.txt"), .rename(temps[1], "/srv/b.txt", replace: false), .chmod(0o644, "/srv/b.txt")]])
        #expect(try SFTPBatch.script(plain[1]) == "rm /srv/b.txt\nrename -l /srv/.b.txt.afm-2 /srv/b.txt\nchmod 644 /srv/b.txt\n")
    }

    @Test func downloadScriptAndEcho() throws {
        let files = [PlannedFile(item: WalkedItem(source: "/var/log/x.log", relative: ["x.log"], isFolder: false, size: 5,
                                                  modified: day), target: "/l/x.log", replace: false)]
        #expect(try SFTPBatch.script(TransferScript.download(files, temps: ["/l/.x.log.afm-1"], keepDates: true))
            == "get -p /var/log/x.log /l/.x.log.afm-1\n")
        #expect(try SFTPBatch.script(TransferScript.download(files, temps: ["/l/.x.log.afm-1"], keepDates: false))
            == "get /var/log/x.log /l/.x.log.afm-1\n")
        #expect(TransferScript.startedFiles("sftp> get -p \"/a\" \"/b\""))
        #expect(TransferScript.startedFiles("sftp> put \"/a\" \"/b\""))
        #expect(!TransferScript.startedFiles("sftp> ls -lna \"/a\""))
        #expect(!TransferScript.startedFiles("Fetching /a to /b"))
        #expect(TransferScript.echoedCount(["sftp> get a b", "Fetching a", "sftp> get c d"]) == 2)
    }

    @Test func sizesFromTheCheckListing() {
        let lines = [
            "sftp> put -p \"/src/a\" \"/srv/.a.afm-1\"",
            "Uploading /src/a to /srv/.a.afm-1",
            "sftp> ls -lna \"/srv/.a.afm-1\"",
            "-rw-r--r--    1 1000     1000         1234 Dec  3 09:41 /srv/.a.afm-1",
            "sftp> put -p \"/src/b\" \"/srv/.b.afm-2\"",
            "sftp> ls -lna \"/srv/.b.afm-2\"",
        ]
        let now = Date(timeIntervalSince1970: 1_764_800_000)
        let sizes = TransferScript.listedSizes(lines, now: now, calendar: Calendar(identifier: .gregorian))
        #expect(sizes.count == 2)
        #expect(sizes[0]?.size == 1234)
        #expect(sizes[1] == nil)
    }

    @Test func batchesByCountAndBytes() {
        let small = (0..<120).map { PlannedFile(item: file(["f\($0)"], size: 1), target: "/srv/f\($0)", replace: false) }
        #expect(TransferScript.batches(small).map(\.count) == [50, 50, 20])
        let big = [PlannedFile(item: file(["a"], size: 100 << 20), target: "/srv/a", replace: false),
                   PlannedFile(item: file(["b"], size: 1), target: "/srv/b", replace: false)]
        #expect(TransferScript.batches(big).map(\.count) == [1, 1])
    }

    // MARK: Walks

    @Test func localWalkFollowsFileLinksAndSkipsFolderLinks() throws {
        let tree = try TempTree()
        try tree.folder("site/img")
        try tree.file("a.css", bytes: 7, in: "site")
        try tree.file("b.png", bytes: 3, in: "site/img")
        try tree.link("site/link.css", to: tree.root.appending(path: "site/a.css").path)
        try tree.link("site/folderlink", to: tree.root.appending(path: "site/img").path)
        let (items, skipped) = TransferWalk.local([tree.root.appending(path: "site")])
        #expect(items.map { $0.relative.joined(separator: "/") }
            == ["site", "site/a.css", "site/img", "site/img/b.png", "site/link.css"])
        #expect(items.first { $0.name == "link.css" }?.size == 7)
        #expect(skipped == 1)
    }

    @Test func remoteWalkFromLevelListings() {
        let id = ConnectionID()
        let lines = [
            "sftp> ls -lnaf \"/var/www\"",
            "drwxr-xr-x    3 1000     1000         4096 Dec  1 10:00 .",
            "drwxr-xr-x    2 1000     1000         4096 Dec  1 10:00 css",
            "-rw-r--r--    1 1000     1000           42 Dec  1 10:00 index.html",
            "sftp> ls -lnaf \"/var/empty\"",
        ]
        let folders = [RemoteRef(connection: id, path: "/var/www"), RemoteRef(connection: id, path: "/var/empty")]
        let level = TransferWalk.level(lines, folders: folders, now: day, calendar: Calendar(identifier: .gregorian))
        #expect(level.map { $0.map(\.name) } == [["css", "index.html"], []])
        let top = Entry(url: RemoteURL.make(folders[0]), name: "www", kind: .folder, size: nil, modified: day, isHidden: false)
        let items = TransferWalk.remoteItems(tops: [top], children: ["/var/www": level[0]])
        #expect(items.map { $0.relative.joined(separator: "/") } == ["www", "www/css", "www/index.html"])
        #expect(items.last?.size == 42)
        #expect(items.last?.mode == 0o644)
    }

    // MARK: Landing on this Mac

    @Test func landingNeverReplacesWithoutReplace() throws {
        let tree = try TempTree()
        let temp = try tree.file(".a.afm-1", bytes: 5).path
        let final = tree.root.appending(path: "a").path
        #expect(LocalLanding.land(temp: temp, final: final, expectedSize: 5, replace: false) == .landed)
        let temp2 = try tree.file(".a.afm-2", bytes: 5).path
        #expect(LocalLanding.land(temp: temp2, final: final, expectedSize: 5, replace: false) == .appeared)
        #expect(!FileManager.default.fileExists(atPath: temp2))
        let temp3 = try tree.file(".a.afm-3", bytes: 9).path
        #expect(LocalLanding.land(temp: temp3, final: final, expectedSize: 9, replace: true) == .landed)
        #expect((try FileManager.default.attributesOfItem(atPath: final)[.size] as? Int) == 9)
        let temp4 = try tree.file(".a.afm-4", bytes: 2).path
        #expect(LocalLanding.land(temp: temp4, final: final, expectedSize: 5, replace: true) == .sizeMismatch)
        #expect(!FileManager.default.fileExists(atPath: temp4))
        #expect((try FileManager.default.attributesOfItem(atPath: final)[.size] as? Int) == 9)
    }

    @Test func movedOriginalsAreCheckedFirst() throws {
        let tree = try TempTree()
        let url = try tree.file("x.txt", bytes: 4)
        let walked = TransferWalk.local([url]).items[0]
        #expect(LocalLanding.isUnchanged(walked))
        try Data(count: 6).write(to: url)
        #expect(!LocalLanding.isUnchanged(walked))
    }

    @Test func progressRate() {
        var progress = TransferProgress()
        progress.bytesTotal = 1000
        #expect(progress.rate(elapsed: 2) == nil)
        progress.bytesDone = 400
        let rate = progress.rate(elapsed: 2)
        #expect(rate?.perSecond == 200)
        #expect(rate?.secondsLeft == 3)
    }
}
