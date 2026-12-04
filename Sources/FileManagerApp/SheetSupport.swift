import AppKit

extension NSWindow {
    /// Shows `sheet` on this window and keeps `owner` alive until the sheet ends (031 T027, generalized in the
    /// app-level tests follow-up). AppKit holds the sheet's window but not the object that built it, and that
    /// object's controls target it weakly: without this, a sheet object kept only by the caller's local variable
    /// goes away at once and its buttons, fields and Esc stop working while the sheet is still up.
    func beginSheet(_ sheet: NSWindow, keeping owner: AnyObject,
                    completion: (@MainActor (NSApplication.ModalResponse) -> Void)? = nil) {
        beginSheet(sheet) { response in
            withExtendedLifetime(owner) { completion?(response) }
        }
    }
}

extension NSPanel {
    /// A sheet built with Auto Layout is exactly as tall (and wide) as its content wants, so no empty gap opens
    /// between its rows (031 T028). Its top edge stays put, so a sheet that is up grows and shrinks downwards.
    func fitToContent() {
        guard let content = contentView else { return }
        content.layoutSubtreeIfNeeded()
        let wanted = frameRect(forContentRect: NSRect(origin: .zero, size: content.fittingSize)).size
        guard wanted != frame.size else { return }
        let top = frame.maxY
        setFrame(NSRect(x: frame.minX, y: top - wanted.height, width: wanted.width, height: wanted.height),
                 display: isVisible, animate: false)
    }
}
