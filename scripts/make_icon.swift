// Renders AFile Manager's app icon (design option A, "Twin panes") to a 1024 px PNG.
// Build-time helper, not part of the app. Regenerate Support/AppIcon.icns with:
//   swift scripts/make_icon.swift /tmp/icon_1024.png
//   mkdir AppIcon.iconset; for s in 16 32 128 256 512: sips -z s s (and 2x) into icon_SxS[@2x].png
//   iconutil -c icns AppIcon.iconset -o Support/AppIcon.icns
import AppKit

func color(_ hex: Int, _ a: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: a)
}

let size = 1024
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
                           samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                           bytesPerRow: 0, bitsPerPixel: 0)!
rep.size = NSSize(width: size, height: size)
NSGraphicsContext.saveGraphicsState()
let ctx = NSGraphicsContext(bitmapImageRep: rep)!
NSGraphicsContext.current = ctx
// Flip so y grows downward, like the design.
let xf = NSAffineTransform()
xf.translateX(by: 0, yBy: CGFloat(size))
xf.scaleX(by: 1, yBy: -1)
xf.concat()

// Apple's macOS icon grid: an 824 pt tile centred in 1024, corner radius ~185.
let tile = NSRect(x: 100, y: 100, width: 824, height: 824)
let tilePath = NSBezierPath(roundedRect: tile, xRadius: 185, yRadius: 185)

// Drop shadow.
NSGraphicsContext.saveGraphicsState()
let shadow = NSShadow()
shadow.shadowColor = color(0x0A142D, 0.35)
shadow.shadowBlurRadius = 36
shadow.shadowOffset = NSSize(width: 0, height: -14) // flipped context: negative = down
shadow.set()
color(0x172544).setFill()
tilePath.fill()
NSGraphicsContext.restoreGraphicsState()

// Navy gradient, lighter at the top.
NSGradient(starting: color(0x2A3F6E), ending: color(0x172544))!.draw(in: tilePath, angle: 90)
// Top inner highlight.
NSGraphicsContext.saveGraphicsState()
tilePath.addClip()
color(0xFFFFFF, 0.18).setFill()
NSRect(x: tile.minX, y: tile.minY, width: tile.width, height: 2).fill()
NSGraphicsContext.restoreGraphicsState()

// Two panes.
let padTop: CGFloat = 116, padSide: CGFloat = 97, gap: CGFloat = 41
let paneW = (tile.width - padSide * 2 - gap) / 2
let paneH = tile.height - padTop * 2
let rowH: CGFloat = 52, rowGap: CGFloat = (824 - 116 * 2 - 82 - 52 * 6) / 5
// (bar width %, highlighted, folder)
let panes: [[(CGFloat, Bool, Bool)]] = [
    [(70, false, true), (55, false, true), (80, true, true), (60, false, false), (45, false, false), (65, false, false)],
    [(60, false, true), (75, false, true), (50, false, false), (68, false, false), (40, false, false), (58, false, false)],
]
for (index, rows) in panes.enumerated() {
    let pane = NSRect(x: tile.minX + padSide + CGFloat(index) * (paneW + gap), y: tile.minY + padTop,
                      width: paneW, height: paneH)
    color(0xF4F6FA).setFill()
    NSBezierPath(roundedRect: pane, xRadius: 41, yRadius: 41).fill()
    let inner = pane.insetBy(dx: 34, dy: 41)
    for (r, row) in rows.enumerated() {
        let rowRect = NSRect(x: inner.minX, y: inner.minY + CGFloat(r) * (rowH + rowGap), width: inner.width, height: rowH)
        if row.1 {
            color(0x2F7CF6).setFill()
            NSBezierPath(roundedRect: rowRect, xRadius: 15, yRadius: 15).fill()
        }
        let dot = NSRect(x: rowRect.minX + 15, y: rowRect.midY - 15, width: 37, height: 30)
        (row.1 ? color(0xFFFFFF) : row.2 ? color(0x5AAEF5) : color(0xB7C0CF)).setFill()
        NSBezierPath(roundedRect: dot, xRadius: 7.5, yRadius: 7.5).fill()
        let barX = dot.maxX + 19
        let barMax = rowRect.maxX - 15 - barX
        let bar = NSRect(x: barX, y: rowRect.midY - 7.5, width: barMax * row.0 / 100, height: 15)
        (row.1 ? color(0xFFFFFF, 0.9) : color(0xC9D0DC)).setFill()
        NSBezierPath(roundedRect: bar, xRadius: 7.5, yRadius: 7.5).fill()
    }
}

NSGraphicsContext.restoreGraphicsState()
let out = CommandLine.arguments[1]
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
print("wrote \(out)")
