import Foundation
import Testing
@testable import BrowserCore

/// Regression (2026-12-02): in Dutch the status bar showed "count.bestand, count.map". StatusLine passed
/// the *translated* word ("bestand") as the counted noun, so the lookup key became `count.bestand`, which
/// no table has, and the raw key reached the screen. English hid the bug because there the translated
/// word equals the internal one. Keys are internal names and are never built from translated text; these
/// tests render the app's sentences in every shipped language and fail on any raw key.
@Suite(.serialized) struct RawKeyRegressionTests {
    /// Something that looks like one of our keys: `count.file`, `status.kind.folder`, `sel.status.none`.
    static let rawKey = try! NSRegularExpression(pattern: #"\b[a-z]+(\.[A-Za-z]+)+\b"#)

    func assertNoRawKey(_ text: String?, _ language: String, _ what: String) {
        guard let text else { return }
        let range = NSRange(text.startIndex..., in: text)
        let match = Self.rawKey.firstMatch(in: text, range: range)
        #expect(match == nil, "\(language) \(what) shows a raw key: \(text)")
    }

    func entry(_ name: String, _ kind: EntryKind = .file, size: Int64? = 1_400) -> Entry {
        Entry(url: URL(filePath: "/x/\(name)"), name: name, kind: kind, size: size, modified: nil, isHidden: false)
    }

    func rows(files: Int, folders: Int) -> [Row] {
        var out: [Row] = [.parent(URL(filePath: "/"))]
        for i in 0..<folders { out.append(.entry(entry("d\(i)", .folder, size: nil))) }
        for i in 0..<files { out.append(.entry(entry("f\(i)"))) }
        return out
    }

    func select(_ names: Set<String>, in rows: [Row]) -> Selection {
        var selection = Selection()
        for (index, row) in rows.enumerated() where names.contains(row.entry?.name ?? "") {
            _ = selection.toggle(at: index, rows: rows)
        }
        return selection
    }

    /// The exact bug: Dutch totals.
    @Test func dutchStatusTotals() {
        L10n.$languageOverride.withValue("nl") {
            #expect(StatusLine.totals(rows: rows(files: 10, folders: 13), selection: Selection()).text
                == "10 bestanden, 13 mappen")
            #expect(StatusLine.totals(rows: rows(files: 1, folders: 1), selection: Selection()).text
                == "1 bestand, 1 map")
        }
    }

    /// Every counted noun has its key, with no raw key and the number shown, in every language.
    @Test(arguments: LanguageSettings.ids)
    func countNounsResolve(language: String) {
        L10n.$languageOverride.withValue(language) {
            for noun in CopyText.CountNoun.allCases {
                for value in [0, 1, 2, 5, 21, 1_234] {
                    let text = CopyText.count(value, noun)
                    assertNoRawKey(text, language, "count \(noun) \(value)")
                    #expect(!text.contains("count."), "\(language): \(text)")
                    #expect(text.contains(L10n.number(value)), "\(language): \(text) lacks \(value)")
                }
            }
        }
    }

    /// The sentences built from counts (status bar, selection, dialog titles, panels) in every language.
    @Test(arguments: LanguageSettings.ids)
    func countedSentencesHaveNoRawKeys(language: String) {
        L10n.$languageOverride.withValue(language) {
            for (files, folders) in [(0, 0), (1, 0), (0, 1), (1, 1), (10, 13), (2, 5)] {
                let list = rows(files: files, folders: folders)
                assertNoRawKey(StatusLine.totals(rows: list, selection: Selection()).text, language, "totals")
                let marked = select(["f0", "d0"], in: list)
                assertNoRawKey(StatusLine.totals(rows: list, selection: marked).text, language, "selected totals")
                assertNoRawKey(CopyText.phrase(files: files, folders: folders), language, "phrase")
                for verb in [CopyText.TitleVerb.copy, .move, .moveOrCopy, .trash, .delete] {
                    assertNoRawKey(CopyText.dialogTitle(files: files, folders: folders, verb: verb), language,
                                   "title \(verb)")
                }
                assertNoRawKey(PanelText.counts(FolderCounts(files: files, folders: folders)), language, "panel counts")
            }
            let entries = [entry("a"), entry("b")]
            assertNoRawKey(SelectionText.menuHeader(entries: entries), language, "menu header")
        }
    }

    /// 028: the tab's git tooltip and VoiceOver labels resolve in every language.
    @Test(arguments: LanguageSettings.ids)
    func gitTabTextResolves(language: String) {
        L10n.$languageOverride.withValue(language) {
            let home = URL(filePath: "/Users/someone", directoryHint: .isDirectory)
            let folder = URL(filePath: "/Users/someone/dev/school/web", directoryHint: .isDirectory)
            let root = URL(filePath: "/Users/someone/dev/school", directoryHint: .isDirectory)
            let location = GitLocation(root: root, head: .branch("develop"))
            let tooltip = GitText.tooltip(folder: folder, location: location, home: home)
            assertNoRawKey(tooltip, language, "git tooltip")
            #expect(tooltip.contains("~/dev/school/web") && tooltip.contains("develop") && tooltip.contains("~/dev/school"))
            let branch = GitText.accessibilityLabel("web", head: .branch("develop"))
            assertNoRawKey(branch, language, "git branch label")
            #expect(branch.contains("web") && branch.contains("develop"))
            let commit = GitText.accessibilityLabel("web", head: .detached("1a2b3c4"))
            assertNoRawKey(commit, language, "git commit label")
            #expect(commit.contains("1a2b3c4"))
        }
    }

    /// 029: every Find File sentence (sheet, results, end lines with skip counts, Found tab, transfers) resolves,
    /// with its numbers, in every language.
    @Test(arguments: LanguageSettings.ids)
    func findFileTextResolves(language: String) {
        L10n.$languageOverride.withValue(language) {
            let home = URL(filePath: "/Users/someone", directoryHint: .isDirectory)
            let root = URL(filePath: "/Users/someone/dev/school", directoryHint: .isDirectory)
            var fixed: [String] = [FindText.menu, FindText.title, FindText.kindLabel, FindText.maskLabel, FindText.textLabel,
                                   FindText.caseSensitive, FindText.wholeWords, FindText.regex, FindText.scopeLabel,
                                   FindText.includeHidden, FindText.followLinks, FindText.skipCloudOnly,
                                   FindText.modifiedAfter, FindText.largerThan, FindText.hint, FindText.sizeError,
                                   FindText.find, FindText.newSearch, FindText.view, FindText.edit, FindText.panel,
                                   FindText.stop, FindText.close, FindText.goTo, FindText.nothingFound,
                                   FindText.folderColumn, FindText.searchAgain, FindText.deleteMultiDrive,
                                   FindText.started, FindText.sheetLabel, FindText.resultsLabel,
                                   FindText.issue(.invalidRegex("bad")), FindText.issue(.invalidSize),
                                   FindText.goToGone("report")]
            fixed += FindKinds.allCases.map(FindText.kind)
            fixed += FindScope.allCases.map { FindText.scope($0, current: root, home: home) }
            fixed += FindText.SizeUnit.allCases.map(\.title)
            for (index, text) in fixed.enumerated() {
                assertNoRawKey(text, language, "find text \(index)")
                #expect(!text.hasPrefix("find."), "\(language): \(text)")
            }
            #expect(FindText.scope(.currentAndSubfolders, current: root, home: home).contains("~/dev/school"))

            let scopes: [FindRoots] = [
                FindRoots(roots: [root], displayRoot: root, recursive: true, crossDevices: false),
                FindRoots(roots: [URL(filePath: "/")], displayRoot: nil, recursive: true, crossDevices: true),
            ]
            for kinds in FindKinds.allCases {
                for text in ["", "api_key"] {
                    for roots in scopes {
                        let header = FindText.header(FindQuery(masks: "*.json; deploy*", kinds: kinds, text: text),
                                                     roots: roots, home: home)
                        assertNoRawKey(header, language, "header")
                        #expect(header.contains("*.json; deploy*"), "\(language): \(header)")
                        if !text.isEmpty, kinds != .folders { #expect(header.contains("api_key"), "\(language): \(header)") }
                    }
                }
            }
            let reading = FindText.reading("/Users/someone/dev/school/backend", home: home)
            assertNoRawKey(reading, language, "reading")
            #expect(reading.contains("~/dev/school/backend"))
            let counts = FindText.counts(checked: 4_812, folders: 2, files: 5)
            assertNoRawKey(counts, language, "counts")
            #expect(counts.contains(L10n.number(4_812)) && counts.contains("2") && counts.contains("5"), "\(language): \(counts)")

            for state in [FindState.complete, .stopped, .capped, .failed("Disk gone"), .running] {
                let summary = FindSummary(state: state, checked: 900, foldersFound: 3, filesFound: 7,
                                          unreadableFolders: 4, notSearched: 6, onlineOnlySkipped: 8)
                let line = FindText.endLine(summary)
                assertNoRawKey(line, language, "end line \(state)")
                for number in ["4", "6", "8"] { #expect(line.contains(number), "\(language): \(line) lacks \(number)") }
                if state == .capped { #expect(line.contains(L10n.number(10))) }
                let info = FindText.infoLine(summary: summary, root: "~/dev/school")
                assertNoRawKey(info, language, "info line \(state)")
                #expect(info.contains("3") && info.contains("7") && info.contains("~/dev/school"), "\(language): \(info)")
            }

            let item = FoundItem(node: FindNode(path: "/Users/someone/dev/school/backend/report", name: "report",
                                                kind: .file, size: 412),
                                 displayRoot: root, home: home)
            let list = FoundList(query: FindQuery(masks: "*.json"), roots: scopes[0], items: [item],
                                 summary: FindSummary(state: .complete, filesFound: 1))
            for (what, text) in [("tab title", list.title), ("tab label", FindText.tabLabel("*.json")),
                                 ("tab tooltip", FindText.tabTooltip(list, home: home)),
                                 ("row", FindText.rowLabel(item)),
                                 ("from", FindText.transferFrom(items: 5, folders: 3, root: "~/dev/school")),
                                 ("nested", FindText.transferNested(2)),
                                 ("numbered", FindText.transferNumbered(4, example: "report (1)"))] {
                assertNoRawKey(text, language, what)
            }
            #expect(list.title.contains("*.json"))
            #expect(FindText.rowLabel(item).contains("report") && FindText.rowLabel(item).contains("backend/"))
            let from = FindText.transferFrom(items: 5, folders: 3, root: "~/dev/school")
            #expect(from.contains("5") && from.contains("3") && from.contains("~/dev/school"), "\(language): \(from)")
            #expect(FindText.transferNested(2).contains("2"))
            let numbered = FindText.transferNumbered(4, example: "report (1)")
            #expect(numbered.contains("4") && numbered.contains("report (1)"), "\(language): \(numbered)")
            let status = StatusLine.item(for: .entry(item.entry), folder: item.relativeFolder)
            assertNoRawKey(status?.detail(maxRank: 2), language, "status")
        }
    }
}
