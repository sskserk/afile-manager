import Darwin
import Foundation

/// The Info panel's "This Mac" section (013 research R5): local facts only, no name lookups.
public struct SystemFacts: Sendable, Equatable {
    public var computerName: String?
    public var userFullName: String
    public var userName: String
    public var osVersion: String
    public var memoryTotal: UInt64
    /// Activity Monitor's "Memory Used": app memory + wired + compressed. Nil if unknown.
    public var memoryUsed: UInt64?

    public init(computerName: String?, userFullName: String, userName: String, osVersion: String,
                memoryTotal: UInt64, memoryUsed: UInt64?) {
        self.computerName = computerName
        self.userFullName = userFullName
        self.userName = userName
        self.osVersion = osVersion
        self.memoryTotal = memoryTotal
        self.memoryUsed = memoryUsed
    }

    /// `computerName` comes from the app (SystemConfiguration); everything else is read here.
    public static func read(computerName: String?) -> SystemFacts {
        SystemFacts(computerName: computerName, userFullName: NSFullUserName(), userName: NSUserName(),
                    osVersion: osVersionText(), memoryTotal: ProcessInfo.processInfo.physicalMemory,
                    memoryUsed: memoryUsedBytes())
    }

    /// "macOS 26.1 (25B78)".
    static func osVersionText() -> String {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        var text = "macOS \(version.majorVersion).\(version.minorVersion)"
        if version.patchVersion > 0 { text += ".\(version.patchVersion)" }
        let full = ProcessInfo.processInfo.operatingSystemVersionString
        if let open = full.range(of: "(Build "), let close = full[open.upperBound...].firstIndex(of: ")") {
            text += " (\(full[open.upperBound..<close]))"
        }
        return text
    }

    /// One `host_statistics64` call (a snapshot; nothing is sampled over time).
    static func memoryUsedBytes() -> UInt64? {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &stats) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        let page = UInt64(getpagesize())
        let app = UInt64(stats.internal_page_count) &- UInt64(stats.purgeable_count)
        return (app + UInt64(stats.wire_count) + UInt64(stats.compressor_page_count)) * page
    }
}

/// The Info panel's "Disk" section: the volume holding a folder (013 research R6).
public struct VolumeFacts: Sendable, Equatable {
    public var name: String?
    public var format: String?
    public var total: Int64?
    public var free: Int64?
    /// Available for important use, purgeable space included (what Finder shows).
    public var available: Int64?
    public var mountPoint: String?
    public var isInternal: Bool?
    public var isRemovable = false
    public var isEjectable = false
    public var isReadOnly = false
    public var uuid: String?

    public init() {}

    public var usedShare: Double? {
        guard let total, total > 0, let free else { return nil }
        return Double(total - free) / Double(total)
    }

    public static func read(_ folder: URL) -> VolumeFacts? {
        let keys: Set<URLResourceKey> = [.volumeLocalizedNameKey, .volumeLocalizedFormatDescriptionKey,
                                         .volumeTotalCapacityKey, .volumeAvailableCapacityKey,
                                         .volumeAvailableCapacityForImportantUsageKey, .volumeURLKey,
                                         .volumeIsInternalKey, .volumeIsRemovableKey, .volumeIsEjectableKey,
                                         .volumeIsReadOnlyKey, .volumeUUIDStringKey]
        guard let values = try? folder.resourceValues(forKeys: keys) else { return nil }
        var facts = VolumeFacts()
        facts.name = values.volumeLocalizedName
        facts.format = values.volumeLocalizedFormatDescription
        facts.total = values.volumeTotalCapacity.map(Int64.init)
        facts.free = values.volumeAvailableCapacity.map(Int64.init)
        facts.available = values.volumeAvailableCapacityForImportantUsage
        facts.mountPoint = values.volume?.path(percentEncoded: false)
        facts.isInternal = values.volumeIsInternal
        facts.isRemovable = values.volumeIsRemovable ?? false
        facts.isEjectable = values.volumeIsEjectable ?? false
        facts.isReadOnly = values.volumeIsReadOnly ?? false
        facts.uuid = values.volumeUUIDString
        return facts
    }
}

/// Far's folder description file, adapted to the Mac (013 Clarifications): Far's defaults are
/// "DirInfo, File_Id.diz, Descript.ion, ReadMe.*, Read.Me"; README comes first here.
public enum DescriptionFile {
    public static let limit = 4096

    /// The first matching name, ignoring case.
    public static func pick(names: [String]) -> String? {
        let lower: [(name: String, lower: String)] = names.map { ($0, $0.lowercased()) }
        let exact = ["readme", "readme.md", "readme.txt"]
        for wanted in exact {
            if let hit = lower.first(where: { $0.lower == wanted }) { return hit.name }
        }
        let others: [String] = lower.filter { $0.lower.hasPrefix("readme.") }.map(\.name).sorted()
        if let hit = others.first { return hit }
        for wanted in ["read.me", "file_id.diz", "dirinfo", "descript.ion"] {
            if let hit = lower.first(where: { $0.lower == wanted }) { return hit.name }
        }
        return nil
    }

    /// Up to `limit` bytes of `url` as text, and whether it was cut.
    /// 019: an online-only file is skipped, never read (reading it would download it).
    public static func read(_ url: URL, limit: Int = limit) -> (text: String, truncated: Bool)? {
        if CloudFileState.isOnlineOnly(url) { return nil }
        guard let head = try? FileHead.read(url, limit: limit) else { return nil }
        let decoded = TextDecoding.decode(head.data, truncated: head.isTruncated)
        return (decoded.text, head.isTruncated)
    }
}
