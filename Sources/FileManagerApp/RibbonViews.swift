import AppKit
import BrowserCore
import ImageIO
import QuickLookThumbnailing

// 039: Ribbon Mode's pane (board "B · Ribbon mode"): a large preview of the cursor item over a ribbon of every row
// (spec FR-010 – FR-017). The rows, the cursor and the marks are the pane model's; the ribbon only draws them and sends
// cursor moves and the list's keys back (the hidden list's own handlers).

// MARK: - Loading

/// The ribbon's pictures: ImageIO decodes, downsampled, off the main thread (FR-016). One job per file and size; a
/// ticket waits on it, the last cancel stops it, results are cached (bounded). No timer, no polling.
@MainActor
final class RibbonImageLoader {
    static let shared = RibbonImageLoader()

    /// A decoded picture (or none: the file couldn't be read as one), with its facts.
    struct Picture {
        let image: NSImage?
        let facts: RibbonImageFacts
        /// The longest side it was decoded to.
        let pixels: Int
    }

    /// What a decode hands back to the main actor.
    struct Decoded: @unchecked Sendable {
        let image: CGImage?
        let facts: RibbonImageFacts
    }

    /// Decodes `url` to at most `pixels` on its longer side (called off the main thread). Tests replace it.
    var decode: @Sendable (URL, Int) -> Decoded = { url, pixels in RibbonImageLoader.decodeImage(url, maxPixels: pixels) }

    /// For tests: how many decodes were started.
    private(set) var startedDecodes = 0

    private struct Job: Hashable {
        let key: ThumbnailKey
        let pixels: Int
        let tile: Bool
        /// FR-R02: a preview made by QuickLook (not a picture ImageIO decodes).
        var document = false
    }

    /// Makes a document's preview at most `pixels` on its longer side (off the main thread). Tests replace it.
    var render: @Sendable (URL, Int) async -> Decoded = { url, pixels in await RibbonImageLoader.quickLookPreview(url, pixels: pixels) }

    private var tiles = LRUCache<ThumbnailKey, Picture>(limit: RibbonRules.tileCacheLimit,
                                                       costLimit: RibbonRules.tileCacheBytes)
    private var previews = LRUCache<ThumbnailKey, Picture>(limit: RibbonRules.previewCacheLimit,
                                                          costLimit: RibbonRules.previewCacheBytes)
    private var waiters = ThumbnailWaiters<Job>()
    private var callbacks: [Int: @MainActor (Picture) -> Void] = [:]
    private var tasks: [Job: Task<Void, Never>] = [:]
    private var nextTicket = 0

    /// Whether the row is a picture the ribbon decodes itself: a local image file whose contents are here.
    static func isPicture(_ row: Row?) -> Bool {
        guard let row, let entry = row.entry, ThumbnailRules.content(for: row) == .preview else { return false }
        return ThumbnailLoader.detailKind(of: entry.url) == .image
    }

    /// FR-R02: a local file QuickLook can draw large (a PDF, a document): not a picture, contents here.
    static func isDocument(_ row: Row?) -> Bool {
        guard let row, let entry = row.entry, ThumbnailRules.content(for: row) == .preview else { return false }
        return ThumbnailLoader.detailKind(of: entry.url) != .image
    }

    func cachedTile(_ entry: Entry) -> Picture? { tiles.value(for: ThumbnailKey(entry: entry)) }
    func cachedPreview(_ entry: Entry) -> Picture? { previews.value(for: ThumbnailKey(entry: entry)) }

    /// How many jobs are running (tests).
    var runningJobs: Int { tasks.count }

    func clearCache() {
        tiles.removeAll()
        previews.removeAll()
    }

    /// How many pictures are cached, and their decoded bytes (tests).
    var cachedCount: Int { tiles.count + previews.count }
    var cachedBytes: Int { tiles.totalCost + previews.totalCost }

    /// Cached pictures of paths that match (tests).
    func cachedCount(where matches: (String) -> Bool) -> Int {
        tiles.count { matches($0.path) } + previews.count { matches($0.path) }
    }

    /// 045 FR-005: drops the tiles and previews of paths that match; returns how many went.
    @discardableResult
    func drop(where matches: (String) -> Bool) -> Int {
        let before = cachedCount
        tiles.removeAll { matches($0.path) }
        previews.removeAll { matches($0.path) }
        return before - cachedCount
    }

    /// A tile's picture; `done` gets it on the main actor. Returns the ticket to cancel with.
    func requestTile(_ entry: Entry, done: @escaping @MainActor (Picture) -> Void) -> Int {
        request(Job(key: ThumbnailKey(entry: entry), pixels: RibbonRules.tilePixels, tile: true), url: entry.url, done: done)
    }

    /// The preview at `pixels` on its longer side.
    func requestPreview(_ entry: Entry, pixels: Int, document: Bool = false,
                        done: @escaping @MainActor (Picture) -> Void) -> Int {
        request(Job(key: ThumbnailKey(entry: entry), pixels: pixels, tile: false, document: document), url: entry.url,
                done: done)
    }

    func cancel(_ ticket: Int) {
        callbacks[ticket] = nil
        guard let job = waiters.remove(ticket) else { return }
        tasks.removeValue(forKey: job)?.cancel()
    }

    private func request(_ job: Job, url: URL, done: @escaping @MainActor (Picture) -> Void) -> Int {
        nextTicket += 1
        let ticket = nextTicket
        callbacks[ticket] = done
        if waiters.add(ticket, for: job) { start(job, url: url) }
        return ticket
    }

    private func start(_ job: Job, url: URL) {
        startedDecodes += 1
        let decode = self.decode
        let render = self.render
        tasks[job] = Task.detached(priority: job.tile ? .utility : .userInitiated) { [weak self] in
            guard !Task.isCancelled else { return }
            let decoded = job.document ? await render(url, job.pixels) : decode(url, job.pixels)
            guard !Task.isCancelled else { return }
            await self?.finished(job, decoded)
        }
    }

    private func finished(_ job: Job, _ decoded: Decoded) {
        guard tasks.removeValue(forKey: job) != nil else { return }
        let image = decoded.image.map { NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height)) }
        let picture = Picture(image: image, facts: decoded.facts, pixels: job.pixels)
        let cost = decoded.image.map { PictureCost.bytes(width: $0.width, height: $0.height) } ?? 0
        if job.tile {
            tiles.set(picture, for: job.key, cost: cost)
        } else if (previews.peek(job.key)?.pixels ?? 0) <= job.pixels {
            previews.set(picture, for: job.key, cost: cost)
        }
        for ticket in waiters.finish(job) {
            let done = callbacks.removeValue(forKey: ticket)
            done?(picture)
        }
    }

    /// FR-R02 / FR-R03: QuickLook's thumbnail at `pixels` (the preview's size, not a tile's), and a PDF's page count.
    /// Cancelling the task cancels the QuickLook request.
    nonisolated static func quickLookPreview(_ url: URL, pixels: Int) async -> Decoded {
        let pages = ThumbnailLoader.withoutDownloads { () -> Int? in
            guard case .pages(let count)? = ThumbnailLoader.pdfPages(url) else { return nil }
            return count
        }
        let side = CGFloat(max(pixels, 1))
        nonisolated(unsafe) let request = QLThumbnailGenerator.Request(
            fileAt: url, size: CGSize(width: side, height: side), scale: 1, representationTypes: .thumbnail)
        let image: CGImage? = await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<CGImage?, Never>) in
                QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { representation, _ in
                    nonisolated(unsafe) let image = representation?.cgImage
                    continuation.resume(returning: image)
                }
            }
        } onCancel: {
            QLThumbnailGenerator.shared.cancel(request)
        }
        let page = ThumbnailLoader.withoutDownloads { pdfPageSize(url) }
        return Decoded(image: image, facts: RibbonImageFacts(pageCount: pages, pageWidth: page?.width, pageHeight: page?.height))
    }

    /// 040 FR-017: a PDF's first page in points (its crop box, its rotation applied); nil for anything else.
    nonisolated static func pdfPageSize(_ url: URL) -> (width: Double, height: Double)? {
        guard url.pathExtension.lowercased() == "pdf", !CloudFileState.isOnlineOnly(url, followLinks: true),
              let document = CGPDFDocument(url as CFURL), let page = document.page(at: 1) else { return nil }
        let box = page.getBoxRect(.cropBox)
        guard box.width > 0, box.height > 0 else { return nil }
        let turned = abs(page.rotationAngle) % 180 == 90
        return turned ? (Double(box.height), Double(box.width)) : (Double(box.width), Double(box.height))
    }

    /// The image's facts and a downsampled image, the EXIF turn applied. Reads with downloads off, so an online-only
    /// file is never fetched (033 FR-006).
    nonisolated static func decodeImage(_ url: URL, maxPixels: Int) -> Decoded {
        ThumbnailLoader.withoutDownloads {
            if CloudFileState.isOnlineOnly(url, followLinks: true) { return Decoded(image: nil, facts: RibbonImageFacts()) }
            let options = [kCGImageSourceShouldCache: false] as CFDictionary
            guard let source = CGImageSourceCreateWithURL(url as CFURL, options) else {
                return Decoded(image: nil, facts: RibbonImageFacts())
            }
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, options) as? [String: Any] ?? [:]
            let thumbnail = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: max(maxPixels, 1),
            ] as CFDictionary
            return Decoded(image: CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnail),
                           facts: RibbonImageFacts(properties: properties))
        }
    }
}

// MARK: - The picture

/// A picture (or an item's large icon) drawn fitted in its true shape, never past 100% (FR-011), or at 100% centred
/// (the full screen's "1"). Loads its own preview for the shown row.
@MainActor
final class RibbonCanvas: NSView {
    var background = NSColor(srgbRed: 0x1f / 255.0, green: 0x1f / 255.0, blue: 0x22 / 255.0, alpha: 1)
    /// 040: Fit, 100% (one picture pixel per point) or a chosen zoom. The tab's preview stays at Fit.
    private(set) var zoomMode: RibbonZoomMode = .fit
    /// 039's 100% switch, kept for its callers: on is `.actualSize`, off is `.fit`.
    var actualSize: Bool {
        get { zoomMode == .actualSize }
        set { setZoomMode(newValue ? .actualSize : .fit) }
    }
    /// 040: the full screen zooms and pans (slider, keys, pinch, ⌘-scroll, drag, scroll); the tab's preview doesn't.
    var allowsZoom = false
    var margin: CGFloat = 12
    var onFacts: (() -> Void)?
    var onClick: (() -> Void)?
    var onDoubleClick: (() -> Void)?
    /// 040: the zoom or the mode changed (the full screen's slider follows).
    var onZoom: (() -> Void)?

    private(set) var row: Row?
    private(set) var picture: RibbonImageLoader.Picture?
    private var ticket: Int?
    private var ticketPixels = 0
    /// 040 FR-012: the drawn picture's top-left corner in the box (nil: centred).
    private var panOrigin: (x: Double, y: Double)?
    private var lastDrag: NSPoint?

    var facts: RibbonImageFacts? { picture?.facts }
    var hasImage: Bool { picture?.image != nil }

    override var isFlipped: Bool { true }

    /// Shows `row`: its cached preview at once, a sharper one when it arrives. Another item opens fitted, or at 100%
    /// when that was chosen (040 FR-014).
    func show(_ row: Row?) {
        let key = row?.entry.map(ThumbnailKey.init)
        let same = key != nil && key == self.row?.entry.map(ThumbnailKey.init)
        self.row = row
        if !same {
            cancel()
            zoomMode = zoomMode.afterMove
            panOrigin = nil
            picture = row?.entry.flatMap {
                RibbonImageLoader.isPicture(row) || RibbonImageLoader.isDocument(row) ? RibbonImageLoader.shared.cachedPreview($0) : nil
            }
            onFacts?()
            onZoom?()
            needsDisplay = true
        }
        requestIfNeeded()
    }

    func cancel() {
        if let ticket { RibbonImageLoader.shared.cancel(ticket) }
        ticket = nil
        ticketPixels = 0
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        requestIfNeeded()
        onZoom?()
    }

    // MARK: 040: zoom

    /// Fit or 100%, centred.
    func setZoomMode(_ mode: RibbonZoomMode) {
        zoomMode = mode
        panOrigin = nil
        zoomChanged()
    }

    /// The zoom in use (1 when nothing is drawn to scale).
    var zoom: Double { viewport?.zoom ?? zoomMode.zoom(fit: 1) }

    /// Zooms to `zoom` keeping the point under `anchor` (view coordinates; nil: the box's centre) still (FR-003, FR-011).
    func zoom(to zoom: Double, anchor: NSPoint? = nil) {
        guard allowsZoom else { return }
        guard let current = viewport else {
            // Nothing drawn to scale yet (loading, or an icon): the zoom applies once the picture shows, centred.
            zoomMode = .zoom(RibbonZoom.clamped(zoom))
            panOrigin = nil
            return zoomChanged()
        }
        let box = self.box
        let point = anchor.map { (x: Double($0.x - box.minX), y: Double($0.y - box.minY)) }
            ?? (x: Double(box.width / 2), y: Double(box.height / 2))
        let target = RibbonZoom.clamped(zoom)
        panOrigin = current.zoomed(to: target, anchor: point).origin
        zoomMode = .zoom(target)
        zoomChanged()
    }

    /// One step in or out (FR-010).
    func step(up: Bool) {
        zoom(to: RibbonZoom.step(from: zoom, up: up))
    }

    /// Moves the picture by `dx`, `dy` points, within its edges (FR-012).
    func pan(dx: Double, dy: Double) {
        guard allowsZoom, let current = viewport, current.canPan else { return }
        panOrigin = current.panned(dx: dx, dy: dy).origin
        needsDisplay = true
    }

    /// Whether the picture is larger than the box (it can be panned).
    var canPan: Bool { viewport?.canPan ?? false }

    private func zoomChanged() {
        requestIfNeeded()
        needsDisplay = true
        onZoom?()
    }

    private var box: NSRect { bounds.insetBy(dx: margin, dy: margin) }

    /// Where the picture lies in the box at the current zoom (nil: no picture, or no room).
    var viewport: RibbonViewport? {
        let box = self.box
        guard box.width > 0, box.height > 0, let image = picture?.image else { return nil }
        let natural = naturalSize(of: image)
        guard natural.width > 0, natural.height > 0 else { return nil }
        let area = (width: Double(box.width), height: Double(box.height))
        let size = (width: Double(natural.width), height: Double(natural.height))
        let fit = RibbonZoom.fit(natural: size, area: area, limit: fitLimit)
        var place = RibbonViewport(natural: size, area: area, zoom: zoomMode.zoom(fit: fit))
        if let panOrigin { place = place.panned(dx: panOrigin.x - place.origin.x, dy: panOrigin.y - place.origin.y) }
        return place
    }

    /// Fit never enlarges a picture past 100% (039 FR-011); a document's page fills the full screen (040 FR-017).
    private var fitLimit: Double {
        allowsZoom && RibbonImageLoader.isDocument(row) ? .infinity : 1
    }

    /// The pixels the shown box needs; a request when the picture has fewer.
    private func requestIfNeeded() {
        let document = RibbonImageLoader.isDocument(row)
        guard let row, RibbonImageLoader.isPicture(row) || document, let entry = row.entry, bounds.width > 0,
              bounds.height > 0 else { return }
        let known = document ? nil : picture.flatMap { facts in
            facts.facts.pixelWidth.flatMap { w in facts.facts.pixelHeight.map { max(w, $0) } }
        }
        let side = viewport.map { max($0.size.width, $0.size.height) } ?? Double(max(bounds.width, bounds.height))
        let scale = Double(window?.backingScaleFactor ?? 2)
        var wanted = RibbonRules.previewPixels(side: side, scale: scale, imagePixels: known)
        if document { wanted = min(wanted, RibbonRules.maxDocumentPixels) }
        if let picture, picture.pixels >= wanted || picture.image == nil { return }
        if ticket != nil, ticketPixels >= wanted { return }
        cancel()
        ticketPixels = wanted
        let key = ThumbnailKey(entry: entry)
        ticket = RibbonImageLoader.shared.requestPreview(entry, pixels: wanted, document: document) { [weak self] picture in
            guard let self, self.row?.entry.map(ThumbnailKey.init) == key else { return }
            self.ticket = nil
            self.ticketPixels = 0
            self.picture = picture
            self.onFacts?()
            self.needsDisplay = true
            self.onZoom?()
            self.requestIfNeeded()
        }
    }

    /// Where the picture (or icon) is drawn.
    var contentRect: NSRect {
        let box = self.box
        guard box.width > 0, box.height > 0 else { return .zero }
        if let place = viewport {
            let rect = place.rect
            return NSRect(x: box.minX + rect.x, y: box.minY + rect.y, width: rect.width, height: rect.height)
        }
        guard row != nil else { return .zero }
        let side = min(128, box.width, box.height)
        return NSRect(x: (bounds.midX - side / 2).rounded(), y: (bounds.midY - side / 2).rounded(), width: side, height: side)
    }

    /// The picture's size at 100%: a picture's own pixels (one per point); in the full screen a PDF's page in points and
    /// another document an A4 page's long side (040 FR-017); else the decoded image's size.
    private func naturalSize(of image: NSImage) -> NSSize {
        if let w = picture?.facts.pixelWidth, let h = picture?.facts.pixelHeight { return NSSize(width: w, height: h) }
        if allowsZoom, RibbonImageLoader.isDocument(row), image.size.width > 0, image.size.height > 0 {
            if let w = picture?.facts.pageWidth, let h = picture?.facts.pageHeight, w > 0, h > 0 {
                return NSSize(width: w, height: h)
            }
            let scale = RibbonRules.documentLongSide / Double(max(image.size.width, image.size.height))
            return NSSize(width: Double(image.size.width) * scale, height: Double(image.size.height) * scale)
        }
        return image.size
    }

    override func draw(_ dirtyRect: NSRect) {
        // FR-R01: views don't clip to their bounds by default (macOS 14), so the dirty rect can reach past them:
        // fill only what is ours, or the dark paints over the tab strip and address row.
        background.setFill()
        bounds.intersection(dirtyRect).fill()
        let rect = contentRect
        guard rect.width > 0 else { return }
        if let image = picture?.image {
            NSGraphicsContext.current?.imageInterpolation = .high
            image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        } else if let icon = RibbonTiles.icon(for: row, side: rect.width) {
            icon.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
    }

    override func mouseDown(with event: NSEvent) {
        lastDrag = convert(event.locationInWindow, from: nil)
        onClick?()
        if event.clickCount == 2, contentRect.contains(convert(event.locationInWindow, from: nil)) { onDoubleClick?() }
    }

    /// 040 FR-012: a drag moves a picture larger than the screen.
    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        defer { lastDrag = point }
        guard allowsZoom, let last = lastDrag else { return super.mouseDragged(with: event) }
        pan(dx: Double(point.x - last.x), dy: Double(point.y - last.y))
    }

    override func mouseUp(with event: NSEvent) {
        lastDrag = nil
        super.mouseUp(with: event)
    }

    /// 040 FR-011, FR-012: ⌘-scroll zooms at the pointer; a scroll moves a picture larger than the screen.
    override func scrollWheel(with event: NSEvent) {
        guard allowsZoom, viewport != nil else { return super.scrollWheel(with: event) }
        let precise = event.hasPreciseScrollingDeltas
        if event.modifierFlags.contains(.command) {
            let delta = Double(event.scrollingDeltaY) * (precise ? 0.01 : 0.1)
            zoom(to: zoom * exp(delta), anchor: convert(event.locationInWindow, from: nil))
        } else {
            let factor = precise ? 1.0 : 12.0
            pan(dx: Double(event.scrollingDeltaX) * factor, dy: Double(event.scrollingDeltaY) * factor)
        }
    }

    /// 040 FR-011: pinch zooms at the pointer.
    override func magnify(with event: NSEvent) {
        guard allowsZoom, viewport != nil else { return super.magnify(with: event) }
        zoom(to: zoom * (1 + Double(event.magnification)), anchor: convert(event.locationInWindow, from: nil))
    }
}

/// The icons the ribbon shows for what isn't a picture: 033's QuickLook thumbnail when it already made one, else the
/// item's icon; `..` the folder icon.
@MainActor
enum RibbonTiles {
    static func icon(for row: Row?, side: CGFloat) -> NSImage? {
        guard let row else { return nil }
        let side = max(min(side, 128), 16)
        guard let entry = row.entry else { return IconProvider.shared.parentIcon(side: side.rounded()) }
        if let preview = ThumbnailLoader.shared.cachedPreview(ThumbnailKey(entry: entry)) { return preview }
        return IconProvider.shared.icon(for: entry, side: side.rounded())
    }
}

// MARK: - The ribbon

/// The ribbon's scroll view: tells when it scrolled (to cancel the requests of tiles gone from view), and turns a
/// vertical wheel into a sideways scroll.
@MainActor
final class RibbonScrollView: NSScrollView {
    var onScroll: (() -> Void)?

    /// 053: the height for `count` tiles in `width`. The bar's room is kept in both of the system's scroll bar styles:
    /// a bar that always shows takes it from the tiles' clip, one that shows while scrolling is drawn over it.
    static func height(count: Int, width: CGFloat) -> CGFloat {
        let bar = NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy)
        return CGFloat(RibbonRules.bandHeight(count: count, width: Double(width), scrollBar: Double(bar)))
    }

    override func reflectScrolledClipView(_ clipView: NSClipView) {
        super.reflectScrolledClipView(clipView)
        onScroll?()
    }

    override func scrollWheel(with event: NSEvent) {
        guard abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX), let document = documentView else {
            return super.scrollWheel(with: event)
        }
        let step = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 12
        let maxX = max(document.frame.width - contentView.bounds.width, 0)
        let x = min(max(contentView.bounds.origin.x - step, 0), maxX)
        contentView.scroll(to: NSPoint(x: x, y: contentView.bounds.origin.y))
        reflectScrolledClipView(contentView)
    }
}

/// One horizontal row of every row of the list, in its order (FR-010, FR-014). Draws only the tiles in view; asks for
/// their pictures and cancels the requests of tiles that left the view (FR-016).
@MainActor
final class RibbonStripView: NSView, NSDraggingSource {
    weak var model: PaneModel?
    /// The hidden list it stands in for (a drag from here counts as one from that pane).
    weak var sourceTable: PaneTableView?
    /// The full screen's band: light text on dark.
    var onDark = false
    /// The cursor's frame in the accent colour (the pane with the keyboard), else grey.
    var accentCursor = true {
        didSet { if accentCursor != oldValue { needsDisplay = true } }
    }
    var onActivate: (() -> Void)?
    var onClick: ((Int, NSEvent.ModifierFlags) -> Void)?
    var onOpen: ((Int) -> Void)?
    var onMenu: ((Int) -> NSMenu?)?

    private var pending: [ThumbnailKey: Int] = [:]
    private var shownCursor = -1
    private var downEvent: NSEvent?
    private var downIndex: Int?
    private var dragging = false

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { false }

    private var count: Int { model?.rows.count ?? 0 }
    private var tileWidth: CGFloat { CGFloat(RibbonRules.tileWidth) }
    private var clip: NSClipView? { enclosingScrollView?.contentView }

    /// The tiles that fit in view (a page for Page Up / Page Down).
    var page: Int { RibbonRules.page(width: Double(clip?.bounds.width ?? bounds.width)) }

    /// Every request dropped.
    func cancelRequests() {
        for ticket in pending.values { RibbonImageLoader.shared.cancel(ticket) }
        pending = [:]
    }

    /// The rows changed: new size, every request dropped, the cursor scrolled into view.
    func reload() {
        cancelRequests()
        resize()
        shownCursor = model?.cursor ?? -1
        needsDisplay = true
        scrollToCursor()
    }

    /// The size for the rows and the clip's width. The height is the tiles' own, whatever the scroll bar takes (053).
    func resize() {
        let width = max(CGFloat(count) * tileWidth, clip?.bounds.width ?? 0)
        let height = CGFloat(RibbonRules.stripHeight)
        if frame.size != NSSize(width: width, height: height) { setFrameSize(NSSize(width: width, height: height)) }
    }

    func cursorChanged() {
        let cursor = model?.cursor ?? -1
        for index in [shownCursor, cursor] where index >= 0 { setNeedsDisplay(tileRect(index)) }
        shownCursor = cursor
        scrollToCursor()
    }

    func marksChanged() { needsDisplay = true }

    func scrollToCursor() {
        guard let clip, let cursor = model?.cursor, count > 0 else { return }
        let offset = Double(clip.bounds.origin.x)
        if let x = RibbonRules.scrollOffset(toShow: cursor, offset: offset, width: Double(clip.bounds.width)) {
            clip.scroll(to: NSPoint(x: min(CGFloat(x), max(frame.width - clip.bounds.width, 0)), y: 0))
            enclosingScrollView?.reflectScrolledClipView(clip)
        }
    }

    /// The tiles in view now.
    var visibleTiles: Range<Int> {
        let rect = clip?.bounds ?? visibleRect
        return RibbonRules.visibleTiles(offset: Double(rect.minX), width: Double(rect.width), count: count)
    }

    /// Scrolled: the requests of tiles no longer in view stop.
    func visibleChanged() {
        guard !pending.isEmpty, let rows = model?.rows else { return }
        let wanted = Set(visibleTiles.compactMap { rows.indices.contains($0) ? rows[$0].entry.map(ThumbnailKey.init) : nil })
        for (key, ticket) in pending where !wanted.contains(key) {
            RibbonImageLoader.shared.cancel(ticket)
            pending[key] = nil
        }
    }

    /// Requests waiting (tests).
    var pendingCount: Int { pending.count }

    func tileRect(_ index: Int) -> NSRect {
        NSRect(x: CGFloat(index) * tileWidth, y: 0, width: tileWidth, height: bounds.height)
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        (onDark ? NSColor.clear : NSColor.controlBackgroundColor).setFill()
        bounds.intersection(dirtyRect).fill() // FR-R01: never past our bounds
        guard let model else { return }
        let rows = model.rows
        let range = RibbonRules.visibleTiles(offset: Double(dirtyRect.minX), width: Double(dirtyRect.width), count: rows.count)
        for index in range { drawTile(index, row: rows[index], model: model) }
    }

    private func drawTile(_ index: Int, row: Row, model: PaneModel) {
        let tile = tileRect(index)
        let gap = CGFloat(RibbonRules.tileGap)
        let imageBox = NSRect(x: tile.minX + gap, y: gap, width: tile.width - 2 * gap, height: CGFloat(RibbonRules.tileImageHeight))
        let nameBox = NSRect(x: tile.minX + 3, y: imageBox.maxY + gap / 2, width: tile.width - 6,
                             height: CGFloat(RibbonRules.tileNameHeight))
        let hidden = row.entry?.isHidden ?? false
        let fraction: CGFloat = hidden ? 0.45 : 1
        if index == model.cursor {
            let frame = NSBezierPath(roundedRect: tile.insetBy(dx: 2, dy: 2), xRadius: 6, yRadius: 6)
            (accentCursor ? NSColor.controlAccentColor : NSColor.secondaryLabelColor).withAlphaComponent(0.18).setFill()
            frame.fill()
            frame.lineWidth = 2
            (accentCursor ? NSColor.controlAccentColor : NSColor.secondaryLabelColor).setStroke()
            frame.stroke()
        }
        if let image = tileImage(row) {
            let size = RibbonRules.fitted(width: image.size.width, height: image.size.height,
                                          box: (imageBox.width, imageBox.height), limit: .infinity)
            let rect = NSRect(x: (imageBox.midX - size.width / 2).rounded(), y: (imageBox.midY - size.height / 2).rounded(),
                              width: size.width, height: size.height)
            image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: fraction, respectFlipped: true, hints: nil)
        }
        let marked = model.selection.isSelected(row)
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.lineBreakMode = .byTruncatingMiddle
        let base: NSColor = marked ? .controlAccentColor : (onDark ? .white : .labelColor)
        let name = row.entry?.name ?? ".."
        (name as NSString).draw(in: nameBox, withAttributes: [
            .font: marked ? NSFont.boldSystemFont(ofSize: 11) : NSFont.systemFont(ofSize: 11),
            .foregroundColor: base.withAlphaComponent(fraction),
            .paragraphStyle: style,
        ])
    }

    /// The tile's picture when cached (else a request, and its icon meanwhile).
    private func tileImage(_ row: Row) -> NSImage? {
        guard RibbonImageLoader.isPicture(row), let entry = row.entry else {
            return RibbonTiles.icon(for: row, side: CGFloat(RibbonRules.tileImageHeight))
        }
        if let picture = RibbonImageLoader.shared.cachedTile(entry) {
            return picture.image ?? RibbonTiles.icon(for: row, side: CGFloat(RibbonRules.tileImageHeight))
        }
        let key = ThumbnailKey(entry: entry)
        if pending[key] == nil {
            pending[key] = RibbonImageLoader.shared.requestTile(entry) { [weak self] _ in
                guard let self else { return }
                self.pending[key] = nil
                if let index = self.model?.rows.firstIndex(where: { $0.entry.map(ThumbnailKey.init) == key }) {
                    self.setNeedsDisplay(self.tileRect(index))
                }
            }
        }
        return RibbonTiles.icon(for: row, side: CGFloat(RibbonRules.tileImageHeight))
    }

    // MARK: Mouse

    private func index(at event: NSEvent) -> Int? {
        RibbonRules.tile(at: Double(convert(event.locationInWindow, from: nil).x), count: count)
    }

    override func mouseDown(with event: NSEvent) {
        onActivate?()
        downEvent = nil
        dragging = false
        guard let index = index(at: event) else { return }
        downEvent = event
        downIndex = index
        if event.clickCount == 2 {
            onOpen?(index)
        } else {
            onClick?(index, event.modifierFlags)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard !dragging, let down = downEvent, let index = downIndex, let model, model.rows.indices.contains(index) else { return }
        let start = down.locationInWindow
        let point = event.locationInWindow
        guard hypot(point.x - start.x, point.y - start.y) >= 4 else { return }
        dragging = true
        let row = model.rows[index]
        guard let entry = row.entry else { return }
        let urls = model.selection.isSelected(row) ? model.selectedEntries.map(\.url) : [entry.url]
        let frame = tileRect(index)
        // 030 / 050: a server's or an archive's item drags as the list's writer gives it (a file promise); an
        // archive item it refuses (password not in memory) doesn't drag.
        let items = urls.compactMap { url -> NSDraggingItem? in
            let writer = sourceTable?.pasteboardWriter?(url) ?? (url.isFileURL ? DragSupport.pasteboardItem(for: url) : nil)
            guard let writer else { return nil }
            let item = NSDraggingItem(pasteboardWriter: writer)
            item.setDraggingFrame(frame, contents: tileImage(row))
            return item
        }
        guard !items.isEmpty else { return }
        let session = beginDraggingSession(with: items, event: down, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = true
        session.draggingFormation = .pile
    }

    override func mouseUp(with event: NSEvent) {
        downEvent = nil
        downIndex = nil
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        onMenu?(index(at: event) ?? -1)
    }

    // MARK: NSDraggingSource (005, 007: Copy or Move inside this app, Copy only to other apps)

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? [.copy, .move] : .copy
    }

    func ignoreModifierKeys(for session: NSDraggingSession) -> Bool { true }
}

// MARK: - The pane's ribbon

/// The pane in ribbon mode: the preview (with its info label and ⤢) over the ribbon. It takes the keyboard in place of
/// the hidden list: its arrows move the cursor one item, and every other key goes the list's way (FR-015).
@MainActor
final class RibbonPaneView: NSView, NSUserInterfaceValidations {
    weak var model: PaneModel? {
        didSet { strip.model = model }
    }
    /// The hidden list whose handlers the keys go to.
    weak var table: PaneTableView? {
        didSet { strip.sourceTable = table }
    }
    var onFocusChange: ((Bool) -> Void)?
    var onFullScreen: (() -> Void)?
    var onOpenTile: ((Int) -> Void)?
    var onClickTile: ((Int, NSEvent.ModifierFlags) -> Void)?
    var onMenu: ((Int) -> NSMenu?)?

    let preview = RibbonCanvas()
    let fullScreenButton = NSButton()
    let infoLabel = NSTextField(labelWithString: "")
    private let infoBack = RibbonBand()
    let scroll = RibbonScrollView()
    let strip = RibbonStripView()

    override init(frame: NSRect) {
        super.init(frame: frame)
        // FR-R01: the ribbon draws only inside the list area it stands in for.
        clipsToBounds = true
        preview.clipsToBounds = true
        strip.clipsToBounds = true
        preview.setAccessibilityElement(true)
        preview.setAccessibilityRole(.image)
        preview.setAccessibilityLabel(RibbonText.previewLabel)
        preview.toolTip = RibbonText.previewTip
        preview.onClick = { [weak self] in self?.takeKeyboard() }
        preview.onDoubleClick = { [weak self] in self?.onFullScreen?() }
        preview.onFacts = { [weak self] in self?.renderInfo() }
        addSubview(preview)

        infoBack.alpha = 0.6
        preview.addSubview(infoBack)
        infoLabel.font = .systemFont(ofSize: 11)
        infoLabel.textColor = .white
        infoLabel.lineBreakMode = .byTruncatingMiddle
        infoLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        preview.addSubview(infoLabel)

        fullScreenButton.image = NSImage(systemSymbolName: "arrow.up.left.and.arrow.down.right",
                                         accessibilityDescription: RibbonText.fullScreenButton)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .semibold))
        fullScreenButton.isBordered = false
        fullScreenButton.bezelStyle = .regularSquare
        fullScreenButton.contentTintColor = .white
        fullScreenButton.refusesFirstResponder = true
        fullScreenButton.target = self
        fullScreenButton.action = #selector(fullScreenPressed(_:))
        fullScreenButton.toolTip = RibbonText.fullScreenTip
        fullScreenButton.setAccessibilityLabel(RibbonText.fullScreenButton)
        preview.addSubview(fullScreenButton)

        scroll.documentView = strip
        scroll.hasHorizontalScroller = true
        scroll.hasVerticalScroller = false
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = true
        scroll.backgroundColor = .controlBackgroundColor
        scroll.onScroll = { [weak self] in self?.strip.visibleChanged() }
        addSubview(scroll)
        strip.setAccessibilityElement(true)
        strip.setAccessibilityRole(.list)
        strip.setAccessibilityLabel(RibbonText.stripLabel)
        strip.toolTip = RibbonText.stripTip
        strip.onActivate = { [weak self] in self?.takeKeyboard() }
        strip.onClick = { [weak self] index, flags in self?.onClickTile?(index, flags) }
        strip.onOpen = { [weak self] index in self?.onOpenTile?(index) }
        strip.onMenu = { [weak self] index in self?.onMenu?(index) }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var canBecomeKeyView: Bool { !isHidden }

    override func layout() {
        super.layout()
        let stripHeight = bandHeight
        scroll.frame = NSRect(x: 0, y: max(bounds.height - stripHeight, 0), width: bounds.width, height: stripHeight)
        preview.frame = NSRect(x: 0, y: 0, width: bounds.width, height: max(bounds.height - stripHeight, 0))
        fullScreenButton.frame = NSRect(x: preview.bounds.width - 34, y: 8, width: 26, height: 24)
        layoutInfo()
        strip.resize()
        strip.scrollToCursor()
    }

    /// 053: the ribbon's height for the rows and the width now.
    private var bandHeight: CGFloat { RibbonScrollView.height(count: model?.rows.count ?? 0, width: bounds.width) }

    private func layoutInfo() {
        let height: CGFloat = 20
        let width = min(ceil(infoLabel.intrinsicContentSize.width) + 2, max(preview.bounds.width - 24, 0))
        let frame = NSRect(x: 12, y: max(preview.bounds.height - height - 10, 0), width: width, height: height - 4)
        infoLabel.frame = frame.offsetBy(dx: 0, dy: 2)
        infoBack.frame = frame.insetBy(dx: -8, dy: -3)
        infoBack.isHidden = infoLabel.stringValue.isEmpty
    }

    // MARK: From the pane

    /// The rows changed.
    func reload() {
        // 053 FR-005: the items may have begun or ceased to fit.
        if scroll.frame.height != bandHeight { needsLayout = true }
        strip.reload()
        renderCursor()
    }

    func cursorChanged() {
        strip.cursorChanged()
        renderCursor()
    }

    func marksChanged() { strip.marksChanged() }

    func setActive(_ active: Bool) { strip.accentCursor = active }

    /// 045 FR-005: hidden, the ribbon lets go of its large preview and stops its requests (`reload` brings them back).
    func releasePictures() {
        strip.cancelRequests()
        preview.show(nil)
    }

    private func renderCursor() {
        preview.show(model?.cursorRow)
        renderInfo()
    }

    private func renderInfo() {
        guard let model else { return }
        infoLabel.stringValue = RibbonInfo.label(for: model.cursorRow, facts: preview.facts, index: model.cursor,
                                                 count: model.rows.count)
        setAccessibilityValue(infoLabel.stringValue)
        layoutInfo()
    }

    @objc private func fullScreenPressed(_ sender: Any?) {
        takeKeyboard()
        onFullScreen?()
    }

    private func takeKeyboard() {
        if window?.firstResponder !== self { window?.makeFirstResponder(self) }
    }

    // MARK: Keys (FR-015)

    override func keyDown(with event: NSEvent) {
        guard let table else { return super.keyDown(with: event) }
        if table.onQuickSearchKey?(event) == true { return }
        if table.onCommandLineKey?(event) == true { return }
        if let key = RibbonKey.pane(KeyPress(event)), let model {
            if let target = RibbonRules.cursor(after: key, cursor: model.cursor, count: model.rows.count, page: strip.page) {
                model.moveCursor(to: target)
            }
            return
        }
        table.keyAfterQuickSearchAndCommandLine(event)
    }

    override func flagsChanged(with event: NSEvent) {
        super.flagsChanged(with: event)
        if !event.modifierFlags.contains(.shift) { table?.onShiftReleased?() }
    }

    /// 027: while the box is open, every key reaches it before the menus' key equivalents (as the list).
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if window?.firstResponder === self, table?.isQuickSearchOpen?() == true, table?.onQuickSearchKey?(event) == true {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    /// ⌘A: the pane's items (the list's own Select All).
    override func selectAll(_ sender: Any?) { table?.selectAll(sender) }
    @objc func paste(_ sender: Any?) { table?.paste(sender) }
    override func performTextFinderAction(_ sender: Any?) { table?.performTextFinderAction(sender) }

    func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        switch item.action {
        case #selector(selectAll(_:)): return (model?.rows.isEmpty == false)
        case #selector(paste(_:)), #selector(performTextFinderAction(_:)): return table?.validateUserInterfaceItem(item) ?? false
        default: return true
        }
    }

    override func mouseDown(with event: NSEvent) { takeKeyboard() }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok { onFocusChange?(true) }
        return ok
    }

    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok { onFocusChange?(false) }
        return ok
    }
}

/// A dark translucent rounded band (the info label's back, the full screen's bars).
@MainActor
final class RibbonBand: NSView {
    var radius: CGFloat = 6
    var alpha: CGFloat = 0.55 {
        didSet { needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(alpha).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }
}
