import CArchive
import Foundation

/// The open-source libraries compiled into the app for archives (spec 050, constitution 6.0.0 Principle I).
/// Settings › Archives lists them; their licence texts are in the bundle's Resources/Licenses (scripts/bundle.sh).
public enum ArchiveLibraries {
    public struct Library: Equatable, Sendable {
        public let name: String
        public let version: String
        public let licence: String
        /// File name in Contents/Resources/Licenses.
        public let licenceFile: String
    }

    public static let all: [Library] = [
        Library(name: "libarchive", version: "3.8.1", licence: "BSD-2-Clause", licenceFile: "libarchive.txt"),
        Library(name: "zstd", version: "1.5.7", licence: "BSD-3-Clause", licenceFile: "zstd.txt"),
        Library(name: "lz4", version: "1.10.0", licence: "BSD-2-Clause", licenceFile: "lz4.txt"),
        Library(name: "xz (liblzma)", version: "5.8.1", licence: "0BSD", licenceFile: "xz.txt"),
        Library(name: "LZMA SDK", version: "25.01", licence: "Public domain", licenceFile: "lzma-sdk.txt"),
    ]

    /// libarchive's own version string, from the linked library ("libarchive 3.8.1 zlib/… liblzma/… …").
    public static var libarchiveDetails: String {
        String(cString: archive_version_details())
    }
}
