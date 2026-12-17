import AppKit
import BrowserCore

/// 050 FR-026 (T027): the delegate of every `ArchiveFilePromise` of a window. The receiving app (Finder, the Desktop,
/// Mail…) asks for each promised item at the drop, naming the folder; the requests that arrive together for one
/// archive and one folder run as one extraction (`run`, the window's archive work) straight into that folder.
/// Requests that arrive while it runs wait for it and run when it ends: no timer, no polling. A drag that ends
/// anywhere else asks for nothing, so nothing is extracted.
@MainActor
final class ArchiveFilePromises: NSObject, NSFilePromiseProviderDelegate {
    /// Extracts `items` (internal URLs of one archive) into `folder`; `finished` gets nil on success, else the
    /// reason in the user's words. It must call `finished` exactly once.
    var run: ((_ items: [URL], _ folder: URL, _ finished: @escaping (String?) -> Void) -> Void)?

    private final class Completion: @unchecked Sendable {
        let handler: (Error?) -> Void
        init(_ handler: @escaping (Error?) -> Void) { self.handler = handler }
    }

    private struct Request {
        let item: URL?
        let folder: URL
        let completion: Completion
        /// The items one extraction can take together: same archive, same drop folder.
        var group: String? {
            guard let item, let ref = ArchiveURL.ref(of: item) else { return nil }
            return "\(ref.archive.path)|\(folder.path)"
        }
    }

    private var pending: [Request] = []
    private var flushScheduled = false
    private var running = false

    // MARK: NSFilePromiseProviderDelegate

    nonisolated func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, fileNameForType fileType: String) -> String {
        (filePromiseProvider.userInfo as? Entry)?.name ?? "Untitled"
    }

    /// The main queue: the archive work starts from the main actor (it runs on its own queue).
    nonisolated func operationQueue(for filePromiseProvider: NSFilePromiseProvider) -> OperationQueue { .main }

    nonisolated func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, writePromiseTo url: URL,
                                         completionHandler: @escaping (Error?) -> Void) {
        let item = (filePromiseProvider as? ArchiveFilePromise)?.archiveURL
        let folder = url.deletingLastPathComponent()
        let completion = Completion(completionHandler)
        if Thread.isMainThread {
            MainActor.assumeIsolated { self.enqueue(item, folder: folder, completion) }
        } else {
            Task { @MainActor in self.enqueue(item, folder: folder, completion) }
        }
    }

    // MARK: Collecting

    private func enqueue(_ item: URL?, folder: URL, _ completion: Completion) {
        pending.append(Request(item: item, folder: folder, completion: completion))
        guard !flushScheduled else { return }
        flushScheduled = true
        // The other requests of the same drop are already queued behind this one: run them together on the next
        // main-queue turn (a one-shot hop, not a timer).
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.flushScheduled = false
            self.flush()
        }
    }

    private func flush() {
        guard !running, let first = pending.first else { return }
        guard let group = first.group, let run else {
            pending.removeFirst()
            first.completion.handler(Self.error(L10n.tr("arc.error.cantRead", first.item.flatMap(ArchiveURL.ref(of:))
                .map { ArchivePath.lastComponent($0.inner) } ?? "")))
            return flush()
        }
        let batch = pending.filter { $0.group == group }
        pending.removeAll { $0.group == group }
        var seen = Set<URL>()
        let items = batch.compactMap(\.item).filter { seen.insert($0).inserted }
        running = true
        run(items, first.folder) { [weak self] failure in
            let error = failure.map(Self.error)
            for request in batch { request.completion.handler(error) }
            guard let self else { return }
            self.running = false
            self.flush()
        }
    }

    private static func error(_ text: String) -> Error {
        NSError(domain: "AFileManager.ArchiveFilePromise", code: 1, userInfo: [NSLocalizedDescriptionKey: text])
    }
}
