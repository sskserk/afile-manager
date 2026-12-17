import AppKit
@testable import BrowserCore
import Testing
@testable import FileManagerApp

/// 052 FR-005 / T008: a closed tab frees what it held. Found by the tab-close cycles (research.md): a tree tab's folder
/// counts (the "n items" its folder rows show) stayed in the shared count cache after the tab closed.
@Suite("Memory: closed tab", .serialized) @MainActor
struct TabCloseReleaseTests {
    init() { TestApp.start() }

    func folderEntry(_ url: URL) throws -> Entry {
        let values = try url.resourceValues(forKeys: [.contentModificationDateKey])
        return Entry(url: url, name: url.lastPathComponent, kind: .folder, size: nil,
                     modified: values.contentModificationDate, isHidden: false)
    }

    func waitFor(_ seconds: Double = 10, _ condition: () -> Bool) async {
        let end = Date().addingTimeInterval(seconds)
        while !condition(), Date() < end { try? await Task.sleep(for: .milliseconds(20)) }
    }

    /// The left pane shows `folder` as a tree in a new tab, with the count of `inner` read.
    func showTree(_ folder: TempFolder, counting inner: Entry, in rig: AppRig) async -> PaneViewController {
        let pane = rig.controller.left
        pane.activate()
        pane.tabs.newTab()
        pane.model.open(folder: folder.url)
        _ = await rig.wait { pane.model.rows.contains { $0.entry?.name == "inner" } }
        rig.controller.toggleTreeCommand(nil)
        FolderCountLoader.shared.request(inner) { _ in }
        await waitFor { FolderCountLoader.shared.cached(inner) != nil }
        return pane
    }

    @Test func closingATreeTabDropsItsFolderCounts() async throws {
        let folder = try TempFolder(files: ["inner/a.txt", "inner/b.txt"], folders: ["inner"])
        let inner = try folderEntry(folder("inner"))
        let rig = try AppRig(files: ["a.txt"])
        defer { rig.close() }
        let pane = await showTree(folder, counting: inner, in: rig)
        #expect(pane.model.showsTree)
        #expect(FolderCountLoader.shared.cached(inner) != nil)
        _ = pane.tabs.close(pane.tabs.active.id, confirmed: true)
        await waitFor(5) { FolderCountLoader.shared.cached(inner) == nil }
        #expect(FolderCountLoader.shared.cached(inner) == nil)
    }

    @Test func aTreeStillShownKeepsItsCounts() async throws {
        let folder = try TempFolder(files: ["inner/a.txt"], folders: ["inner"])
        let inner = try folderEntry(folder("inner"))
        let rig = try AppRig(files: ["a.txt"])
        defer { rig.close() }
        let pane = await showTree(folder, counting: inner, in: rig)
        // Another tab opens and closes; the tree tab stays: its counts stay.
        pane.tabs.newTab()
        _ = pane.tabs.close(pane.tabs.active.id, confirmed: true)
        #expect(pane.tabs.active.showsTree)
        #expect(FolderCountLoader.shared.cached(inner) != nil)
        // Tree off: they go.
        rig.controller.toggleTreeCommand(nil)
        await waitFor(5) { FolderCountLoader.shared.cached(inner) == nil }
        #expect(FolderCountLoader.shared.cached(inner) == nil)
    }
}
