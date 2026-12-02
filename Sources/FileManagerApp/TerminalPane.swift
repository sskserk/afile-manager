import AppKit
import BrowserCore
import Synchronization
@preconcurrency import SwiftTerm

/// The terminal under the panes (012): SwiftTerm's local-process view, set up for this app.
/// - A steady caret, whatever programs ask for (Constitution II: no blinking, no wakeups).
/// - Links are never detected or opened (Constitution III).
/// - Programs can't read the clipboard: OSC 52 reads get nothing (`ClipboardGuard`).
/// - OSC 7 / 133 / 7701 reach the window on the main queue, in order; alternate-screen switches too.
@MainActor
final class TerminalPane: LocalProcessTerminalView {
    /// An OSC report (code, payload text), on the main queue, in order.
    var onReport: ((Int, String) -> Void)?
    /// A full-screen program entered (`true`) or left the alternate screen.
    var onAlternateScreen: ((Bool) -> Void)?
    /// A click in the terminal (it starts the shell when none runs).
    var onClick: (() -> Void)?

    private let alternate = Mutex(false)
    /// Lets the parse thread reach this view on the main actor without capturing it.
    private let relay = WeakPane()
    private var reports: TerminalOscObservation?
    /// Held strongly: SwiftTerm keeps its delegate weakly.
    private var clipboardGuard: ClipboardGuard?

    /// The caret shape chosen in Settings (014), read on the parse thread by `cursorStyleChanged`.
    private let chosenCaret = Mutex(CursorStyle.steadyBlock)
    /// The settings and appearance side last applied (014), so unchanged ones are not re-applied.
    private var applied: (settings: TerminalSettings, dark: Bool)?

    init(settings: TerminalSettings) {
        var options = TerminalOptions.default
        // The engine's own default stays xterm's blinking block: a program's caret reset (CSI 0 SP q)
        // comes back as `.blinkBlock`, which `cursorStyleChanged` turns into the chosen steady shape
        // (research R4). The chosen shape is set right below, before anything is drawn.
        options.cursorStyle = .blinkBlock
        super.init(frame: NSRect(x: 0, y: 0, width: 600, height: 40), font: TerminalLook.font(for: settings),
                   options: options)
        linkReporting = .none
        apply(settings)
        setAccessibilityLabel(CommandLineText.terminalLabel)
        let guardian = ClipboardGuard(view: self)
        clipboardGuard = guardian
        terminalDelegate = guardian
        relay.pane = self
        let box = relay
        reports = observeOscEvents(codes: [7, 133, ShellIntegration.followCapabilityCode]) { event in
            let text = String(decoding: event.payload, as: UTF8.self)
            let code = event.code
            Task { @MainActor in box.pane?.onReport?(code, text) }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    /// One terminal row, as SwiftTerm lays it out (ascent + descent + leading, rounded up), for the
    /// current font (014: it changes with Settings).
    var rowHeight: CGFloat {
        ceil(font.ascender - font.descender + font.leading)
    }

    /// How many cells fit across, for the placeholder prompt (016); 0 before the first layout.
    var columns: Int {
        let advance = ("W" as NSString).size(withAttributes: [.font: font]).width
        return advance > 0 ? Int(bounds.width / advance) : 0
    }

    // MARK: - Settings (014)

    /// Applies colours, font, bold rule and caret shape for the current appearance. The shell, the
    /// screen and the scroll-back are kept. Returns whether the font (and so the row height) changed.
    @discardableResult
    func apply(_ settings: TerminalSettings) -> Bool {
        let dark = TerminalLook.isDark(effectiveAppearance)
        if let applied, applied.settings == settings, applied.dark == dark { return false }
        let rowBefore = rowHeight
        let caretBefore = applied?.settings.cursor
        applied = (settings, dark)
        TerminalLook.apply(settings, dark: dark, to: self)
        if caretBefore != settings.cursor {
            let steady = TerminalLook.steadyStyle(settings.cursor)
            chosenCaret.withLock { $0 = steady }
            setCursorStyle(steady)
        }
        return rowHeight != rowBefore
    }

    /// "System" resolves its dynamic colours by itself; a separate Dark Mode theme needs re-applying.
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        if let settings = applied?.settings { apply(settings) }
    }

    // MARK: - SwiftTerm hooks

    /// Blinking caret styles become steady ones (Constitution II). `.blinkBlock` is the engine's
    /// default, so a reset returns to the shape chosen in Settings (research R4). The steady style is
    /// written back into the engine, whose state the renderer reads; steady styles map to themselves,
    /// so the write-back calls this method once more and stops.
    nonisolated override func cursorStyleChanged(source: Terminal, newStyle: CursorStyle) {
        let steady: CursorStyle = switch newStyle {
        case .blinkBlock: chosenCaret.withLock { $0 }
        case .steadyBlock: .steadyBlock
        case .blinkUnderline, .steadyUnderline: .steadyUnderline
        case .blinkBar, .steadyBar: .steadyBar
        }
        guard steady == newStyle else {
            source.setCursorStyle(steady)
            return
        }
        super.cursorStyleChanged(source: source, newStyle: steady)
    }

    nonisolated override func bufferActivated(source: Terminal) {
        super.bufferActivated(source: source)
        let on = source.isCurrentBufferAlternate
        let changed = alternate.withLock { value in
            guard value != on else { return false }
            value = on
            return true
        }
        guard changed else { return }
        let box = relay
        Task { @MainActor in box.pane?.onAlternateScreen?(on) }
    }

    /// Whether a full-screen program has the alternate screen.
    var isAlternateScreen: Bool { alternate.withLock { $0 } }

    /// Links are not followed (Constitution III); `linkReporting = .none` already hides them.
    override func requestOpenLink(source: TerminalView, request: TerminalLinkRequest) {}

    override func mouseDown(with event: NSEvent) {
        onClick?()
        super.mouseDown(with: event)
    }

    // MARK: - Placeholder

    /// Far's prompt, dim, while no shell runs (nothing runs on launch).
    func showPlaceholder(_ prompt: String, accessibility: String? = nil) {
        feed(text: "\r\u{1B}[2K\u{1B}[2m" + prompt + "\u{1B}[0m")
        setAccessibilityValue(accessibility ?? prompt)
    }

    /// Clears the placeholder line before the shell draws its own prompt.
    func clearPlaceholder() {
        feed(text: "\r\u{1B}[2K")
    }
}

/// A weak reference the OSC observer (a `@Sendable` closure) can hold; read only on the main actor.
private final class WeakPane: @unchecked Sendable {
    weak var pane: TerminalPane?
}

/// Stands between SwiftTerm and the view (a pattern SwiftTerm documents): forwards everything to the
/// view, except clipboard reads (OSC 52 `?`), which get nothing (Constitution III).
@MainActor
private final class ClipboardGuard: TerminalViewDelegate {
    private unowned let view: LocalProcessTerminalView

    init(view: LocalProcessTerminalView) { self.view = view }

    func clipboardRead(source: TerminalView) -> Data? { nil }

    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        view.sizeChanged(source: source, newCols: newCols, newRows: newRows)
    }
    func setTerminalTitle(source: TerminalView, title: String) { view.setTerminalTitle(source: source, title: title) }
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {
        view.hostCurrentDirectoryUpdate(source: source, directory: directory)
    }
    func send(source: TerminalView, data: ArraySlice<UInt8>) { view.send(source: source, data: data) }
    func scrolled(source: TerminalView, position: Double) { view.scrolled(source: source, position: position) }
    func requestOpenLink(source: TerminalView, request: TerminalLinkRequest) {}
    func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {}
    func bell(source: TerminalView) { view.bell(source: source) }
    func bell(source: TerminalView, style: BellStyle) { view.bell(source: source, style: style) }
    func clipboardCopy(source: TerminalView, content: Data) { view.clipboardCopy(source: source, content: content) }
    func kittyClipboardCapabilities(source: TerminalView) -> KittyClipboardCapabilities {
        view.kittyClipboardCapabilities(source: source)
    }
    func kittyClipboardAvailableMimeTypes(source: TerminalView, location: KittyClipboardLocation) -> [String]? {
        view.kittyClipboardAvailableMimeTypes(source: source, location: location)
    }
    func kittyClipboardRead(source: TerminalView, location: KittyClipboardLocation, mimeType: String) -> KittyClipboardReadResult? {
        view.kittyClipboardRead(source: source, location: location, mimeType: mimeType)
    }
    func kittyClipboardWrite(source: TerminalView, location: KittyClipboardLocation,
                             content: KittyClipboardWriteContent) -> KittyClipboardWriteResult {
        view.kittyClipboardWrite(source: source, location: location, content: content)
    }
    func kittyClipboardRequestPermission(source: TerminalView,
                                         request: KittyClipboardPermissionRequest) -> KittyClipboardPermissionResult {
        view.kittyClipboardRequestPermission(source: source, request: request)
    }
    func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) { view.iTermContent(source: source, content: content) }
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) { view.rangeChanged(source: source, startY: startY, endY: endY) }
    func programStatusChanged(source: TerminalView, records: [TerminalProgramStatus]) {
        view.programStatusChanged(source: source, records: records)
    }
    func selectionFinished(source: TerminalView) { view.selectionFinished(source: source) }
}
