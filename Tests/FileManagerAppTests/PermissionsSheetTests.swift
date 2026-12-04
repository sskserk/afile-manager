import AppKit
@testable import BrowserCore
import Testing
@testable import FileManagerApp

// 031 follow-up FT-004, FT-005 (T031): the Permissions and Info dialog, driven in-process on an offscreen window.

@Suite("Permissions dialog", .serialized) @MainActor
struct PermissionsSheetTests {
    static func facts(size: String? = "12 bytes", hasFolders: Bool = false, several: Bool = false, count: Int = 1)
        -> PermissionsSheet.Facts {
        PermissionsSheet.Facts(title: "a.txt", place: "u@h:/srv/a.txt", size: size, modified: "1 Dec 2026",
                               owner: "tester (1000) · staff (20)", hasFolders: hasFolders, hasLinks: false,
                               several: several, count: count)
    }

    /// The dialog up on an offscreen window, held only by itself, and what it answered.
    @MainActor
    final class Rig {
        let driver = SheetDriver()
        let sheet: Weak<PermissionsSheet>

        init(_ facts: PermissionsSheet.Facts = PermissionsSheetTests.facts(), modes: [UInt16] = [0o644],
             onCalculate: ((@escaping (String) -> Void) -> Void)? = nil) {
            TestApp.start()
            let box = Box()
            sheet = driver.presentDropping({ () -> PermissionsSheet in
                let sheet = PermissionsSheet(facts: facts, modes: modes)
                sheet.onCalculate = onCalculate
                return sheet
            }) { sheet, window in sheet.present(on: window) { box.answers.append($0) } }
            self.box = box
        }

        private let box: Box
        final class Box { var answers: [PermissionsSheet.Answer?] = [] }
        var answered: [PermissionsSheet.Answer?] { box.answers }

        func box(_ who: String, _ what: String) -> NSButton? {
            driver.control(labelled: L10n.tr(who) + " " + L10n.tr(what)) as? NSButton
        }

        var octal: NSTextField? { driver.control(labelled: L10n.tr("srv.perm.octal")) as? NSTextField }
        var labels: [String] { driver.labels() }
        var apply: NSButton? {
            driver.defaultButton
        }
    }

    @Test func clickingABoxUpdatesTheOctalTheNoteAndApply() throws {
        let rig = Rig()
        #expect(rig.octal?.stringValue == "0644")
        #expect(rig.labels.contains("rw-r--r--"))
        #expect(rig.apply?.isEnabled == false, "nothing changed yet")
        let box = try #require(rig.box("srv.perm.ownerRow", "srv.perm.execute"))
        #expect(box.state == .off)
        SheetDriver.press(box)
        #expect(box.state == .on)
        #expect(rig.octal?.stringValue == "0744")
        #expect(rig.labels.contains("rwxr--r--"))
        #expect(rig.apply?.isEnabled == true)
        rig.driver.endAll()
    }

    @Test func typingOctalUpdatesTheBoxes() throws {
        let rig = Rig()
        let field = try #require(rig.octal)
        SheetDriver.type("755", into: field)
        #expect(rig.box("srv.perm.ownerRow", "srv.perm.execute")?.state == .on)
        #expect(rig.box("srv.perm.group", "srv.perm.execute")?.state == .on)
        #expect(rig.box("srv.perm.others", "srv.perm.write")?.state == .off)
        #expect(rig.labels.contains("rwxr-xr-x"))
        #expect(field.stringValue == "755", "typing isn't overwritten")
        #expect(rig.apply?.isEnabled == true)
        // Not octal: nothing changes.
        SheetDriver.type("79", into: field)
        #expect(rig.box("srv.perm.ownerRow", "srv.perm.execute")?.state == .on)
        rig.driver.endAll()
    }

    @Test func aMixedBoxCyclesThroughOnOffAndBack() throws {
        let rig = Rig(Self.facts(several: true, count: 2), modes: [0o644, 0o664])
        let box = try #require(rig.box("srv.perm.group", "srv.perm.write"))
        #expect(box.state == .mixed)
        #expect(rig.octal?.stringValue == "06?4")
        #expect(rig.labels.contains(L10n.tr("srv.perm.mixed")))
        SheetDriver.press(box)
        #expect(box.state == .on)
        #expect(rig.octal?.stringValue == "0664")
        SheetDriver.press(box)
        #expect(box.state == .off)
        #expect(rig.octal?.stringValue == "0644")
        SheetDriver.press(box)
        #expect(box.state == .mixed)
        #expect(rig.octal?.stringValue == "06?4")
        #expect(rig.apply?.isEnabled == false, "back as each item is")
        // A box that isn't mixed only goes on and off.
        let other = try #require(rig.box("srv.perm.others", "srv.perm.read"))
        SheetDriver.press(other)
        SheetDriver.press(other)
        #expect(other.state == .on)
        rig.driver.endAll()
    }

    @Test func applyReturnsTheEdit() throws {
        let rig = Rig()
        try autoreleasepool {
            SheetDriver.press(try #require(rig.box("srv.perm.group", "srv.perm.write")))
            let apply = try #require(rig.apply)
            #expect(apply.title == L10n.tr("srv.perm.apply"))
            SheetDriver.press(apply)
        }
        let answer = try #require(rig.answered.first ?? nil)
        #expect(answer.edit.octalText == "0664")
        #expect(answer.edit.applied(to: 0o644, isFolder: false, onlyFoldersX: true) == 0o664)
        #expect(answer.recursive == false)
        #expect(rig.driver.sheet == nil, "the sheet ended")
        #expect(rig.sheet.value == nil, "and let go of the dialog")
    }

    @Test func returnAppliesOnlyWhenSomethingChanged() throws {
        let rig = Rig()
        rig.driver.pressReturn()
        #expect(rig.answered.isEmpty, "Apply is dimmed")
        SheetDriver.press(try #require(rig.box("srv.perm.others", "srv.perm.write")))
        rig.driver.pressReturn()
        #expect(rig.answered.count == 1)
        #expect(rig.answered.first??.edit.octalText == "0646")
    }

    @Test func cancelAndEscapeReturnNothing() {
        let rig = Rig()
        rig.driver.click(L10n.tr("common.cancel"))
        #expect(rig.answered.count == 1 && rig.answered[0] == nil)
        #expect(rig.driver.sheet == nil)
        let esc = Rig()
        esc.driver.pressEscape()
        #expect(esc.answered.count == 1 && esc.answered[0] == nil)
        #expect(esc.driver.sheet == nil)
    }

    @Test func folderOptions() throws {
        let rig = Rig(Self.facts(hasFolders: true), modes: [0o755])
        #expect(rig.apply?.isEnabled == false)
        rig.driver.click(L10n.tr("srv.perm.recursive"))
        #expect(rig.apply?.isEnabled == true, "recursive alone is a change")
        rig.driver.click(L10n.tr("srv.perm.onlyFoldersX"))
        SheetDriver.press(try #require(rig.apply))
        let answer = try #require(rig.answered.first ?? nil)
        #expect(answer.recursive == true)
        #expect(answer.onlyFoldersX == false)
    }

    @Test func folderOptionsDefaults() throws {
        let rig = Rig(Self.facts(hasFolders: true), modes: [0o755])
        SheetDriver.press(try #require(rig.box("srv.perm.others", "srv.perm.read")))
        SheetDriver.press(try #require(rig.apply))
        let answer = try #require(rig.answered.first ?? nil)
        #expect(answer.recursive == false)
        #expect(answer.onlyFoldersX == true, "X is on by default")
    }

    @Test func calculateFillsTheSize() throws {
        var fill: ((String) -> Void)?
        let rig = Rig(Self.facts(size: nil)) { fill = $0 }
        let calculate = try #require(rig.driver.button(L10n.tr("srv.perm.calculate")))
        SheetDriver.press(calculate)
        #expect(calculate.isEnabled == false)
        #expect(rig.labels.contains(L10n.tr("srv.size.calculatingShort")))
        let give = try #require(fill)
        give("1.2 MB")
        #expect(rig.labels.contains("1.2 MB"))
        #expect(calculate.isHidden)
        rig.driver.endAll()
    }

    @Test func severalItemsTitleTheButton() {
        let rig = Rig(Self.facts(several: true, count: 3), modes: [0o644, 0o644, 0o600])
        #expect(rig.driver.button(L10n.tr("srv.perm.applyItems", CopyText.count(3, .menuItem))) != nil)
        rig.driver.endAll()
    }

    @Test(arguments: [false, true])
    func theDialogIsAsTallAsItsContent(folders: Bool) throws {
        let rig = Rig(Self.facts(size: folders ? nil : "1 KB", hasFolders: folders), modes: [0o644])
        let sheet = try rig.driver.requireSheet()
        let heights = SheetDriver.heights(of: sheet)
        #expect(abs(heights.content - heights.fitting) < 1, "content \(heights.content), fitting \(heights.fitting)")
        rig.driver.endAll()
    }
}
