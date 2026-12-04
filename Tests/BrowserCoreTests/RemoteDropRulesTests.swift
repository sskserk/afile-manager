import Foundation
import Testing
@testable import BrowserCore

/// 030 follow-up (spec FR-105–FR-112, T132): every drop that involves a server. Local facts come from temporary
/// folders; server sides are paths and connection states only.
@Suite struct RemoteDropRulesTests {
    let prod = ConnectionID()
    let stage = ConnectionID()
    let both = DragOffer(copy: true, move: true)
    let copyOnly = DragOffer(copy: true, move: false)
    let moveOnly = DragOffer(copy: false, move: true)
    let none = DragModifiers()
    let option = DragModifiers(option: true)
    let command = DragModifiers(command: true)
    let shift = DragModifiers(shift: true)

    /// A temporary folder with `a.txt`, `b.txt` and `sub/`; removed by the caller.
    func scratch() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appending(path: "rdr-" + UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root.appending(path: "sub"), withIntermediateDirectories: true)
        for name in ["a.txt", "b.txt"] { try Data("x".utf8).write(to: root.appending(path: name)) }
        return root
    }

    func server(_ path: String = "/srv", connected: Bool = true, _ id: ConnectionID? = nil) -> RemoteDropDestination {
        .server(RemoteRef(connection: id ?? prod, path: path), connected: connected)
    }

    func verdict(_ source: RemoteDropSource, _ destination: RemoteDropDestination, _ keys: DragModifiers = DragModifiers(),
                 offer: DragOffer? = nil, canStart: Bool = true) -> RemoteDropVerdict {
        RemoteDropRules.verdict(source: source, destination: destination, modifiers: keys, offer: offer ?? both,
                                canStart: canStart)
    }

    // MARK: Upload (FR-107)

    @Test func localToServerCopiesByDefaultAndMovesWithCommandOrShift() throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let items = [root.appending(path: "a.txt"), root.appending(path: "sub")]
        let ref = RemoteRef(connection: prod, path: "/srv/www")
        let normalized = items.map(DropRules.normalized)
        #expect(verdict(.local(items), server("/srv/www")) == .upload(.copy, sources: normalized, into: ref))
        #expect(verdict(.local(items), server("/srv/www"), option) == .upload(.copy, sources: normalized, into: ref))
        #expect(verdict(.local(items), server("/srv/www"), command) == .upload(.move, sources: normalized, into: ref))
        #expect(verdict(.local(items), server("/srv/www"), shift) == .upload(.move, sources: normalized, into: ref))
        // ⌥ wins over ⌘.
        #expect(verdict(.local(items), server("/srv/www"), DragModifiers(option: true, command: true)).operation == .copy)
    }

    @Test func uploadFollowsTheDraggingAppsOffer() throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let items = [root.appending(path: "a.txt")]
        // A default falls back to what is offered; a forced one refuses.
        #expect(verdict(.local(items), server(), offer: moveOnly).operation == .move)
        #expect(verdict(.local(items), server(), command, offer: copyOnly) == .refused(.operationNotOffered))
        #expect(verdict(.local(items), server(), option, offer: moveOnly) == .refused(.operationNotOffered))
        #expect(verdict(.local(items), server(), offer: DragOffer(copy: false, move: false)) == .refused(.operationNotOffered))
    }

    @Test func moveNeedsDeletableSources() throws {
        let root = try scratch()
        let locked = root.appending(path: "sub")
        try Data("x".utf8).write(to: locked.appending(path: "c.txt"))
        chmod(locked.path, 0o555)
        defer {
            chmod(locked.path, 0o755)
            try? FileManager.default.removeItem(at: root)
        }
        let item = locked.appending(path: "c.txt")
        #expect(RemoteDropRules.isDeletable(root.appending(path: "a.txt")))
        #expect(!RemoteDropRules.isDeletable(item))
        #expect(verdict(.local([item]), server()).operation == .copy)
        #expect(verdict(.local([item]), server(), command) == .refused(.sourceNotDeletable))
        // One locked item refuses the whole Move (006: any failing item refuses the drop).
        #expect(verdict(.local([root.appending(path: "a.txt"), item]), server(), shift) == .refused(.sourceNotDeletable))
        // A Move from an app that offers only Move, by default, still needs it.
        #expect(verdict(.local([item]), server(), offer: moveOnly) == .refused(.sourceNotDeletable))
    }

    @Test func goneLocalSourcesRefuse() throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(verdict(.local([root.appending(path: "a.txt"), root.appending(path: "nope")]), server())
            == .refused(.sourceGone))
        #expect(verdict(.local([]), server()) == .refused(.noFile))
    }

    // MARK: Download (FR-108)

    @Test func serverToLocalCopiesByDefaultAndMovesWithCommandOrShift() throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = RemoteDropSource.server(prod, items: ["/srv/a.txt", "/srv/site/"], connected: true)
        let paths = ["/srv/a.txt", "/srv/site"]
        #expect(verdict(source, .local(root)) == .download(.copy, connection: prod, sources: paths, into: root))
        #expect(verdict(source, .local(root), option).operation == .copy)
        #expect(verdict(source, .local(root), command) == .download(.move, connection: prod, sources: paths, into: root))
        #expect(verdict(source, .local(root), shift).operation == .move)
        #expect(verdict(source, .local(root), command, offer: copyOnly) == .refused(.operationNotOffered))
        #expect(verdict(source, .local(root), offer: moveOnly).operation == .move)
    }

    @Test func downloadNeedsALocalFolder() throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = RemoteDropSource.server(prod, items: ["/srv/a.txt"], connected: true)
        #expect(verdict(source, .local(root.appending(path: "a.txt"))) == .refused(.targetMissing))
        #expect(verdict(source, .local(root.appending(path: "missing"))) == .refused(.targetMissing))
        #expect(verdict(.server(prod, items: [], connected: true), .local(root)) == .refused(.noFile))
    }

    // MARK: Server to server (FR-110)

    @Test func sameServerMovesAndRefusesCopy() {
        let source = RemoteDropSource.server(prod, items: ["/srv/a.txt", "/srv/site"], connected: true)
        let into = RemoteRef(connection: prod, path: "/var/www")
        let move = RemoteDropVerdict.moveOnServer(sources: ["/srv/a.txt", "/srv/site"], into: into)
        #expect(verdict(source, server("/var/www")) == move)
        #expect(verdict(source, server("/var/www"), command) == move)
        #expect(verdict(source, server("/var/www"), shift) == move)
        #expect(verdict(source, server("/var/www"), option) == .refused(.copyOnServer))
        #expect(verdict(source, server("/var/www"), offer: copyOnly) == .refused(.operationNotOffered))
        #expect(move.operation == .move)
    }

    @Test func sameServerRefusesSameFolderAndIntoItself() {
        let source = RemoteDropSource.server(prod, items: ["/srv/a.txt", "/srv/site"], connected: true)
        #expect(verdict(source, server("/srv")) == .refused(.sameFolder))
        #expect(verdict(source, server("/srv/site")) == .refused(.intoItself))
        #expect(verdict(source, server("/srv/site/css")) == .refused(.intoItself))
        // `..` of /srv/x is /srv: a sibling folder's parent is fine.
        #expect(verdict(.server(prod, items: ["/srv/x/a.txt"], connected: true), server("/srv")).isAccepted)
        // A name that only starts like the folder isn't inside it.
        #expect(verdict(source, server("/srv/site2")).isAccepted)
    }

    @Test func differentServersAreRefusedWithTheirNotice() {
        let source = RemoteDropSource.server(prod, items: ["/srv/a.txt"], connected: true)
        #expect(verdict(source, server("/srv", stage)) == .refused(.betweenServers(.copy)))
        #expect(verdict(source, server("/srv", stage), command) == .refused(.betweenServers(.move)))
        #expect(verdict(source, server("/srv", stage), option) == .refused(.betweenServers(.copy)))
        #expect(RemoteDropRefusal.betweenServers(.copy).hasNotice)
    }

    // MARK: Connection state (FR-111) and the rest (FR-112)

    @Test func disconnectedSidesRefuseWithTheConnectionNotice() throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = [root.appending(path: "a.txt")]
        #expect(verdict(.local(file), server(connected: false)) == .refused(.notConnected(prod)))
        #expect(verdict(.server(stage, items: ["/a"], connected: false), .local(root)) == .refused(.notConnected(stage)))
        // Both down: the destination (under the pointer) speaks.
        #expect(verdict(.server(stage, items: ["/a"], connected: false), server(connected: false))
            == .refused(.notConnected(prod)))
        #expect(RemoteDropRefusal.notConnected(prod).hasNotice)
    }

    @Test func busyComesFirstAndIsSilent() throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(verdict(.local([root.appending(path: "a.txt")]), server(connected: false), canStart: false) == .refused(.busy))
        #expect(verdict(.server(prod, items: ["/a"], connected: true), .local(root), canStart: false) == .refused(.busy))
        #expect(!RemoteDropRefusal.busy.hasNotice)
        for silent: RemoteDropRefusal in [.noFile, .sourceGone, .targetMissing, .intoItself, .sameFolder,
                                          .operationNotOffered, .sourceNotDeletable] {
            #expect(!silent.hasNotice)
        }
        #expect(RemoteDropRefusal.copyOnServer.hasNotice)
    }

    @Test func theRootsParentRowIsNoDestination() throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(RemoteDropDestination.of(RemoteURL.connectionsList, connected: { _ in true }) == .none)
        #expect(verdict(.local([root.appending(path: "a.txt")]), .none) == .refused(.targetMissing))
        #expect(verdict(.server(prod, items: ["/a"], connected: true), .none) == .refused(.targetMissing))
    }

    @Test func destinationsFromDropTargetFolders() {
        let ref = RemoteRef(connection: prod, path: "/srv/www")
        #expect(RemoteDropDestination.of(RemoteURL.make(ref), connected: { $0 == self.prod }) == .server(ref, connected: true))
        #expect(RemoteDropDestination.of(RemoteURL.make(ref), connected: { _ in false }) == .server(ref, connected: false))
        let local = URL(filePath: "/tmp", directoryHint: .isDirectory)
        #expect(RemoteDropDestination.of(local, connected: { _ in true }) == .local(local))
    }

    @Test func serverListTargetsReuseTheLocalRowRule() {
        // 005's `listTarget` on a server tab: folder rows and `..` are row targets, files mean the shown folder.
        let folder = RemoteURL.make(RemoteRef(connection: prod, path: "/srv"))
        func row(_ name: String, _ kind: EntryKind) -> Row {
            .entry(Entry(url: RemoteURL.make(RemoteRef(connection: prod, path: "/srv/" + name)), name: name, kind: kind,
                         size: nil, modified: nil, isHidden: false))
        }
        let rows: [Row] = [.parent(RemoteURL.make(RemoteRef(connection: prod, path: "/"))), row("www", .folder),
                           row("a.txt", .file), row("l", .linkToFolder)]
        #expect(DropRules.listTarget(rows: rows, row: 1, paneFolder: folder)?.folder
            == RemoteURL.make(RemoteRef(connection: prod, path: "/srv/www")))
        #expect(DropRules.listTarget(rows: rows, row: 3, paneFolder: folder)?.place == .row(3))
        #expect(DropRules.listTarget(rows: rows, row: 2, paneFolder: folder) == DropTarget(folder: folder, place: .pane))
        #expect(DropRules.listTarget(rows: rows, row: 0, paneFolder: folder)?.folder
            == RemoteURL.make(RemoteRef(connection: prod, path: "/")))
    }

    @Test func localToLocalIsDropRulesUnchanged() throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let items = [root.appending(path: "a.txt")]
        let target = root.appending(path: "sub")
        let expected = DropRules.verdict(items: items, target: target, modifiers: command, offer: both, canStart: true)
        #expect(verdict(.local(items), .local(target), command) == .local(expected))
        #expect(verdict(.local(items), .local(target), command).operation == .move)
        #expect(verdict(.local(items), .local(root)).refusal == nil)
        #expect(!verdict(.local(items), .local(root)).isAccepted)
    }

    // MARK: Notices (FR-112)

    @Test func noticesNameTheReason() {
        let context: (ConnectionID) -> RemoteErrorContext = { _ in RemoteErrorContext(name: "prod", host: "example.com") }
        #expect(RemoteText.dropNotice(.notConnected(prod), context: context)
            == RemoteText.message(.connectionLost, RemoteErrorContext(name: "prod", host: "example.com")))
        #expect(RemoteText.dropNotice(.notConnected(prod), context: context)?.contains("prod") == true)
        #expect(RemoteText.dropNotice(.copyOnServer, context: context) == "Copying within a server isn't available. Drop without ⌥ to move.")
        #expect(RemoteText.dropNotice(.betweenServers(.copy), context: context) == L10n.tr("sftp.copy.betweenServers"))
        #expect(RemoteText.dropNotice(.betweenServers(.move), context: context) == L10n.tr("sftp.move.acrossConnections"))
        for silent: RemoteDropRefusal in [.busy, .noFile, .sourceGone, .targetMissing, .intoItself, .sameFolder,
                                          .operationNotOffered, .sourceNotDeletable] {
            #expect(RemoteText.dropNotice(silent, context: context) == nil)
        }
    }
}
