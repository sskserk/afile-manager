import AppKit
import BrowserCore

/// 030: file work on server tabs. Stage 1 (US1-7, FR-042, FR-043): F3 and Return on a server file download
/// it into a private folder of the run folder (`files/<6>/`, 0700), show the download with Stop when it is
/// over 1 MB, open the viewer on the copy, and delete the copy when the viewer closes (else at quit, else at
/// the next launch).
@MainActor
final class RemoteCoordinator {
    static let progressThreshold: Int64 = 1_000_000

    private let connections: ConnectionManager
    /// Temporary copies shown now: the copy → its private folder.
    private var copies: [URL: URL] = [:]
    private var running: Cancellable?
    private var sheet: DownloadSheet?
    /// 049 FR-023: the window's activity line and the download's item there.
    var activities: ActivityCenter?
    private var activity: ActivityID?

    init(connections: ConnectionManager) {
        self.connections = connections
    }

    /// A download is running (F3 waits; other file commands wait too).
    var isBusy: Bool { running != nil }

    /// Downloads `url` (a server file of `pane`) and hands the copy to `open` with the viewer's subtitle.
    func view(_ url: URL, from pane: PaneViewController, window: NSWindow,
              open: @escaping (_ copy: URL, _ subtitle: String) -> Void) {
        guard running == nil, let ref = RemoteURL.ref(of: url), let connection = connections.connection(ref.connection)
        else { return }
        let entry = pane.model.rows.compactMap(\.entry).first { $0.url == url }
        let name = RemotePath.lastComponent(ref.path)
        if entry?.isUnusableName == true || !SFTPQuote.isUsable(name) {
            pane.model.showNotice(RemoteText.message(.unusableName(name), connections.context(ref.connection, path: ref.path)))
            return
        }
        let folder: URL
        do {
            folder = try connections.makeCopyFolder()
        } catch {
            pane.model.showNotice(RemoteText.message(.failed(ref.path), connections.context(ref.connection, path: ref.path)))
            return
        }
        let local = folder.appending(path: name, directoryHint: .notDirectory)
        let size = entry?.size ?? 0
        if size > Self.progressThreshold {
            let sheet = DownloadSheet(title: RemoteText.opening(name, connection: connection.name), total: size, file: local)
            sheet.onStop = { [weak self] in self?.stopDownload() }
            sheet.present(on: window)
            self.sheet = sheet
            activity = activities?.start(.download, text: ActivityText.downloading(name, done: 0, total: size),
                                         sides: [pane.model.side], fraction: 0, stop: { [weak self] in self?.stopDownload() })
            sheet.onGrow = { [weak self] done in
                guard let self, let activity = self.activity else { return }
                self.activities?.update(activity, text: ActivityText.downloading(name, done: done, total: size),
                                        fraction: .some(Double(done) / Double(max(size, 1))))
            }
        }
        let place = RemoteText.headerText(connection, path: RemotePath.parent(of: ref.path) ?? "/")
        running = connections.download(ref, to: local) { [weak self, weak pane] result in
            guard let self else { return }
            self.running = nil
            self.sheet?.close()
            self.sheet = nil
            self.endActivity()
            switch result {
            case .success:
                self.copies[local] = folder
                open(local, RemoteText.fileSubtitle(name: name, place: place))
            case .failure(let error):
                try? FileManager.default.removeItem(at: folder)
                guard error != .cancelled else { return }
                pane?.model.showNotice(RemoteText.message(error, self.connections.context(ref.connection, path: ref.path)))
            }
        }
        if running == nil, sheet != nil {
            sheet?.close()
            sheet = nil
            endActivity()
        }
    }

    private func stopDownload() {
        running?.cancel()
        if let activity { activities?.setStoppable(activity, false) }
    }

    private func endActivity() {
        if let activity { activities?.finish(activity, .done(nil)) }
        activity = nil
    }

    /// Whether `url` is one of this run's temporary copies.
    func isCopy(_ url: URL) -> Bool { copies[url] != nil }

    /// The viewer closed: its copy is deleted at once.
    func closed(_ url: URL) {
        guard let folder = copies.removeValue(forKey: url) else { return }
        try? FileManager.default.removeItem(at: folder)
    }

    /// Window close and quit: a running download stops and every copy goes.
    func cancelAll() {
        running?.cancel()
        running = nil
        sheet?.close()
        sheet = nil
        endActivity()
        for folder in copies.values { try? FileManager.default.removeItem(at: folder) }
        copies = [:]
    }
}

/// The download of one server file (F3 over 1 MB): its name, the bytes so far and Stop. The bytes follow
/// the copy as it grows, through kqueue events on the file (coalesced to 10 updates a second by comparing
/// the events' own times): no timer, no polling (FR-038).
@MainActor
final class DownloadSheet: NSObject {
    let panel: NSPanel
    var onStop: (() -> Void)?
    /// 049 FR-023: the bytes so far, for the activity line.
    var onGrow: ((Int64) -> Void)?
    private let total: Int64
    private let file: URL
    private let bar = NSProgressIndicator()
    private let bytes = NSTextField(labelWithString: "")
    private var folderSource: DispatchSourceFileSystemObject?
    private var fileSource: DispatchSourceFileSystemObject?
    private var lastUpdate: ContinuousClock.Instant?

    init(title text: String, total: Int64, file: URL) {
        self.total = total
        self.file = file
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 420, height: 140), styleMask: [.titled],
                        backing: .buffered, defer: true)
        super.init()
        // FR-091: "Opening access.log from Build server".
        let title = NSTextField(labelWithString: text)
        title.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        title.lineBreakMode = .byTruncatingMiddle
        panel.title = title.stringValue
        bar.style = .bar
        bar.isIndeterminate = false
        bar.minValue = 0
        bar.maxValue = 1
        bar.setAccessibilityLabel(L10n.tr("progress.size"))
        bytes.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        bytes.textColor = .secondaryLabelColor
        bytes.stringValue = CopyText.bytesOf(done: 0, total: total)
        let stop = NSButton(title: L10n.tr("common.stop"), target: self, action: #selector(stop(_:)))
        stop.keyEquivalent = "\u{1b}"
        stop.setTip(L10n.tr("tip.stop"))
        let buttons = NSStackView(views: [NSView(), stop])
        let stack = NSStackView(views: [title, bar, bytes, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false
        for view in [title, bar, buttons] {
            view.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40).isActive = true
        }
        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            content.widthAnchor.constraint(equalToConstant: 420),
        ])
        panel.contentView = content
        panel.initialFirstResponder = stop
    }

    func present(on window: NSWindow) {
        panel.fitToContent()
        window.beginSheet(panel, keeping: self)
        watchFolder()
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [
            .announcement: panel.title, .priority: NSAccessibilityPriorityLevel.medium.rawValue,
        ])
    }

    func close() {
        folderSource?.cancel()
        folderSource = nil
        fileSource?.cancel()
        fileSource = nil
        panel.sheetParent?.endSheet(panel)
    }

    @objc private func stop(_ sender: NSButton) {
        sender.isEnabled = false
        onStop?()
    }

    /// The copy doesn't exist until `sftp` creates it: the folder's write event says when.
    private func watchFolder() {
        let folder = file.deletingLastPathComponent().path(percentEncoded: false)
        let fd = open(folder, O_EVTONLY | O_CLOEXEC)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.watchFile() }
        }
        source.setCancelHandler { Darwin.close(fd) }
        folderSource = source
        source.resume()
    }

    private func watchFile() {
        guard fileSource == nil else { return }
        let fd = open(file.path(percentEncoded: false), O_EVTONLY | O_CLOEXEC)
        guard fd >= 0 else { return }
        folderSource?.cancel()
        folderSource = nil
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.extend, .write], queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.grew() }
        }
        source.setCancelHandler { Darwin.close(fd) }
        fileSource = source
        source.resume()
    }

    private func grew() {
        let now = ContinuousClock.now
        if let lastUpdate, now - lastUpdate < .milliseconds(100) { return }
        lastUpdate = now
        let size = (try? FileManager.default.attributesOfItem(atPath: file.path(percentEncoded: false))[.size] as? Int64) ?? 0
        bar.doubleValue = total > 0 ? min(1, Double(size) / Double(total)) : 0
        bytes.stringValue = CopyText.bytesOf(done: size, total: total)
        bar.setAccessibilityValueDescription(bytes.stringValue)
        onGrow?(size)
    }
}
