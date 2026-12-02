import Foundation
import Testing
@testable import BrowserCore

@Suite struct NameRulesTests {
    @Test(arguments: [
        ("report.pdf", "report", "pdf"),
        ("archive.tar.gz", "archive", "tar.gz"),
        ("Archive.TAR.GZ", "Archive", "TAR.GZ"),
        ("backup.tar.zst", "backup", "tar.zst"),
        (".tar.gz", ".tar", "gz"),
        (".zshrc", ".zshrc", ""),
        ("trailing.", "trailing.", ""),
        ("noext", "noext", ""),
        ("a.b.c.txt", "a.b.c", "txt"),
        ("long.abcdefghijk", "long.abcdefghijk", ""),
        ("ten.abcdefghij", "ten", "abcdefghij"),
        ("weird.tx-t", "weird.tx-t", ""),
        ("accent.été", "accent.été", ""),
        ("émoji 🚀.md", "émoji 🚀", "md"),
        (" leading space", " leading space", ""),
    ])
    func fileExtensions(name: String, display: String, ext: String) {
        let split = NameRules.split(name: name, kind: .file)
        #expect(split.displayName == display)
        #expect(split.ext == ext)
    }

    @Test func foldersHaveNoExtension() {
        #expect(NameRules.split(name: "my.folder", kind: .folder) == ("my.folder", ""))
        #expect(NameRules.split(name: "photos.2024", kind: .linkToFolder) == ("photos.2024", ""))
    }

    @Test func packagesUseWhatFollowsTheLastDot() {
        #expect(NameRules.split(name: "Example.app", kind: .package) == ("Example", "app"))
        #expect(NameRules.split(name: "My.Project.xcodeproj", kind: .package) == ("My.Project", "xcodeproj"))
        #expect(NameRules.split(name: "NoDot", kind: .package) == ("NoDot", ""))
    }

    @Test func linksToFilesUseTheFileRule() {
        #expect(NameRules.split(name: "notes.txt", kind: .linkToFile) == ("notes", "txt"))
    }

    @Test func naturalCaseInsensitiveOrder() {
        let names = ["file10", "File1", "file2", "apple", "Banana", "banana2"]
        let sorted = names.sorted { NameRules.compare($0, $1) == .orderedAscending }
        #expect(sorted == ["apple", "Banana", "banana2", "File1", "file2", "file10"])
    }

    @Test func compareIsTotal() {
        #expect(NameRules.compare("a", "A") != .orderedSame)
        #expect(NameRules.compare("same", "same") == .orderedSame)
    }
}
