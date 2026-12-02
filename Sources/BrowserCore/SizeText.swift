import Foundation

/// The Size column text (FR-011, FR-012).
public enum SizeText {
    /// The unit symbols in the app's language (French `ko`, `Mo`; Russian `кБ`, `МБ`; 026).
    /// Two decimals, no grouping (`1000.00`), with the language's decimal separator.
    static let number = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(2)).grouping(.never)
        .locale(L10n.locale)

    static let units = ["kB", "MB", "GB", "TB", "PB"].map { L10n.tr("size.unit.\($0)") }

    /// Folder-like entries show `<dir>`; unknown sizes show nothing.
    public static func string(for entry: Entry) -> String {
        if entry.kind.isFolderLike { return "<dir>" }
        guard let size = entry.size else { return "" }
        return string(bytes: size)
    }

    /// Decimal units, with the decimal separator of the app's language (`1,20 MB` in German): `0 bytes`, `1 byte`, `999 bytes`, `1.00 kB`, `12.35 MB`. The unit is
    /// chosen before rounding, as in the existing app, so 999,999 bytes is `1000.00 kB`.
    public static func string(bytes: Int64) -> String {
        if bytes < 1000 { return L10n.plural("size.bytes", Int(bytes)) }
        var value = Double(bytes) / 1000
        var unit = 0
        while value >= 1000, unit < units.count - 1 {
            value /= 1000
            unit += 1
        }
        return value.formatted(number) + " " + units[unit]
    }
}
