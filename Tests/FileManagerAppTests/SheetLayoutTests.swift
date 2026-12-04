import AppKit
@testable import BrowserCore
import Testing
@testable import FileManagerApp

// 031 follow-up FT-005 (T032): every custom sheet panel is exactly as tall as its content once it is up, so no empty
// gap opens between its rows (the Permissions dialog's fixed height did, T028).

@Suite("Sheets fit their content", .serialized) @MainActor
struct SheetLayoutTests {
    enum Kind: String, CaseIterable {
        case permissions, permissionsFolders, operationProgress, transferProgress, download, connection, connectionEdit,
             copy, copyProgress, clash, delete, deleteProgress, selectPattern, findForm
    }

    /// Presents one of each the way the app does; the object is returned to keep it for the check.
    static func present(_ kind: Kind, on window: NSWindow, folder: TempFolder) -> AnyObject {
        switch kind {
        case .permissions:
            let sheet = PermissionsSheet(facts: PermissionsSheetTests.facts(), modes: [0o644])
            sheet.present(on: window) { _ in }
            return sheet
        case .permissionsFolders:
            let sheet = PermissionsSheet(facts: PermissionsSheetTests.facts(size: nil, hasFolders: true, several: true, count: 2),
                                         modes: [0o755, 0o700])
            sheet.present(on: window) { _ in }
            return sheet
        case .operationProgress:
            let sheet = OperationProgressSheet(title: "Deleting 3 items on Test")
            sheet.present(on: window)
            return sheet
        case .transferProgress:
            let sheet = TransferProgressSheet(title: "Uploading to Test")
            sheet.present(on: window)
            return sheet
        case .download:
            let sheet = DownloadSheet(title: "Opening a.log from Test", total: 10_000_000, file: folder("a.log"))
            sheet.present(on: window)
            return sheet
        case .connection, .connectionEdit:
            let connection = Connection(name: "Test", host: "h.invalid", user: "u")
            let sheet = kind == .connection ? ConnectionSheet(editing: nil, list: ConnectionList(), prefill: ConnectionDraft())
                : ConnectionSheet(editing: connection, list: ConnectionList(connections: [connection]), inUse: true)
            sheet.present(on: window) { _ in }
            return sheet
        case .copy:
            let dialog = CopyDialog(sources: [(url: folder("a.txt"), kind: .file)], sourceFolder: folder.url,
                                    destinationFolder: folder("to")) { _ in }
            dialog.present(on: window)
            return dialog
        case .copyProgress:
            let sheet = CopyProgressSheet(route: "/a → /b")
            window.beginSheet(sheet.panel, keeping: sheet)
            return sheet
        case .clash:
            let facts = ItemFacts(kind: .file, size: 1, modified: Date(timeIntervalSince1970: 0))
            let prompt = ClashPrompt(Clash(name: "a.txt", destination: folder("to/a.txt"), shape: .sameKind,
                                           existing: facts, incoming: facts)) { _ in }
            prompt.present(on: window)
            return prompt
        case .delete:
            let dialog = DeleteDialog(items: [DeleteItem(url: folder("a.txt"), kind: .file, size: 1)], routing: .permanent,
                                      folder: folder.url) { _ in }
            dialog.present(on: window)
            return dialog
        case .deleteProgress:
            let sheet = DeleteProgressSheet(mode: .permanent)
            window.beginSheet(sheet.panel, keeping: sheet)
            return sheet
        case .selectPattern:
            let dialog = SelectPatternDialog(adding: true, countMatches: { _ in 1 }) { _ in }
            dialog.present(on: window)
            return dialog
        case .findForm:
            let sheet = FindFileSheet()
            sheet.showForm(query: FindQuery(), context: FindScopeContext(currentFolder: folder.url, home: folder.url))
            window.beginSheet(sheet.panel, keeping: sheet)
            return sheet
        }
    }

    @Test(arguments: Kind.allCases)
    func asTallAsItsContent(kind: Kind) throws {
        let folder = try TempFolder(files: ["a.txt"], folders: ["to"])
        let driver = SheetDriver()
        let object = Self.present(kind, on: driver.host, folder: folder)
        defer { withExtendedLifetime(object) { driver.endAll() } }
        let sheet = try driver.requireSheet()
        let heights = SheetDriver.heights(of: sheet)
        #expect(abs(heights.content - heights.fitting) < 1,
                "\(kind): content \(heights.content) pt, fitting \(heights.fitting) pt")
        ScreenGuard.expectNothingOnScreen()
    }
}

extension SheetLayoutTests {
    /// The connection sheet's rows come and go (sign-in method, Advanced, issues): it fits after each.
    @Test func theConnectionSheetFollowsItsRows() throws {
        let driver = SheetDriver()
        let sheet = ConnectionSheet(editing: nil, list: ConnectionList(), prefill: ConnectionDraft())
        sheet.present(on: driver.host) { _ in }
        defer { withExtendedLifetime(sheet) { driver.endAll() } }
        let panel = try driver.requireSheet()
        func fits(_ step: String) {
            let heights = SheetDriver.heights(of: panel)
            #expect(abs(heights.content - heights.fitting) < 1, "\(step): \(heights.content) vs \(heights.fitting)")
        }
        fits("shown")
        let before = panel.frame.height
        let advanced = try #require(driver.buttons().first { $0.action == NSSelectorFromString("toggleAdvanced:") })
        SheetDriver.press(advanced)
        fits("Advanced open")
        #expect(panel.frame.height > before)
        SheetDriver.press(advanced)
        fits("Advanced closed")
        #expect(abs(panel.frame.height - before) < 1)
        let method = try #require(SheetDriver.views(NSSegmentedControl.self, in: panel.contentView).first)
        for segment in 0..<method.segmentCount {
            method.selectedSegment = segment
            _ = method.sendAction(method.action, to: method.target)
            fits("sign-in method \(segment)")
        }
    }
}
