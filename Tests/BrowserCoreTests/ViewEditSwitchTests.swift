import Darwin
import Foundation
import Testing
@testable import BrowserCore

/// 011: the viewer ⇄ editor switch rules (temp folders only).
@Suite struct ViewEditSwitchTests {
    func write(_ tree: TempTree, _ name: String, _ bytes: [UInt8]) throws -> URL {
        let url = tree.root.appending(path: name, directoryHint: .notDirectory)
        try Data(bytes).write(to: url)
        return url
    }

    func refusal(_ url: URL) -> SwitchRefusal? {
        if case .failure(let reason) = ViewEditSwitch.prepareEditor(at: url) { return reason }
        return nil
    }

    // MARK: prepareEditor

    @Test func acceptsTextALinkAndAnEmptyFile() throws {
        let tree = try TempTree()
        let url = try write(tree, "notes.txt", Array("one\r\ntwo\r\n".utf8))
        let start = try ViewEditSwitch.prepareEditor(at: url).get()
        #expect(start.decoded.text == "one\r\ntwo\r\n")
        #expect(start.decoded.lineEnding == .crlf)
        #expect(start.head.totalSize == 10)
        #expect(start.stamp == FileStamp.read(url))

        try tree.link("link.txt", to: url.path)
        let viaLink = try ViewEditSwitch.prepareEditor(at: tree.root.appending(path: "link.txt")).get()
        #expect(viaLink.decoded.text == start.decoded.text)

        let empty = try write(tree, "empty", [])
        #expect(try ViewEditSwitch.prepareEditor(at: empty).get().decoded.text == "")
    }

    @Test func refusesEachReason() throws {
        let tree = try TempTree()
        #expect(refusal(try write(tree, "bin", [0x7F, 0x45, 0x4C, 0x46, 0x00, 0x01])) == .notEditable(.binary))
        #expect(refusal(try write(tree, "latin", Array("caf".utf8) + [0xE9, 0x0A])) == .notEditable(.notUnicode))
        #expect(refusal(try write(tree, "odd16", [0xFF, 0xFE, 0x41, 0x00, 0x42])) == .notEditable(.wouldChange))
        let big = try tree.file("big.txt", bytes: 0)
        try Data(repeating: 0x61, count: EditLimits.maxBytes + 1).write(to: big)
        #expect(refusal(big) == .notEditable(.tooLarge(limit: EditLimits.maxBytes)))

        let locked = try write(tree, "locked.txt", Array("hi\n".utf8))
        chmod(locked.path, 0o444)
        #expect(refusal(locked) == .notEditable(.notWritable))

        let secret = try write(tree, "secret.txt", Array("hi\n".utf8))
        chmod(secret.path, 0o000)
        if access(secret.path, R_OK) != 0 { // root could still read it
            #expect(refusal(secret) == .unreadable)
        }

        #expect(refusal(tree.root.appending(path: "gone.txt")) == .missing)
        #expect(refusal(try tree.folder("sub")) == .notAFile)
    }

    @Test func stampIsTheOneBeforeTheBytes() throws {
        let tree = try TempTree()
        let url = try write(tree, "a.txt", Array("a\n".utf8))
        let start = try ViewEditSwitch.prepareEditor(at: url).get()
        try Data("ab\n".utf8).write(to: url)
        // 010's save check now sees a different file and asks.
        #expect(FileStamp.read(url) != start.stamp)
        #expect(throws: SaveError.changedOnDisk) {
            try AtomicSave.save(Data("x".utf8), to: url, expected: start.stamp)
        }
    }

    @Test func noticesAndAnnouncements() {
        #expect(SwitchRefusal.notEditable(.binary).notice == "Can't edit: binary file")
        #expect(SwitchRefusal.notEditable(.tooLarge(limit: EditLimits.maxBytes)).notice == "Can't edit: larger than 4.00 MB")
        #expect(SwitchRefusal.notEditable(.notUnicode).notice == "Can't edit: not UTF-8 or UTF-16")
        #expect(SwitchRefusal.notEditable(.wouldChange).notice == "Can't edit: can't be saved back unchanged")
        #expect(SwitchRefusal.notEditable(.notWritable).notice == "Can't edit: you can't write to this file")
        #expect(SwitchRefusal.missing.notice == "Can't edit: the file is no longer there")
        #expect(SwitchRefusal.unreadable.notice == "Can't edit: permission denied")
        #expect(SwitchRefusal.notAFile.notice == "Can't edit: not a file")
        #expect(FileViewMode.editor.announcement(name: "notes.txt") == "Editing notes.txt")
        #expect(FileViewMode.viewer.announcement(name: "notes.txt") == "Viewing notes.txt")
        #expect(FileViewMode.viewer.label == "View" && FileViewMode.editor.label == "Edit")
        #expect(FileViewMode.viewer.switchTitle == "Switch to Editor")
        #expect(FileViewMode.editor.switchTitle == "Switch to Viewer")
    }

    // MARK: TextPlace

    let text = (1...100).map { "line \($0)" }.joined(separator: "\n") as NSString

    @Test func unchangedTextKeepsThePlace() {
        let place = TextPlace(topLine: 40, visibleLines: 30, selectionStart: 400, selectionLength: 7)
        #expect(place.restored(in: text, caretIntoView: false) == place)
        #expect(place.restored(in: text, caretIntoView: true) == place)
    }

    @Test func shorterTextClampsEverything() {
        let short = "a\nb\nc" as NSString
        let place = TextPlace(topLine: 40, visibleLines: 30, selectionStart: 400, selectionLength: 7)
        let restored = place.restored(in: short, caretIntoView: false)
        #expect(restored.topLine == 2)
        #expect(restored.selectionStart == 5 && restored.selectionLength == 0)
        let partly = TextPlace(topLine: 0, visibleLines: 3, selectionStart: 2, selectionLength: 50).restored(in: short, caretIntoView: false)
        #expect(partly.selectionStart == 2 && partly.selectionLength == 3)
        #expect(TextPlace.top.restored(in: "" as NSString, caretIntoView: true) == .top)
    }

    @Test func caretComesIntoViewOnlyWhenEmptyAndOffScreen() {
        // The viewer's default caret (offset 0) while lines 40–69 are shown.
        let offScreen = TextPlace(topLine: 40, visibleLines: 30, selectionStart: 0, selectionLength: 0)
        let moved = offScreen.restored(in: text, caretIntoView: true)
        #expect(moved.selectionStart == LineMap(text).starts[40] && moved.selectionLength == 0)
        #expect(offScreen.restored(in: text, caretIntoView: false).selectionStart == 0)
        // A selection is kept even off screen.
        let selected = TextPlace(topLine: 40, visibleLines: 30, selectionStart: 0, selectionLength: 4)
        #expect(selected.restored(in: text, caretIntoView: true) == selected)
        // An on-screen caret stays.
        let onScreen = TextPlace(topLine: 0, visibleLines: 30, selectionStart: 12, selectionLength: 0)
        #expect(onScreen.restored(in: text, caretIntoView: true) == onScreen)
    }

    @Test func neverSplitsASurrogatePairOrACRLF() {
        let emoji = "a😀b" as NSString // 😀 is two UTF-16 units at 1–2
        let inside = TextPlace(topLine: 0, visibleLines: 1, selectionStart: 2, selectionLength: 0).restored(in: emoji, caretIntoView: false)
        #expect(inside.selectionStart == 1)
        let crlf = "a\r\nb" as NSString
        let between = TextPlace(topLine: 0, visibleLines: 2, selectionStart: 2, selectionLength: 0).restored(in: crlf, caretIntoView: false)
        #expect(between.selectionStart == 1)
        let ending = TextPlace(topLine: 0, visibleLines: 2, selectionStart: 0, selectionLength: 2).restored(in: emoji, caretIntoView: false)
        #expect(ending.selectionStart == 0 && ending.selectionLength == 1)
    }

    // MARK: Rows

    @Test func rowsCarryF6() {
        let viewer = FunctionKeyBar.viewerCells(ViewerKeyState(mode: .hex, wrap: false, hasMedia: true))
        #expect(viewer.first { $0.number == 6 }?.action == .switchToEditor)
        let readOnlyEditor = FunctionKeyBar.viewerCells(ViewerKeyState(mode: .text, wrap: false, hasMedia: false), switchTo: .viewer)
        #expect(readOnlyEditor.first { $0.number == 6 }?.label == "View")
        #expect(readOnlyEditor.first { $0.number == 6 }?.accessibilityLabel == "F6, View")
        let editor = FunctionKeyBar.editorCells(canSave: true)
        #expect(editor.first { $0.number == 6 }.map { $0.action == .switchToViewer && $0.enabled } == true)
        #expect(FunctionKeyAction.switchToEditor.isBuilt && FunctionKeyAction.switchToViewer.isBuilt)
    }
}
