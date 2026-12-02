import Foundation
import Testing
@testable import BrowserCore

@Suite struct CopyTargetTests {
    let home = URL(filePath: "/Users/me", directoryHint: .isDirectory)
    let source = URL(filePath: "/data/src", directoryHint: .isDirectory)

    func resolve(_ text: String, name: String = "a.txt", folder: Bool = false) -> Result<URL, CopyPathIssue> {
        CopyTarget.resolve(text, sourceFolder: source, sourceName: name, sourceIsFolder: folder, home: home)
    }

    func path(_ text: String, name: String = "a.txt") -> String? {
        try? resolve(text, name: name).get().path
    }

    @Test func prefillIsTheOtherFolderPlusTheName() {
        #expect(CopyTarget.prefill(destinationFolder: URL(filePath: "/x/y"), name: "a b.txt") == "/x/y/a b.txt")
        #expect(CopyTarget.prefill(destinationFolder: URL(filePath: "/"), name: "a") == "/a")
    }

    @Test func pathForms() {
        #expect(path("/x/y/b.txt") == "/x/y/b.txt")
        #expect(path("/x/y/") == "/x/y/a.txt")
        #expect(path("/") == "/a.txt")
        #expect(path("~/Documents/") == "/Users/me/Documents/a.txt")
        #expect(path("~/c.txt") == "/Users/me/c.txt")
        #expect(path("sub/c.txt") == "/data/src/sub/c.txt")
        #expect(path("../c.txt") == "/data/c.txt")
        #expect(path("../../../../c.txt") == "/c.txt")
        #expect(path("..") == "/data/a.txt")
        #expect(path("./d/") == "/data/src/d/a.txt")
        #expect(path("b.txt") == "/data/src/b.txt")
    }

    @Test func refusedTexts() {
        #expect(resolve("") == .failure(.empty))
        #expect(resolve("/x/\0y") == .failure(.nullCharacter))
        #expect(resolve("/x/.") == .failure(.dotName(isFolder: false)))
        #expect(resolve("/x/..", folder: true) == .failure(.dotName(isFolder: true)))
        let long = String(repeating: "é", count: 128) // 256 bytes
        #expect(resolve("/x/" + long) == .failure(.tooLong(bytes: 256, isFolder: false)))
        #expect(CopyPathIssue.tooLong(bytes: 256, isFolder: false).message == "Filename is too long (256/255 bytes)")
        #expect(CopyPathIssue.dotName(isFolder: false).message == "Filenames can’t be “.” or “..”")
        #expect(CopyPathIssue.empty.message == "Path can’t be empty")
    }

    @Test func checks() throws {
        let tree = try TempTree()
        let folder = try tree.folder("F/Sub")
        let f = folder.deletingLastPathComponent()
        let file = try tree.file("a.txt", bytes: 1)
        try tree.folder("R")

        #expect(CopyTarget.check(target: file, source: file, sourceKind: .file).refusal == "“a.txt” is already in this location")
        #expect(CopyTarget.check(target: f, source: f, sourceKind: .folder).refusal == "“F” is already in this location")
        #expect(CopyTarget.check(target: folder.appending(path: "F"), source: f, sourceKind: .folder).refusal
            == "Can’t copy “F” into its own subfolder")
        try tree.link("alias", to: "F")
        #expect(CopyTarget.check(target: tree.root.appending(path: "alias/Sub/new/F"), source: f, sourceKind: .folder).refusal
            == "Can’t copy “F” into its own subfolder")
        // Regression (found in 005): a link to a subfolder of F, not to F itself.
        try tree.link("toSub", to: folder.path)
        #expect(CopyTarget.check(target: tree.root.appending(path: "toSub/F"), source: f, sourceKind: .folder).refusal
            == "Can’t copy “F” into its own subfolder")
        #expect(CopyTarget.check(target: tree.root.appending(path: "toSub/new/F"), source: f, sourceKind: .folder).refusal
            == "Can’t copy “F” into its own subfolder")

        let fine = CopyTarget.check(target: tree.root.appending(path: "R/a.txt"), source: file, sourceKind: .file)
        #expect(fine == TargetCheck())
        let missing = CopyTarget.check(target: tree.root.appending(path: "R/new/deeper/a.txt"), source: file, sourceKind: .file)
        #expect(missing.refusal == nil)
        #expect(missing.warning == "This folder doesn’t exist yet. AFile Manager will create it during the copy.")
        let inTheWay = CopyTarget.check(target: tree.root.appending(path: "a.txt/sub/b"), source: file, sourceKind: .file)
        #expect(inTheWay.refusal == "There’s a file at “\(file.path)”, where a folder needs to be.")

        let readOnly = try tree.folder("RO")
        chmod(readOnly.path, 0o555)
        #expect(CopyTarget.check(target: readOnly.appending(path: "a.txt"), source: file, sourceKind: .file).refusal
            == "You don’t have permission to add files to this folder.")
    }

    @Test func previews() throws {
        let tree = try TempTree()
        try tree.file("file", bytes: 1)
        try tree.folder("dir")
        try tree.link("link", to: "dir")
        let root = tree.root
        #expect(CopyTarget.preview(target: root.appending(path: "none"), incoming: .file) == ClashPreview.none)
        #expect(CopyTarget.preview(target: root.appending(path: "file"), incoming: .file) == .sameKind)
        #expect(CopyTarget.preview(target: root.appending(path: "link"), incoming: .file) == .sameKind)
        #expect(CopyTarget.preview(target: root.appending(path: "dir"), incoming: .folder) == .merge)
        #expect(CopyTarget.preview(target: root.appending(path: "dir"), incoming: .file) == .crossKind(existingIsFolder: true))
        #expect(CopyTarget.preview(target: root.appending(path: "link"), incoming: .folder) == .crossKind(existingIsFolder: false))
    }
}
