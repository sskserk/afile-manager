import AppKit
import BrowserCore
import UniformTypeIdentifiers

/// Icons for visible rows only, cached (research.md R11). Files are looked up by type, not
/// per file; only packages (for example apps) get their own icon, per path.
@MainActor
final class IconProvider {
    static let shared = IconProvider()

    private var cache: [String: NSImage] = [:]
    private let iconSize = NSSize(width: 16, height: 16)

    func icon(for entry: Entry) -> NSImage {
        switch entry.kind {
        case .folder:
            return cached("folder") { NSWorkspace.shared.icon(for: .folder) }
        case .package:
            return cached("pkg:" + entry.url.path) { NSWorkspace.shared.icon(forFile: entry.url.path) }
        // 030: a server link's target is unknown (research R5): the link badge on a plain document icon, by
        // extension only; nothing is read for remote entries.
        case .linkToFile where !entry.url.isFileURL && entry.ext.isEmpty:
            return cached("link:remote") { badged(NSWorkspace.shared.icon(for: .data), symbol: "arrow.up.right.square.fill", tint: .controlAccentColor) }
        case .linkToFolder:
            return cached("link:folder") { badged(NSWorkspace.shared.icon(for: .folder), symbol: "arrow.up.right.square.fill", tint: .controlAccentColor) }
        case .file where entry.isOnlineOnly:
            // 019: an online-only file in a cloud drive: its type icon with a small cloud.
            let type = typeKey(entry.ext)
            return cached("cloud:" + type) { badged(NSWorkspace.shared.icon(for: contentType(type)), symbol: "icloud.fill", tint: .systemGray) }
        case .file:
            let type = typeKey(entry.ext)
            return cached("type:" + type) { NSWorkspace.shared.icon(for: contentType(type)) }
        case .linkToFile:
            let type = typeKey(entry.ext)
            return cached("link:" + type) { badged(NSWorkspace.shared.icon(for: contentType(type)), symbol: "arrow.up.right.square.fill", tint: .controlAccentColor) }
        case .brokenLink:
            return cached("broken") { badged(NSWorkspace.shared.icon(for: .data), symbol: "exclamationmark.triangle.fill", tint: .systemRed) }
        }
    }

    func parentIcon() -> NSImage {
        cached("parent") { NSWorkspace.shared.icon(for: .folder) }
    }

    private func typeKey(_ ext: String) -> String { ext.lowercased() }

    private func contentType(_ ext: String) -> UTType {
        guard !ext.isEmpty, let type = UTType(filenameExtension: ext) else { return .data }
        return type
    }

    private func cached(_ key: String, _ make: () -> NSImage) -> NSImage {
        if let image = cache[key] { return image }
        let image = make()
        image.size = iconSize
        cache[key] = image
        return image
    }

    /// Draws `base` with a small badge in the bottom-left corner, as a 2x bitmap.
    private func badged(_ base: NSImage, symbol: String, tint: NSColor) -> NSImage {
        let scale = 2
        let px = Int(iconSize.width) * scale
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0),
            let context = NSGraphicsContext(bitmapImageRep: rep)
        else { return base }
        rep.size = iconSize
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        base.draw(in: NSRect(origin: .zero, size: iconSize))
        let config = NSImage.SymbolConfiguration(pointSize: 7, weight: .bold)
            .applying(.init(paletteColors: [.white, tint]))
        if let badge = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(config) {
            badge.draw(in: NSRect(x: 0, y: 0, width: 8, height: 8))
        }
        NSGraphicsContext.restoreGraphicsState()
        let image = NSImage(size: iconSize)
        image.addRepresentation(rep)
        return image
    }
}
