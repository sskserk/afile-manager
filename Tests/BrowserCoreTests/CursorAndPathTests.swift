import Foundation
import Testing
@testable import BrowserCore

@Suite struct CursorAndPathTests {
    let parent = Row.parent(URL(filePath: "/p/"))
    func rows(_ names: String...) -> [Row] { [parent] + names.map { .entry(entry($0)) } }

    @Test func rereadKeepsTheSameEntry() {
        let old = rows("a", "b", "c")
        #expect(CursorRules.afterReread(oldRows: old, oldCursor: 2, newRows: rows("new", "a", "b", "c")) == 3)
        #expect(CursorRules.afterReread(oldRows: old, oldCursor: 2, newRows: rows("b", "c")) == 1)
    }

    @Test func rereadAfterDeletionTakesTheReplacementRow() {
        let old = rows("a", "b", "c")
        #expect(CursorRules.afterReread(oldRows: old, oldCursor: 2, newRows: rows("a", "c")) == 2)
        #expect(CursorRules.afterReread(oldRows: old, oldCursor: 3, newRows: rows("a", "b")) == 2)
    }

    @Test func goingUpLandsOnTheChild() {
        let newRows = rows("Docs", "Music", "Pictures")
        #expect(CursorRules.afterGoingUp(from: URL(filePath: "/p/Music/"), newRows: newRows) == 2)
        #expect(CursorRules.afterGoingUp(from: URL(filePath: "/p/Gone/"), newRows: newRows) == 0)
    }

    @Test func hidingHiddenMovesToNearestVisible() {
        let old: [Row] = [parent, .entry(entry(".a")), .entry(entry(".b")), .entry(entry("c")), .entry(entry(".z"))]
        let new: [Row] = [parent, .entry(entry("c"))]
        #expect(CursorRules.afterHidingHidden(oldRows: old, oldCursor: 1, newRows: new) == 1)
        #expect(CursorRules.afterHidingHidden(oldRows: old, oldCursor: 4, newRows: new) == 1)
        #expect(CursorRules.afterHidingHidden(oldRows: old, oldCursor: 3, newRows: new) == 1)
        #expect(CursorRules.afterHidingHidden(oldRows: old, oldCursor: 0, newRows: new) == 0)
    }

    @Test func parents() {
        #expect(PathRules.parent(of: URL(filePath: "/")) == nil)
        #expect(PathRules.parent(of: URL(filePath: "/Users/me/"))?.path == "/Users")
        #expect(PathRules.parent(of: URL(filePath: "/Volumes/USB/"))?.path == "/Volumes")
    }

    @Test func nearestExistingAncestor() {
        let existing: Set<String> = ["/", "/a", "/a/b"]
        let found = PathRules.nearestExistingAncestor(of: URL(filePath: "/a/b/c/d/")) {
            existing.contains($0.path)
        }
        #expect(found.path == "/a/b")
        #expect(PathRules.nearestExistingAncestor(of: URL(filePath: "/x/y")) { _ in false }.path == "/")
    }
}
