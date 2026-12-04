import AppKit
import BrowserCore

/// 030 follow-up (spec FR-109, FR-114; research R27): the delegate of every `RemoteFilePromise` of a window. The
/// receiving app (Finder, the Desktop, Mail…) asks for each promised item separately; the requests that arrive
/// together run as one download into the folder it names, through `run` (the window's transfer). Requests that
/// arrive while that download runs wait for it and run when it ends: no timer, no polling.
@MainActor
final class RemoteFilePromises: NSObject, NSFilePromiseProviderDelegate {
    /// Starts one promised download of `entries` (items of one server folder) into `folder`; `finished` gets nil
    /// on success, else the reason in the user's words. It must call `finished` exactly once.
    var run: ((_ entries: [Entry], _ folder: URL, _ finished: @escaping (String?) -> Void) -> Void)?

    /// A receiving app's completion handler; it is called once, on the main queue.
    private final class Completion: @unchecked Sendable {
        let handler: (Error?) -> Void
        init(_ handler: @escaping (Error?) -> Void) { self.handler = handler }
    }

    private struct Request {
        let entry: Entry?
        let folder: URL
        let completion: Completion
        /// The items one download can take together: same connection, same server folder, same drop folder.
        var group: String? {
            guard let entry, let ref = RemoteURL.ref(of: entry.url) else { return nil }
            return "\(ref.connection)|\(RemotePath.parent(of: ref.path) ?? "/")|\(folder.path)"
        }
    }

    private var pending: [Request] = []
    private var flushScheduled = false
    private var running = false

    // MARK: NSFilePromiseProviderDelegate

    nonisolated func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, fileNameForType fileType: String) -> String {
        (filePromiseProvider.userInfo as? Entry)?.name ?? "Untitled"
    }

    /// The main queue, so every request reaches the main actor directly (the transfer engine lives there).
    nonisolated func operationQueue(for filePromiseProvider: NSFilePromiseProvider) -> OperationQueue { .main }

    nonisolated func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, writePromiseTo url: URL,
                                         completionHandler: @escaping (Error?) -> Void) {
        let entry = filePromiseProvider.userInfo as? Entry
        let folder = url.deletingLastPathComponent()
        let completion = Completion(completionHandler)
        if Thread.isMainThread {
            MainActor.assumeIsolated { self.enqueue(entry, folder: folder, completion) }
        } else {
            Task { @MainActor in self.enqueue(entry, folder: folder, completion) }
        }
    }

    // MARK: Collecting

    private func enqueue(_ entry: Entry?, folder: URL, _ completion: Completion) {
        pending.append(Request(entry: entry, folder: folder, completion: completion))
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

    /// Runs the first group of waiting requests, unless a promised download already runs (it calls back here).
    private func flush() {
        guard !running, let first = pending.first else { return }
        guard let group = first.group, let run else {
            pending.removeFirst()
            first.completion.handler(Self.error(L10n.tr("sftp.error.failed", first.entry?.name ?? "")))
            return flush()
        }
        let batch = pending.filter { $0.group == group }
        pending.removeAll { $0.group == group }
        // One entry per item, even when the receiving app asked twice.
        var seen = Set<URL>()
        let entries = batch.compactMap(\.entry).filter { seen.insert($0.url).inserted }
        running = true
        run(entries, first.folder) { [weak self] failure in
            let error = failure.map(Self.error)
            for request in batch { request.completion.handler(error) }
            guard let self else { return }
            self.running = false
            self.flush()
        }
    }

    private static func error(_ text: String) -> Error {
        NSError(domain: "AFileManager.RemoteFilePromise", code: 1, userInfo: [NSLocalizedDescriptionKey: text])
    }
}
