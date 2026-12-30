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
    /// 053 FR-003, FR-004: the band's height for `count` tiles in `width`: with a scroll bar's room under the tiles
    /// when they don't all fit, so the bar never covers the names.
    public static func bandHeight(count: Int, width: Double, scrollBar: Double) -> Double {
        Double(count) * tileWidth > width ? stripHeight + scrollBar : stripHeight
    }
    /// The tile's picture is decoded to this many pixels on its longer side (research: the 2× tile box).
    public static let tilePixels = 160
    /// Cache bounds: tiles (small) and previews (one large picture each).
    public static let tileCacheLimit = 600
    public static let previewCacheLimit = 6
    /// 045 FR-003: decoded bytes at most: tiles (~100 KB each) and previews (a large picture is tens of MB; one
    /// larger than the limit is shown but not kept).
    public static let tileCacheBytes = 24 * 1_048_576
    public static let previewCacheBytes = 64 * 1_048_576
    /// A preview is decoded in steps of this many pixels on its longer side, so a resized pane reuses it.
    public static let previewPixelStep = 512
    /// The longest side a preview is ever decoded to (a 100% full-screen picture is clipped beyond it).
    public static let maxPreviewPixels = 16_384
    /// 040 FR-013: a document's preview is never made larger than this on its longer side (memory).
    public static let maxDocumentPixels = 6_144
    /// 040 FR-017: a document that isn't a PDF counts an A4 page's long side (points) as its size at 100%.
    public static let documentLongSide = 842.0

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

// MARK: - 040: zoom

/// How the full screen sizes its picture (040).
public enum RibbonZoomMode: Sendable, Equatable {
    /// Fitted in the area (039 FR-011: never past 100% for a picture).
    case fit
    /// One picture pixel per point (039 "1").
    case actualSize
    /// A zoom the user chose with the slider, the steps or the trackpad.
    case zoom(Double)

    /// FR-014: the mode the next item opens in: a chosen zoom doesn't carry over, Fit and 100% do.
    public var afterMove: RibbonZoomMode {
        if case .zoom = self { return .fit }
        return self
    }

    /// The zoom in use for a picture whose fitted zoom is `fit`.
    public func zoom(fit: Double) -> Double {
        switch self {
        case .fit: fit
        case .actualSize: 1
        case .zoom(let zoom): RibbonZoom.clamped(zoom)
        }
    }
}

/// The zoom's limits, steps and the slider's scale (040 FR-002, FR-010).
public enum RibbonZoom {
    public static let minimum = 0.25
    public static let maximum = 8.0
    public static let steps: [Double] = [0.25, 1.0 / 3, 0.5, 2.0 / 3, 0.75, 1, 1.5, 2, 3, 4, 6, 8]

    public static func clamped(_ zoom: Double) -> Double {
        guard zoom.isFinite else { return 1 }
        return min(max(zoom, minimum), maximum)
    }

    /// The next step above (`up`) or below `zoom`; at the ends, the end.
    public static func step(from zoom: Double, up: Bool) -> Double {
        let zoom = clamped(zoom)
        let tolerance = 0.001
        if up { return steps.first { $0 > zoom + tolerance } ?? maximum }
        return steps.last { $0 < zoom - tolerance } ?? minimum
    }

    /// The slider's place (0…1) for `zoom`, on a log scale so 100% is always in the same place.
    public static func sliderValue(for zoom: Double) -> Double {
        log(clamped(zoom) / minimum) / log(maximum / minimum)
    }

    /// The zoom at slider place `value` (0…1).
    public static func zoom(forSlider value: Double) -> Double {
        let value = value.isFinite ? min(max(value, 0), 1) : 0
        return clamped(minimum * pow(maximum / minimum, value))
    }

    /// The zoom that fits `natural` (its size at 100%) into `area`, never past `limit` (100% for pictures, 039 FR-011).
    /// Zero sizes give 1.
    public static func fit(natural: (width: Double, height: Double), area: (width: Double, height: Double),
                           limit: Double = 1) -> Double {
        guard natural.width > 0, natural.height > 0, area.width > 0, area.height > 0 else { return 1 }
        return min(area.width / natural.width, area.height / natural.height, limit)
    }
}

/// Where a zoomed picture lies in its area (040 FR-012): `origin` is the drawn picture's top-left corner in the area's
/// coordinates (y down). On an axis where the picture is smaller than the area it is centred; where it is larger it
/// covers the area, never showing past its edges.
public struct RibbonViewport: Sendable {
    public var natural: (width: Double, height: Double)
    public var area: (width: Double, height: Double)
    public var zoom: Double
    public var origin: (x: Double, y: Double)

    /// A viewport at `zoom`, centred.
    public init(natural: (width: Double, height: Double), area: (width: Double, height: Double), zoom: Double) {
        self.natural = natural
        self.area = area
        self.zoom = zoom
        origin = (0, 0)
        origin = clampedOrigin((area.width - size.width) / 2, (area.height - size.height) / 2)
    }

    /// The drawn size.
    public var size: (width: Double, height: Double) { (natural.width * zoom, natural.height * zoom) }

    /// The drawn rect, whole points.
    public var rect: (x: Double, y: Double, width: Double, height: Double) {
        (origin.x.rounded(), origin.y.rounded(), size.width.rounded(), size.height.rounded())
    }

    /// Whether the picture can move on either axis.
    public var canPan: Bool { size.width > area.width + 0.5 || size.height > area.height + 0.5 }

    /// The same picture at `zoom`, the point under `anchor` (area coordinates) staying put.
    public func zoomed(to zoom: Double, anchor: (x: Double, y: Double)) -> RibbonViewport {
        var next = self
        let ratio = self.zoom > 0 ? zoom / self.zoom : 1
        next.zoom = zoom
        next.origin = next.clampedOrigin(anchor.x - (anchor.x - origin.x) * ratio, anchor.y - (anchor.y - origin.y) * ratio)
        return next
    }

    /// Moved by `dx`, `dy` points (a drag's direction: the picture follows the pointer), within its edges.
    public func panned(dx: Double, dy: Double) -> RibbonViewport {
        var next = self
        next.origin = clampedOrigin(origin.x + dx, origin.y + dy)
        return next
    }

    private func clampedOrigin(_ x: Double, _ y: Double) -> (x: Double, y: Double) {
        func axis(_ value: Double, drawn: Double, room: Double) -> Double {
            if drawn <= room || !value.isFinite { return (room - drawn) / 2 }
            return min(max(value, room - drawn), 0)
        }
        return (axis(x, drawn: size.width, room: area.width), axis(y, drawn: size.height, room: area.height))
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
    /// 040 FR-010: one zoom step in or out.
    case zoomIn
    case zoomOut

    /// Esc and ⌥⌘F leave; ← → (↑ ↓) Home End move; Space marks; 0 / 1 Fit / 100%; R the ribbon; + = − and ⌘+ ⌘= ⌘−
    /// zoom, ⌘0 fits (040 FR-010).
    public static func action(for key: KeyPress) -> RibbonFullScreenAction? {
        if key.modifiers == [.command, .option], key.baseCharacters.lowercased() == "f" || key.keyCode == 3 { return .exit }
        if key.modifiers == [.command] || key.modifiers == [.command, .shift] {
            switch key.baseCharacters.isEmpty ? key.characters : key.baseCharacters {
            case "+", "=": return .zoomIn
            case "-", "_": return .zoomOut
            case "0": return key.modifiers == [.command] ? .fit : nil
            default: return nil
            }
        }
        guard key.modifiers.isDisjoint(with: [.command, .option, .control]) else { return nil }
        if key.keyCode == 53 { return .exit }
        if key.modifiers.isEmpty, let move = RibbonKey.pane(key) { return .move(move) }
        guard key.modifiers.isEmpty || key.modifiers == [.shift] else { return nil }
        if key.keyCode == 49, key.modifiers.isEmpty { return .toggleMark }
        switch key.characters.lowercased() {
        case "0": return key.modifiers.isEmpty ? .fit : nil
        case "1": return key.modifiers.isEmpty ? .actualSize : nil
        case "r": return .toggleRibbon
        case "+", "=": return .zoomIn
        case "-": return .zoomOut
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
    /// 040 FR-017: a PDF's first page in points, its rotation applied.
    public var pageWidth: Double?
    public var pageHeight: Double?

    public init(pixelWidth: Int? = nil, pixelHeight: Int? = nil, cameraModel: String? = nil, focalLength: Double? = nil,
                aperture: Double? = nil, pageCount: Int? = nil, pageWidth: Double? = nil, pageHeight: Double? = nil) {
        self.pageCount = pageCount
        self.pageWidth = pageWidth
        self.pageHeight = pageHeight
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

    // 040: the full screen's zoom.
    public static var zoomLabel: String { L10n.tr("ribbon.ax.zoom") }
    public static var zoomIn: String { L10n.tr("ribbon.zoomIn") }
    public static var zoomOut: String { L10n.tr("ribbon.zoomOut") }
    public static var zoomTip: String { TooltipText.with(L10n.tr("tip.ribbon.zoom"), key: "+ −") }
    public static var zoomInTip: String { TooltipText.with(L10n.tr("tip.ribbon.zoomIn"), key: "+") }
    public static var zoomOutTip: String { TooltipText.with(L10n.tr("tip.ribbon.zoomOut"), key: "−") }
    /// "250 %", "250 %" or "250%" as the language writes a percent.
    public static func percent(_ zoom: Double) -> String {
        (zoom.isFinite ? zoom : 1).formatted(.percent.precision(.fractionLength(0)).locale(L10n.locale))
    }
    public static var stripTip: String { L10n.tr("tip.ribbon.strip") }
}

extension Shortcut {
    // 039 (spec FR-002, FR-030; checked free 2026-12-08): ⌃⇧⌘P Ribbon Mode (next to ⌃⇧⌘T / ⌃⇧⌘L), ⌥⌘F Ribbon Full
    // Screen (⌃⌘F stays the system's window full screen).
    public static let ribbonMode = Shortcut(.character("p"), command: true, shift: true, control: true)
    public static let ribbonFullScreen = Shortcut(.character("f"), command: true, option: true)
}
