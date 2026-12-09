import Foundation

/// 043: one app colour theme (data, no AppKit). System Light / System Dark have no colours of their own: the app
/// draws them with macOS's colours exactly as before (FR-002). Every other theme gives each role an sRGB hex.
public struct AppTheme: Sendable, Equatable, Identifiable {
    /// Which macOS appearance the theme's window takes (FR-003).
    public enum Kind: String, Sendable { case light, dark }
    /// The Settings pane's card groups (FR-001).
    public enum Group: Int, Sendable, CaseIterable { case light, dark, retro }

    /// The colours a theme sets, as `0xRRGGBB`.
    public struct Colors: Sendable, Equatable {
        /// The file list (FR-003, FR-004).
        public var listBackground: UInt32
        public var listZebra: UInt32
        public var listText: UInt32
        public var listSecondary: UInt32
        public var marked: UInt32
        public var cursor: UInt32
        public var cursorText: UInt32
        /// The window: status bars, quick search, function key bar.
        public var bar: UInt32
        /// The tab strip.
        public var strip: UInt32
        /// The path row and the active tab.
        public var row: UInt32
        /// The path field.
        public var field: UInt32
        /// Favourite chips.
        public var chip: UInt32
        /// Tab marker, pane command buttons, focus.
        public var accent: UInt32
        /// 044: a marked row's own background (nil: the marked colour as a 16 % tint).
        public var markedRow: UInt32?
        /// 044: a marked name on the cursor bar (nil: the cursor text blended towards the marked colour).
        public var markedOnCursor: UInt32?

        public init(listBackground: UInt32, listZebra: UInt32, listText: UInt32, listSecondary: UInt32, marked: UInt32,
                    cursor: UInt32, cursorText: UInt32, bar: UInt32, strip: UInt32, row: UInt32, field: UInt32,
                    chip: UInt32, accent: UInt32, markedRow: UInt32? = nil, markedOnCursor: UInt32? = nil) {
            self.markedRow = markedRow
            self.markedOnCursor = markedOnCursor
            self.listBackground = listBackground
            self.listZebra = listZebra
            self.listText = listText
            self.listSecondary = listSecondary
            self.marked = marked
            self.cursor = cursor
            self.cursorText = cursorText
            self.bar = bar
            self.strip = strip
            self.row = row
            self.field = field
            self.chip = chip
            self.accent = accent
        }
    }

    public let id: String
    /// A key of the string table, or a proper name shown as is (FR-017).
    let nameKey: String?
    let properName: String?
    /// For a hybrid: the theme whose window it keeps ("%@, light list").
    let lightListOf: String?
    public let kind: Kind
    public let group: Group
    /// FR-005: the file list in the monospaced system font.
    public let monospacedList: Bool
    /// nil: macOS's own colours (System Light / Dark).
    public let colors: Colors?

    public var name: String {
        if let base = lightListOf { return L10n.tr("theme.app.lightList", AppThemes.theme(id: base)?.name ?? base) }
        if let nameKey { return L10n.tr(nameKey) }
        return properName ?? id
    }
}

/// 043: the built-in themes (FR-001), in the Settings pane's order. Colours from the design canvas.
public enum AppThemes {
    public static let systemLightID = "light"
    public static let systemDarkID = "dark"

    public static let all: [AppTheme] = light + dark + retro

    public static func theme(id: String) -> AppTheme? { all.first { $0.id == id } }

    public static let contrastID = "contrast"

    /// The Light pop-up of Follow macOS (FR-012): the light themes and High Contrast.
    public static var lightChoices: [AppTheme] { all.filter { $0.kind == .light || $0.id == contrastID } }
    /// The Dark pop-up: the dark and retro themes (High Contrast among them).
    public static var darkChoices: [AppTheme] { all.filter { $0.kind == .dark } }

    // swiftlint:disable function_parameter_count
    private static func theme(_ id: String, key: String? = nil, name: String? = nil, _ kind: AppTheme.Kind,
                              _ group: AppTheme.Group, mono: Bool = false, lightListOf: String? = nil,
                              _ c: AppTheme.Colors?) -> AppTheme {
        AppTheme(id: id, nameKey: key, properName: name, lightListOf: lightListOf, kind: kind, group: group,
                 monospacedList: mono, colors: c)
    }

    /// The canvas's columns: list bg, zebra, text, quiet text, marked, cursor, cursor text, bar, strip, row, field,
    /// chip, accent.
    private static func c(_ bg: UInt32, _ zebra: UInt32, _ text: UInt32, _ dim: UInt32, _ marked: UInt32,
                          _ cursor: UInt32, _ cursorText: UInt32, bar: UInt32, row: UInt32? = nil, field: UInt32,
                          chip: UInt32, accent: UInt32? = nil) -> AppTheme.Colors {
        AppTheme.Colors(listBackground: bg, listZebra: zebra, listText: text, listSecondary: dim, marked: marked,
                        cursor: cursor, cursorText: cursorText, bar: bar, strip: bar, row: row ?? bg, field: field,
                        chip: chip, accent: accent ?? cursor)
    }

    /// 044: a marked row's own background and a marked name's colour on the cursor bar.
    private static func marks(_ base: AppTheme.Colors, row: UInt32, onCursor: UInt32) -> AppTheme.Colors {
        var colors = base
        colors.markedRow = row
        colors.markedOnCursor = onCursor
        return colors
    }

    /// A dark theme's window around a light list (FR-004).
    private static func lightList(_ base: AppTheme.Colors, bg: UInt32, zebra: UInt32, text: UInt32, dim: UInt32,
                                  marked: UInt32) -> AppTheme.Colors {
        var colors = base
        colors.listBackground = bg
        colors.listZebra = zebra
        colors.listText = text
        colors.listSecondary = dim
        colors.marked = marked
        return colors
    }
    // swiftlint:enable function_parameter_count

    static let light: [AppTheme] = [
        theme(systemLightID, key: "theme.app.systemLight", .light, .light, nil),
        theme("paper", key: "theme.app.paper", .light, .light,
              c(0xF6F0E4, 0xEFE7D7, 0x2B2520, 0x62564A, 0xA0321A, 0x6E4426, 0xFFF8EE,
                bar: 0xE9E0CE, field: 0xFBF7EF, chip: 0xF6F0E4)),
        theme("solarized", name: "Solarized Light", .light, .light,
              c(0xFDF6E3, 0xF6EFDA, 0x36474D, 0x586E75, 0xB04012, 0x268BD2, 0xFDF6E3,
                bar: 0xEEE8D5, field: 0xFDF6E3, chip: 0xFDF6E3)),
        // 044: a lighter slate cursor bar; marked rows in warm stone with brown names.
        theme("graphite", key: "theme.app.graphite", .light, .light,
              marks(c(0xFAFAFA, 0xF2F2F3, 0x222226, 0x5C5C63, 0x5A4026, 0x737983, 0xFFFFFF,
                      bar: 0xE4E4E6, field: 0xFFFFFF, chip: 0xFAFAFA, accent: 0x4A4F57),
                    row: 0xEAE3D6, onCursor: 0xF6E3C8)),
        theme("sage", key: "theme.app.sage", .light, .light,
              c(0xF3F6F1, 0xEAF0E6, 0x1F2A22, 0x4E5E52, 0xA2461B, 0x3C7A57, 0xFFFFFF,
                bar: 0xDFE7DA, field: 0xFFFFFF, chip: 0xF3F6F1)),
        theme("gruvlight", name: "Gruvbox Light", .light, .light,
              c(0xFBF1C7, 0xF5E8BC, 0x3C3836, 0x665C54, 0xAF3A03, 0x076678, 0xFBF1C7,
                bar: 0xEBDBB2, field: 0xFBF1C7, chip: 0xFBF1C7)),
        theme("latte", name: "Catppuccin Latte", .light, .light,
              c(0xEFF1F5, 0xE8EBF1, 0x4C4F69, 0x5C5F77, 0xC20F35, 0x8839EF, 0xFFFFFF,
                bar: 0xE6E9EF, field: 0xFFFFFF, chip: 0xEFF1F5)),
    ]

    static let nordColors = c(0x2E3440, 0x323846, 0xECEFF4, 0xAEB7C7, 0xEBCB8B, 0x5E81AC, 0xFFFFFF,
                              bar: 0x3B4252, field: 0x2E3440, chip: 0x434C5E)
    static let tokyoColors = c(0x1A1B26, 0x1F2030, 0xC0CAF5, 0x9AA5CE, 0xE0AF68, 0x3D59A1, 0xFFFFFF,
                               bar: 0x16161E, field: 0x1A1B26, chip: 0x292E42)

    static let dark: [AppTheme] = [
        theme(systemDarkID, key: "theme.app.systemDark", .dark, .dark, nil),
        theme("nord", name: "Nord", .dark, .dark, nordColors),
        theme("nordlight", .dark, .dark, lightListOf: "nord",
              lightList(nordColors, bg: 0xFFFFFF, zebra: 0xF2F4F8, text: 0x2E3440, dim: 0x4C566A, marked: 0x9A4F2C)),
        theme("dracula", name: "Dracula", .dark, .dark,
              c(0x282A36, 0x2D2F3D, 0xF8F8F2, 0xA9B1D6, 0xF1FA8C, 0xBD93F9, 0x21222C,
                bar: 0x21222C, field: 0x282A36, chip: 0x44475A)),
        theme("soldark", name: "Solarized Dark", .dark, .dark,
              c(0x002B36, 0x04313C, 0xA3B1B1, 0x839496, 0xD6A400, 0x268BD2, 0xFDF6E3,
                bar: 0x073642, field: 0x002B36, chip: 0x073642)),
        theme("gruvdark", name: "Gruvbox Dark", .dark, .dark,
              c(0x282828, 0x2E2C2B, 0xEBDBB2, 0xBDAE93, 0xFABD2F, 0x458588, 0xFBF1C7,
                bar: 0x1D2021, field: 0x282828, chip: 0x3C3836)),
        theme("onedark", name: "One Dark", .dark, .dark,
              c(0x282C34, 0x2C313A, 0xDCDFE4, 0x9DA5B4, 0xE5C07B, 0x4D78CC, 0xFFFFFF,
                bar: 0x21252B, field: 0x282C34, chip: 0x3E4451)),
        theme("tokyo", name: "Tokyo Night", .dark, .dark, tokyoColors),
        theme("tokyolight", .dark, .dark, lightListOf: "tokyo",
              lightList(tokyoColors, bg: 0xFFFFFF, zebra: 0xF3F4F9, text: 0x343B58, dim: 0x5A607D, marked: 0x965027)),
        theme("mocha", name: "Catppuccin Mocha", .dark, .dark,
              c(0x1E1E2E, 0x232336, 0xCDD6F4, 0xA6ADC8, 0xF9E2AF, 0xCBA6F7, 0x1E1E2E,
                bar: 0x181825, field: 0x1E1E2E, chip: 0x313244)),
        theme("midnight", key: "theme.app.midnight", .dark, .dark,
              c(0x0B0F17, 0x101622, 0xD6DEEB, 0x93A0B5, 0xF2CC60, 0x1F6FEB, 0xFFFFFF,
                bar: 0x05070C, field: 0x0B0F17, chip: 0x161B26)),
    ]

    static let retro: [AppTheme] = [
        theme("far", name: "Far Classic", .dark, .retro, mono: true,
              c(0x000080, 0x000080, 0x55FFFF, 0x00C0C0, 0xFFFF55, 0x00A0A0, 0x000000,
                bar: 0x000060, field: 0x000060, chip: 0x000080)),
        theme("amber", key: "theme.app.amber", .dark, .retro, mono: true,
              c(0x120C02, 0x120C02, 0xFFB000, 0xC88A00, 0xFFF1C2, 0xFFB000, 0x120C02,
                bar: 0x0A0700, field: 0x0A0700, chip: 0x120C02)),
        theme("phosphor", key: "theme.app.phosphor", .dark, .retro, mono: true,
              c(0x031A08, 0x031A08, 0x33FF66, 0x22B84A, 0xFFFFFF, 0x33FF66, 0x031A08,
                bar: 0x021204, field: 0x021204, chip: 0x031A08)),
        theme(contrastID, key: "theme.app.contrast", .dark, .retro,
              c(0x000000, 0x000000, 0xFFFFFF, 0xE0E0E0, 0x00E5FF, 0xFFE600, 0x000000,
                bar: 0x000000, field: 0x000000, chip: 0x000000)),
    ]
}
