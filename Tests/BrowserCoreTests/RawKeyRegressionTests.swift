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
}
