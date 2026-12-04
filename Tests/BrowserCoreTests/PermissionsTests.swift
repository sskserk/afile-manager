import Foundation
import Testing
@testable import BrowserCore

// 031 US3 (T006): Permissions and Info's math: the grid, the octal field, mixed bits and the X rule.

@Suite struct PermissionsTests {
    @Test func oneModeReadsBack() {
        let edit = PermissionEdit(modes: [0o644])
        #expect(edit.octalText == "0644")
        #expect(edit.rwxText == "rw-r--r--")
        #expect(edit.grid(0, 0) == .on && edit.grid(0, 1) == .on && edit.grid(0, 2) == .off)
        #expect(edit.grid(1, 0) == .on && edit.grid(1, 1) == .off)
        #expect(edit.grid(2, 0) == .on && edit.grid(2, 2) == .off)
        #expect(edit.applied(to: 0o644, isFolder: false, onlyFoldersX: false) == 0o644)
        #expect(!edit.differs(from: PermissionEdit(modes: [0o644])))
    }

    @Test func specialBitsShowInOctalAndRwx() {
        #expect(PermissionEdit(modes: [0o4755]).octalText == "4755")
        #expect(PermissionEdit(modes: [0o4755]).rwxText == "rwsr-xr-x")
        #expect(PermissionEdit(modes: [0o2750]).rwxText == "rwxr-s---")
        #expect(PermissionEdit(modes: [0o1777]).rwxText == "rwxrwxrwt")
        #expect(PermissionEdit(modes: [0o1776]).rwxText == "rwxrwxrwT")
        #expect(PermissionEdit(modes: [0o4644]).rwxText == "rwSr--r--")
    }

    /// Board 7.3: two files 0644 and 0600: group and others read differ.
    @Test func mixedBitsShowAsQuestionMarks() {
        let edit = PermissionEdit(modes: [0o644, 0o600])
        #expect(edit.octalText == "06??")
        #expect(edit.rwxText == nil)
        #expect(edit.grid(1, 0) == .mixed && edit.grid(2, 0) == .mixed)
        #expect(edit.grid(0, 0) == .on && edit.grid(0, 2) == .off)
        // Untouched, Apply leaves each as it was.
        #expect(edit.applied(to: 0o644, isFolder: false, onlyFoldersX: false) == 0o644)
        #expect(edit.applied(to: 0o600, isFolder: false, onlyFoldersX: false) == 0o600)
        // Owner execute ticked: 0744 and 0700 (spec US3-2).
        var changed = edit
        changed.set(0, 2, .on)
        #expect(changed.octalText == "07??")
        #expect(changed.differs(from: edit))
        #expect(changed.applied(to: 0o644, isFolder: false, onlyFoldersX: false) == 0o744)
        #expect(changed.applied(to: 0o600, isFolder: false, onlyFoldersX: false) == 0o700)
        // Clearing a mixed bit clears it everywhere.
        var cleared = edit
        cleared.set(2, 0, .off)
        #expect(cleared.applied(to: 0o644, isFolder: false, onlyFoldersX: false) == 0o640)
    }

    @Test func groupWriteTickedGivesOctal() {
        var edit = PermissionEdit(modes: [0o644])
        edit.set(1, 1, .on)
        #expect(edit.octalText == "0664")
        #expect(edit.rwxText == "rw-rw-r--")
        #expect(edit.applied(to: 0o644, isFolder: false, onlyFoldersX: false) == 0o664)
    }

    @Test func octalTextEditsTheGrid() {
        let base = PermissionEdit(modes: [0o644])
        let typed = PermissionEdit(octal: "755", base: base)
        #expect(typed?.octalText == "0755")
        #expect(typed?.grid(2, 2) == .on)
        #expect(PermissionEdit(octal: "4755", base: base)?.octalText == "4755")
        // Three digits keep the specials as they were.
        let setuid = PermissionEdit(modes: [0o4755])
        #expect(PermissionEdit(octal: "700", base: setuid)?.octalText == "4700")
        // `?` and dashes keep that digit as the grid showed it (mixed stays mixed).
        let mixed = PermissionEdit(modes: [0o644, 0o600])
        #expect(PermissionEdit(octal: "07??", base: mixed)?.octalText == "07??")
        #expect(PermissionEdit(octal: "07–5", base: mixed)?.octalText == "07?5")
        #expect(PermissionEdit(octal: "7-5", base: mixed)?.octalText == "07?5")
        // Not octal: refused (the grid stays).
        for bad in ["", "8", "64", "77777", "0x75", "abc", "١٢٣", " 9 "] {
            #expect(PermissionEdit(octal: bad, base: base) == nil, "\(bad)")
        }
        #expect(PermissionEdit(octal: " 600 ", base: base)?.octalText == "0600")
    }

    /// chmod's X (research R5): an execute bit being set reaches folders, and files that already execute.
    @Test func executeOnlyOnFolders() {
        var edit = PermissionEdit(modes: [0o755, 0o644])
        edit.set(2, 2, .on)
        #expect(edit.applied(to: 0o755, isFolder: true, onlyFoldersX: true) == 0o755)
        #expect(edit.applied(to: 0o710, isFolder: true, onlyFoldersX: true) == 0o755)
        #expect(edit.applied(to: 0o644, isFolder: false, onlyFoldersX: true) == 0o644)
        #expect(edit.applied(to: 0o744, isFolder: false, onlyFoldersX: true) == 0o745)
        #expect(edit.applied(to: 0o644, isFolder: false, onlyFoldersX: false) == 0o645)
        // Clearing applies to everything.
        var clear = edit
        clear.set(0, 2, .off)
        #expect(clear.applied(to: 0o755, isFolder: false, onlyFoldersX: true) & 0o100 == 0)
    }

    @Test func noModesIsAllOff() {
        let edit = PermissionEdit(modes: [])
        #expect(edit.octalText == "0000")
        #expect(edit.bits.allSatisfy { $0 == .off })
    }

    @Test func specialBitsMixed() {
        let edit = PermissionEdit(modes: [0o4755, 0o755])
        #expect(edit.octalText == "?755")
        #expect(edit.applied(to: 0o4755, isFolder: false, onlyFoldersX: false) == 0o4755)
        #expect(edit.applied(to: 0o755, isFolder: false, onlyFoldersX: false) == 0o755)
    }

    // MARK: Owners (research R6)

    @Test func ownersPairByName() {
        let numeric = [
            "drwxr-xr-x    5 1001     33           4096 Dec  4 09:10 /var/www/.",
            "drwxr-xr-x    5 0        0            4096 Dec  4 09:10 /var/www/..",
            "-rw-r--r--    1 1001     33       19084288 Dec  4 09:10 /var/www/release 2.4.tar.gz",
            "-rw-------    1 1002     1002           12 Dec  4 09:10 /var/www/.env",
        ]
        let named = [
            "drwxr-xr-x    5 deploy   www          4096 Dec  4 09:10 /var/www/.",
            "-rw-r--r--    1 deploy   www      19084288 Dec  4 09:10 /var/www/release 2.4.tar.gz",
            "-rw-------    1 1002     1002           12 Dec  4 09:10 /var/www/.env",
        ]
        let owners = OwnerFacts.pair(numeric: numeric, named: named)
        #expect(owners["release 2.4.tar.gz"] == OwnerFacts(user: "deploy", uid: "1001", group: "www", gid: "33"))
        #expect(owners["release 2.4.tar.gz"]?.display == "deploy (1001) · group www (33)")
        #expect(owners["."]?.user == "deploy")
        #expect(owners[".."] == nil)
        // A name that is its own id shows once.
        #expect(owners[".env"]?.display == "1002 · group 1002")
    }
}
