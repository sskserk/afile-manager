import Darwin
import Foundation

// 019: Google Drive (and every other File Provider cloud drive) as an ordinary folder. Like cmdr, the app
// never talks to a cloud service: "Google Drive for desktop" mounts the drive under
// ~/Library/CloudStorage/GoogleDrive-<account>/ and macOS does the syncing. Everything here is path
// comparison and one `stat` flag; nothing asks the provider's daemon (no XPC, no download).

/// A cloud service whose drive macOS presents as a folder (spec 019 data-model.md `CloudProvider`).
public enum CloudProvider: Sendable, Equatable, Hashable {
    case googleDrive
    case iCloudDrive
    case dropbox
    case oneDrive
    case oneDriveForBusiness
    case box
    case pCloud
    /// A provider not known by name, with the label taken from its folder name.
    case other(String)

    /// The name shown in the path field, the tab title and the menus.
    public var displayName: String {
        switch self {
        case .googleDrive: "Google Drive"
        case .iCloudDrive: "iCloud Drive"
        case .dropbox: "Dropbox"
        case .oneDrive: "OneDrive"
        case .oneDriveForBusiness: "OneDrive for Business"
        case .box: "Box"
        case .pCloud: "pCloud"
        case .other(let label): label
        }
    }

    /// The app that syncs it, for the error hints; nil when there is no single app to name.
    public var appName: String? {
        switch self {
        case .googleDrive: "Google Drive"
        case .dropbox: "Dropbox"
        case .oneDrive, .oneDriveForBusiness: "OneDrive"
        case .box: "Box Drive"
        case .pCloud: "pCloud Drive"
        case .iCloudDrive, .other: nil
        }
    }

    /// Whether the service keeps deleted items recoverable (cmdr: Google Drive and Dropbox keep 30
    /// days). False for a provider not known by name: a `CloudStorage` folder can be a phone
    /// (MacDroid), where a delete is final.
    public var keepsDeletedItemsRecoverable: Bool {
        if case .other = self { return false }
        return true
    }

    /// The provider a `~/Library/CloudStorage` folder name belongs to (`<Provider>` or
    /// `<Provider>-<account>`); nil for an empty name.
    public static func fromCloudStorageFolder(_ name: String) -> CloudProvider? {
        guard !name.isEmpty, !name.hasPrefix(".") else { return nil }
        if name.hasPrefix("GoogleDrive") { return .googleDrive }
        if name.hasPrefix("Dropbox") { return .dropbox }
        if name.hasPrefix("OneDrive") { return name.contains("Business") ? .oneDriveForBusiness : .oneDrive }
        if name.hasPrefix("Box") { return .box }
        if name.hasPrefix("pCloud") { return .pCloud }
        let label = name.split(separator: "-", maxSplits: 1).first.map(String.init) ?? name
        return .other(label.isEmpty ? name : label)
    }

    /// Menu order: Google Drive first (the headline case), then iCloud Drive, then the rest by name.
    var sortRank: Int {
        switch self {
        case .googleDrive: 0
        case .iCloudDrive: 1
        default: 2
        }
    }
}

/// One cloud drive: its provider and the folder that is the drive's root (data-model.md `CloudDrive`).
public struct CloudDrive: Sendable, Equatable, Hashable {
    public let provider: CloudProvider
    /// The drive's root folder, never a folder inside it.
    public let root: URL
    /// The part of the folder name after `<Provider>-` (an account or a label), if any. Shown only to
    /// tell two drives of the same provider apart; never logged or saved.
    public let account: String?

    public init(provider: CloudProvider, root: URL, account: String?) {
        self.provider = provider
        self.root = root
        self.account = account
    }

    public var path: String { CloudDrives.trimmed(root.standardizedFileURL.path(percentEncoded: false)) }

    /// The friendly name: "Google Drive", whatever the account.
    public var name: String { provider.displayName }
}

/// Finding cloud drives by path (cmdr `cloud_provider::locate`). Pure: compares paths, reads no disk,
/// takes `home` so tests never need a real mount.
public enum CloudDrives {
    /// Where macOS mounts third-party File Provider drives (Google Drive, Dropbox, OneDrive, …).
    public static let cloudStorageSubpath = "Library/CloudStorage"
    /// iCloud Drive's documents.
    public static let iCloudDriveSubpath = "Library/Mobile Documents/com~apple~CloudDocs"

    /// The user's real home folder (not `$HOME`, which a shell can change).
    public static var userHome: URL { FileManager.default.homeDirectoryForCurrentUser }

    /// The drive holding `url` (or `url` itself when it is a drive's root); nil outside every drive,
    /// for the `CloudStorage` container itself, and for Google Drive's mirror mode (plain local files
    /// in a folder the user picked, indistinguishable by path).
    public static func locate(_ url: URL, home: URL = userHome) -> CloudDrive? {
        let parts = components(url)
        let homeParts = components(home)
        guard parts.count > homeParts.count, Array(parts.prefix(homeParts.count)) == homeParts else { return nil }
        let rest = Array(parts.dropFirst(homeParts.count))
        let iCloud = iCloudDriveSubpath.split(separator: "/").map(String.init)
        if rest.count >= iCloud.count, Array(rest.prefix(iCloud.count)) == iCloud {
            return CloudDrive(provider: .iCloudDrive, root: folderURL(homeParts + iCloud), account: nil)
        }
        let container = cloudStorageSubpath.split(separator: "/").map(String.init)
        guard rest.count > container.count, Array(rest.prefix(container.count)) == container else { return nil }
        let folder = rest[container.count]
        guard let provider = CloudProvider.fromCloudStorageFolder(folder) else { return nil }
        return CloudDrive(provider: provider, root: folderURL(homeParts + container + [folder]),
                          account: account(in: folder))
    }

    /// The text after the first `-` of a `CloudStorage` folder name, if any.
    static func account(in folder: String) -> String? {
        guard let dash = folder.firstIndex(of: "-") else { return nil }
        let rest = folder[folder.index(after: dash)...]
        return rest.isEmpty ? nil : String(rest)
    }

    /// The folder as the header shows it: `Google Drive/My Drive/Reports` instead of
    /// `~/Library/CloudStorage/GoogleDrive-<account>/My Drive/Reports`; nil outside a drive.
    public static func friendlyPath(_ url: URL, home: URL = userHome) -> String? {
        guard let drive = locate(url, home: home) else { return nil }
        let below = Array(components(url).dropFirst(components(drive.root).count))
        return ([drive.name] + below).joined(separator: "/")
    }

    /// A folder's display name: the drive's friendly name for a drive root, else nil (use the folder's
    /// own name).
    public static func rootName(_ url: URL, home: URL = userHome) -> String? {
        guard let drive = locate(url, home: home), drive.path == trimmed(url.standardizedFileURL.path(percentEncoded: false))
        else { return nil }
        return drive.name
    }

    /// The drives on this Mac, from the names in `~/Library/CloudStorage` plus iCloud Drive when its
    /// folder exists, in menu order. `list` returns a folder's names (nil when unreadable); `isFolder`
    /// says whether a path is a folder. Only the container's names are read, never a drive's contents.
    public static func discover(home: URL = userHome,
                                list: (URL) -> [String]? = { try? FileManager.default.contentsOfDirectory(atPath: $0.path) },
                                isFolder: (URL) -> Bool = PathRules.isExistingFolder) -> [CloudDrive] {
        var drives: [CloudDrive] = []
        let container = home.appending(path: cloudStorageSubpath, directoryHint: .isDirectory)
        for name in list(container) ?? [] {
            let root = container.appending(path: name, directoryHint: .isDirectory)
            guard let provider = CloudProvider.fromCloudStorageFolder(name), isFolder(root) else { continue }
            drives.append(CloudDrive(provider: provider, root: root, account: account(in: name)))
        }
        let iCloud = home.appending(path: iCloudDriveSubpath, directoryHint: .isDirectory)
        if isFolder(iCloud) { drives.append(CloudDrive(provider: .iCloudDrive, root: iCloud, account: nil)) }
        return drives.sorted { a, b in
            if a.provider.sortRank != b.provider.sortRank { return a.provider.sortRank < b.provider.sortRank }
            if a.name != b.name { return a.name.localizedStandardCompare(b.name) == .orderedAscending }
            return a.path < b.path
        }
    }

    /// The menu title for each drive: its friendly name, with the account added only when two drives
    /// share a name ("Google Drive — user@example.com").
    public static func menuTitles(_ drives: [CloudDrive]) -> [String] {
        var counts: [String: Int] = [:]
        for drive in drives { counts[drive.name, default: 0] += 1 }
        return drives.map { drive in
            guard counts[drive.name, default: 0] > 1, let account = drive.account else { return drive.name }
            return "\(drive.name) — \(account)"
        }
    }

    static func components(_ url: URL) -> [String] {
        url.standardizedFileURL.path(percentEncoded: false).split(separator: "/").map(String.init)
    }

    static func folderURL(_ parts: [String]) -> URL {
        URL(filePath: "/" + parts.joined(separator: "/"), directoryHint: .isDirectory)
    }

    static func trimmed(_ path: String) -> String {
        var path = path
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return path
    }
}

// MARK: - Online-only files

/// Whether a file's contents are on this Mac (data-model.md `CloudFileState`). Read from the file's own
/// `SF_DATALESS` flag (Finder's "online-only"), never from the provider: asking the provider is a
/// synchronous call into its daemon that can block (cmdr sync_status DETAILS).
public enum CloudFileState: Sendable, Equatable {
    /// The contents are here.
    case downloaded
    /// Only a placeholder is here; reading it downloads it.
    case onlineOnly

    /// From `st_flags`.
    public static func from(flags: UInt32) -> CloudFileState {
        flags & UInt32(SF_DATALESS) != 0 ? .onlineOnly : .downloaded
    }

    /// One `stat` (or `lstat` when `followLinks` is false); `.downloaded` when the path can't be read.
    /// Never opens the file, so it never downloads anything.
    public static func of(path: String, followLinks: Bool = true) -> CloudFileState {
        var info = stat()
        let result = followLinks ? stat(path, &info) : lstat(path, &info)
        return result == 0 ? from(flags: info.st_flags) : .downloaded
    }

    public static func isOnlineOnly(_ url: URL, followLinks: Bool = true) -> Bool {
        of(path: url.path(percentEncoded: false), followLinks: followLinks) == .onlineOnly
    }
}

// MARK: - Problems with a drive

/// Why a cloud folder or file could not be read (data-model.md `CloudProblem`).
public enum CloudProblem: Sendable, Equatable {
    /// macOS hasn't let FileManager into this drive (Privacy & Security).
    case accessNotGranted
    /// The provider app is signed out.
    case signedOut
    /// No connection to the service.
    case offline
    /// The provider app isn't running, is being updated, or its drive is turned off.
    case providerUnavailable

    /// `NSFileProviderErrorDomain` (FileProvider.framework), spelled out so BrowserCore stays
    /// Foundation-only; the codes are checked against the framework in the tests.
    public static let fileProviderErrorDomain = "NSFileProviderErrorDomain"
    public enum FileProviderCode {
        public static let notAuthenticated = -1000
        public static let serverUnreachable = -1004
        public static let providerNotFound = -2001
        public static let providerTranslocated = -2002
        public static let olderExtensionVersionRunning = -2003
        public static let newerExtensionVersionFound = -2004
        public static let cannotSynchronize = -2005
        public static let domainDisabled = -2011
        public static let providerDomainTemporarilyUnavailable = -2012
        public static let providerDomainNotFound = -2013
        public static let applicationExtensionNotFound = -2014
    }

    /// The problem one error names, looking through its underlying errors; nil when it names none of
    /// these (then the ordinary message is used).
    public static func classify(_ error: any Error) -> CloudProblem? {
        var current: NSError? = error as NSError
        var depth = 0
        while let ns = current, depth < 8 {
            if let problem = classify(domain: ns.domain, code: ns.code) { return problem }
            current = ns.userInfo[NSUnderlyingErrorKey] as? NSError
            depth += 1
        }
        return nil
    }

    public static func classify(domain: String, code: Int) -> CloudProblem? {
        switch domain {
        case fileProviderErrorDomain:
            switch code {
            case FileProviderCode.notAuthenticated: return .signedOut
            case FileProviderCode.serverUnreachable: return .offline
            case FileProviderCode.providerNotFound, FileProviderCode.providerTranslocated,
                 FileProviderCode.olderExtensionVersionRunning, FileProviderCode.newerExtensionVersionFound,
                 FileProviderCode.cannotSynchronize, FileProviderCode.domainDisabled,
                 FileProviderCode.providerDomainTemporarilyUnavailable, FileProviderCode.providerDomainNotFound,
                 FileProviderCode.applicationExtensionNotFound:
                return .providerUnavailable
            default: return nil
            }
        case NSPOSIXErrorDomain:
            switch Int32(code) {
            case ENETDOWN, ENETUNREACH, ENOTCONN, ETIMEDOUT, EHOSTUNREACH, EHOSTDOWN: return .offline
            default: return nil
            }
        case NSURLErrorDomain:
            switch code {
            case NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost, NSURLErrorTimedOut,
                 NSURLErrorCannotConnectToHost, NSURLErrorCannotFindHost:
                return .offline
            default: return nil
            }
        default:
            return nil
        }
    }

    /// Whether macOS privacy controls are what shut a drive: its root can't even be opened. One `open`
    /// of the root folder (no listing), only on an error path.
    public static func rootIsShut(_ drive: CloudDrive) -> Bool {
        let fd = open(drive.path, O_RDONLY | O_DIRECTORY)
        if fd >= 0 {
            close(fd)
            return false
        }
        return errno == EPERM || errno == EACCES
    }
}

// MARK: - Delete routing (wired by 022's F8, through `DeleteRouting`)

/// cmdr's rule for "move to Trash" inside a cloud drive (delete/cloud_trash.rs). Trashing an
/// online-only file downloads it first (the Trash is on the startup disk), so such an item is deleted
/// in the drive instead, where the service keeps it recoverable. 022's F8 routes through this
/// (`DeleteRouting.forTrash`).
public enum CloudTrashRoute: Sendable, Equatable {
    /// The ordinary system Trash.
    case systemTrash
    /// Delete in place (its own, clearly different confirmation); the service's trash keeps it.
    case deleteInDrive

    /// `onlineOnly`: the item (or anything inside a selected folder) is online-only.
    public static func decide(_ url: URL, onlineOnly: Bool, home: URL = CloudDrives.userHome) -> CloudTrashRoute {
        guard onlineOnly, let drive = CloudDrives.locate(url, home: home) else { return .systemTrash }
        // iCloud Drive trashes fine (Finder does it); an unknown provider may keep nothing; a drive's own
        // root is never deleted in place.
        guard drive.provider != .iCloudDrive, drive.provider.keepsDeletedItemsRecoverable,
              drive.path != CloudDrives.trimmed(url.standardizedFileURL.path(percentEncoded: false))
        else { return .systemTrash }
        return .deleteInDrive
    }
}
