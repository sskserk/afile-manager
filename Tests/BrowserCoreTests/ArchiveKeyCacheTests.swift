import Darwin
import Foundation
import Testing
@testable import BrowserCore

/// 052 FR-005 / T008: found by the protected-archive tab-close cycles. The LZMA SDK's 7z AES code kept every password
/// it was given (as UTF-16) with its derived key in a process-wide cache of 32 (7zAes.cpp `g_GlobalKeyCache`), after
/// the app had wiped its own copy and the archive's tab was closed. Forgetting a password now empties that cache.
@Suite(.serialized) struct ArchiveKeyCacheTests {
    /// Whether `needle` is in the live part of this process's malloc memory (regions tagged as malloc's).
    static func inMallocMemory(_ needle: [UInt8]) -> Bool { !places(needle).isEmpty }

    /// Where `needle` is (address, region tag), leaving out the needle's own storage. Regions are copied with
    /// `mach_vm_read_overwrite` into a buffer outside malloc (never scanned itself): tests running alongside free and
    /// unmap memory while this looks, and a region gone in between is skipped instead of crashing the run.
    static func places(_ needle: [UInt8]) -> [(UInt, UInt32)] {
        var found: [(UInt, UInt32)] = []
        let own = needle.withUnsafeBytes { UInt(bitPattern: $0.baseAddress) }
        let task = mach_task_self_
        let chunk: mach_vm_size_t = 1 << 20
        var buffer: mach_vm_address_t = 0
        guard mach_vm_allocate(task, &buffer, chunk, VM_FLAGS_ANYWHERE) == KERN_SUCCESS else { return found }
        defer { mach_vm_deallocate(task, buffer, chunk) }
        let scratch = UnsafeRawPointer(bitPattern: UInt(buffer))!
        let overlap = mach_vm_size_t(needle.count - 1)
        var address: mach_vm_address_t = 0
        var depth: natural_t = 0
        while true {
            var size: mach_vm_size_t = 0
            var info = vm_region_submap_info_data_64_t()
            var count = mach_msg_type_number_t(MemoryLayout<vm_region_submap_info_data_64_t>.size / MemoryLayout<natural_t>.size)
            let result = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: Int32.self, capacity: Int(count)) {
                    mach_vm_region_recurse(task, &address, &size, &depth, $0, &count)
                }
            }
            guard result == KERN_SUCCESS else { return found }
            if info.is_submap != 0 {
                depth += 1
                continue
            }
            // VM_MEMORY_MALLOC … VM_MEMORY_MALLOC_MEDIUM (1–12), resident and readable.
            let tag = info.user_tag
            if (1...12).contains(tag), info.protection & VM_PROT_READ != 0, info.pages_resident > 0 {
                var at = address
                let end = address + size
                while at < end {
                    let length = min(chunk, end - at)
                    var read: mach_vm_size_t = 0
                    guard mach_vm_read_overwrite(task, at, length, buffer, &read) == KERN_SUCCESS else { break }
                    var start = scratch
                    var left = Int(read)
                    while left >= needle.count, let hit = memmem(start, left, needle, needle.count) {
                        let place = UInt(at) + UInt(UnsafeRawPointer(hit) - scratch)
                        if place != own, !found.contains(where: { $0.0 == place }) { found.append((place, tag)) }
                        let skip = UnsafeRawPointer(hit) - start + 1
                        start = UnsafeRawPointer(hit + 1)
                        left -= skip
                    }
                    if length <= overlap || at + length >= end { break }
                    at += length - overlap   // a needle across two chunks is still seen
                }
            }
            address += size
        }
    }

    static func utf16(_ text: String) -> [UInt8] { text.utf16.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] } }

    @Test func forgettingAPasswordEmptiesTheSevenZipKeyCache() throws {
        // A password no other test uses; the app's own copies are UTF-8, the SDK's are UTF-16.
        let password = "fm052-keycache-\(UUID().uuidString.prefix(8))"
        let needle = Self.utf16(password)
        let f = try ArchiveFixtures()
        let archive = try f.make(.sevenZip, name: "keycache.7z", password: password, hideNames: true)
        let passwords = ArchivePasswords()
        let secret = ArchiveSecret(password)
        passwords.remember(secret, for: archive)
        // The SDK's cache is process-wide: a forget in a test running alongside would push this key out before it
        // is seen, so no forget may run between listing and looking.
        try ArchivePasswords.keyCacheGate.withLock { _ in
            let listing = try ArchiveReader.list(archive, password: passwords.password(for: archive))
            #expect(listing.count > 0)
            #expect(Self.inMallocMemory(needle), "the 7z code keeps the password while it is remembered")
        }

        passwords.forget(archive)
        #expect(secret.isWiped)
        #expect(!Self.inMallocMemory(needle), "the 7z code still holds the forgotten password")
    }
}
