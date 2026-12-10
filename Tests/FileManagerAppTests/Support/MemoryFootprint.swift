import AppKit
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// 045: memory as Activity Monitor shows it (physical footprint), in bytes.
enum MemoryFootprint {
    static let megabyte = 1_048_576.0

    /// This process.
    static func current() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? info.phys_footprint : 0
    }

    /// Another process of this user (0 when it is gone).
    static func of(pid: pid_t) -> UInt64 {
        var usage = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &usage) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V4, $0)
            }
        }
        return result == 0 ? usage.ri_phys_footprint : 0
    }

    /// The median of three readings half a second apart, in MB.
    static func settled(_ read: @Sendable () -> UInt64) async -> Double {
        var samples: [UInt64] = []
        for index in 0..<3 {
            if index > 0 { try? await Task.sleep(for: .milliseconds(500)) }
            samples.append(read())
        }
        return Double(samples.sorted()[1]) / megabyte
    }

    /// The same, for this process, while the main run loop keeps turning (autorelease pools drain).
    @MainActor
    static func settledHere() async -> Double {
        await settled { current() }
    }
}

/// 045 FR-008: the budgets the memory tests hold the app to, in MB. Set from T001's baseline (debug build,
/// `swift build`), lowered as tasks land; raised only with a note in specs/045-memory-footprint/research.md.
enum MemoryBudget {
    /// MT-20: idle footprint 10 s after launch (baseline 63.9 MB, 2026-12-10).
    static let launch = 70.0
    /// MT-21: after the browsing script, idle, at most this above the launch reading. Measured +57.7 / +65.3 MB: the
    /// allocator keeps freed memory (research.md), so this guards against growth, it is not the spec's first goal.
    static let afterBrowsing = 75.0
    /// MT-22: after the browsing script 10 times, idle. Measured 93.8 and 149.4 MB on the same script (the allocator's
    /// reuse decides it); a guard against runaway growth.
    static let longUse = 170.0
}

/// Generated pictures (no files in the repository): `count` PNGs of `side`×`side` pixels.
enum PictureFixtures {
    static func make(count: Int, side: Int, in folder: URL) throws {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        for index in 0..<count {
            guard let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { continue }
            let hue = CGFloat(index % 36) / 36
            context.setFillColor(NSColor(hue: hue, saturation: 0.6, brightness: 0.8, alpha: 1).cgColor)
            context.fill(CGRect(x: 0, y: 0, width: side, height: side))
            context.setFillColor(NSColor(hue: 1 - hue, saturation: 0.7, brightness: 0.5, alpha: 1).cgColor)
            context.fillEllipse(in: CGRect(x: side / 8, y: side / 8, width: side * 3 / 4, height: side * 3 / 4))
            guard let image = context.makeImage() else { continue }
            let url = folder.appending(path: String(format: "picture-%04d.png", index))
            guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
            else { continue }
            CGImageDestinationAddImage(destination, image, nil)
            CGImageDestinationFinalize(destination)
        }
    }

    /// `count` empty files (a large folder listing).
    static func makeFiles(count: Int, in folder: URL) {
        for index in 0..<count {
            FileManager.default.createFile(atPath: folder.appending(path: "file-\(index).txt").path, contents: nil)
        }
    }
}
