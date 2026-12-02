import Foundation
import Testing
@testable import BrowserCore

/// 024: typed paths in the path field and their Tab completion. Paths are made up under a fake home;
/// the only account text is a placeholder.
@Suite struct TypedPathTests {
    let home = URL(filePath: "/Users/test", directoryHint: .isDirectory)
    let googleRoot = "/Users/test/Library/CloudStorage/GoogleDrive-user@example.com"

    var display: DisplayPaths {
        let drive = CloudDrives.locate(URL(filePath: googleRoot, directoryHint: .isDirectory), home: home)!
        return DisplayPaths(home: home, drives: [drive])
    }

    func path(_ text: String, base: String? = "/Users/test/dev") -> String? {
        TypedPath.resolve(text, base: base.map { URL(filePath: $0, directoryHint: .isDirectory) }, home: home,
                          display: display)?.path(percentEncoded: false)
    }

    // MARK: Resolve

    @Test func absoluteAndHome() {
        #expect(path("/tmp") == "/tmp")
        #expect(path("/") == "/")
        #expect(path("~") == "/Users/test")
        #expect(path("~/") == "/Users/test")
        #expect(path("~/Documents") == "/Users/test/Documents")
    }

    @Test func relativeToThePane() {
        #expect(path("labs") == "/Users/test/dev/labs")
        #expect(path("./labs/x") == "/Users/test/dev/labs/x")
        #expect(path("..") == "/Users/test")
        #expect(path("../tmp") == "/Users/test/tmp")
        #expect(path(".") == "/Users/test/dev")
        #expect(path("labs", base: nil) == nil)
    }

    @Test func dotsSlashesAndClamping() {
        #expect(path("/a//b///c/") == "/a/b/c")
        #expect(path("/a/b/../c/./d") == "/a/c/d")
        #expect(path("/../../x") == "/x")
        #expect(path("../../../../..") == "/")
    }

    @Test func pastedText() {
        #expect(path("  /tmp\n") == "/tmp")
        #expect(path("\"/Users/test/My Files\"") == "/Users/test/My Files")
        #expect(path("'~/a b'") == "/Users/test/a b")
        #expect(path("file:///Users/test/a%20b/") == "/Users/test/a b")
        #expect(path("") == nil)
        #expect(path("   ") == nil)
    }

    @Test func friendlyCloudName() {
        #expect(path("Google Drive") == googleRoot)
        #expect(path("Google Drive/My Drive/family") == googleRoot + "/My Drive/family")
        // The display form the field starts with reads back to the same folder.
        let folder = googleRoot + "/My Drive/family"
        #expect(path(display.display(folder)) == folder)
        #expect(path(display.display("/Users/test/dev/labs")) == "/Users/test/dev/labs")
    }

    // MARK: Locate (disk)

    @Test func locateFolderFileAndMissing() throws {
        let tree = try TempTree()
        try tree.folder("sub")
        try tree.file("note.txt", in: "sub")
        try tree.link("linked", to: tree.root.appending(path: "sub").path)
        let base = tree.root
        let locate = { (text: String) in TypedPath.locate(text, base: base, home: home, display: display) }
        #expect(locate("sub") == .folder(base.appending(path: "sub", directoryHint: .isDirectory)))
        #expect(locate("linked/") == .folder(base.appending(path: "linked", directoryHint: .isDirectory)))
        #expect(locate("sub/note.txt")
            == .file(folder: base.appending(path: "sub", directoryHint: .isDirectory), name: "note.txt"))
        guard case .notFound = locate("nope/x") else { Issue.record("expected notFound"); return }
        #expect(locate("") == .empty)
    }

    // MARK: Completion query

    @Test func querySplitsHeadAndPrefix() {
        let base = URL(filePath: "/Users/test/dev", directoryHint: .isDirectory)
        let q = { (text: String) in PathCompletion.query(for: text, base: base, home: home, display: display) }
        #expect(q("la")?.folder.path(percentEncoded: false) == "/Users/test/dev")
        #expect(q("la")?.head == "")
        #expect(q("la")?.prefix == "la")
        #expect(q("~/Doc")?.folder.path(percentEncoded: false) == "/Users/test")
        #expect(q("~/Doc")?.head == "~/")
        #expect(q("/usr/")?.prefix == "")
        #expect(q("/usr/")?.folder.path(percentEncoded: false) == "/usr")
        #expect(q("/x")?.folder.path(percentEncoded: false) == "/")
        #expect(q("Google Drive/My")?.folder.path(percentEncoded: false) == googleRoot)
        #expect(q("Google Drive/My")?.head == "Google Drive/")
        #expect(q("~") == nil)
        #expect(PathCompletion.query(for: "la", base: nil, home: home, display: display) == nil)
    }

    // MARK: Candidates

    let entries: [PathCompletion.Candidate] = [
        .init(name: "notes.txt", isFolder: false),
        .init(name: "Documents", isFolder: true),
        .init(name: "Downloads", isFolder: true),
        .init(name: "dotfile.md", isFolder: false),
        .init(name: ".config", isFolder: true, isHidden: true),
        .init(name: "Desktop", isFolder: true),
        .init(name: "doc10", isFolder: false),
        .init(name: "doc9", isFolder: false),
    ]

    @Test func caseInsensitiveFoldersFirstFinderOrder() {
        let names = PathCompletion.candidates(prefix: "do", from: entries, showHidden: false).map(\.name)
        #expect(names == ["Documents", "Downloads", "doc9", "doc10", "dotfile.md"])
    }

    @Test func hiddenOnlyForDotPrefixOrShownHidden() {
        #expect(!PathCompletion.candidates(prefix: "", from: entries, showHidden: false).map(\.name).contains(".config"))
        #expect(PathCompletion.candidates(prefix: ".", from: entries, showHidden: false).map(\.name) == [".config"])
        #expect(PathCompletion.candidates(prefix: "", from: entries, showHidden: true).map(\.name).contains(".config"))
    }

    @Test func commonPrefixIgnoresCase() {
        #expect(PathCompletion.commonPrefix(["Documents", "docker"]) == "Doc")
        #expect(PathCompletion.commonPrefix(["abc"]) == "abc")
        #expect(PathCompletion.commonPrefix(["abc", "xyz"]) == "")
        #expect(PathCompletion.commonPrefix([]) == "")
    }

    // MARK: Steps

    func step(_ text: String) -> PathCompletion.Step {
        PathCompletion.step(for: text, base: home, home: home, display: display, showHidden: false) { _ in entries }
    }

    @Test func uniqueFolderGetsASlash() {
        #expect(step("~/docu") == .completed("~/Documents/"))
        #expect(step("~/dot") == .completed("~/dotfile.md"))
        #expect(step("Desk") == .completed("Desktop/"))
    }

    @Test func extendsToCommonPrefixThenLists() {
        #expect(step("~/Dow") == .completed("~/Downloads/"))
        #expect(step("~/doc") == .choices([.init(name: "Documents", isFolder: true), .init(name: "doc9", isFolder: false),
                                            .init(name: "doc10", isFolder: false)]))
        #expect(step("~/D").isChoices)
        if case .choices(let all) = step("~/") { #expect(all.count == 7) } else { Issue.record("expected choices") }
    }

    @Test func extendsWhenLonger() {
        let two: [PathCompletion.Candidate] = [.init(name: "project-alpha", isFolder: true),
                                               .init(name: "Project-beta", isFolder: true)]
        let result = PathCompletion.step(for: "/x/pr", base: nil, home: home, display: display, showHidden: false) { _ in two }
        #expect(result == .completed("/x/project-"))
    }

    @Test func noMatchTildeAndUnreadable() {
        #expect(step("~/zzz") == .noMatch)
        #expect(step("~") == .completed("~/"))
        let unreadable = PathCompletion.step(for: "/x/a", base: nil, home: home, display: display, showHidden: false) { _ in nil }
        #expect(unreadable == .noMatch)
    }

    // MARK: Listing (disk)

    @Test func listsNamesAndFolderness() throws {
        let tree = try TempTree()
        try tree.folder("Alpha")
        try tree.file("beta.txt")
        try tree.file(".hidden")
        try tree.link("toAlpha", to: tree.root.appending(path: "Alpha").path)
        try tree.link("toBeta", to: tree.root.appending(path: "beta.txt").path)
        let listed = try #require(PathCompletion.list(tree.root))
        let byName = Dictionary(uniqueKeysWithValues: listed.map { ($0.name, $0) })
        #expect(byName["Alpha"]?.isFolder == true)
        #expect(byName["beta.txt"]?.isFolder == false)
        #expect(byName[".hidden"]?.isHidden == true)
        #expect(byName["toAlpha"]?.isFolder == true)
        #expect(byName["toBeta"]?.isFolder == false)
        #expect(PathCompletion.list(tree.root.appending(path: "missing")) == nil)
    }

    @Test func completesAgainstARealFolder() throws {
        let tree = try TempTree()
        try tree.folder("Reports 2026")
        try tree.file("readme.md")
        let text = tree.root.path(percentEncoded: false) + "/rep"
        let result = PathCompletion.step(for: text, base: nil, home: home, display: display, showHidden: false,
                                         list: PathCompletion.list)
        #expect(result == .completed(tree.root.path(percentEncoded: false) + "/Reports 2026/"))
    }
}

extension PathCompletion.Step {
    var isChoices: Bool { if case .choices = self { true } else { false } }
}
