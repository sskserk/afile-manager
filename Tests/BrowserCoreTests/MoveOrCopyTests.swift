import Foundation
import Testing
@testable import BrowserCore

/// 021: the move-or-copy footer and the dialog's display paths. Paths are made up under a fake home;
/// the only account text is a placeholder.
@Suite struct MoveOrCopyTests {
    let home = URL(filePath: "/Users/test", directoryHint: .isDirectory)
    let googleRoot = "/Users/test/Library/CloudStorage/GoogleDrive-user@example.com"
    let iCloudRoot = "/Users/test/Library/Mobile Documents/com~apple~CloudDocs"

    func drive(_ path: String) -> CloudDrive {
        CloudDrives.locate(URL(filePath: path, directoryHint: .isDirectory), home: home)!
    }

    var paths: DisplayPaths {
        DisplayPaths(home: home, drives: [drive(googleRoot), drive(iCloudRoot),
                                          drive("/Users/test/Library/CloudStorage/Dropbox")])
    }

    // MARK: Footer

    @Test func normallyMoveIsTheDefaultAndCopyOneClickAway() {
        let footer = MoveOrCopyFooter(optionHeld: false)
        #expect(footer.primary == .move)
        #expect(footer.secondary == .copy)
        #expect(footer.hint == "↩ Move · ⌥↩ Copy")
        #expect(!footer.hintAccessibility.isEmpty)
    }

    @Test func optionSwapsTheDefault() {
        let footer = MoveOrCopyFooter(optionHeld: true)
        #expect(footer.primary == .copy)
        #expect(footer.secondary == .move)
        #expect(footer.hint == "↩ Copy · release ⌥ to move")
        #expect(footer != MoveOrCopyFooter(optionHeld: false))
    }

    @Test func optionReturnAlwaysCopies() {
        #expect(MoveOrCopyFooter.returnAction(optionHeld: true) == .copy)
        #expect(MoveOrCopyFooter.returnAction(optionHeld: false) == .move)
    }

    @Test func titlesUseTheCountWording() {
        #expect(MoveOrCopyText.dialogTitle(files: 1, folders: 0) == "Move or copy 1 file")
        #expect(MoveOrCopyText.dialogTitle(files: 0, folders: 1) == "Move or copy 1 folder")
        #expect(MoveOrCopyText.dialogTitle(files: 3, folders: 1) == "Move or copy 3 files and 1 folder")
        #expect(MoveOrCopyText.buttonTitle(.move) == "Move")
        #expect(MoveOrCopyText.buttonTitle(.copy) == "Copy")
        #expect(MoveOrCopyText.buttonHelp(.copy, isDefault: false).contains("Option-Return"))
    }

    // MARK: Display

    @Test func cloudPathsShowTheFriendlyName() {
        #expect(paths.display(googleRoot + "/My Drive/family") == "Google Drive/My Drive/family")
        #expect(paths.display(googleRoot + "/My Drive/family/") == "Google Drive/My Drive/family/")
        #expect(paths.display(googleRoot) == "Google Drive")
        #expect(paths.display(iCloudRoot + "/Notes/a.txt") == "iCloud Drive/Notes/a.txt")
        #expect(paths.display("/Users/test/Library/CloudStorage/Dropbox/x") == "Dropbox/x")
    }

    @Test func noDisplayedPathContainsTheAccount() {
        for path in [googleRoot, googleRoot + "/My Drive", googleRoot + "/My Drive/a b/c.pdf"] {
            #expect(!paths.display(path).contains("user@example.com"))
        }
    }

    @Test func homeIsAbbreviated() {
        #expect(paths.display("/Users/test") == "~")
        #expect(paths.display("/Users/test/") == "~/")
        #expect(paths.display("/Users/test/Documents/a.txt") == "~/Documents/a.txt")
        #expect(paths.display("/Users/testing/a") == "/Users/testing/a")
        #expect(paths.display("/tmp/x") == "/tmp/x")
        #expect(paths.display("/") == "/")
        #expect(paths.display("relative/x") == "relative/x")
    }

    @Test func sharedNamesAreNotUsed() {
        let second = drive("/Users/test/Library/CloudStorage/GoogleDrive-other@example.com")
        let shared = DisplayPaths(home: home, drives: [drive(googleRoot), second, drive(googleRoot)])
        #expect(shared.drives.isEmpty)
        #expect(shared.display(googleRoot + "/My Drive") == "~/Library/CloudStorage/GoogleDrive-user@example.com/My Drive")
        #expect(shared.expand("Google Drive/My Drive") == "Google Drive/My Drive")
    }

    // MARK: Parsing back

    @Test func friendlyPrefixExpandsToTheRealFolder() {
        #expect(paths.expand("Google Drive/My Drive/family") == googleRoot + "/My Drive/family")
        #expect(paths.expand("Google Drive/My Drive/family/") == googleRoot + "/My Drive/family/")
        #expect(paths.expand("Google Drive") == googleRoot + "/")
        #expect(paths.expand("iCloud Drive/Notes") == iCloudRoot + "/Notes")
    }

    @Test func otherTextIsLeftForTheParser() {
        #expect(paths.expand("~/Desktop/") == "~/Desktop/")
        #expect(paths.expand("/tmp/x") == "/tmp/x")
        #expect(paths.expand("sub/x") == "sub/x")
        #expect(paths.expand("Google Drives/x") == "Google Drives/x")
        #expect(paths.expand("./Google Drive/x") == "./Google Drive/x")
    }

    @Test func displayThenResolveLandsOnTheRealPath() throws {
        let source = URL(filePath: "/Users/test/Documents", directoryHint: .isDirectory)
        for real in [googleRoot + "/My Drive/family/a.txt", "/Users/test/Desktop/a.txt", "/tmp/a.txt",
                     iCloudRoot + "/a.txt"] {
            let shown = paths.display(real)
            let url = try CopyTarget.resolve(paths.expand(shown), sourceFolder: source, sourceName: "a.txt",
                                             sourceIsFolder: false, home: home).get()
            #expect(url.path(percentEncoded: false) == real)
        }
        // Several items: the folder form.
        let folder = try CopyTarget.resolveFolder(paths.expand(paths.display(googleRoot + "/My Drive")),
                                                  sourceFolder: source, home: home).get()
        #expect(folder.path(percentEncoded: false).hasPrefix(googleRoot + "/My Drive"))
        // Into the drive by its name alone.
        let into = try CopyTarget.resolve(paths.expand("Google Drive"), sourceFolder: source, sourceName: "a.txt",
                                          sourceIsFolder: false, home: home).get()
        #expect(into.path(percentEncoded: false) == googleRoot + "/a.txt")
    }

    @Test func currentAddsTheDrivesHoldingTheGivenPaths() {
        let fakeHome = URL(filePath: "/nonexistent-021-home", directoryHint: .isDirectory)
        let inside = URL(filePath: "/nonexistent-021-home/Library/CloudStorage/Dropbox/x", directoryHint: .notDirectory)
        let current = DisplayPaths.current(including: [inside], home: fakeHome)
        #expect(current.drives.map(\.name) == ["Dropbox"])
        #expect(current.display(inside.path(percentEncoded: false)) == "Dropbox/x")
    }
}
