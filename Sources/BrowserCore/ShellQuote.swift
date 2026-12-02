import Foundation

/// Words for a POSIX shell's command line (012): what the insertion keys type. A quoted word never
/// holds a raw control character, so typing it into a shell can't run anything.
public enum ShellQuote {
    /// Characters that need no quoting.
    private static let plain = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_@%+=:,./-".unicodeScalars)

    /// `text` as one shell word: plain when safe, else `'…'`, or `$'…'` when it has a control character.
    public static func word(_ text: String) -> String {
        if !text.isEmpty, text.unicodeScalars.allSatisfy({ plain.contains($0) }) { return text }
        if text.unicodeScalars.contains(where: isControl) { return ansiC(text) }
        return "'" + text.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
    }

    static func isControl(_ scalar: Unicode.Scalar) -> Bool {
        scalar.value < 0x20 || scalar.value == 0x7F
    }

    /// `$'…'` (zsh, bash, ksh): every control character escaped.
    private static func ansiC(_ text: String) -> String {
        var out = "$'"
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\n": out += "\\n"
            case "\t": out += "\\t"
            case "\r": out += "\\r"
            case "\\": out += "\\\\"
            case "'": out += "\\'"
            case _ where isControl(scalar): out += String(format: "\\x%02X", scalar.value)
            default: out.unicodeScalars.append(scalar)
            }
        }
        return out + "'"
    }
}
