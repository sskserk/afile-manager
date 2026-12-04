import AppKit
@testable import FileManagerApp
import Testing

// App-level tests (031 follow-up, research R13): AppKit in-process with nothing on the user's screen.
//
// - `TestApp.start()` makes `NSApplication.shared` and nothing else: no `run()`, no activation. The test process has
//   no bundle, so its activation policy stays `.prohibited` (it can't become active or take focus).
// - Sheets go on an `OffscreenWindow`: a window that is never ordered in. AppKit still attaches a sheet to it
//   logically (`sheet.sheetParent` is set, `endSheet` runs the completion handler, NSAlert's buttons end it), but the
//   window server keeps every one of these windows off screen (zero bounds; see `ScreenGuard`). Note that an unshown
//   window's `attachedSheet` stays nil: use `SheetDriver.sheet` to find the sheet.
// - Controls are driven in-process only: `SheetDriver.press` (a click's state change, then the action sent as the
//   cell sends it), a field's text plus its delegate's text-changed message, Esc/Return as the button with that key
//   equivalent. No CGEvent, AppleScript or accessibility scripting, and no `performClick`/`performKeyEquivalent`:
//   those spin a nested event loop whose window-server wake-up can stop Swift Testing's main run loop (the test
//   process then exits 0 mid-run with no summary).

@MainActor
enum TestApp {
    /// The app's clipboard in tests: private, so no test reads or overwrites the user's clipboard.
    static let clipboard = NSPasteboard(name: NSPasteboard.Name("afm-tests-clipboard-" + UUID().uuidString))

    static func start() {
        _ = NSApplication.shared
        if Clipboard.board !== clipboard { Clipboard.board = clipboard }
    }
}

/// A sheet host that can never be shown: every way of ordering it in or making it key does nothing.
@MainActor
final class OffscreenWindow: NSWindow {
    init(size: NSSize = NSSize(width: 1100, height: 680)) {
        TestApp.start()
        super.init(contentRect: NSRect(origin: NSPoint(x: -20_000, y: -20_000), size: size),
                   styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: true)
        isReleasedWhenClosed = false
        isRestorable = false
        animationBehavior = .none
    }

    override func makeKeyAndOrderFront(_ sender: Any?) {}
    override func orderFront(_ sender: Any?) {}
    override func orderFrontRegardless() {}
    override func orderBack(_ sender: Any?) {}
    override func makeKey() {}
    override func makeMain() {}
    override func order(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {
        // Ordering out is harmless; nothing is ever ordered in.
        if place == .out { super.order(place, relativeTo: otherWin) }
    }
    override func center() {}
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// The window server's view: windows of this process that are on screen. Must stay empty.
@MainActor
enum ScreenGuard {
    static var windowsOnScreen: [String] {
        let pid = ProcessInfo.processInfo.processIdentifier
        let all = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        return all.filter { ($0[kCGWindowOwnerPID as String] as? Int32) == pid }.map { info in
            "\(info[kCGWindowNumber as String] ?? "?") \(info[kCGWindowBounds as String] ?? "")"
        }
    }

    static func expectNothingOnScreen(sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(windowsOnScreen.isEmpty, "a test put a window on screen", sourceLocation: sourceLocation)
        #expect(!NSApp.isActive, "a test activated the app", sourceLocation: sourceLocation)
    }
}
