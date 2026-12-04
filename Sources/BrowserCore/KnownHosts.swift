import CryptoKit
import Foundation

// 030: host keys the user chose to remember (research R8) and the cleanup of a crashed run (R3). File logic
// only; tested on temporary folders.

public enum KnownHosts {
    public enum Failure: Error, Equatable {
        case write(String)
    }

    /// Appends to `userFile` the lines of `privateFile` that it doesn't hold yet (byte for byte), creating its
    /// folder (0700) and the file (0600) when missing. Existing bytes are never rewritten. Returns how many
    /// lines were appended.
    @discardableResult
    public static func appendAccepted(from privateFile: URL, to userFile: URL) throws -> Int {
        guard let source = try? String(contentsOf: privateFile, encoding: .utf8) else { return 0 }
        let fresh = source.split(whereSeparator: \.isNewline).map(String.init)
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty && !$0.hasPrefix("#") }
        guard !fresh.isEmpty else { return 0 }
        let files = FileManager.default
        let folder = userFile.deletingLastPathComponent()
        if !files.fileExists(atPath: folder.path(percentEncoded: false)) {
            try files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        let existingText = (try? String(contentsOf: userFile, encoding: .utf8)) ?? ""
        var existing = Set(existingText.split(whereSeparator: \.isNewline).map(String.init))
        var toAppend: [String] = []
        for line in fresh where existing.insert(line).inserted { toAppend.append(line) }
        guard !toAppend.isEmpty else { return 0 }
        let path = userFile.path(percentEncoded: false)
        let fd = open(path, O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw Failure.write(path) }
        defer { close(fd) }
        var text = ""
        // A file whose last line has no newline gets one first, so the new line starts on its own.
        if !existingText.isEmpty, !existingText.hasSuffix("\n") { text += "\n" }
        text += toAppend.joined(separator: "\n") + "\n"
        let bytes = Array(text.utf8)
        var offset = 0
        while offset < bytes.count {
            let written = bytes[offset...].withUnsafeBufferPointer { write(fd, $0.baseAddress, $0.count) }
            guard written > 0 else { throw Failure.write(path) }
            offset += written
        }
        return toAppend.count
    }

    /// FR-072: the SHA256 fingerprint (as `ssh-keygen -l` prints it) of the key on line `line` (1-based) of a
    /// known-hosts file; nil when the line is missing or unreadable. Only that line is read.
    public static func fingerprint(file: String, line: Int) -> String? {
        guard line >= 1, let text = try? String(contentsOfFile: file, encoding: .utf8) else { return nil }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        guard line <= lines.count else { return nil }
        return fingerprint(ofLine: String(lines[line - 1]))
    }

    /// The fingerprint of one known-hosts line: `[@marker] hosts type base64-key [comment]`.
    public static func fingerprint(ofLine text: String) -> String? {
        var fields = text.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        if fields.first?.hasPrefix("@") == true { fields.removeFirst() }
        guard fields.count >= 3, let key = Data(base64Encoded: fields[2]), !key.isEmpty else { return nil }
        let digest = Data(SHA256.hash(data: key)).base64EncodedString()
        return "SHA256:" + digest.replacingOccurrences(of: "=", with: "")
    }

    /// The user's file a remembered key goes to: the first of the effective known-hosts files that isn't the
    /// private one, else `~/.ssh/known_hosts`.
    public static func firstUserFile(resolved: SSHResolvedConfig, useConfig: Bool, privateFile: String,
                                     home: String = NSHomeDirectory()) -> URL {
        let files = useConfig ? resolved.userKnownHostsFiles.filter { $0 != privateFile } : []
        return URL(filePath: files.first ?? home + "/.ssh/known_hosts")
    }
}

/// The launch cleanup of a run that ended without closing its connections (research R3).
public enum SFTPHousekeeping {
    public static let runFolderPrefix = "afm-"

    /// The app's run folders under `tmp` other than `current`.
    public static func staleRunFolders(in tmp: URL, current: URL?) -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: tmp.path(percentEncoded: false))) ?? []
        let currentPath = current?.standardizedFileURL.path(percentEncoded: false)
        return names.filter { $0.hasPrefix(runFolderPrefix) }.sorted().compactMap { name in
            let url = tmp.appending(path: name, directoryHint: .isDirectory)
            guard url.standardizedFileURL.path(percentEncoded: false) != currentPath else { return nil }
            var isFolder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false), isDirectory: &isFolder),
                  isFolder.boolValue, isOwnedByUser(url) else { return nil }
            return url
        }
    }

    /// The control sockets left in a run folder (`c-*`).
    public static func controlSockets(in folder: URL) -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []
        return names.filter { $0.hasPrefix("c-") }.sorted().map { folder.appending(path: $0, directoryHint: .notDirectory) }
    }

    static func isOwnedByUser(_ url: URL) -> Bool {
        var info = stat()
        guard lstat(url.path(percentEncoded: false), &info) == 0 else { return false }
        return info.st_uid == getuid()
    }
}
