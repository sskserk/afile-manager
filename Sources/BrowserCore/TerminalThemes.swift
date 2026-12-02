import Foundation

/// A colour as 8-bit sRGB components (014). Parsed from `#RRGGBB`; compared by WCAG 2 contrast.
public struct RGB: Equatable, Hashable, Sendable {
    public let red: UInt8
    public let green: UInt8
    public let blue: UInt8

    public init(red: UInt8, green: UInt8, blue: UInt8) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    /// `#RRGGBB` or `RRGGBB`, any case, surrounding spaces ignored; anything else is nil.
    public init?(hex: String) {
        var text = hex.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("#") { text.removeFirst() }
        guard text.count == 6, text.allSatisfy(\.isHexDigit), let value = UInt32(text, radix: 16) else { return nil }
        red = UInt8((value >> 16) & 0xFF)
        green = UInt8((value >> 8) & 0xFF)
        blue = UInt8(value & 0xFF)
    }

    /// `#RRGGBB`, upper case.
    public var hex: String {
        let digits = String(format: "%02X%02X%02X", red, green, blue)
        return "#" + digits
    }

    /// WCAG 2 relative luminance, 0 (black) … 1 (white).
    public var luminance: Double {
        func linear(_ component: UInt8) -> Double {
            let c = Double(component) / 255
            return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    /// WCAG 2 contrast ratio, 1 … 21, in either order.
    public static func contrast(_ a: RGB, _ b: RGB) -> Double {
        let (l1, l2) = (a.luminance, b.luminance)
        return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
    }
}

/// A theme as written in source: hex strings, parsed and checked by `TerminalTheme.parse`.
public struct ThemeDefinition: Sendable {
    public var id: String
    public var name: String
    public var kind: TerminalTheme.Kind
    public var ansi: [String]
    public var foreground: String
    public var background: String
    public var cursor: String
    public var selection: String
    /// System only: foreground, background, cursor, selection in Dark Mode.
    public var dark: [String]?
    public var source: String

    public init(id: String, name: String, kind: TerminalTheme.Kind, ansi: [String], foreground: String,
                background: String, cursor: String, selection: String, dark: [String]? = nil, source: String) {
        self.id = id
        self.name = name
        self.kind = kind
        self.ansi = ansi
        self.foreground = foreground
        self.background = background
        self.cursor = cursor
        self.selection = selection
        self.dark = dark
        self.source = source
    }
}

public enum ThemeError: Error, Equatable {
    case badColor(String)
    case wrongCount(Int)
}

/// One terminal colour theme (014): 16 ANSI colours, foreground, background, caret and selection.
public struct TerminalTheme: Equatable, Sendable, Identifiable {
    public enum Kind: String, Sendable {
        case light, dark
        /// Follows the appearance with the system's own text colours (the System theme).
        case system
    }

    /// The four non-ANSI colours of one appearance.
    public struct Base: Equatable, Sendable {
        public let foreground: RGB
        public let background: RGB
        public let cursor: RGB
        public let selection: RGB
    }

    public let id: String
    public let name: String
    public let kind: Kind
    public let ansi: [RGB]
    /// For `.system`, the Light Mode values.
    public let base: Base
    /// `.system` only: the Dark Mode values (the app uses the dynamic system colours instead).
    public let darkVariant: Base?
    public let source: String

    public var foreground: RGB { base.foreground }
    public var background: RGB { base.background }
    public var cursor: RGB { base.cursor }
    public var selection: RGB { base.selection }

    /// The four colours for an appearance (`dark` matters only for `.system`).
    public func base(dark: Bool) -> Base { dark ? (darkVariant ?? base) : base }

    public static func parse(_ definition: ThemeDefinition) throws -> TerminalTheme {
        func color(_ text: String, _ field: String) throws -> RGB {
            guard let rgb = RGB(hex: text) else { throw ThemeError.badColor(field) }
            return rgb
        }
        guard definition.ansi.count == 16 else { throw ThemeError.wrongCount(definition.ansi.count) }
        let ansi = try definition.ansi.enumerated().map { try color($0.element, "ansi \($0.offset)") }
        let base = Base(foreground: try color(definition.foreground, "foreground"),
                        background: try color(definition.background, "background"),
                        cursor: try color(definition.cursor, "cursor"),
                        selection: try color(definition.selection, "selection"))
        var dark: Base?
        if let values = definition.dark {
            guard values.count == 4 else { throw ThemeError.wrongCount(values.count) }
            dark = Base(foreground: try color(values[0], "dark foreground"), background: try color(values[1], "dark background"),
                        cursor: try color(values[2], "dark cursor"), selection: try color(values[3], "dark selection"))
        }
        return TerminalTheme(id: definition.id, name: definition.name, kind: definition.kind, ansi: ansi,
                             base: base, darkVariant: dark, source: definition.source)
    }
}

/// The contrast rules every built-in theme meets (spec FR-011).
public enum ThemeCheck {
    /// WCAG AA for text.
    public static let minimumTextContrast = 4.5
    /// WCAG non-text contrast.
    public static let minimumCursorContrast = 3.0
    /// Selected text (foreground on the selection colour), WCAG large-text level.
    public static let minimumSelectedTextContrast = 3.0

    /// Empty when the theme is valid; otherwise one line per problem.
    public static func problems(_ theme: TerminalTheme) -> [String] {
        var problems: [String] = []
        if theme.ansi.count != 16 { problems.append("\(theme.id): \(theme.ansi.count) ANSI colours") }
        var bases = [("", theme.base)]
        if let dark = theme.darkVariant { bases.append((" (dark)", dark)) }
        for (label, base) in bases {
            let text = RGB.contrast(base.foreground, base.background)
            if text < minimumTextContrast {
                problems.append("\(theme.id)\(label): text contrast \(String(format: "%.2f", text))")
            }
            let caret = RGB.contrast(base.cursor, base.background)
            if caret < minimumCursorContrast {
                problems.append("\(theme.id)\(label): caret contrast \(String(format: "%.2f", caret))")
            }
            if base.selection == base.background { problems.append("\(theme.id)\(label): selection equals background") }
            // Selected text is drawn in the foreground colour on the selection colour.
            let selected = RGB.contrast(base.foreground, base.selection)
            if selected < minimumSelectedTextContrast {
                problems.append("\(theme.id)\(label): selected text contrast \(String(format: "%.2f", selected))")
            }
        }
        return problems
    }
}

/// The built-in themes, in popup order: System, the light ones, the dark ones (research R2).
public enum TerminalThemes {
    public static let all: [TerminalTheme] = definitions.map { definition in
        // The definitions are constants checked by the unit tests; a bad one is a programming error.
        do { return try TerminalTheme.parse(definition) } catch { preconditionFailure("theme \(definition.id): \(error)") }
    }

    public static let systemID = "system"
    public static var system: TerminalTheme { all[0] }

    public static func theme(id: String) -> TerminalTheme? { all.first { $0.id == id } }

    /// Terminal.app's ANSI palette, as published in SwiftTerm `Color.terminalAppColors` (MIT).
    static let terminalApp = [
        "#000000", "#C23621", "#25BC24", "#ADAD27", "#492EE1", "#D338D3", "#33BBC8", "#CBCCCD",
        "#818383", "#FC391F", "#31E722", "#EAEC23", "#5833FF", "#F935F8", "#14F0F0", "#E9EBEB",
    ]

    // Solarized (Ethan Schoonover, MIT).
    private static let base03 = "#002B36", base02 = "#073642", base01 = "#586E75", base00 = "#657B83"
    private static let base0 = "#839496", base1 = "#93A1A1", base2 = "#EEE8D5", base3 = "#FDF6E3"
    private static let solarizedANSI = [
        base02, "#DC322F", "#859900", "#B58900", "#268BD2", "#D33682", "#2AA198", base2,
        base03, "#CB4B16", base01, base00, base0, "#6C71C4", base1, base3,
    ]

    static let definitions: [ThemeDefinition] = [
        ThemeDefinition(
            id: systemID, name: L10n.tr("theme.system"), kind: .system, ansi: terminalApp,
            foreground: "#000000", background: "#FFFFFF", cursor: "#000000", selection: "#B3D7FF",
            dark: ["#FFFFFF", "#1E1E1E", "#FFFFFF", "#3F638B"],
            source: "Terminal.app ANSI palette via SwiftTerm (MIT); the system text and background colours"),
        ThemeDefinition(
            id: "basic", name: L10n.tr("theme.basic"), kind: .light, ansi: terminalApp,
            foreground: "#000000", background: "#FFFFFF", cursor: "#7F7F7F", selection: "#A4CDFF",
            source: "Terminal.app Basic profile; ANSI palette via SwiftTerm (MIT)"),
        ThemeDefinition(
            id: "solarized-light", name: "Solarized Light", kind: .light, ansi: solarizedANSI,
            // base01 instead of base00 for the text: base00 is 4.13:1 on base3 (research R2).
            foreground: base01, background: base3, cursor: base01, selection: base2,
            source: "Solarized, Ethan Schoonover (MIT)"),
        ThemeDefinition(
            id: "gruvbox-light", name: "Gruvbox Light", kind: .light,
            ansi: ["#FBF1C7", "#CC241D", "#98971A", "#D79921", "#458588", "#B16286", "#689D6A", "#7C6F64",
                   "#928374", "#9D0006", "#79740E", "#B57614", "#076678", "#8F3F71", "#427B58", "#3C3836"],
            foreground: "#3C3836", background: "#FBF1C7", cursor: "#3C3836", selection: "#D5C4A1",
            source: "gruvbox, Pavel Pertsev (MIT)"),
        ThemeDefinition(
            id: "pro", name: "Pro", kind: .dark, ansi: terminalApp,
            // The profile's dark grey caret is under 3:1 on black (research R2).
            foreground: "#F2F2F2", background: "#000000", cursor: "#A0A0A0", selection: "#414141",
            source: "Terminal.app Pro profile; ANSI palette via SwiftTerm (MIT)"),
        ThemeDefinition(
            id: "homebrew", name: "Homebrew", kind: .dark, ansi: terminalApp,
            foreground: "#28FE14", background: "#000000", cursor: "#38FE27", selection: "#1F4D1F",
            source: "Terminal.app Homebrew profile; ANSI palette via SwiftTerm (MIT)"),
        ThemeDefinition(
            id: "solarized-dark", name: "Solarized Dark", kind: .dark, ansi: solarizedANSI,
            foreground: base0, background: base03, cursor: base1, selection: base02,
            source: "Solarized, Ethan Schoonover (MIT)"),
        ThemeDefinition(
            id: "one-dark", name: "One Dark", kind: .dark,
            ansi: ["#282C34", "#E06C75", "#98C379", "#E5C07B", "#61AFEF", "#C678DD", "#56B6C2", "#ABB2BF",
                   "#5C6370", "#E06C75", "#98C379", "#E5C07B", "#61AFEF", "#C678DD", "#56B6C2", "#FFFFFF"],
            foreground: "#ABB2BF", background: "#282C34", cursor: "#528BFF", selection: "#3E4451",
            source: "Atom One Dark (MIT); terminal mapping as in onedark.vim (MIT)"),
        ThemeDefinition(
            id: "dracula", name: "Dracula", kind: .dark,
            ansi: ["#21222C", "#FF5555", "#50FA7B", "#F1FA8C", "#BD93F9", "#FF79C6", "#8BE9FD", "#F8F8F2",
                   "#6272A4", "#FF6E6E", "#69FF94", "#FFFFA5", "#D6ACFF", "#FF92DF", "#A4FFFF", "#FFFFFF"],
            foreground: "#F8F8F2", background: "#282A36", cursor: "#F8F8F2", selection: "#44475A",
            source: "Dracula Theme specification (MIT)"),
        ThemeDefinition(
            id: "nord", name: "Nord", kind: .dark,
            ansi: ["#3B4252", "#BF616A", "#A3BE8C", "#EBCB8B", "#81A1C1", "#B48EAD", "#88C0D0", "#E5E9F0",
                   "#4C566A", "#BF616A", "#A3BE8C", "#EBCB8B", "#81A1C1", "#B48EAD", "#8FBCBB", "#ECEFF4"],
            foreground: "#D8DEE9", background: "#2E3440", cursor: "#D8DEE9", selection: "#434C5E",
            source: "Nord, Arctic Ice Studio (MIT)"),
        ThemeDefinition(
            id: "gruvbox-dark", name: "Gruvbox Dark", kind: .dark,
            ansi: ["#282828", "#CC241D", "#98971A", "#D79921", "#458588", "#B16286", "#689D6A", "#A89984",
                   "#928374", "#FB4934", "#B8BB26", "#FABD2F", "#83A598", "#D3869B", "#8EC07C", "#EBDBB2"],
            foreground: "#EBDBB2", background: "#282828", cursor: "#EBDBB2", selection: "#504945",
            source: "gruvbox, Pavel Pertsev (MIT)"),
        ThemeDefinition(
            id: "far-classic", name: "Far Classic", kind: .dark,
            // IBM PC CGA palette; blue lightened so it shows on navy (research R2).
            ansi: ["#000000", "#AA0000", "#00AA00", "#AA5500", "#7B7BFF", "#AA00AA", "#00AAAA", "#AAAAAA",
                   "#555555", "#FF5555", "#55FF55", "#FFFF55", "#A8A8FF", "#FF55FF", "#55FFFF", "#FFFFFF"],
            foreground: "#55FFFF", background: "#000080", cursor: "#FFFF55", selection: "#008080",
            source: "IBM PC CGA palette (public); Far Manager / Norton Commander panel colours"),
    ]
}
