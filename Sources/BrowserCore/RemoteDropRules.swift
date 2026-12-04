import Darwin
import Foundation

// 030 follow-up (spec FR-105–FR-114): what a drop means when a server is on either side. Pure: reads the local
// disk with `lstat` / `stat` / `access` only (as 005's `DropRules`), never the network, never writes.

/// What is being dragged.
public enum RemoteDropSource: Sendable, Equatable {
    /// Local files: from a pane of this app, Finder or another app.
    case local([URL])
    /// Items of a server tab of this app (their server paths), with whether that tab's connection is up.
    case server(ConnectionID, items: [String], connected: Bool)
}

/// Where it is dropped.
public enum RemoteDropDestination: Sendable, Equatable {
    /// A local folder.
    case local(URL)
    /// A server folder, with whether its connection is up.
    case server(RemoteRef, connected: Bool)
    /// Not a folder at all (the root's `..`, which leads to the Connections tab).
    case none

    /// The destination for a drop target's folder URL: a server folder (its connection state from `connected`),
    /// a local folder, or `.none`.
    public static func of(_ folder: URL, connected: (ConnectionID) -> Bool) -> RemoteDropDestination {
        if let ref = RemoteURL.ref(of: folder) { return .server(ref, connected: connected(ref.connection)) }
        return folder.isFileURL ? .local(folder) : .none
    }
}

/// Why a drop involving a server is refused (FR-112). Only some carry words for the pane's notice line.
public enum RemoteDropRefusal: Sendable, Equatable {
    case busy
    case noFile
    /// FR-111: the server tab on either side isn't connected (the destination's connection checked first).
    case notConnected(ConnectionID)
    case sourceGone
    case targetMissing
    case intoItself
    case sameFolder
    case operationNotOffered
    /// FR-107: a Move of local files whose folder doesn't let them be removed.
    case sourceNotDeletable
    /// FR-110: ⌥ between two tabs of one server (no server-side copy).
    case copyOnServer
    /// FR-110: between two different servers.
    case betweenServers(DropOperation)

    /// Whether the pane under the pointer explains this refusal (FR-112); the others are silent, as in 005.
    public var hasNotice: Bool {
        switch self {
        case .notConnected, .copyOnServer, .betweenServers: true
        default: false
        }
    }
}

/// What a drop does (FR-105).
public enum RemoteDropVerdict: Sendable, Equatable {
    /// Both sides local: 005/007's verdict, unchanged.
    case local(DropVerdict)
    /// FR-107: local files into a server folder (F5 / F6's upload).
    case upload(DropOperation, sources: [URL], into: RemoteRef)
    /// FR-108: server items (paths) into a local folder (F5 / F6's download).
    case download(DropOperation, connection: ConnectionID, sources: [String], into: URL)
    /// FR-110: server items into another folder of the same server (F6's rename on the server).
    case moveOnServer(sources: [String], into: RemoteRef)
    case refused(RemoteDropRefusal)

    /// The operation AppKit shows while hovering; nil when refused.
    public var operation: DropOperation? {
        switch self {
        case .local(let verdict): verdict.operation
        case .upload(let operation, _, _), .download(let operation, _, _, _): operation
        case .moveOnServer: .move
        case .refused: nil
        }
    }

    public var isAccepted: Bool { operation != nil }

    /// The refusal, when there is one (a local refusal maps to nil: 005's refusals are silent).
    public var refusal: RemoteDropRefusal? {
        if case .refused(let refusal) = self { return refusal }
        return nil
    }
}

/// Every drag-and-drop decision that involves a server (spec FR-105–FR-112).
public enum RemoteDropRules {
    /// The verdict for dropping `source` onto `destination`, run on every hover update and again on release.
    /// Keys as 007: ⌥ Copy (wins), ⌘ or ⇧ Move; by default Copy between this Mac and a server, Move within one
    /// server. A forced operation the dragging app doesn't allow refuses; a default one falls back to the other.
    public static func verdict(source: RemoteDropSource, destination: RemoteDropDestination, modifiers: DragModifiers,
                               offer: DragOffer, canStart: Bool) -> RemoteDropVerdict {
        if case .local(let items) = source, case .local(let folder) = destination {
            return .local(DropRules.verdict(items: items, target: folder, modifiers: modifiers, offer: offer,
                                            canStart: canStart))
        }
        guard canStart else { return .refused(.busy) }
        switch source {
        case .local(let items): if items.isEmpty { return .refused(.noFile) }
        case .server(_, let items, _): if items.isEmpty { return .refused(.noFile) }
        }
        // FR-111: a server side that isn't connected; the destination's first (it is under the pointer).
        if case .server(let ref, false) = destination { return .refused(.notConnected(ref.connection)) }
        if case .server(let id, _, false) = source { return .refused(.notConnected(id)) }

        switch (source, destination) {
        case (_, .none):
            return .refused(.targetMissing)

        case (.local(let items), .server(let folder, _)):
            let sources = items.map(DropRules.normalized)
            guard sources.allSatisfy(FileCopier.exists) else { return .refused(.sourceGone) }
            guard let operation = operation(default: .copy, modifiers: modifiers, offer: offer) else {
                return .refused(.operationNotOffered)
            }
            if operation == .move, !sources.allSatisfy(isDeletable) { return .refused(.sourceNotDeletable) }
            return .upload(operation, sources: sources, into: folder)

        case (.server(let id, let items, _), .local(let folder)):
            guard isFolder(folder) else { return .refused(.targetMissing) }
            guard let operation = operation(default: .copy, modifiers: modifiers, offer: offer) else {
                return .refused(.operationNotOffered)
            }
            return .download(operation, connection: id, sources: items.map(RemotePath.normalize), into: folder)

        case (.server(let id, let items, _), .server(let folder, _)):
            let forced = modifiers.forced
            guard id == folder.connection else { return .refused(.betweenServers(forced ?? .copy)) }
            let paths = items.map(RemotePath.normalize)
            if paths.contains(where: { RemotePath.isInside(folder.path, folder: $0) }) { return .refused(.intoItself) }
            if paths.contains(where: { RemotePath.parent(of: $0) == folder.path }) { return .refused(.sameFolder) }
            if forced == .copy { return .refused(.copyOnServer) }
            // Within one server only Move exists: the app must allow it.
            guard offer.move else { return .refused(.operationNotOffered) }
            return .moveOnServer(sources: paths, into: folder)

        case (.local, .local):
            return .refused(.noFile) // handled above
        }
    }

    /// 007's choice: the forced operation if allowed, else the default, else the other one.
    static func operation(default fallback: DropOperation, modifiers: DragModifiers, offer: DragOffer) -> DropOperation? {
        if let forced = modifiers.forced { return offer.allows(forced) ? forced : nil }
        if offer.allows(fallback) { return fallback }
        return offer.allows(fallback.other) ? fallback.other : nil
    }

    /// FR-107: a local item can be removed after its upload: its folder is writable.
    public static func isDeletable(_ item: URL) -> Bool {
        guard let parent = PathRules.parent(of: item) else { return false }
        return access(parent.path, W_OK) == 0
    }

    private static func isFolder(_ url: URL) -> Bool {
        var st = stat()
        return stat(url.path, &st) == 0 && st.st_mode & S_IFMT == S_IFDIR
    }
}
