import AppKit
import AVFoundation
import BrowserCore
import ImageIO
import QuickLookThumbnailing
import UniformTypeIdentifiers

/// 033: previews and second lines for the rows the list shows (spec FR-005–FR-009, research R2–R6).
///
/// One job per file (`ThumbnailKey`): first the dataless check and the details (off the main thread), then, for a
/// file whose contents are here, a QuickLook thumbnail request. Rows wait on a job by ticket; the first ticket starts
/// it, the last cancel stops it. Results (including "none") are cached in memory, bounded. No timer, no polling: the
/// work starts from AppKit's row callbacks and ends with the readers' and QuickLook's completions.
@MainActor
final class ThumbnailLoader {
    static let shared = ThumbnailLoader()

    /// A finished preview: an image, or "QuickLook has none" (cached so it isn't asked again).
    enum Preview {
        case image(NSImage)
        case none
    }

    /// Reads the file's own `SF_DATALESS` flag (one `stat`, following a link). Tests replace it.
    var isOnlineOnly: @Sendable (URL) -> Bool = { CloudFileState.isOnlineOnly($0, followLinks: true) }
    /// Reads the second line's facts (called off the main thread). Tests replace it.
    var readDetail: @Sendable (URL, ThumbnailDetailKind) async -> ThumbnailDetail? = { url, kind in
        await ThumbnailLoader.detail(of: url, kind: kind)
    }
    /// Asks QuickLook for a thumbnail; returns a way to cancel it. Tests replace it.
    var generate: (URL, CGFloat, @escaping @MainActor (CGImage?) -> Void) -> (@MainActor () -> Void) = { url, scale, done in
        ThumbnailLoader.quickLook(url, scale: scale, done: done)
    }

    /// For tests: how many jobs (each starts with the dataless check) and QuickLook requests were started.
    private(set) var startedChecks = 0
    private(set) var startedPreviews = 0

    private var previews = LRUCache<ThumbnailKey, Preview>(limit: ThumbnailRules.imageCacheLimit,
                                                          costLimit: ThumbnailRules.imageCacheBytes)
    private var details = LRUCache<ThumbnailKey, ThumbnailDetail?>(limit: ThumbnailRules.detailCacheLimit)
    private var waiters = ThumbnailWaiters<ThumbnailKey>()
    private var callbacks: [Int: Callbacks] = [:]
    private var jobs: [ThumbnailKey: Job] = [:]
    private var nextTicket = 0

    private struct Callbacks {
        let onPreview: @MainActor (NSImage) -> Void
        let onDetail: @MainActor (ThumbnailDetail) -> Void
    }

    @MainActor
    private final class Job {
        var task: Task<Void, Never>?
        var cancelQuickLook: (@MainActor () -> Void)?
        var cancelled = false
    }

    // MARK: Cache

    func cachedPreview(_ key: ThumbnailKey) -> NSImage? {
        if case .image(let image)? = previews.value(for: key) { return image }
        return nil
    }

    /// The cached second line: `.some(nil)` when it is known to be empty, nil when not read yet.
    func cachedDetail(_ key: ThumbnailKey) -> ThumbnailDetail?? {
        details.value(for: key)
    }

    /// Everything for `key` is already known (no request needed).
    func isSettled(_ key: ThumbnailKey) -> Bool {
        previews.contains(key) && details.contains(key)
    }

    func clearCache() {
        previews.removeAll()
        details.removeAll()
    }

    /// How many previews are cached, and their decoded bytes (tests).
    var cachedPreviewCount: Int { previews.count }
    var cachedPreviewBytes: Int { previews.totalCost }

    /// Cached previews and details of paths that match (tests).
    func cachedCount(where matches: (String) -> Bool) -> Int {
        previews.count { matches($0.path) } + details.count { matches($0.path) }
    }

    /// 045 FR-005: drops the previews and details of paths that match; returns how many previews went.
    @discardableResult
    func drop(where matches: (String) -> Bool) -> Int {
        let before = previews.count
        previews.removeAll { matches($0.path) }
        details.removeAll { matches($0.path) }
        return before - previews.count
    }

    // MARK: Requests

    /// Asks for `entry`'s preview and second line. Calls back on the main actor with what arrives (only what wasn't
    /// cached). Returns a ticket to cancel with, or nil when nothing is needed (all cached, or not a preview row).
    func request(_ entry: Entry, scale: CGFloat, onPreview: @escaping @MainActor (NSImage) -> Void,
                 onDetail: @escaping @MainActor (ThumbnailDetail) -> Void) -> Int? {
        guard ThumbnailRules.content(for: .entry(entry)) == .preview else { return nil }
        let key = ThumbnailKey(entry: entry)
        if isSettled(key) { return nil }
        nextTicket += 1
        let ticket = nextTicket
        callbacks[ticket] = Callbacks(onPreview: onPreview, onDetail: onDetail)
        if waiters.add(ticket, for: key) { start(key, url: entry.url, scale: scale) }
        return ticket
    }

    /// The row no longer needs its ticket (scrolled away, reused, or the list left thumbnail mode).
    func cancel(_ ticket: Int) {
        callbacks[ticket] = nil
        guard let key = waiters.remove(ticket), let job = jobs.removeValue(forKey: key) else { return }
        job.cancelled = true
        job.task?.cancel()
        job.cancelQuickLook?()
    }

    private func start(_ key: ThumbnailKey, url: URL, scale: CGFloat) {
        let job = Job()
        jobs[key] = job
        let kind = details.contains(key) ? .none : Self.detailKind(of: url)
        let needsDetail = !details.contains(key)
        let isOnlineOnly = self.isOnlineOnly
        let readDetail = self.readDetail
        startedChecks += 1
        job.task = Task.detached(priority: .utility) { [weak self] in
            // FR-006: the file's own flag again, right before anything reads it.
            let dataless = isOnlineOnly(url)
            var detail: ThumbnailDetail?
            if !dataless, needsDetail, kind != .none, !Task.isCancelled { detail = await readDetail(url, kind) }
            let found = detail
            await MainActor.run { self?.checked(key, job: job, url: url, scale: scale, dataless: dataless,
                                                needsDetail: needsDetail, detail: found) }
        }
    }

    private func checked(_ key: ThumbnailKey, job: Job, url: URL, scale: CGFloat, dataless: Bool, needsDetail: Bool,
                         detail: ThumbnailDetail?) {
        guard !job.cancelled else { return }
        if needsDetail {
            details.set(detail, for: key)
            if let detail { for ticket in waiters.tickets(for: key) { callbacks[ticket]?.onDetail(detail) } }
        }
        // A dataless file never reaches QuickLook (research R3); nor does a file already known.
        if dataless || previews.contains(key) {
            if dataless { previews.set(.none, for: key) }
            finish(key)
            return
        }
        startedPreviews += 1
        job.cancelQuickLook = generate(url, scale) { [weak self, weak job] image in
            guard let self, let job, !job.cancelled else { return }
            let side = ThumbnailRules.previewSide
            let preview: Preview = image.map { .image(NSImage(cgImage: $0, size: NSSize(width: side, height: side))) } ?? .none
            self.previews.set(preview, for: key,
                              cost: image.map { PictureCost.bytes(width: $0.width, height: $0.height) } ?? 0)
            if case .image(let shown) = preview {
                for ticket in self.waiters.tickets(for: key) { self.callbacks[ticket]?.onPreview(shown) }
            }
            self.finish(key)
        }
    }

    private func finish(_ key: ThumbnailKey) {
        jobs[key] = nil
        for ticket in waiters.finish(key) { callbacks[ticket] = nil }
    }

    // MARK: Readers

    /// Which second line a file gets, from its type (research R4).
    nonisolated static func detailKind(of url: URL) -> ThumbnailDetailKind {
        guard let type = UTType(filenameExtension: url.pathExtension) else { return .none }
        if type.conforms(to: .pdf) { return .pdf }
        if type.conforms(to: .image) { return .image }
        if type.conforms(to: .movie) { return .video }
        return .none
    }

    /// The facts for the second line. Image and PDF reads run with this thread's dataless policy off, so a file that
    /// became online-only fails to read instead of downloading (research R3).
    nonisolated static func detail(of url: URL, kind: ThumbnailDetailKind) async -> ThumbnailDetail? {
        switch kind {
        case .image, .pdf:
            return withoutDownloads {
                kind == .image ? imageSize(url) : pdfPages(url)
            }
        case .video:
            let asset = AVURLAsset(url: url)
            guard let duration = try? await asset.load(.duration) else { return nil }
            return ThumbnailDetail.duration(duration.seconds)
        case .none:
            return nil
        }
    }

    /// The image's header only (no decoding).
    nonisolated static func imageSize(_ url: URL) -> ThumbnailDetail? {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, options),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, options) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue else { return nil }
        let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue
        return ThumbnailDetail.imageSize(width: width, height: height, orientation: orientation)
    }

    nonisolated static func pdfPages(_ url: URL) -> ThumbnailDetail? {
        guard let document = CGPDFDocument(url as CFURL) else { return nil }
        return ThumbnailDetail.pageCount(document.numberOfPages)
    }

    /// Runs `body` with this thread's materialisation of dataless files turned off (as FindEngine does, 029).
    nonisolated static func withoutDownloads<T>(_ body: () -> T) -> T {
        let previous = getiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD)
        setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
        defer {
            if previous >= 0 { setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, previous) }
        }
        return body()
    }

    /// A QuickLook thumbnail (the thumbnail representation only, research R2), 40 × 40 pt at `scale`.
    static func quickLook(_ url: URL, scale: CGFloat, done: @escaping @MainActor (CGImage?) -> Void) -> (@MainActor () -> Void) {
        let side = ThumbnailRules.previewSide
        let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: side, height: side), scale: scale,
                                                   representationTypes: .thumbnail)
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { representation, _ in
            let image = representation?.cgImage
            Task { @MainActor in done(image) }
        }
        return { QLThumbnailGenerator.shared.cancel(request) }
    }
}
