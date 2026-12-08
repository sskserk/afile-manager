import Foundation

// 039: Ribbon Mode, one option per tab (spec FR-001 – FR-005), the pane's preview over a ribbon of thumbnails
// (FR-010 – FR-017) and its full screen (FR-030 – FR-035). The rules and texts here; the app draws them.

/// Every rule of the ribbon.
public enum RibbonRules {
    /// The ribbon's tile: the picture's box and the name under it (points).
    public static let tileWidth = 96.0
    public static let tileImageHeight = 64.0
    public static let tileNameHeight = 16.0
    public static let tileGap = 6.0
    /// The ribbon's band: a row of tiles with a margin above and below.
    public static let stripHeight = tileImageHeight + tileNameHeight + 3 * tileGap
    /// The tile's picture is decoded to this many pixels on its longer side (research: the 2× tile box).
    public static let tilePixels = 160
    /// Cache bounds: tiles (small) and previews (one large picture each).
    public static let tileCacheLimit = 600
    public static let previewCacheLimit = 6
    /// A preview is decoded in steps of this many pixels on its longer side, so a resized pane reuses it.
    public static let previewPixelStep = 512
    /// The longest side a preview is ever decoded to (a 100% full-screen picture is clipped beyond it).
    public static let maxPreviewPixels = 16_384

    /// The option can apply to the tab: a local folder (not a server, the Connections list or a Found list, FR-003).
    public static func applies(to tab: TabState) -> Bool {
        tab.remote == nil && !tab.isConnections && !tab.isFound
    }

    /// The option is on and applies.
    public static func isShown(_ tab: TabState) -> Bool {
        tab.showsRibbon && applies(to: tab)
    }

    /// The menu items' and the button's state for `tab` (FR-002, FR-003), with the reason when dimmed.
    public static func menuState(for tab: TabState) -> ThumbnailMenuState {
        if tab.isConnections { return ThumbnailMenuState(enabled: false, checked: false, note: ThumbnailText.notOnConnections) }
        if tab.remote != nil { return ThumbnailMenuState(enabled: false, checked: false, note: ThumbnailText.notOnServer) }
        if tab.isFound { return ThumbnailMenuState(enabled: false, checked: false, note: TreeText.notOnFound) }
        return ThumbnailMenuState(enabled: true, checked: tab.showsRibbon)
    }

    /// Show as Tree and Show Thumbnails are dimmed while the ribbon is shown (FR-004).
    public static func dimsOtherViews(_ tab: TabState) -> Bool { isShown(tab) }

    /// The dimmed state of Show as Tree / Show Thumbnails while the ribbon is shown (FR-004).
    public static var dimmedByRibbon: ThumbnailMenuState { ThumbnailMenuState(enabled: false, checked: false, note: RibbonText.offInRibbon) }

    /// The page a Page Up / Page Down moves: the tiles that fit in `width`, at least 1.
    public static func page(width: Double) -> Int {
        max(Int(width / tileWidth), 1)
    }

    /// The tiles `0..<count` that show in a ribbon scrolled to `offset` and `width` wide.
    public static func visibleTiles(offset: Double, width: Double, count: Int) -> Range<Int> {
        guard count > 0, width > 0 else { return 0..<0 }
        let first = min(max(Int(floor(offset / tileWidth)), 0), count)
        let last = min(max(Int(ceil((offset + width) / tileWidth)), first), count)
        return first..<last
    }

    /// The tile under `x` (the ribbon's own coordinates), nil past the last one.
    public static func tile(at x: Double, count: Int) -> Int? {
        guard x >= 0 else { return nil }
        let index = Int(x / tileWidth)
        return index < count ? index : nil
    }

    /// The scroll offset that shows tile `index` whole, starting from `offset` (nil: no scroll needed).
    public static func scrollOffset(toShow index: Int, offset: Double, width: Double) -> Double? {
        let start = Double(index) * tileWidth
        let end = start + tileWidth
        if start < offset { return start }
        if end > offset + width { return max(end - width, 0) }
        return nil
    }

    /// A picture `width` × `height` fitted into `box` in its true shape, never larger than `limit` (its size at 100%,
    /// FR-011). Zero sizes give zero.
    public static func fitted(width: Double, height: Double, box: (width: Double, height: Double),
                              limit: Double = 1) -> (width: Double, height: Double) {
        guard width > 0, height > 0, box.width > 0, box.height > 0 else { return (0, 0) }
        let scale = min(box.width / width, box.height / height, limit)
        return ((width * scale).rounded(), (height * scale).rounded())
    }

    /// The pixel size a preview of a box `side` points long at `scale` is decoded to: rounded up to the next step,
    /// at most the picture's own (`imagePixels`, when known) and `maxPreviewPixels`.
    public static func previewPixels(side: Double, scale: Double, imagePixels: Int? = nil) -> Int {
        let wanted = max(Int((side * max(scale, 1)).rounded(.up)), 1)
        let stepped = ((wanted + previewPixelStep - 1) / previewPixelStep) * previewPixelStep
        let capped = min(stepped, maxPreviewPixels)
        if let imagePixels, imagePixels > 0 { return min(capped, imagePixels) }
        return capped
    }

    /// Where a key moves the cursor in the ribbon (FR-015): ← / ↑ one back, → / ↓ one on, Home, End, Page Up /
    /// Page Down by `page`. Nil: not a ribbon key, or no rows.
    public static func cursor(after key: RibbonKey, cursor: Int, count: Int, page: Int = 1) -> Int? {
        guard count > 0 else { return nil }
        let target: Int = switch key {
        case .previous: cursor - 1
        case .next: cursor + 1
        case .home: 0
        case .end: count - 1
        case .pageBack: cursor - max(page, 1)
        case .pageOn: cursor + max(page, 1)
        }
        return min(max(target, 0), count - 1)
    }
}

/// A key that moves the ribbon's cursor.
public enum RibbonKey: Sendable, Equatable {
    case previous, next, home, end, pageBack, pageOn

    /// The key for a press in the pane's ribbon (← → ↑ ↓ Home End Page Up Page Down without modifiers), else nil.
    public static func pane(_ key: KeyPress) -> RibbonKey? {
        guard key.modifiers.isDisjoint(with: [.command, .option, .control, .shift]) else { return nil }
        switch key.keyCode {
        case 123, 126: return .previous
        case 124, 125: return .next
        case 115: return .home
        case 119: return .end
        case 116: return .pageBack
        case 121: return .pageOn
        default: return nil
        }
    }
}

/// What a key does in the full screen (FR-032 – FR-035).
public enum RibbonFullScreenAction: Sendable, Equatable {
    case exit
    case move(RibbonKey)
    case toggleMark
    case fit
    case actualSize
    case toggleRibbon

    /// Esc and ⌥⌘F leave; ← → (↑ ↓) Home End move; Space marks; 0 / 1 Fit / 100%; R the ribbon.
    public static func action(for key: KeyPress) -> RibbonFullScreenAction? {
        if key.modifiers == [.command, .option], key.baseCharacters.lowercased() == "f" || key.keyCode == 3 { return .exit }
        guard key.modifiers.isDisjoint(with: [.command, .option, .control]) else { return nil }
        if key.keyCode == 53 { return .exit }
        if key.modifiers.isEmpty, let move = RibbonKey.pane(key) { return .move(move) }
        guard key.modifiers.isEmpty || key.modifiers == [.shift] else { return nil }
        if key.keyCode == 49, key.modifiers.isEmpty { return .toggleMark }
        switch key.characters.lowercased() {
        case "0": return key.modifiers.isEmpty ? .fit : nil
        case "1": return key.modifiers.isEmpty ? .actualSize : nil
        case "r": return .toggleRibbon
        default: return nil
        }
    }
}

/// A picture's facts from its image properties (ImageIO's dictionary, read by the app): pixel size and the camera
/// details the full screen shows (FR-032).
public struct RibbonImageFacts: Sendable, Equatable {
    public var pixelWidth: Int?
    public var pixelHeight: Int?
    public var cameraModel: String?
    /// Millimetres.
    public var focalLength: Double?
    /// The f-number.
    public var aperture: Double?
    /// 039 FR-R03: a PDF's pages.
    public var pageCount: Int?

    public init(pixelWidth: Int? = nil, pixelHeight: Int? = nil, cameraModel: String? = nil, focalLength: Double? = nil,
                aperture: Double? = nil, pageCount: Int? = nil) {
        self.pageCount = pageCount
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.cameraModel = cameraModel
        self.focalLength = focalLength
        self.aperture = aperture
    }

    /// From `CGImageSourceCopyPropertiesAtIndex`'s dictionary (its keys as strings: `PixelWidth`, `Orientation`,
    /// `{TIFF}` › `Model`, `{Exif}` › `FocalLength` / `FNumber`). EXIF orientations 5–8 swap width and height.
    public init(properties: [String: Any]) {
        func int(_ value: Any?) -> Int? { (value as? NSNumber)?.intValue ?? (value as? Int) }
        func double(_ value: Any?) -> Double? {
            guard let number = (value as? NSNumber)?.doubleValue ?? (value as? Double), number.isFinite, number > 0 else { return nil }
            return number
        }
        let width = int(properties["PixelWidth"])
        let height = int(properties["PixelHeight"])
        if let width, let height, case .pixels(let w, let h)? = ThumbnailDetail.imageSize(width: width, height: height,
                                                                                         orientation: int(properties["Orientation"])) {
            pixelWidth = w
            pixelHeight = h
        }
        let tiff = properties["{TIFF}"] as? [String: Any]
        let exif = properties["{Exif}"] as? [String: Any]
        let model = (tiff?["Model"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
        cameraModel = model?.isEmpty == false ? model : nil
        focalLength = double(exif?["FocalLength"])
        aperture = double(exif?["FNumber"])
    }

    public var pixels: ThumbnailDetail? {
        guard let pixelWidth, let pixelHeight else { return nil }
        return ThumbnailDetail.imageSize(width: pixelWidth, height: pixelHeight)
    }
}

/// The info texts (FR-012, FR-032).
public enum RibbonInfo {
    /// "6 / 16": the cursor's place among the rows (1-based).
    public static func position(_ index: Int, of count: Int) -> String {
        guard count > 0 else { return "" }
        return RibbonText.position(min(max(index, 0), count - 1) + 1, count)
    }

    /// The preview's label: name · pixel size (pictures) · size · modified · position (FR-012). Empty parts are left out.
    public static func label(for row: Row?, facts: RibbonImageFacts?, index: Int, count: Int,
                             timeZone: TimeZone = .current) -> String {
        guard let row else { return "" }
        var parts = [row.entry?.name ?? ".."]
        parts += details(for: row, facts: facts, camera: false, timeZone: timeZone)
        parts.append(position(index, of: count))
        return parts.filter { !$0.isEmpty }.joined(separator: separator)
    }

    /// The full screen's details: pixel size, size, modified and, when known, camera, focal length and aperture
    /// (FR-032). Empty parts are left out.
    public static func details(for row: Row?, facts: RibbonImageFacts?, camera: Bool = true,
                               timeZone: TimeZone = .current) -> [String] {
        guard let entry = row?.entry else { return [] }
        var parts: [String] = []
        if let pixels = facts?.pixels { parts.append(ThumbnailText.detail(pixels)) }
        if let pages = facts?.pageCount.flatMap(ThumbnailDetail.pageCount) { parts.append(ThumbnailText.detail(pages)) }
        if !entry.kind.isFolderLike { parts.append(SizeText.string(for: entry)) }
        parts.append(DateText.string(entry.modified, timeZone: timeZone))
        if camera, let facts {
            if let model = facts.cameraModel { parts.append(model) }
            if let focal = facts.focalLength { parts.append(RibbonText.focalLength(focal)) }
            if let aperture = facts.aperture { parts.append(RibbonText.aperture(aperture)) }
        }
        return parts.filter { !$0.isEmpty }
    }

    /// The folder the full screen names: the row's folder, `~` for home.
    public static func folder(of row: Row?, home: URL) -> String {
        guard let url = row?.entry?.url else { return "" }
        let folder = url.deletingLastPathComponent().standardizedFileURL.path(percentEncoded: false)
        var path = folder.count > 1 && folder.hasSuffix("/") ? String(folder.dropLast()) : folder
        let homePath = home.standardizedFileURL.path(percentEncoded: false).trimmingSuffix("/")
        if !homePath.isEmpty, path == homePath { path = "~" } else if !homePath.isEmpty, path.hasPrefix(homePath + "/") {
            path = "~" + path.dropFirst(homePath.count)
        }
        return path
    }

    public static let separator = " · "
}

private extension String {
    func trimmingSuffix(_ suffix: String) -> String {
        count > 1 && hasSuffix(suffix) ? String(dropLast(suffix.count)) : self
    }
}

/// Every user-visible string of 039.
public enum RibbonText {
    public static var menuTitle: String { L10n.tr("ribbon.menu") }
    public static var fullScreenMenuTitle: String { L10n.tr("ribbon.fullScreenMenu") }
    public static var tabMarkTooltip: String { L10n.tr("ribbon.tabMark") }
    public static var offInRibbon: String { L10n.tr("ribbon.offInRibbon") }
    public static var marked: String { L10n.tr("ribbon.marked") }
    public static var exit: String { L10n.tr("ribbon.exit") }
    public static var fit: String { L10n.tr("ribbon.fit") }
    public static var actualSize: String { L10n.tr("ribbon.actualSize") }
    public static var hideRibbon: String { L10n.tr("ribbon.hideRibbon") }
    public static var showRibbon: String { L10n.tr("ribbon.showRibbon") }
    public static var previous: String { L10n.tr("ribbon.previous") }
    public static var next: String { L10n.tr("ribbon.next") }
    public static var fullScreenButton: String { L10n.tr("ribbon.fullScreenButton") }
    public static var previewLabel: String { L10n.tr("ribbon.ax.preview") }
    public static var stripLabel: String { L10n.tr("ribbon.ax.strip") }

    /// The tab's accessibility label while the option applies (FR-005).
    public static func tabLabel(_ label: String) -> String { L10n.tr("tab.ribbonLabel", label) }

    public static func position(_ index: Int, _ count: Int) -> String {
        L10n.tr("ribbon.position", L10n.number(index), L10n.number(count))
    }

    public static func focalLength(_ millimetres: Double) -> String { L10n.tr("ribbon.focal", decimal(millimetres)) }
    public static func aperture(_ fNumber: Double) -> String { L10n.tr("ribbon.aperture", decimal(fNumber)) }

    /// Up to one decimal, none when whole ("50", "1.8", "1,8" in German).
    static func decimal(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0...1)).grouping(.never).locale(L10n.locale))
    }

    // Tooltips (038's wording: what it does, then its key).
    public static var fullScreenTip: String { TooltipText.with(L10n.tr("tip.ribbon.fullScreen"), key: Shortcut.ribbonFullScreen.displayText) }
    public static var exitTip: String { TooltipText.with(L10n.tr("tip.ribbon.exit"), key: TooltipText.escapeKey) }
    public static var previousTip: String { TooltipText.with(L10n.tr("tip.ribbon.previous"), key: "←") }
    public static var nextTip: String { TooltipText.with(L10n.tr("tip.ribbon.next"), key: "→") }
    public static var fitTip: String { TooltipText.with(L10n.tr("tip.ribbon.fit"), key: "0") }
    public static var actualSizeTip: String { TooltipText.with(L10n.tr("tip.ribbon.actualSize"), key: "1") }
    public static func ribbonTip(hidden: Bool) -> String {
        TooltipText.with(L10n.tr(hidden ? "tip.ribbon.showRibbon" : "tip.ribbon.hideRibbon"), key: "R")
    }
    public static var previewTip: String { L10n.tr("tip.ribbon.preview") }
    public static var stripTip: String { L10n.tr("tip.ribbon.strip") }
}

extension Shortcut {
    // 039 (spec FR-002, FR-030; checked free 2026-12-08): ⌃⇧⌘P Ribbon Mode (next to ⌃⇧⌘T / ⌃⇧⌘L), ⌥⌘F Ribbon Full
    // Screen (⌃⌘F stays the system's window full screen).
    public static let ribbonMode = Shortcut(.character("p"), command: true, shift: true, control: true)
    public static let ribbonFullScreen = Shortcut(.character("f"), command: true, option: true)
}
