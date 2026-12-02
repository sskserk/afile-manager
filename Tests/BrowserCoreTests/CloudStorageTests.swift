import FileProvider
import Foundation
import Testing
@testable import BrowserCore

/// 019: cloud drives as folders. Every path here is made up under a fake home; nothing touches a real
/// cloud mount, and the only account text is a placeholder.
@Suite struct CloudStorageTests {
    let home = URL(filePath: "/Users/test", directoryHint: .isDirectory)
    var drive: String { "/Users/test/Library/CloudStorage/GoogleDrive-user@example.com" }

    func url(_ path: String) -> URL { URL(filePath: path, directoryHint: .isDirectory) }

    // MARK: Detection

    @Test func providersFromFolderNames() {
        #expect(CloudProvider.fromCloudStorageFolder("GoogleDrive-user@example.com") == .googleDrive)
        #expect(CloudProvider.fromCloudStorageFolder("Dropbox") == .dropbox)
        #expect(CloudProvider.fromCloudStorageFolder("OneDrive-Personal") == .oneDrive)
        #expect(CloudProvider.fromCloudStorageFolder("OneDrive-Business") == .oneDriveForBusiness)
        #expect(CloudProvider.fromCloudStorageFolder("Box-Box") == .box)
        #expect(CloudProvider.fromCloudStorageFolder("pCloud") == .pCloud)
        #expect(CloudProvider.fromCloudStorageFolder("Fastmail-user@example.com") == .other("Fastmail"))
        #expect(CloudProvider.fromCloudStorageFolder("") == nil)
        #expect(CloudProvider.fromCloudStorageFolder(".DS_Store") == nil)
    }

    @Test func locateFindsTheDriveRootForAnyPathInside() throws {
        let found = try #require(CloudDrives.locate(url(drive + "/My Drive/Reports/q3.pdf"), home: home))
        #expect(found.provider == .googleDrive)
        #expect(found.path == drive)
        #expect(found.account == "user@example.com")
        #expect(found.name == "Google Drive")
        #expect(CloudDrives.locate(url(drive), home: home)?.path == drive)
        let iCloud = try #require(CloudDrives.locate(
            url("/Users/test/Library/Mobile Documents/com~apple~CloudDocs/Notes"), home: home))
        #expect(iCloud.provider == .iCloudDrive)
        #expect(iCloud.path == "/Users/test/Library/Mobile Documents/com~apple~CloudDocs")
    }

    @Test func locateIgnoresEverythingElse() {
        #expect(CloudDrives.locate(url("/"), home: home) == nil)
        #expect(CloudDrives.locate(url("/Users/test/Documents"), home: home) == nil)
        #expect(CloudDrives.locate(url("/Users/test/Library/CloudStorage"), home: home) == nil)
        #expect(CloudDrives.locate(url("/Users/other/Library/CloudStorage/GoogleDrive-user@example.com"), home: home) == nil)
        #expect(CloudDrives.locate(url("/Users/test/Library/Mobile Documents/com~apple~CloudDocsBackup"), home: home) == nil)
        // Drive's mirror mode is plain local files: not detectable by path, by design.
        #expect(CloudDrives.locate(url("/Users/test/My Drive/report.pdf"), home: home) == nil)
    }

    // MARK: Friendly names

    @Test func friendlyNamesHideTheAccountFolder() {
        #expect(CloudDrives.friendlyPath(url(drive + "/My Drive/Reports"), home: home) == "Google Drive/My Drive/Reports")
        #expect(CloudDrives.friendlyPath(url(drive), home: home) == "Google Drive")
        #expect(CloudDrives.friendlyPath(url("/Users/test/dev"), home: home) == nil)
        #expect(CloudDrives.rootName(url(drive), home: home) == "Google Drive")
        #expect(CloudDrives.rootName(url(drive + "/My Drive"), home: home) == nil)
        #expect(TabText.title(for: url(drive), home: home) == "Google Drive")
        #expect(TabText.title(for: url(drive + "/My Drive"), home: home) == "My Drive")
    }

    @Test func headerSplitUsesTheFriendlyPath() {
        let parts = PathText.split(url(drive + "/My Drive/Reports"), home: home)
        #expect(parts.parent == "Google Drive/My Drive/")
        #expect(parts.name == "Reports")
        let root = PathText.split(url(drive), home: home)
        #expect(root.parent == "")
        #expect(root.name == "Google Drive")
        #expect(!(parts.parent + parts.name).contains("example.com"))
        // Ordinary folders keep the ~ form.
        #expect(PathText.split(url("/Users/test/dev/app"), home: home) == ("~/dev/", "app"))
    }

    @Test func favoriteOfTheDriveRootIsNamedAfterTheDrive() {
        let real = CloudDrives.userHome.appending(path: "Library/CloudStorage/GoogleDrive-user@example.com")
        let path = FavoriteList.key(real)!
        #expect(Favorite(path: path).name == "Google Drive")
        #expect(Favorite(path: path + "/My Drive").name == "My Drive")
        #expect(Favorite(path: path, label: "Work").name == "Work")
    }

    @Test func menuTitlesAddTheAccountOnlyWhenNeeded() {
        let one = CloudDrive(provider: .googleDrive, root: url(drive), account: "user@example.com")
        #expect(CloudDrives.menuTitles([one]) == ["Google Drive"])
        let two = CloudDrive(provider: .googleDrive, root: url("/Users/test/Library/CloudStorage/GoogleDrive-other@example.com"),
                             account: "other@example.com")
        #expect(CloudDrives.menuTitles([one, two]) == ["Google Drive — user@example.com", "Google Drive — other@example.com"])
    }

    // MARK: Discovery, including Drive being absent

    @Test func discoverListsDrivesGoogleFirst() {
        let names = ["Dropbox", "GoogleDrive-user@example.com", ".DS_Store", "Box-Box"]
        let drives = CloudDrives.discover(home: home, list: { _ in names }, isFolder: { !$0.lastPathComponent.hasPrefix(".") })
        #expect(drives.map(\.name) == ["Google Drive", "iCloud Drive", "Box", "Dropbox"])
    }

    @Test func discoverWithNoCloudStorageFolderFindsNothing() {
        let drives = CloudDrives.discover(home: home, list: { _ in nil }, isFolder: { _ in false })
        #expect(drives.isEmpty)
        #expect(CloudDrives.menuTitles(drives).isEmpty)
    }

    @Test func discoverWithAnEmptyFolderOrNoDriveFolderFindsNothing() {
        #expect(CloudDrives.discover(home: home, list: { _ in [] }, isFolder: { _ in false }).isEmpty)
        // Signed out / uninstalled: only junk left behind, or a name whose folder is gone.
        let leftovers = CloudDrives.discover(home: home, list: { _ in [".DS_Store", "GoogleDrive-user@example.com"] },
                                             isFolder: { _ in false })
        #expect(leftovers.isEmpty)
    }

    @Test func discoverOnARealTemporaryHome() throws {
        let tree = try TempTree()
        #expect(CloudDrives.discover(home: tree.root).isEmpty) // no Library at all
        try tree.folder("Library/CloudStorage")
        #expect(CloudDrives.discover(home: tree.root).isEmpty) // container, no drive
        try tree.folder("Library/CloudStorage/GoogleDrive-user@example.com/My Drive")
        try tree.file("stray-file", in: "Library/CloudStorage")
        let drives = CloudDrives.discover(home: tree.root)
        #expect(drives.map(\.provider) == [.googleDrive])
        // The drive disappears while the app runs: the next look simply doesn't find it.
        try FileManager.default.removeItem(at: tree.root.appending(path: "Library/CloudStorage/GoogleDrive-user@example.com"))
        #expect(CloudDrives.discover(home: tree.root).isEmpty)
    }

    @Test func missingDriveFavoriteAndSessionFolderFallBack() throws {
        let tree = try TempTree()
        try tree.folder("Library/CloudStorage")
        let gone = tree.root.appending(path: "Library/CloudStorage/GoogleDrive-user@example.com/My Drive/Reports")
        #expect(FavoriteStatus.of(path: gone.path) == .missing)
        let landing = SessionFolders.fallback(for: gone, home: tree.root)
        #expect(PathRules.isExistingFolder(landing))
        #expect(landing.path(percentEncoded: false).hasPrefix(tree.root.path(percentEncoded: false)))
    }

    // MARK: Online-only files

    @Test func onlineOnlyComesFromTheDatalessFlag() throws {
        #expect(CloudFileState.from(flags: 0) == .downloaded)
        #expect(CloudFileState.from(flags: UInt32(SF_DATALESS)) == .onlineOnly)
        #expect(CloudFileState.from(flags: UInt32(SF_DATALESS) | UInt32(UF_COMPRESSED)) == .onlineOnly)
        let tree = try TempTree()
        let file = try tree.file("local.txt", bytes: 3)
        #expect(CloudFileState.of(path: file.path) == .downloaded)
        #expect(CloudFileState.of(path: tree.root.appending(path: "missing").path) == .downloaded)
    }

    @Test func onlineOnlyFilesAreNeverReadByQuickView() {
        let file = URL(filePath: "/x/report.pdf")
        let cloud = Entry(url: file, name: "report.pdf", kind: .file, size: 10, modified: nil, isHidden: false,
                          isOnlineOnly: true)
        #expect(QuickViewTarget.decide(row: .entry(cloud)) == .onlineOnly(file))
        let local = Entry(url: file, name: "report.pdf", kind: .file, size: 10, modified: nil, isHidden: false)
        #expect(QuickViewTarget.decide(row: .entry(local)) == .file(file))
        #expect(AccessibilityText.row(.entry(cloud)).contains("online only"))
        #expect(!AccessibilityText.row(.entry(local)).contains("online only"))
    }

    @Test func listingAnOrdinaryFolderMarksNothingOnlineOnly() async throws {
        let tree = try TempTree()
        try tree.file("a.txt", bytes: 4)
        let listing = try await DirectoryReader.read(tree.root)
        #expect(listing.entries.allSatisfy { !$0.isOnlineOnly })
    }

    @Test func itemDetailsOutsideADriveHaveNoCloudRow() throws {
        let tree = try TempTree()
        let file = try tree.file("a.txt", bytes: 4)
        let facts = ItemDetails.read(file, lastOpened: false)
        #expect(facts.cloudDrive == nil)
        #expect(!PanelText.item(facts, size: nil).rows.contains { $0.label == "Cloud" })
        var cloud = facts
        cloud.cloudDrive = CloudDrive(provider: .googleDrive, root: url(drive), account: "user@example.com")
        cloud.cloudState = .onlineOnly
        let row = PanelText.item(cloud, size: nil).rows.first { $0.label == "Cloud" }
        #expect(row?.value == "Google Drive · online only (not downloaded)")
    }

    // MARK: Problems

    @Test func fileProviderCodesMatchTheFramework() {
        #expect(CloudProblem.fileProviderErrorDomain == NSFileProviderErrorDomain)
        typealias C = CloudProblem.FileProviderCode
        #expect(C.notAuthenticated == NSFileProviderError.Code.notAuthenticated.rawValue)
        #expect(C.serverUnreachable == NSFileProviderError.Code.serverUnreachable.rawValue)
        #expect(C.providerNotFound == NSFileProviderError.Code.providerNotFound.rawValue)
        #expect(C.providerTranslocated == NSFileProviderError.Code.providerTranslocated.rawValue)
        #expect(C.olderExtensionVersionRunning == NSFileProviderError.Code.olderExtensionVersionRunning.rawValue)
        #expect(C.newerExtensionVersionFound == NSFileProviderError.Code.newerExtensionVersionFound.rawValue)
        #expect(C.cannotSynchronize == NSFileProviderError.Code.cannotSynchronize.rawValue)
        #expect(C.domainDisabled == NSFileProviderError.Code.domainDisabled.rawValue)
        #expect(C.providerDomainTemporarilyUnavailable == NSFileProviderError.Code.providerDomainTemporarilyUnavailable.rawValue)
        #expect(C.providerDomainNotFound == NSFileProviderError.Code.providerDomainNotFound.rawValue)
        #expect(C.applicationExtensionNotFound == NSFileProviderError.Code.applicationExtensionNotFound.rawValue)
    }

    @Test func problemsAreClassifiedThroughUnderlyingErrors() {
        let fp = CloudProblem.fileProviderErrorDomain
        #expect(CloudProblem.classify(NSError(domain: fp, code: -1000)) == .signedOut)
        #expect(CloudProblem.classify(NSError(domain: fp, code: -1004)) == .offline)
        #expect(CloudProblem.classify(NSError(domain: fp, code: -2001)) == .providerUnavailable)
        #expect(CloudProblem.classify(NSError(domain: NSPOSIXErrorDomain, code: Int(ETIMEDOUT))) == .offline)
        #expect(CloudProblem.classify(NSError(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet)) == .offline)
        let wrapped = NSError(domain: NSCocoaErrorDomain, code: NSFileReadUnknownError,
                              userInfo: [NSUnderlyingErrorKey: NSError(domain: fp, code: -2011)])
        #expect(CloudProblem.classify(wrapped) == .providerUnavailable)
        #expect(CloudProblem.classify(NSError(domain: NSPOSIXErrorDomain, code: Int(ENOENT))) == nil)
        #expect(CloudProblem.classify(NSError(domain: NSCocoaErrorDomain, code: NSFileReadNoPermissionError)) == nil)
    }

    @Test func listingErrorsInADriveNameTheDrive() {
        let gd = CloudDrive(provider: .googleDrive, root: url(drive), account: "user@example.com")
        let signedOut = DirectoryReader.cloudMap(.unreadable("x"), error: NSError(domain: CloudProblem.fileProviderErrorDomain, code: -1000),
                                                 drive: gd, rootIsShut: { _ in false })
        #expect(signedOut == .cloud(drive: "Google Drive", app: "Google Drive", problem: .signedOut))
        #expect(signedOut.message(folderName: "My Drive")
            == "Can’t open “My Drive”: Google Drive is signed out. Open Google Drive, sign in, then try again.")
        let plain = NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES))
        #expect(DirectoryReader.cloudMap(.noPermission, error: plain, drive: gd, rootIsShut: { _ in true })
            == .cloud(drive: "Google Drive", app: "Google Drive", problem: .accessNotGranted))
        #expect(DirectoryReader.cloudMap(.noPermission, error: plain, drive: gd, rootIsShut: { _ in false }) == .noPermission)
        #expect(DirectoryReader.cloudMap(.notFound, error: NSError(domain: NSPOSIXErrorDomain, code: Int(ENOENT)),
                                         drive: gd, rootIsShut: { _ in true }) == .notFound)
        #expect(DirectoryReader.cloudMap(.unreadable("odd"), error: NSError(domain: "X", code: 1), drive: gd,
                                         rootIsShut: { _ in false })
            == .cloud(drive: "Google Drive", app: "Google Drive", problem: .providerUnavailable))
    }

    @Test func iCloudHintsNameNoSeparateApp() {
        let text = CloudText.listingFailed(folderName: "Notes", drive: "iCloud Drive", app: nil, problem: .offline)
        #expect(text.contains("iCloud Drive can’t be reached"))
        #expect(!text.contains("nil"))
    }

    // MARK: Delete routing (cmdr cloud_trash)

    @Test func onlyOnlineOnlyItemsInAKnownDriveSkipTheTrash() {
        let inside = url(drive + "/My Drive/big.mov")
        #expect(CloudTrashRoute.decide(inside, onlineOnly: true, home: home) == .deleteInDrive)
        #expect(CloudTrashRoute.decide(inside, onlineOnly: false, home: home) == .systemTrash)
        #expect(CloudTrashRoute.decide(url(drive), onlineOnly: true, home: home) == .systemTrash)
        #expect(CloudTrashRoute.decide(url("/Users/test/Library/Mobile Documents/com~apple~CloudDocs/a"),
                                       onlineOnly: true, home: home) == .systemTrash)
        #expect(CloudTrashRoute.decide(url("/Users/test/Library/CloudStorage/MacDroid-Phone/DCIM/a.jpg"),
                                       onlineOnly: true, home: home) == .systemTrash)
        #expect(CloudTrashRoute.decide(url("/Users/test/Downloads/a"), onlineOnly: true, home: home) == .systemTrash)
    }
}
