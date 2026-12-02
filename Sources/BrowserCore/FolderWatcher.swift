import Dispatch
import Foundation

/// What happened to a watched folder.
public enum WatchEvent: Sendable, Equatable {
    /// An entry was added, removed, or renamed.
    case contentsChanged
    /// The folder itself was deleted or moved away.
    case folderGone
    /// The volume holding the folder went away (unmounted).
    case volumeGone
}

/// Watches exactly one shown folder with a kqueue vnode source (research.md R9). No polling,
/// no timers: the app wakes only when the folder's entries change. Cancel it as soon as the
/// folder is no longer shown.
@MainActor
public final class FolderWatcher {
    private let source: any DispatchSourceFileSystemObject

    /// `nil` if the folder cannot be opened for watching.
    public init?(folder: URL, onEvent: @escaping @MainActor (WatchEvent) -> Void) {
        let fd = open(folder.path, O_EVTONLY)
        guard fd >= 0 else { return nil }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd, eventMask: [.write, .delete, .rename, .revoke], queue: .main)
        source.setEventHandler { [weak source] in
            guard let source else { return }
            let flags = source.data
            MainActor.assumeIsolated {
                if flags.contains(.revoke) {
                    onEvent(.volumeGone)
                } else if flags.contains(.delete) || flags.contains(.rename) {
                    onEvent(.folderGone)
                } else {
                    onEvent(.contentsChanged)
                }
            }
        }
        source.setCancelHandler { close(fd) }
        self.source = source
        source.resume()
    }

    public func cancel() {
        source.cancel()
    }

    isolated deinit {
        source.cancel()
    }
}
