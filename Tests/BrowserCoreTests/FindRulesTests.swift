import Foundation
import Testing
@testable import BrowserCore

/// 029: roots, prune rules, filter and query validation (pure; paths are made up, nothing is read).
@Suite struct FindRulesTests {
    let home = URL(filePath: "/Users/test", directoryHint: .isDirectory)

    func url(_ path: String) -> URL { URL(filePath: path, directoryHint: .isDirectory) }

    // MARK: Roots

    @Test func currentScopesUseThePaneFolder() throws {
        let context = FindScopeContext(currentFolder: url("/Users/test/dev"), home: home)
        let sub = try #require(FindRoots.make(scope: .currentAndSubfolders, context: context))
        #expect(sub.roots.map(\.path) == ["/Users/test/dev"])
        #expect(sub.displayRoot?.path == "/Users/test/dev")
        #expect(sub.recursive)
        #expect(!sub.crossDevices)
        let only = try #require(FindRoots.make(scope: .currentOnly, context: context))
        #expect(!only.recursive)
        let homeRoots = try #require(FindRoots.make(scope: .home, context: context))
        #expect(homeRoots.roots.map(\.path) == ["/Users/test"])
    }

    @Test func selectedFoldersAreDeduplicatedAndNestedOnesDropped() throws {
        let context = FindScopeContext(currentFolder: url("/p"),
                                       selectedFolders: [url("/p/a"), url("/p/b"), url("/p/a/inner"), url("/p/a"),
                                                         url("/p/ab")],
                                       home: home)
        let roots = try #require(FindRoots.make(scope: .selectedFolders, context: context))
        #expect(roots.roots.map(\.path) == ["/p/a", "/p/b", "/p/ab"])
        #expect(roots.displayRoot?.path == "/p")
        let none = FindScopeContext(currentFolder: url("/p"), home: home)
        #expect(FindRoots.make(scope: .selectedFolders, context: none) == nil)
        #expect(!none.offers(.selectedFolders))
        #expect(FindQuery(scope: .selectedFolders).fitting(none).scope == .currentAndSubfolders)
    }

    @Test func allLocalDisksFiltersVolumes() throws {
        let context = FindScopeContext(currentFolder: url("/p"), home: home)
        let volumes = [
            FindVolume(url: url("/Volumes/Macintosh HD"), isLocal: true, isBrowsable: true, device: 1),
            FindVolume(url: url("/Volumes/USB"), isLocal: true, isBrowsable: true, device: 7),
            FindVolume(url: url("/Volumes/Share"), isLocal: false, isBrowsable: true, device: 8),
            FindVolume(url: url("/Volumes/Recovery"), isLocal: true, isBrowsable: false, device: 9),
        ]
        let roots = try #require(FindRoots.make(scope: .allLocalDisks, context: context, volumes: volumes,
                                                startupDevice: 1))
        #expect(roots.roots.map(\.path) == ["/", "/Volumes/USB"])
        #expect(roots.displayRoot == nil)
        #expect(roots.crossDevices)
    }

    // MARK: Prune

    func node(_ path: String, _ kind: EntryKind = .folder, hidden: Bool? = nil, dataless: Bool = false,
              device: UInt64 = 1, root: Bool = false) -> FindNode {
        let name = (path as NSString).lastPathComponent
        return FindNode(path: path, name: name, kind: kind, isHidden: hidden ?? name.hasPrefix("."),
                        isDataless: dataless, device: device, isRoot: root)
    }

    func context(_ root: String = "/Users/test/dev", query: FindQuery = FindQuery(), cross: Bool = false,
                 local: @escaping @Sendable (UInt64) -> Bool = { $0 != 9 }) -> FindPruneContext {
        FindPruneContext.make(root: root, rootDevice: 1, query: query, crossDevices: cross, home: "/Users/test",
                              isLocalVolume: local)
    }

    @Test func rootsAreAlwaysEntered() {
        #expect(FindPrune.decision(for: node("/Users/test/dev/node_modules", root: true), context: context()) == .enter)
    }

    @Test func hiddenFoldersAreSkippedUnlessIncluded() {
        #expect(FindPrune.decision(for: node("/Users/test/dev/.vscode"), context: context()) == .skip)
        var query = FindQuery()
        query.includeHidden = true
        #expect(FindPrune.decision(for: node("/Users/test/dev/.vscode"), context: context(query: query)) == .enter)
        #expect(FindPrune.decision(for: node("/Users/test/dev/flagged", hidden: true), context: context()) == .skip)
    }

    @Test func prunedNamesAreListedNotEntered() {
        for name in ["node_modules", "DerivedData", "__pycache__"] {
            #expect(FindPrune.decision(for: node("/Users/test/dev/\(name)"), context: context()) == .listOnly)
        }
        var query = FindQuery()
        query.includeHidden = true
        #expect(FindPrune.decision(for: node("/Users/test/dev/.git"), context: context(query: query)) == .listOnly)
        // Starting inside one turns the rule off for its subtree.
        let inside = context("/Users/test/dev/node_modules/pkg")
        #expect(FindPrune.decision(for: node("/Users/test/dev/node_modules/pkg/node_modules"), context: inside) == .enter)
    }

    @Test func packagesLinksAndOnlineOnlyFoldersAreListOnly() {
        #expect(FindPrune.decision(for: node("/Users/test/dev/App.app", .package), context: context()) == .listOnly)
        #expect(FindPrune.decision(for: node("/Users/test/dev/l", .linkToFolder), context: context()) == .listOnly)
        var follow = FindQuery()
        follow.followLinks = true
        #expect(FindPrune.decision(for: node("/Users/test/dev/l", .linkToFolder), context: context(query: follow)) == .enter)
        #expect(FindPrune.decision(for: node("/Users/test/dev/cloud", dataless: true), context: context()) == .listOnly)
        #expect(FindPrune.decision(for: node("/Users/test/dev/a.txt", .file), context: context()) == .listOnly)
    }

    @Test func protectedAppDataIsListOnlyUnlessTheRootIsInside() {
        let fromHome = context("/Users/test")
        #expect(FindPrune.decision(for: node("/Users/test/Library/Containers"), context: fromHome) == .listOnly)
        #expect(FindPrune.decision(for: node("/Users/test/Library/Application Support/AddressBook"), context: fromHome)
            == .listOnly)
        #expect(FindPrune.decision(for: node("/Users/test/Library/Fonts"), context: fromHome) == .enter)
        let inside = context("/Users/test/Library/Containers/com.x")
        #expect(FindPrune.decision(for: node("/Users/test/Library/Containers/com.x/Data"), context: inside) == .enter)
    }

    @Test func cloudDrivesAreEnteredOnlyFromInside() {
        let fromHome = context("/Users/test")
        #expect(FindPrune.decision(for: node("/Users/test/Library/CloudStorage"), context: fromHome) == .listOnly)
        #expect(FindPrune.decision(for: node("/Users/test/Library/Mobile Documents"), context: fromHome) == .listOnly)
        let inside = context("/Users/test/Library/CloudStorage/GoogleDrive-user@example.com")
        #expect(FindPrune.decision(for: node("/Users/test/Library/CloudStorage/GoogleDrive-user@example.com/My Drive"),
                                   context: inside) == .enter)
    }

    @Test func otherDevicesAndNetworkVolumes() {
        #expect(FindPrune.decision(for: node("/Users/test/dev/mnt", device: 5), context: context()) == .listOnly)
        let all = context("/", cross: true)
        #expect(FindPrune.decision(for: node("/Volumes"), context: all) == .skip) // its volumes are roots of their own
        #expect(FindPrune.decision(for: node("/mnt/usb", device: 5), context: all) == .enter)
        #expect(FindPrune.decision(for: node("/mnt/share", device: 9), context: all) == .listOnly)
        #expect(FindPrune.decision(for: node("/System/Volumes"), context: all) == .skip)
        // A network root: its own device is searched.
        let network = FindPruneContext.make(root: "/Volumes/Share", rootDevice: 9, query: FindQuery(), crossDevices: false,
                                            home: "/Users/test", isLocalVolume: { $0 != 9 })
        #expect(FindPrune.decision(for: node("/Volumes/Share/docs", device: 9), context: network) == .enter)
    }

    // MARK: Filter

    @Test func filterKinds() {
        let file = node("/p/a.txt", .file)
        let folder = node("/p/a", .folder)
        let link = node("/p/l", .linkToFile)
        let broken = node("/p/b", .brokenLink)
        let mask = FileMask(parsing: "")
        #expect(FindFilter.accepts(file, query: FindQuery(kinds: .files), mask: mask))
        #expect(FindFilter.accepts(link, query: FindQuery(kinds: .files), mask: mask))
        #expect(FindFilter.accepts(broken, query: FindQuery(kinds: .files), mask: mask))
        #expect(!FindFilter.accepts(folder, query: FindQuery(kinds: .files), mask: mask))
        #expect(FindFilter.accepts(folder, query: FindQuery(kinds: .folders), mask: mask))
        #expect(FindFilter.accepts(node("/p/x.app", .package), query: FindQuery(kinds: .folders), mask: mask))
        #expect(!FindFilter.accepts(file, query: FindQuery(kinds: .folders), mask: mask))
        // Text makes Files and folders mean Files.
        #expect(!FindFilter.accepts(folder, query: FindQuery(text: "x"), mask: mask))
        #expect(FindQuery(text: "x").effectiveKinds == .files)
        #expect(FindQuery(kinds: .folders, text: "x").effectiveKinds == .folders)
    }

    @Test func filterHiddenAndCloudOnly() {
        let mask = FileMask(parsing: "")
        let hidden = node("/p/.env", .file)
        #expect(!FindFilter.accepts(hidden, query: FindQuery(), mask: mask))
        #expect(FindFilter.accepts(hidden, query: FindQuery(includeHidden: true), mask: mask))
        let online = node("/p/big.mov", .file, dataless: true)
        #expect(!FindFilter.accepts(online, query: FindQuery(), mask: mask))
        #expect(FindFilter.accepts(online, query: FindQuery(skipCloudOnly: false), mask: mask))
    }

    @Test func filterDateAndSize() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Europe/Prague"))
        let day = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 1, hour: 15)))
        let start = calendar.startOfDay(for: day)
        var query = FindQuery(modifiedAfter: day)
        let filter = FindFilter(query: query, calendar: calendar)
        var item = node("/p/a.txt", .file)
        item.modified = start
        #expect(filter.accepts(item))
        item.modified = start.addingTimeInterval(-1)
        #expect(!filter.accepts(item))
        item.modified = nil
        #expect(!filter.accepts(item))

        query = FindQuery(largerThan: 1_000)
        var file = node("/p/b.bin", .file)
        file.size = 1_000
        #expect(!FindFilter(query: query).accepts(file))
        file.size = 1_001
        #expect(FindFilter(query: query).accepts(file))
        #expect(!FindFilter(query: query).accepts(node("/p/dir", .folder)))
    }

    // MARK: Validation

    @Test func validation() {
        #expect(FindQuery.default.validate() == nil)
        #expect(FindQuery(text: "(", regex: true).validate() != nil)
        if case .invalidRegex(let reason)? = FindQuery(text: "(", regex: true).validate() {
            #expect(!reason.isEmpty)
        } else {
            Issue.record("expected a regex issue")
        }
        #expect(FindQuery(text: "(", regex: false).validate() == nil)
        // Folders ignore the text, so a bad expression does not block them.
        #expect(FindQuery(kinds: .folders, text: "(", regex: true).validate() == nil)
        #expect(FindQuery(largerThan: 0).validate() == .invalidSize)
        #expect(FindQuery(largerThan: 1).validate() == nil)
        #expect(FindText.bytes("1.5", unit: .kb) == 1_500)
        #expect(FindText.bytes("0", unit: .mb) == nil)
        #expect(FindText.bytes("abc", unit: .mb) == nil)
        #expect(FindText.bytes("2", unit: .gb) == 2_000_000_000)
        #expect(FindQuery.singleLine("a\nb\r\nc") == "a b c")
    }
}
