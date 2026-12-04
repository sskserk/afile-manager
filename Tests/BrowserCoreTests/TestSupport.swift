import Foundation
@testable import BrowserCore

/// A throwaway folder under the temp directory, removed on deinit.
final class TempTree {
    let root: URL

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appending(path: "BrowserCoreTests-\(UUID().uuidString)", directoryHint: .isDirectory)
            .resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    deinit {
        let root = root
        // A big tree (10,000 files) takes seconds to clear on a busy machine: never on the main thread, where it
        // would stall every other main-actor test of the process (030 follow-up flakiness fix).
        if Thread.isMainThread {
            DispatchQueue.global(qos: .utility).async { Self.remove(root) }
        } else {
            Self.remove(root)
        }
    }

    private static func remove(_ root: URL) {
        // Restore permissions and clear Locked flags so cleanup always works.
        chmod(root.path, 0o755)
        if let items = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) {
            for case let url as URL in items {
                lchflags(url.path, 0)
                if (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink != true {
                    chmod(url.path, 0o755)
                }
            }
        }
        try? FileManager.default.removeItem(at: root)
    }

    @discardableResult
    func file(_ name: String, bytes: Int = 0, in sub: String? = nil) throws -> URL {
        let folder = sub.map { root.appending(path: $0, directoryHint: .isDirectory) } ?? root
        let url = folder.appending(path: name, directoryHint: .notDirectory)
        try Data(count: bytes).write(to: url)
        return url
    }

    @discardableResult
    func folder(_ name: String) throws -> URL {
        let url = root.appending(path: name, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func link(_ name: String, to destination: String) throws {
        try FileManager.default.createSymbolicLink(
            atPath: root.appending(path: name).path, withDestinationPath: destination)
    }
}

func entry(_ name: String, _ kind: EntryKind = .file, size: Int64? = nil,
           modified: Date? = nil, hidden: Bool = false) -> Entry {
    Entry(url: URL(filePath: "/x/\(name)"), name: name, kind: kind, size: size,
          modified: modified, isHidden: hidden || name.hasPrefix("."))
}

extension Array where Element == Row {
    var names: [String] {
        map { row in
            switch row {
            case .parent: ".."
            case .entry(let e): e.name
            }
        }
    }
}

/// Foundation also has a `SortOrder`; the tests mean the core one.
typealias SortOrder = BrowserCore.SortOrder
