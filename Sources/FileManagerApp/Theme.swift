import AppKit
import BrowserCore

/// 043: the app colour theme in AppKit terms. Every role is a dynamic `NSColor`, resolved when it is drawn: under a
/// dark appearance the Dark theme of Follow macOS (or the fixed theme), under a light one the Light theme. A theme
/// with no colours of its own (System Light / Dark) gives each role today's macOS colour (FR-002).
@MainActor
enum Theme {
    /// Posted after a change was applied (views that cache colours in layers refresh).
    static let didChange = Notification.Name("fm.theme.didChange")

    /// Settings › Appearance as last applied. Read from drawing code, which runs on the main thread.
    nonisolated(unsafe) private(set) static var settings = AppearanceSettings.defaults

    nonisolated static func theme(for appearance: NSAppearance) -> AppTheme {
        settings.theme(systemDark: appearance.isDark)
    }

    /// The theme's own colours where the view is drawn; nil for System Light / Dark.
    nonisolated static func colors(for appearance: NSAppearance) -> AppTheme.Colors? {
        theme(for: appearance).colors
    }

    // MARK: Applying

    /// Loads the settings and applies them: the app's appearance (nil in Follow macOS), then a redraw of every
    /// window. Nothing happens when nothing changed, unless `force`.
    static func apply(from store: PreferenceStore = UserDefaults.standard, force: Bool = false) {
        let loaded = AppearanceSettingsStore.load(from: store)
        guard force || loaded != settings else { return }
        settings = loaded
        switch loaded.forcedKind {
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        case nil: NSApp.appearance = nil
        }
        for window in NSApp.windows { redraw(window.contentView) }
        NotificationCenter.default.post(name: didChange, object: nil)
    }

    private static func redraw(_ view: NSView?) {
        guard let view else { return }
        view.needsDisplay = true
        view.needsLayout = true
        // Fonts (retro themes) and colours set at configure time: the rows on screen are styled again in place
        // (a reload would disturb the cursor and selection); rows made later pick the theme up as they are made.
        if let table = view as? NSTableView { restyle(table) }
        for sub in view.subviews { redraw(sub) }
    }

    static func restyle(_ table: NSTableView) {
        table.enumerateAvailableRowViews { rowView, _ in
            rowView.needsDisplay = true
            for case let cell as EntryCellView in rowView.subviews { cell.applyStyle() }
        }
    }

    // MARK: Roles

    nonisolated static func hex(_ value: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((value >> 16) & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255,
                blue: CGFloat(value & 0xFF) / 255, alpha: 1)
    }

    nonisolated static func role(_ name: String, fallback: NSColor,
                                 _ pick: @escaping @Sendable (AppTheme.Colors) -> NSColor) -> NSColor {
        NSColor(name: NSColor.Name("fm.theme." + name)) { appearance in
            guard let colors = colors(for: appearance) else { return fallback }
            return pick(colors)
        }
    }

    // The file list (FR-003, FR-004).
    static let listBackground = role("list", fallback: NSColor.alternatingContentBackgroundColors[0]) { hex($0.listBackground) }
    static let listZebra = role("zebra", fallback: NSColor.alternatingContentBackgroundColors[1]) { hex($0.listZebra) }
    static let listText = role("text", fallback: .labelColor) { hex($0.listText) }
    static let listSecondary = role("secondary", fallback: .secondaryLabelColor) { hex($0.listSecondary) }
    static let listTertiary = role("tertiary", fallback: .tertiaryLabelColor) { hex($0.listSecondary).withAlphaComponent(0.7) }
    static let marked = role("marked", fallback: .systemBlue) { hex($0.marked) }
    /// A marked row's background: the theme's own (044), else the marked colour as a tint.
    static let markedTint = role("markedTint", fallback: NSColor.systemBlue.withAlphaComponent(0.16)) {
        $0.markedRow.map(hex) ?? hex($0.marked).withAlphaComponent(0.16)
    }
    /// A marked name on the cursor bar: the theme's own (044), else the cursor's text tinted towards the marked colour.
    static let markedOnCursor = role("markedOnCursor", fallback: NSColor(srgbRed: 0.80, green: 0.90, blue: 1, alpha: 1)) {
        if let own = $0.markedOnCursor { return hex(own) }
        return hex($0.cursorText).blended(withFraction: 0.35, of: hex($0.marked)) ?? hex($0.cursorText)
    }
    static let cursorText = role("cursorText", fallback: .alternateSelectedControlTextColor) { hex($0.cursorText) }
    static let cursorSecondary = role("cursorSecondary",
                                      fallback: NSColor.alternateSelectedControlTextColor.withAlphaComponent(0.75)) {
        hex($0.cursorText).withAlphaComponent(0.75)
    }
    /// The cursor bar; nil where macOS draws its own (System Light / Dark).
    static func cursor(for appearance: NSAppearance) -> NSColor? {
        colors(for: appearance).map { hex($0.cursor) }
    }

    // The window (FR-003).
    static let bar = role("bar", fallback: .windowBackgroundColor) { hex($0.bar) }
    static let accent = role("accent", fallback: .controlAccentColor) { hex($0.accent) }

    /// FR-005: the file list's font (monospaced in the retro themes).
    static func listFont(size: CGFloat, weight: NSFont.Weight, for appearance: NSAppearance) -> NSFont {
        theme(for: appearance).monospacedList
            ? .monospacedSystemFont(ofSize: size, weight: weight) : .systemFont(ofSize: size, weight: weight)
    }
}

extension NSAppearance {
    nonisolated var isDark: Bool { bestMatch(from: [.darkAqua, .aqua]) == .darkAqua }
}
