import Foundation

/// The extension rule and the name ordering (research.md R6, R7).
public enum NameRules {
    /// Compound extensions recognized for files, matching the existing app.
    public static let compoundExtensions = ["tar.gz", "tar.bz2", "tar.xz", "tar.zst"]

    /// Longest plain extension, in ASCII characters.
    static let maxExtensionLength = 10

    /// Splits `name` into the text shown in the Name column and the Ext column.
    public static func split(name: String, kind: EntryKind) -> (displayName: String, ext: String) {
        let ext = extensionOf(name, kind: kind)
        guard !ext.isEmpty else { return (name, "") }
        return (String(name.dropLast(ext.count + 1)), ext)
    }

    /// The extension of `name` without its dot, or empty when it has none.
    public static func extensionOf(_ name: String, kind: EntryKind) -> String {
        switch kind {
        case .folder, .linkToFolder:
            return ""
        case .package:
            guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return "" }
            return String(name[name.index(after: dot)...])
        case .file, .linkToFile, .brokenLink:
            return compoundExtension(name) ?? plainExtension(name) ?? ""
        }
    }

    private static func compoundExtension(_ name: String) -> String? {
        for compound in compoundExtensions {
            // A real stem is needed before the dot, so `.tar.gz` alone is a dotfile.
            guard name.count > compound.count + 1 else { continue }
            let tail = name.suffix(compound.count + 1)
            guard tail.first == "." else { continue }
            let ext = tail.dropFirst()
            if ext.lowercased() == compound { return String(ext) }
        }
        return nil
    }

    private static func plainExtension(_ name: String) -> String? {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return nil }
        let ext = name[name.index(after: dot)...]
        guard !ext.isEmpty, ext.count <= maxExtensionLength,
              ext.unicodeScalars.allSatisfy({ $0.isASCII && CharacterSet.alphanumerics.contains($0) })
        else { return nil }
        return String(ext)
    }

    /// Finder's natural, case-insensitive order (`file2` before `file10`), made total by a
    /// literal comparison when Finder's order calls two names equal.
    public static func compare(_ a: String, _ b: String) -> ComparisonResult {
        let natural = a.localizedStandardCompare(b)
        if natural != .orderedSame { return natural }
        if a == b { return .orderedSame }
        return a < b ? .orderedAscending : .orderedDescending
    }
}

extension NameRules {
    /// 025: the text the Name column shows for `entry`. Off (the default): the name without the
    /// extension the Ext column shows (001 FR-009). On: the full file name, as on disk. The Ext
    /// column, sorting and every other place that names a file are unaffected either way.
    public static func visibleName(of entry: Entry, showingExtensions: Bool) -> String {
        showingExtensions ? entry.name : entry.displayName
    }
}
