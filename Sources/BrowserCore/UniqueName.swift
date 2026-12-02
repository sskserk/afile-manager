import Foundation

/// FileManager's ` (N)` names for Rename (spec FR-025, research R10).
public enum UniqueName {
    /// `stem (N).ext`, or the bare name for counter 0.
    public static func numberedName(base: String, ext: String?, counter: Int) -> String {
        switch (ext, counter) {
        case (let ext?, 0): "\(base).\(ext)"
        case (nil, 0): base
        case (let ext?, let n): "\(base) (\(n)).\(ext)"
        case (nil, let n): "\(base) (\(n))"
        }
    }

    /// Reads a trailing ` (digits)` off a stem so numbering continues the series:
    /// `photo (1)` → (`photo`, 2). Anything else is plain text: (`stem`, 1).
    public static func splitSequence(_ stem: String) -> (base: String, next: Int) {
        guard stem.hasSuffix(")"), let open = stem.range(of: " (", options: .backwards) else { return (stem, 1) }
        let digits = stem[open.upperBound..<stem.index(before: stem.endIndex)]
        guard !digits.isEmpty, digits.allSatisfy({ $0.isASCII && $0.isNumber }),
              let current = Int(digits), current < Int(Int32.max) else { return (stem, 1) }
        return (String(stem[..<open.lowerBound]), current + 1)
    }

    /// A file keeps its extension last (`photo.jpg` → `photo`, `jpg`); a leading-dot name has no
    /// extension; a folder numbers its whole name.
    public static func split(name: String, isFolder: Bool) -> (stem: String, ext: String?) {
        guard !isFolder, let dot = name.lastIndex(of: "."), dot != name.startIndex,
              name.index(after: dot) != name.endIndex else { return (name, nil) }
        return (String(name[..<dot]), String(name[name.index(after: dot)...]))
    }

    /// The first free sibling name for `name` in `folder`, starting at ` (1)` (or the next number
    /// of an existing series). A name is taken when anything is there, a dangling link included.
    public static func firstFree(for name: String, isFolder: Bool, in folder: URL) -> URL {
        let (stem, ext) = split(name: name, isFolder: isFolder)
        let (base, start) = splitSequence(stem)
        var counter = start
        while true {
            let candidate = folder.appending(path: numberedName(base: base, ext: ext, counter: counter),
                                             directoryHint: .notDirectory)
            if !FileCopier.exists(candidate) { return candidate }
            counter += 1
        }
    }
}
