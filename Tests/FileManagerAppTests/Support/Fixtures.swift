import AppKit
import BrowserCore

/// A throwaway folder with files, removed with the value.
final class TempFolder {
    let url: URL

    init(files: [String] = [], folders: [String] = []) throws {
        url = URL(filePath: NSTemporaryDirectory(), directoryHint: .isDirectory)
            .appending(path: "fm-app-tests-" + UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        for name in folders { try FileManager.default.createDirectory(at: url.appending(path: name), withIntermediateDirectories: true) }
        for name in files { FileManager.default.createFile(atPath: url.appending(path: name).path, contents: Data("x".utf8)) }
    }

    func callAsFunction(_ name: String) -> URL { url.appending(path: name) }

    var path: String { url.path(percentEncoded: false) }

    deinit { try? FileManager.default.removeItem(at: url) }
}
