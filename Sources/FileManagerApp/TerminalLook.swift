import AppKit
import BrowserCore
@preconcurrency import SwiftTerm

/// Turns `TerminalSettings` (014) into SwiftTerm colours, font and bold rule, for the terminal under
/// the panes and the Settings preview alike. Only public setters that keep the terminal's buffer are
/// used (research R3).
@MainActor
enum TerminalLook {
    /// The appearance's light / dark side.
    static func isDark(_ appearance: NSAppearance) -> Bool {
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }

    /// The chosen family at the chosen size; System Monospaced when none is chosen or it is not
    /// installed (the saved name is kept, spec Clarifications).
    static func font(for settings: TerminalSettings) -> NSFont {
        let size = CGFloat(settings.fontSize)
        if let family = settings.fontFamily,
           let font = NSFontManager.shared.font(withFamily: family, traits: [], weight: 5, size: size) {
            return font
        }
        return .monospacedSystemFont(ofSize: size, weight: .regular)
    }

    static func isInstalled(family: String) -> Bool {
        NSFontManager.shared.availableMembers(ofFontFamily: family) != nil
    }

    /// Installed families whose regular member is fixed pitch, sorted (research R6). Read on demand.
    static func monospacedFamilies() -> [String] {
        let manager = NSFontManager.shared
        let families = manager.availableFontFamilies.filter { family in
            guard let first = manager.availableMembers(ofFontFamily: family)?.first, first.count > 3,
                  let traits = first[3] as? NSNumber else { return false }
            return NSFontTraitMask(rawValue: traits.uintValue).contains(.fixedPitchFontMask)
        }
        return families.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// The steady SwiftTerm style for a shape (never a blinking one, Constitution II).
    static func steadyStyle(_ shape: CursorShape) -> CursorStyle {
        switch shape {
        case .block: .steadyBlock
        case .underline: .steadyUnderline
        case .bar: .steadyBar
        }
    }

    /// Colours, ANSI palette, bold rule and font of `settings` for the given appearance side.
    static func apply(_ settings: TerminalSettings, dark: Bool, to view: TerminalView) {
        let theme = settings.theme(dark: dark)
        if theme.kind == .system {
            // Dynamic system colours: SwiftTerm resolves them again when the appearance changes.
            view.nativeForegroundColor = .textColor
            view.nativeBackgroundColor = .textBackgroundColor
            view.selectedTextBackgroundColor = .selectedTextBackgroundColor
            view.selectedTextForegroundColor = .selectedTextColor
            view.caretColor = .textColor
        } else {
            view.nativeForegroundColor = theme.foreground.nsColor
            view.nativeBackgroundColor = theme.background.nsColor
            view.selectedTextBackgroundColor = theme.selection.nsColor
            view.selectedTextForegroundColor = theme.foreground.nsColor
            view.caretColor = theme.cursor.nsColor
        }
        // The character under a block caret takes the background colour (SwiftTerm's default).
        view.caretTextColor = nil
        view.installColors(theme.ansi.map(\.terminalColor))
        // Off: bold keeps its colour, and colours asked for by number stay as they are (research R3).
        view.collapseBrightColorsToBase = false
        view.useBrightColors = settings.boldAsBright
        let font = font(for: settings)
        if !view.font.isEqual(font) { view.font = font }
    }
}

extension RGB {
    var nsColor: NSColor {
        NSColor(srgbRed: CGFloat(red) / 255, green: CGFloat(green) / 255, blue: CGFloat(blue) / 255, alpha: 1)
    }

    var terminalColor: SwiftTerm.Color {
        SwiftTerm.Color(red8: UInt16(red), green8: UInt16(green), blue8: UInt16(blue))
    }
}
