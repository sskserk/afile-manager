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

    // MARK: 030 SFTP connections

    /// Every 030 sentence built from parts or counts, in every language: no raw key, the numbers shown. Hosts
    /// have no dots here, so the raw-key pattern can't mistake one for a key.
    @Test(arguments: LanguageSettings.ids)
    func sftpSentencesHaveNoRawKeys(language: String) {
        L10n.$languageOverride.withValue(language) {
            let context = RemoteErrorContext(name: "prod", host: "server", user: "deploy", port: 2222, timeout: 15,
                                             path: "/srv/site")
            let change = HostKeyChange(host: "[server]:2222", keyType: "ED25519", fingerprint: "SHA256:abc",
                                       file: "/Users/u/.ssh/known_hosts", line: 12)
            let errors: [RemoteError] = [
                .unknownHost, .refused, .timeout, .noRoute, .signInRefused, .hostKeyChanged(change), .hostKeyNotTrusted,
                .noSFTP, .keyUnreadable("/k"), .keychainUnreadable, .noAgent, .connectionLost, .notFound("/a"),
                .permissionDenied("/a"), .noSpace("/a"), .notADirectory("/a"), .exists("/a"), .startFolderNotFound("/a"),
                .unusableName("a"), .noShell, .cancelled, .failed("/a"), .connection("odd"), .connection(""),
            ]
            for error in errors { assertNoRawKey(RemoteText.message(error, context), language, "error \(error)") }
            for count in [0, 1, 2, 5, 21] {
                let status = RemoteText.statusCount(connections: count, groups: count)
                assertNoRawKey(status, language, "status \(count)")
                #expect(status.contains(L10n.number(count)), "\(language): \(status)")
                assertNoRawKey(RemoteText.groupRowLabel("Work", count: count), language, "group row")
                assertNoRawKey(RemoteText.deleteGroupQuestion("Work", count: count), language, "delete group")
                assertNoRawKey(RemoteText.unreadableLines(count), language, "unreadable")
                let quit = L10n.tr("sftp.term.quitQuestion", CopyText.count(count, .sshSession))
                assertNoRawKey(quit, language, "quit")
                #expect(quit.contains(L10n.number(count)), "\(language): \(quit)")
            }
            let connection = Connection(name: "prod", host: "server", port: 2222, user: "deploy",
                                        auth: .keyFile(path: "/Users/u/.ssh/id_ed25519", savePassphrase: false),
                                        startFolder: "/var/www", lastUsed: Date(timeIntervalSince1970: 1_764_597_780))
            for auth in [ConnectionAuth.password(storage: .keychain), .password(storage: .ask), .agent] {
                assertNoRawKey(RemoteText.signInSummary(auth), language, "sign-in")
            }
            assertNoRawKey(RemoteText.infoLine(connection, home: "/Users/u"), language, "info line")
            assertNoRawKey(RemoteText.rowLabel(connection), language, "row label")
            assertNoRawKey(RemoteText.lastUsed(nil), language, "never")
            assertNoRawKey(RemoteText.headerTooltip(connection, path: "/srv"), language, "header tooltip")
            assertNoRawKey(RemoteText.tabTitle(path: "/srv/site", connection: "prod"), language, "tab title")
            assertNoRawKey(RemoteText.tabAccessibilityLabel(path: "/srv/site", connection: "prod"), language, "tab label")
            for issue in ConnectionIssue.allCases { assertNoRawKey(RemoteText.issue(issue), language, "issue \(issue)") }
            let question = HostKeyQuestion(host: "server", port: 2222, keyType: "ED25519", fingerprint: "SHA256:abc")
            assertNoRawKey(RemoteText.hostKeyTitle(question), language, "host key title")
            assertNoRawKey(RemoteText.hostKeyLine(question), language, "host key line")
            assertNoRawKey(RemoteText.hostKeyChangedBody(change, home: "/Users/u"), language, "changed body")
            #expect(RemoteText.hostKeyChangedBody(change, home: "/Users/u").contains(L10n.number(12)))
            assertNoRawKey(RemoteText.passwordTitle(user: "deploy", host: "server"), language, "password title")
            assertNoRawKey(RemoteText.passphraseTitle("/Users/u/.ssh/id", home: "/Users/u"), language, "passphrase title")
            for key in ["sftp.state.connected", "sftp.state.connecting", "sftp.state.notConnected", "sftp.state.disconnected",
                        "sftp.state.reconnect", "sftp.state.connect", "sftp.tab.connections", "sftp.menu.all", "sftp.menu.new",
                        "sftp.empty", "sftp.drop.copyOnServer", "sftp.quickView.unavailable", "sftp.column.rights"] {
                assertNoRawKey(L10n.tr(key), language, key)
            }
            for key in ["sftp.placeholder", "sftp.loading", "sftp.notice.connecting", "sftp.ax.connecting",
                        "sftp.ax.connected", "sftp.ax.disconnected", "sftp.progress.downloading"] {
                assertNoRawKey(L10n.tr(key, "prod"), language, key)
            }
            assertNoRawKey(L10n.tr("sftp.term.portNote", "2222"), language, "port note")
            // 030 approved mockups (Phases 4 and 6): composed and counted sentences.
            for minutes in [0, 1, 2, 5, 21, 61] {
                let since = Date(timeIntervalSince1970: 0)
                let text = RemoteText.lostBar(since: since, now: since.addingTimeInterval(Double(minutes) * 60 + 5))
                assertNoRawKey(text, language, "lost bar \(minutes)")
                if minutes > 0 { #expect(text.contains(L10n.number(minutes)), "\(language): \(text)") }
            }
            for count in [1, 2, 4, 5, 21] {
                for text in [RemoteText.forOthers(count), RemoteText.keptOriginals(count)] {
                    assertNoRawKey(text, language, "counted \(count)")
                    #expect(text.contains(L10n.number(count)) || count == 1, "\(language): \(text)")
                }
            }
            for direction in [TransferDirection.upload, .download] {
                for move in [false, true] {
                    let what = RemoteText.transferWhat(files: 3, folders: 0, bytes: 24_600_000)
                    let title = RemoteText.transferTitle(direction, move: move, what: what, connection: "Build server")
                    assertNoRawKey(title, language, "transfer title")
                    #expect(title.contains("Build server") && title.contains(L10n.number(3)), "\(language): \(title)")
                    assertNoRawKey(RemoteText.progressTitle(direction, move: move, connection: "Build server"), language, "progress")
                    assertNoRawKey(RemoteText.transferButton(direction, move: move), language, "button")
                }
                var progress = TransferProgress()
                progress.filesDone = 2
                progress.filesTotal = 3
                progress.bytesDone = 14_100_000
                progress.bytesTotal = 24_600_000
                assertNoRawKey(RemoteText.progressCounts(progress), language, "counts")
                assertNoRawKey(RemoteText.backgroundNotice(direction, progress), language, "background")
                assertNoRawKey(RemoteText.clashTitle("config", direction: direction, connection: "Build server",
                                                     localFolder: "/Users/u/x", home: "/Users/u"), language, "clash title")
                let labels = RemoteText.clashLabels(direction)
                assertNoRawKey(labels.existing + labels.incoming, language, "clash labels")
            }
            assertNoRawKey(RemoteText.transferWhat(files: 2, folders: 1, bytes: nil), language, "what")
            assertNoRawKey(RemoteText.rateLine(perSecond: 3_200_000, secondsLeft: 4), language, "rate")
            for policy in ExistsPolicy.allCases { assertNoRawKey(RemoteText.existsLabel(policy), language, "exists") }
            assertNoRawKey(RemoteText.keepBothNote("config (1)"), language, "keep both")
            assertNoRawKey(RemoteText.appeared("a"), language, "appeared")
            assertNoRawKey(RemoteText.sizeMismatch("a"), language, "size")
            assertNoRawKey(RemoteText.opening("access", connection: "Build server"), language, "opening")
            assertNoRawKey(RemoteText.connectingHost("server"), language, "connecting")
            let keyed = Connection(name: "b", host: "h", user: "deploy", auth: .keyFile(path: "/Users/u/.ssh/id", savePassphrase: false))
            assertNoRawKey(RemoteText.signingIn(keyed, home: "/Users/u"), language, "signing in key")
            #expect(RemoteText.signingIn(keyed, home: "/Users/u").contains("~/.ssh/id"))
            assertNoRawKey(RemoteText.signingIn(Connection(name: "b", host: "h", user: "pi"), home: "/Users/u"), language, "signing in")
            assertNoRawKey(RemoteText.hostKeyChangedTitle("Web prod"), language, "changed title")
            assertNoRawKey(RemoteText.hostKeyChangedFix("ssh-keygen -R server"), language, "fix")
            for box in [PromptBox.saveInKeychain, .replaceSaved, .savePassphrase] { assertNoRawKey(box.title, language, "box") }
            for key in ["sftp.signInFailed.title", "sftp.signInFailed.saved", "sftp.signInFailed.typed",
                        "sftp.password.askEachTime"] {
                assertNoRawKey(L10n.tr(key, "pi@server"), language, key)
            }
            for key in ["sftp.hostKey.keyType", "sftp.hostKey.fingerprint", "sftp.passphrase.rejected", "sftp.hostKeyChanged.saved",
                        "sftp.hostKeyChanged.now", "sftp.hostKeyChanged.unknown", "sftp.lost.justNow", "sftp.tabMenu.disconnect",
                        "sftp.tabMenu.duplicate", "keys.download", "keys.upload", "sftp.transfer.from", "sftp.transfer.to",
                        "sftp.transfer.ifExists", "sftp.transfer.keepDates", "sftp.transfer.keepPermissions",
                        "sftp.transfer.busy", "sftp.progress.preparing", "sftp.progress.background", "sftp.clash.keepBoth",
                        "sftp.signInFailed.replace"] {
                assertNoRawKey(L10n.tr(key), language, key)
            }
            // 030 US3 (Phase 5): the Connections tab's composed and counted sentences.
            for count in [0, 1, 2, 5, 21] {
                let text = RemoteText.groupCount(count)
                assertNoRawKey(text, language, "group count \(count)")
                #expect(text.contains(L10n.number(count)), "\(language): \(text)")
            }
            let password = SecretKey.password(host: "server", user: "deploy", port: 22)
            let passphrase = SecretKey.passphrase(keyPath: "/k")
            for keys in [[password], [passphrase], [password, passphrase]] {
                assertNoRawKey(RemoteText.deleteKeychainBox(keys), language, "keychain box")
            }
            #expect(Set([RemoteText.deleteKeychainBox([password]), RemoteText.deleteKeychainBox([passphrase]),
                         RemoteText.deleteKeychainBox([password, passphrase])]).count == 3)
            assertNoRawKey(RemoteText.deleteTitle("prod"), language, "delete title")
            assertNoRawKey(RemoteText.inUseQuestion("prod"), language, "in use")
            assertNoRawKey(RemoteText.importFailed("prod"), language, "import failed")
            #expect(RemoteText.importFailed("prod").contains("prod"))
            assertNoRawKey(RemoteText.testOK(home: "/home/deploy"), language, "test ok")
            var browser = ConnectionsBrowser()
            browser.show(ConnectionList(groups: [ConnectionGroup(name: "Work")], connections: [connection]))
            assertNoRawKey(browser.infoLine(home: "/Users/u"), language, "group info line")
            for key in ["sftp.menu.edit", "sftp.delete.disconnectAndDelete", "sftp.group.rename", "sftp.group.new",
                        "sftp.group.defaultName", "sftp.rename.title", "sftp.rename.group", "sftp.rename.noGroup",
                        "sftp.issue.duplicateGroup", "sftp.ctx.newGroup", "sftp.ctx.connect", "sftp.ctx.connectNewTab",
                        "sftp.ctx.edit", "sftp.ctx.duplicate", "sftp.ctx.rename", "sftp.ctx.delete", "sftp.ctx.copyAddress",
                        "sftp.ctx.clearLastUsed", "sftp.sheet.import", "sftp.sheet.importNone", "sftp.sheet.test",
                        "sftp.sheet.testing", "sftp.menu.goConnections", "keys.duplicate", "keys.newGroup",
                        "keys.newConnection"] {
                assertNoRawKey(L10n.tr(key), language, key)
            }
            for action in FunctionKeyAction.allCases where action.connectionsKey != nil {
                assertNoRawKey(action.label, language, "key \(action)")
            }
            let entry = Entry(url: RemoteURL.make(RemoteRef(connection: connection.id, path: "/srv/a.txt")), name: "a.txt",
                              kind: .file, size: 1_234, modified: nil, isHidden: false)
            for row in RemoteText.infoSection(entry, connection: connection).rows {
                assertNoRawKey(row.label, language, "info row")
            }
        }
    }
}
