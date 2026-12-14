import Foundation
import Testing
@testable import BrowserCore

/// 038: the tooltips' texts (SC-002) and the builders the app sets them from.
@Suite struct TooltipTextTests {
    static let tipKeys = LocalizationTests.english.strings.keys.filter { $0.hasPrefix("tip.") }.sorted()

    @Test(arguments: LanguageSettings.ids)
    func everyTipIsInEveryLanguage(_ lang: String) {
        #expect(Self.tipKeys.count > 150)
        let table = LocalizationTests.table(lang)
        for key in Self.tipKeys {
            let value = table.strings[key]
            #expect(value?.isEmpty == false, "\(lang): \(key) missing")
            #expect(value != key, "\(lang): \(key) untranslated")
            #expect(L10n.tr(key, language: lang) != key, "\(lang): \(key) doesn't resolve")
        }
    }

    @Test func translatedLanguagesDifferFromEnglish() {
        for lang in ["de", "es", "es-419", "fr", "ko", "nl", "pt-BR", "ru", "zh-Hans", "zh-Hant"] {
            let table = LocalizationTests.table(lang)
            let same = Self.tipKeys.filter { table.strings[$0] == LocalizationTests.english.strings[$0] }
            #expect(same.isEmpty, "\(lang): left in English: \(same)")
        }
    }

    @Test func britishAndAustralianSpellOnlyDifferently() {
        for lang in ["en-GB", "en-AU"] {
            let table = LocalizationTests.table(lang)
            for key in Self.tipKeys {
                let english = LocalizationTests.english.strings[key] ?? ""
                let local = table.strings[key] ?? ""
                #expect(local.replacingOccurrences(of: "favourite", with: "favorite")
                    .replacingOccurrences(of: "colour", with: "color")
                    .replacingOccurrences(of: "the Bin", with: "the Trash")
                    .replacingOccurrences(of: "no Bin", with: "no Trash") == english, "\(lang): \(key)")
            }
        }
    }

    // MARK: Builders

    @Test func keysAreNamedAsMenusShowThem() {
        #expect(TooltipText.keyName("\r") == "↩")
        #expect(TooltipText.keyName("\u{1b}") == "Esc")
        #expect(TooltipText.keyName("n", command: true) == "⌘N")
        #expect(TooltipText.keyName("s") == "S")
        #expect(TooltipText.keyName("") == nil)
        #expect(TooltipText.with("Cancel", key: "Esc") == "Cancel Esc")
        #expect(TooltipText.with("Cancel", key: nil) == "Cancel")
    }

    @Test func functionKeysSayWhatTheyDoAndTheirKey() {
        let context = FunctionKeyContext(hasFolder: true, cursorOnItem: true, cursorOnFile: true, hasCommandItems: true,
                                         canStartTransfer: true, isRemote: false, remoteConnected: false)
        let plain = FunctionKeyBar.cells(shift: false, context: context)
        #expect(plain.first { $0.number == 5 }?.tooltip == "Copy the selected items to the other pane F5")
        #expect(plain.first { $0.number == 8 }?.tooltip == "Move the selected items to the Trash F8")
        // 049: built on local tabs.
        #expect(plain.first { $0.number == 7 }?.tooltip == "Create a folder here F7")
        let shift = FunctionKeyBar.cells(shift: true, context: context)
        #expect(shift.first { $0.number == 3 }?.tooltip == "⇧F3: no command")
        let server = FunctionKeyContext(hasFolder: true, cursorOnItem: true, cursorOnFile: true, hasCommandItems: true,
                                        canStartTransfer: true, isRemote: true, remoteConnected: true)
        let remote = FunctionKeyBar.cells(shift: false, context: server)
        #expect(remote.first { $0.number == 5 }?.tooltip == "Download the selected items to the other pane F5")
        #expect(remote.first { $0.number == 8 }?.tooltip == "Delete the selected items from the server F8")
        // 035's note wins: it says why the key is dimmed.
        let note = FunctionKeyCell(number: 5, shift: false, action: .copy, enabled: false, note: TreeText.chooseOneFolder)
        #expect(note.tooltip == TreeText.chooseOneFolder)
    }

    @Test(arguments: LanguageSettings.ids)
    func functionKeyTooltipsResolveInEveryLanguage(_ lang: String) {
        L10n.$languageOverride.withValue(lang) {
            let context = FunctionKeyContext(hasFolder: true, cursorOnItem: true, hasCommandItems: true,
                                             canStartTransfer: true, isRemote: false, remoteConnected: false)
            var cells = FunctionKeyBar.cells(shift: false, context: context) + FunctionKeyBar.cells(shift: true, context: context)
            cells += FunctionKeyBar.viewerCells(ViewerKeyState(mode: .text, wrap: true, hasMedia: false))
            cells += FunctionKeyBar.editorCells(canSave: true)
            for cell in cells { #expect(!cell.tooltip.contains("tip."), "\(lang): \(cell.tooltip)") }
        }
    }

    @Test func conflictsPoliciesAndDeleteRoutes() {
        #expect(TooltipText.conflict(.skip) == "Leave the existing item and go on S")
        #expect(TooltipText.conflict(.cancel) == "Cancel Esc")
        for answer in ConflictAnswer.allCases { #expect(!TooltipText.conflict(answer).hasPrefix("tip.")) }
        #expect(TooltipText.policy(.overwriteOlder) == "Replace an existing item only when it is older")
        #expect(TooltipText.delete(.trash).hasSuffix(" ↩"))
        #expect(TooltipText.delete(.permanent) == "Delete the items for good; this can’t be undone ↩")
    }

    @Test func permissionBoxesNameTheirBit() {
        #expect(TooltipText.permissionBox(who: 0, what: 0) == "Owner Read (400)")
        #expect(TooltipText.permissionBox(who: 1, what: 1) == "Group Write (020)")
        #expect(TooltipText.permissionBox(who: 2, what: 2) == "Others Execute (001)")
    }

    @Test func theConnectionItemFollowsItsState() {
        #expect(TooltipText.connection(ConnectionStatus(text: RemoteText.connected, isAction: false)) == "Connected to the server")
        #expect(TooltipText.connection(ConnectionStatus(text: RemoteText.disconnected, isAction: true))
            == "Connect to the server again ⌘R")
        #expect(TooltipText.connection(ConnectionStatus(text: RemoteText.notConnected, isAction: true)) == "Connect to the server")
        #expect(TooltipText.git(.branch("main")) == "Git branch main")
    }
}
