import AppKit
import BrowserCore

/// 049 FR-032: one progress bar on the Dock icon while the app is not in front and work has run longer than 5 s.
/// Exists only while shown: the tile's content view is made when it appears and dropped when the work ends or the
/// app comes to the front. The 5 s wait is a one-shot timer that ends with the work; no polling.
@MainActor
final class DockProgress {
    static let shared = DockProgress()

    /// How long work runs before the bar shows (tests shorten it).
    var delay: Duration = .seconds(5)
    private var centers: [WeakCenter] = []
    private var bar: NSProgressIndicator?
    private var waiting: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []
    /// Tests: whether the bar shows and its amount.
    var isShown: Bool { bar != nil }
    var fraction: Double? { bar.map { $0.isIndeterminate ? nil : $0.doubleValue } ?? nil }
    /// Tests: pretend the app is in the back.
    var appIsActive: () -> Bool = { NSApp.isActive }

    private struct WeakCenter {
        weak var center: ActivityCenter?
    }

    private init() {
        let center = NotificationCenter.default
        for name in [NSApplication.didResignActiveNotification, NSApplication.didBecomeActiveNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { DockProgress.shared.refresh() }
            })
        }
    }

    func add(_ center: ActivityCenter) {
        centers.removeAll { $0.center == nil || $0.center === center }
        centers.append(WeakCenter(center: center))
    }

    private var items: [Activity] { centers.compactMap(\.center).flatMap(\.items) }

    /// Called on every change of the work and when the app goes to the back or the front.
    func refresh() {
        let items = items
        guard !items.isEmpty, !appIsActive() else {
            waiting?.cancel()
            waiting = nil
            return hide()
        }
        let oldest = items.map(\.started).min() ?? .now
        let due = oldest + delay
        if bar == nil, ContinuousClock.now < due {
            guard waiting == nil else { return }
            waiting = Task { [weak self] in
                try? await Task.sleep(until: due, clock: .continuous)
                guard !Task.isCancelled, let self else { return }
                self.waiting = nil
                self.refresh()
            }
            return
        }
        show(items)
    }

    private func show(_ items: [Activity]) {
        let known = items.compactMap(\.fraction)
        let fraction = known.count == items.count ? known.reduce(0, +) / Double(max(known.count, 1)) : nil
        let tile = NSApp.dockTile
        if bar == nil {
            let image = NSImageView(image: NSApp.applicationIconImage ?? NSImage())
            image.frame = NSRect(origin: .zero, size: tile.size)
            let bar = NSProgressIndicator(frame: NSRect(x: tile.size.width * 0.1, y: tile.size.height * 0.08,
                                                        width: tile.size.width * 0.8, height: 14))
            bar.style = .bar
            bar.minValue = 0
            bar.maxValue = 1
            image.addSubview(bar)
            tile.contentView = image
            self.bar = bar
        }
        if let fraction {
            bar?.isIndeterminate = false
            bar?.doubleValue = fraction
        } else {
            bar?.isIndeterminate = true
        }
        tile.display()
    }

    private func hide() {
        guard bar != nil else { return }
        bar = nil
        NSApp.dockTile.contentView = nil
        NSApp.dockTile.display()
    }
}
