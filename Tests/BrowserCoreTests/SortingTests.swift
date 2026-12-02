import Foundation
import Testing
@testable import BrowserCore

@Suite struct SortingTests {
    let d1 = Date(timeIntervalSince1970: 1000)
    let d2 = Date(timeIntervalSince1970: 2000)
    let d3 = Date(timeIntervalSince1970: 3000)

    var sample: [Entry] {
        [
            entry("b.txt", size: 300, modified: d1),
            entry("a.md", size: 100, modified: d3),
            entry("c.txt", size: 200, modified: d2),
            entry("noext", size: 200, modified: nil),
            entry("Zeta", .folder, modified: d1),
            entry("alpha", .folder, modified: d3),
            entry("App.app", .package, modified: d2),
            entry("link", .linkToFolder),
            entry("broken", .brokenLink),
        ]
    }

    func names(_ order: SortOrder) -> [String] {
        Sorting.sorted(sample, by: order).map(\.name)
    }

    @Test func defaultOrderIsNameAscendingFoldersFirst() {
        #expect(names(.default) == ["alpha", "App.app", "link", "Zeta", "a.md", "b.txt", "broken", "c.txt", "noext"])
    }

    @Test func nameDescending() {
        #expect(names(SortOrder(column: .name, ascending: false))
            == ["Zeta", "link", "App.app", "alpha", "noext", "c.txt", "broken", "b.txt", "a.md"])
    }

    @Test func sizeDescendingFoldersByName() {
        // Files: biggest first; ties by name; nil sizes last. Folders stay by name ascending.
        #expect(names(SortOrder(column: .size, ascending: false))
            == ["alpha", "App.app", "link", "Zeta", "b.txt", "c.txt", "noext", "a.md", "broken"])
        #expect(names(SortOrder(column: .size, ascending: true))
            == ["alpha", "App.app", "link", "Zeta", "broken", "a.md", "c.txt", "noext", "b.txt"])
    }

    @Test func modifiedDescendingNilLast() {
        #expect(names(SortOrder(column: .modified, ascending: false))
            == ["alpha", "App.app", "Zeta", "link", "a.md", "c.txt", "b.txt", "broken", "noext"])
    }

    @Test func extAscendingEmptyFirstTiesByName() {
        #expect(names(SortOrder(column: .ext, ascending: true))
            == ["alpha", "link", "Zeta", "App.app", "broken", "noext", "a.md", "b.txt", "c.txt"])
    }

    @Test func choosingColumns() {
        let size = SortOrder.default.choosing(.size)
        #expect(size == SortOrder(column: .size, ascending: false))
        #expect(size.choosing(.size) == SortOrder(column: .size, ascending: true))
        #expect(size.choosing(.ext) == SortOrder(column: .ext, ascending: true))
        #expect(SortOrder.default.choosing(.modified).ascending == false)
        #expect(SortOrder.default.choosing(.name) == SortOrder(column: .name, ascending: false))
    }

    @Test func rowsPutParentFirstAndFilterHidden() {
        let listing = FolderListing(folder: URL(filePath: "/x/", directoryHint: .isDirectory),
                                    entries: [entry(".config", .folder), entry("notes.txt"), entry("sys", hidden: true)])
        #expect(listing.rows(showHidden: false, sort: .default).names == ["..", "notes.txt"])
        #expect(listing.rows(showHidden: true, sort: .default).names == ["..", ".config", "notes.txt", "sys"])
        let root = FolderListing(folder: URL(filePath: "/"), entries: [entry("a")])
        #expect(root.rows(showHidden: false, sort: .default).names == ["a"])
    }
}
