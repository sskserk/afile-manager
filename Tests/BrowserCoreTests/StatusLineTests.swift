import Foundation
import Testing
@testable import BrowserCore

/// 023: the pane's status bar (commander info line).
@Suite struct StatusLineTests {
    let utc = TimeZone(identifier: "UTC")!

    func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utc
        return calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    var now: Date { date(2026, 12, 2, 12) }

    // MARK: Permissions

    @Test func permissionsLikeLs() {
        #expect(StatusLine.permissions(0o644) == "rw-r--r--")
        #expect(StatusLine.permissions(0o755) == "rwxr-xr-x")
        #expect(StatusLine.permissions(0o000) == "---------")
        #expect(StatusLine.permissions(0o777) == "rwxrwxrwx")
        #expect(StatusLine.permissions(0o4755) == "rwsr-xr-x")
        #expect(StatusLine.permissions(0o4644) == "rwSr--r--")
        #expect(StatusLine.permissions(0o2755) == "rwxr-sr-x")
        #expect(StatusLine.permissions(0o1777) == "rwxrwxrwt")
        #expect(StatusLine.permissions(0o1776) == "rwxrwxrwT")
    }

    // MARK: Dates

    @Test func compactDateThisYearShowsTime() {
        #expect(StatusLine.compactDate(date(2026, 11, 27, 22, 57), now: now, timeZone: utc) == "27 Nov 22:57")
        #expect(StatusLine.compactDate(date(2026, 1, 5, 7, 3), now: now, timeZone: utc) == "5 Jan 07:03")
    }

    @Test func compactDateOtherYearShowsYear() {
        #expect(StatusLine.compactDate(date(2024, 11, 27, 22, 57), now: now, timeZone: utc) == "27 Nov 2024")
        #expect(StatusLine.compactDate(date(2027, 3, 1), now: now, timeZone: utc) == "1 Mar 2027")
    }

    // MARK: Left part

    func file(_ name: String, kind: EntryKind = .file, size: Int64? = 22_190, mode: UInt16? = 0o644,
              online: Bool = false) -> Entry {
        Entry(url: URL(filePath: "/x/\(name)"), name: name, kind: kind, size: size,
              modified: date(2026, 11, 27, 22, 57), isHidden: false, isOnlineOnly: online, permissions: mode)
    }

    @Test func fileItemHasSizeDatePermissions() {
        let item = StatusLine.item(for: file("report.pdf"), now: now, timeZone: utc)
        #expect(item.name == "report.pdf")
        #expect(item.detail(maxRank: 2) == "22.19 kB · 27 Nov 22:57 · rw-r--r--")
        #expect(item.detailTiers == ["22.19 kB · 27 Nov 22:57 · rw-r--r--", "22.19 kB · 27 Nov 22:57", "22.19 kB"])
    }

    @Test func folderLikeKindsAreWords() {
        let folder = StatusLine.item(for: file("Docs", kind: .folder, mode: 0o755), now: now, timeZone: utc)
        #expect(folder.detail(maxRank: 2) == "folder · 27 Nov 22:57 · rwxr-xr-x")
        #expect(StatusLine.sizeOrKind(file("A.app", kind: .package)) == "package")
        #expect(StatusLine.sizeOrKind(file("l", kind: .linkToFolder)) == "folder link")
        #expect(StatusLine.sizeOrKind(file("l", kind: .linkToFile)) == "22.19 kB (link)")
        #expect(StatusLine.sizeOrKind(file("b", kind: .brokenLink)) == "broken link")
        #expect(StatusLine.sizeOrKind(file("tiny", size: 1)) == "1 byte")
    }

    @Test func brokenLinkHasNoPermissions() {
        let item = StatusLine.item(for: file("b", kind: .brokenLink, mode: 0o755), now: now, timeZone: utc)
        #expect(item.detail(maxRank: 2) == "broken link · 27 Nov 22:57")
    }

    @Test func missingPiecesAreLeftOut() {
        let bare = Entry(url: URL(filePath: "/x/a"), name: "a", kind: .file, size: 5, modified: nil, isHidden: false)
        #expect(StatusLine.item(for: bare, now: now, timeZone: utc).detail(maxRank: 2) == "5 bytes")
    }

    @Test func onlineOnlyNoteIsKeptWhenNarrow() {
        let item = StatusLine.item(for: file("doc.pdf", online: true), now: now, timeZone: utc)
        #expect(item.detail(maxRank: 2) == "22.19 kB · 27 Nov 22:57 · rw-r--r-- · online only")
        #expect(item.detail(maxRank: 0) == "22.19 kB · online only")
    }

    @Test func parentRow() {
        let item = StatusLine.item(for: .parent(URL(filePath: "/x")), now: now, timeZone: utc)
        #expect(item == StatusItem(name: "..", details: [StatusDetail("Parent folder", rank: 0)], isParent: true))
        #expect(StatusLine.item(for: nil) == nil)
    }

    // MARK: Right part

    func rows(files: Int, folders: Int) -> [Row] {
        var out: [Row] = [.parent(URL(filePath: "/"))]
        for i in 0..<folders { out.append(.entry(entry("d\(i)", .folder))) }
        for i in 0..<files { out.append(.entry(entry("f\(i)", size: 1_400))) }
        return out
    }

    @Test func totalsPluralsAndZeros() {
        let none = Selection()
        #expect(StatusLine.totals(rows: rows(files: 10, folders: 13), selection: none)
            == StatusTotals(text: "10 files, 13 folders", isSelection: false))
        #expect(StatusLine.totals(rows: rows(files: 1, folders: 1), selection: none).text == "1 file, 1 folder")
        #expect(StatusLine.totals(rows: rows(files: 10, folders: 0), selection: none).text == "10 files")
        #expect(StatusLine.totals(rows: rows(files: 0, folders: 2), selection: none).text == "2 folders")
        #expect(StatusLine.totals(rows: rows(files: 0, folders: 0), selection: none).text == "No items")
        #expect(StatusLine.totals(rows: [], selection: none).text == "No items")
        #expect(StatusLine.totals(rows: rows(files: 1_234, folders: 0), selection: none).text == "1,234 files")
    }

    func select(_ names: Set<String>, in rows: [Row]) -> Selection {
        var selection = Selection()
        for (index, row) in rows.enumerated() where names.contains(row.entry?.name ?? "") {
            _ = selection.toggle(at: index, rows: rows)
        }
        return selection
    }

    @Test func markedFilesShowCountAndSize() {
        let list = rows(files: 5, folders: 2)
        let totals = StatusLine.totals(rows: list, selection: select(["f0", "f1", "f2"], in: list))
        #expect(totals == StatusTotals(text: "3 selected · 4.20 kB", isSelection: true))
    }

    @Test func unknownFoldersAreCountedNotScanned() {
        let list = rows(files: 5, folders: 2)
        var asked: [String] = []
        let totals = StatusLine.totals(rows: list, selection: select(["f0", "f1", "d0"], in: list)) { url in
            asked.append(url.lastPathComponent)
            return nil
        }
        #expect(totals.text == "3 selected · 2.80 kB + 1 folder")
        #expect(asked == ["d0"])
        let folders = StatusLine.totals(rows: list, selection: select(["d0", "d1"], in: list))
        #expect(folders.text == "2 selected · 2 folders")
    }

    @Test func knownFolderSizesAreAdded() {
        let list = rows(files: 5, folders: 2)
        let totals = StatusLine.totals(rows: list, selection: select(["f0", "d0", "d1"], in: list)) { url in
            url.lastPathComponent == "d0" ? 10_000 : nil
        }
        #expect(totals.text == "3 selected · 11.40 kB + 1 folder")
        let all = StatusLine.totals(rows: list, selection: select(["d0"], in: list)) { _ in 0 }
        #expect(all.text == "1 selected · 0 bytes")
    }

    // MARK: Fitting

    @Test func fitKeepsEverythingWhenWide() {
        let fit = StatusLine.fit(nameWidth: 100, detailWidths: [200, 140, 60], gap: 8, available: 400)
        #expect(fit == StatusFit(tier: 0, nameWidth: 100, detailWidth: 200))
    }

    @Test func fitShrinksNameBeforeDroppingDetails() {
        let fit = StatusLine.fit(nameWidth: 300, detailWidths: [200, 140, 60], gap: 8, available: 400)
        #expect(fit == StatusFit(tier: 0, nameWidth: 192, detailWidth: 200))
    }

    @Test func fitDropsPermissionsThenDate() {
        let noPerms = StatusLine.fit(nameWidth: 300, detailWidths: [200, 140, 60], gap: 8, available: 250)
        #expect(noPerms == StatusFit(tier: 1, nameWidth: 102, detailWidth: 140))
        let sizeOnly = StatusLine.fit(nameWidth: 300, detailWidths: [200, 140, 60], gap: 8, available: 160)
        #expect(sizeOnly == StatusFit(tier: 2, nameWidth: 92, detailWidth: 60))
    }

    @Test func shortNameNeedsOnlyItsWidth() {
        let fit = StatusLine.fit(nameWidth: 30, detailWidths: [200, 140, 60], gap: 8, available: 238)
        #expect(fit == StatusFit(tier: 0, nameWidth: 30, detailWidth: 200))
    }

    @Test func fitWhenNothingFits() {
        let fit = StatusLine.fit(nameWidth: 300, detailWidths: [200, 140, 60], gap: 8, available: 100)
        #expect(fit == StatusFit(tier: 2, nameWidth: 80, detailWidth: 12))
        let tiny = StatusLine.fit(nameWidth: 300, detailWidths: [200, 140, 60], gap: 8, available: 50)
        #expect(tiny == StatusFit(tier: 2, nameWidth: 50, detailWidth: 0))
    }

    // MARK: VoiceOver

    @Test func accessibilityValueReadsTheWholeLine() {
        let item = StatusLine.item(for: file("report.pdf"), now: now, timeZone: utc)
        let totals = StatusTotals(text: "10 files, 13 folders", isSelection: false)
        #expect(StatusLine.accessibilityValue(item: item, totals: totals)
            == "report.pdf, 22.19 kB, 27 Nov 22:57, rw-r--r--. 10 files, 13 folders")
        #expect(StatusLine.accessibilityValue(item: nil, totals: totals) == "10 files, 13 folders")
    }

    // MARK: Reader

    @Test func readerSetsPermissions() async throws {
        let tree = try TempTree()
        let plain = try tree.file("plain.txt", bytes: 3)
        chmod(plain.path, 0o640)
        let tool = try tree.file("tool", bytes: 3)
        chmod(tool.path, 0o755)
        try tree.link("link", to: "plain.txt")
        let listing = try await DirectoryReader.read(tree.root)
        let byName = Dictionary(uniqueKeysWithValues: listing.entries.map { ($0.name, $0) })
        #expect(byName["plain.txt"]?.permissions == 0o640)
        #expect(byName["tool"]?.permissions == 0o755)
        // A reachable link shows its target's mode.
        #expect(byName["link"]?.permissions == 0o640)
    }
}

// MARK: - 029: the found item's folder

extension StatusLineTests {
    @Test func foundItemShowsItsFolderFirst() throws {
        let file = Entry(url: URL(filePath: "/r/backend/deploy/s.json"), name: "s.json", kind: .file, size: 412,
                         modified: nil, isHidden: false, identity: "backend/deploy/s.json")
        let item = try #require(StatusLine.item(for: .entry(file), folder: "backend/deploy/"))
        #expect(item.name == "s.json")
        #expect(item.details.first == StatusDetail("backend/deploy/", rank: 0))
        #expect(item.detail(maxRank: 0).hasPrefix("backend/deploy/ · "))
        let plain = try #require(StatusLine.item(for: .entry(file), folder: nil))
        #expect(plain.details.first?.text != "backend/deploy/")
    }
}

// MARK: - 030 connection item (T036)

@Suite struct ConnectionStatusTests {
    @Test func everyState() {
        #expect(StatusLine.connection(.connected(home: "/", capabilities: ServerCapabilities()), isRemote: true, isStale: false)
            == ConnectionStatus(text: "Connected", isAction: false))
        #expect(StatusLine.connection(.connecting(.signingIn), isRemote: true, isStale: false)
            == ConnectionStatus(text: "Connecting…", isAction: false))
        #expect(StatusLine.connection(.notConnected, isRemote: true, isStale: false)
            == ConnectionStatus(text: "Not connected · Connect", isAction: true))
        #expect(StatusLine.connection(nil, isRemote: true, isStale: false)?.text == "Not connected · Connect")
        #expect(StatusLine.connection(.failed(.timeout), isRemote: true, isStale: false)?.isAction == true)
        #expect(StatusLine.connection(.disconnected(.connectionLost), isRemote: true, isStale: false)
            == ConnectionStatus(text: "Disconnected · Reconnect", isAction: true))
        #expect(StatusLine.connection(.connected(home: "/", capabilities: ServerCapabilities()), isRemote: true, isStale: true)?
            .text == "Disconnected · Reconnect")
        #expect(StatusLine.connection(.connected(home: "/", capabilities: ServerCapabilities()), isRemote: false,
                                      isStale: false) == nil)
    }

    @Test func remoteEntriesShowTheirRights() {
        var item = Entry(url: RemoteURL.make(RemoteRef(connection: ConnectionID(), path: "/a")), name: "a", kind: .file,
                         size: 10, modified: nil, isHidden: false, permissions: 0o644)
        item.remoteRights = "rw-r--r--"
        #expect(StatusLine.item(for: item).details.map(\.text).contains("rw-r--r--"))
    }
}
