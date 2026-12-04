import AppKit
@testable import BrowserCore
@testable import FileManagerApp
@testable import SSHTestSupport
import Testing

// 030 follow-up (full SFTP test coverage): driving a whole window against a real local sshd, the way the user does.
//
//     let server = try await LocalSSHServer.sharedOrSkip()
//     let rig = try AppRig(server: server)
//     defer { rig.close() }
//     let folder = try server.makeFolder("x")                       // a local path: the server's files
//     let pane = rig.controller.left
//     try await rig.open(server.connection(startFolder: folder), in: pane)   // Connections tab → Return
//     try await rig.choose(.newFolder, in: pane)                    // the right-click menu's item, as AppKit sends it
//     try rig.sheets.type("docs", into: 0); rig.sheets.click(L10n.tr("srv.create"))
//     try await rig.wait { FileManager.default.fileExists(atPath: folder + "/docs") }
//
// - Commands go through the window's responder chain exactly as a menu item, its key equivalent or a function key
//   cell sends them (`perform`), or through the menu item a right-click builds (`choose`). No NSEvent, no
//   `performClick`/`performKeyEquivalent` (see OffscreenWindow.swift).
// - Sheets are answered with `SheetDriver`. Results are checked on the server's folder (a local directory) and in
//   the pane's rows and notice line.
// - Every wait is bounded and on a condition (`AppRig.wait`); a hang fails the test instead of blocking it.

/// Why a bounded wait failed (the test stops there).
struct TimedOut: Error, CustomStringConvertible {
    let description: String
}

extension AppRig {
    // MARK: Waiting

    /// Waits until `condition` holds, failing the test (and throwing) after `seconds`.
    func until(_ what: @autoclosure () -> String = "condition", _ seconds: Double = 30,
               sourceLocation: SourceLocation = #_sourceLocation, _ condition: () -> Bool) async throws {
        if await wait(seconds, until: condition) { return }
        let text = "timed out after \(seconds) s waiting for \(what())"
        Issue.record(Comment(rawValue: text + "\n" + diagnostics), sourceLocation: sourceLocation)
        throw TimedOut(description: text)
    }

    /// Waits for a sheet (the newest one, nested sheets included).
    @discardableResult
    func sheet(_ seconds: Double = 30, sourceLocation: SourceLocation = #_sourceLocation) async throws -> NSWindow {
        try await until("a sheet", seconds, sourceLocation: sourceLocation) { sheets.sheet != nil }
        return sheets.sheet!
    }

    /// Waits until no sheet is up.
    func noSheet(_ seconds: Double = 30, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await until("the sheets to close", seconds, sourceLocation: sourceLocation) { sheets.sheet == nil }
    }

    /// What the panes and sheets show (failure messages).
    var diagnostics: String {
        var lines: [String] = []
        for pane in [controller.left, controller.right] {
            lines.append("\(pane.model.side): remote \(pane.model.remote.map { "\($0.path)" } ?? "-") connected "
                         + "\(pane.model.remoteConnected) notice \(pane.model.notice ?? "-") rows \(names(pane))")
        }
        if let sheet = sheets.sheet {
            lines.append("sheet: \(sheet.title) labels \(sheets.labels()) buttons \(sheets.buttons().map(\.title))")
        }
        if let server { lines.append("sshd log tail:\n" + server.logText.suffix(800)) }
        return lines.joined(separator: "\n")
    }

    // MARK: Panes

    /// The names a pane lists (no `..`), in row order.
    func names(_ pane: PaneViewController) -> [String] { pane.model.rows.compactMap(\.entry).map(\.name) }

    /// The row of `name` in `pane`.
    func row(_ name: String, in pane: PaneViewController, sourceLocation: SourceLocation = #_sourceLocation) throws -> Int {
        try #require(pane.model.rows.firstIndex { $0.entry?.name == name }, "no row “\(name)” in \(names(pane))",
                     sourceLocation: sourceLocation)
    }

    func entry(_ name: String, in pane: PaneViewController, sourceLocation: SourceLocation = #_sourceLocation) throws -> Entry {
        try #require(pane.model.rows.first { $0.entry?.name == name }?.entry, "no entry “\(name)”",
                     sourceLocation: sourceLocation)
    }

    /// Puts the cursor on `name` (a click on the row) and gives the pane the keyboard.
    func cursor(on name: String, in pane: PaneViewController) throws {
        pane.activate()
        pane.model.moveCursor(to: try row(name, in: pane))
    }

    /// Selects exactly `names` (Insert on each) and leaves the cursor on the first.
    func select(_ names: [String], in pane: PaneViewController) throws {
        pane.activate()
        pane.model.deselectAll()
        for name in names {
            pane.model.moveCursor(to: try row(name, in: pane))
            pane.model.toggleSelection(advance: false)
        }
        if let first = names.first { pane.model.moveCursor(to: try row(first, in: pane)) }
    }

    /// Waits until the pane is a connected server tab at `path` whose listing arrived (and `names`, when given).
    func listed(_ pane: PaneViewController, at path: String? = nil, names expected: [String]? = nil, _ seconds: Double = 30,
                sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await until("\(pane.model.side) listing \(path ?? "") \(expected.map { "\($0)" } ?? "")", seconds,
                        sourceLocation: sourceLocation) {
            pane.model.remoteConnected && pane.model.loadingRemotePath == nil && pane.model.listing != nil
                && (path == nil || pane.model.remote?.path == path)
                && (expected == nil || Set(names(pane)) == Set(expected!))
        }
    }

    // MARK: Connecting

    /// Saves `connection` and opens it the way the user does: the pane's Connections tab, the cursor on it, Return
    /// (FR-068: the tab becomes the server tab). Waits for the start folder's listing.
    func open(_ connection: Connection, in pane: PaneViewController, sourceLocation: SourceLocation = #_sourceLocation)
        async throws {
        save(connection)
        pane.tabs.showConnections()
        pane.activate()
        pane.connectionsList.show(connections.list)
        pane.connectionsList.select(.connection(connection.id))
        controller.connectionsAction(.connect(connection.id, newTab: false), in: pane)
        try await listed(pane, at: connection.startFolder, sourceLocation: sourceLocation)
    }

    /// Saves a connection to the book (as the sheet's Save does, without a secret).
    func save(_ connection: Connection) {
        connections.book.change { _ = $0.save(connection) }
    }

    // MARK: Commands

    /// Sends `selector` the way AppKit sends a menu item's or key equivalent's nil-targeted action: to the first
    /// object of the window's responder chain that implements it, after asking it to validate. Returns false when
    /// nobody takes it or the handler refuses it (a dimmed item; nothing is sent).
    @discardableResult
    func perform(_ selector: Selector, sender: Any? = nil, sourceLocation: SourceLocation = #_sourceLocation) -> Bool {
        let item = sender as? NSMenuItem ?? NSMenuItem(title: "", action: selector, keyEquivalent: "")
        item.action = selector
        guard let handler = Responders.handler(for: item, in: window) else {
            Issue.record("nobody in the responder chain answers \(selector)", sourceLocation: sourceLocation)
            return false
        }
        guard Responders.validates(item, handler: handler) else { return false }
        autoreleasepool { _ = NSApp.sendAction(selector, to: handler, from: sender ?? item) }
        return true
    }

    /// The right-click menu of `row` (-1: empty space), as the pane builds it.
    func menu(row: Int, in pane: PaneViewController, sourceLocation: SourceLocation = #_sourceLocation) throws -> NSMenu {
        try #require(pane.table.menuForRow?(row), "no menu for row \(row)", sourceLocation: sourceLocation)
    }

    /// The item `item` of `menu`.
    func item(_ item: ServerMenuItem, in menu: NSMenu, sourceLocation: SourceLocation = #_sourceLocation) throws -> NSMenuItem {
        try #require(menu.items.first { $0.identifier == ServerMenuBuilder.identifier(item) },
                     "no “\(item)” in \(menu.items.map(\.title))", sourceLocation: sourceLocation)
    }

    /// Right-click on `name` (nil: empty space; with a selection made by `select`, a selected row acts on all of
    /// it), then a click on `item`: its action goes through the responder chain. The item must be enabled; an
    /// operation that just ended may still hold the window busy for a moment (its last step), so the right-click is
    /// tried again until the item is enabled, within a bound.
    func choose(_ item: ServerMenuItem, on name: String? = nil, in pane: PaneViewController,
                sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await idle(sourceLocation: sourceLocation)
        let row = try name.map { try self.row($0, in: pane, sourceLocation: sourceLocation) } ?? -1
        var menuItem = try self.item(item, in: try menu(row: row, in: pane, sourceLocation: sourceLocation),
                                     sourceLocation: sourceLocation)
        if !menuItem.isEnabled {
            _ = await wait(5) {
                menuItem = (try? self.item(item, in: try self.menu(row: row, in: pane))) ?? menuItem
                return menuItem.isEnabled
            }
        }
        try #require(menuItem.isEnabled, "“\(menuItem.title)” is dimmed", sourceLocation: sourceLocation)
        let action = try #require(menuItem.action)
        #expect(perform(action, sender: menuItem, sourceLocation: sourceLocation), "“\(menuItem.title)” didn't run",
                sourceLocation: sourceLocation)
    }

    /// Waits until no copy, move, delete, transfer or server operation is open or running and no sheet is up.
    func idle(_ seconds: Double = 30, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await until("the window to be idle", seconds, sourceLocation: sourceLocation) {
            !controller.fileOperationBusy && sheets.sheet == nil
        }
    }

    // MARK: Server files

    /// The names in a server folder (a local directory), sorted.
    nonisolated static func serverNames(_ folder: String) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).sorted()
    }

    nonisolated static func text(_ path: String) -> String? { try? String(contentsOfFile: path, encoding: .utf8) }

    nonisolated static func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }

    nonisolated static func mode(_ path: String) -> UInt16? {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        return UInt16(info.st_mode & 0o7777)
    }

    nonisolated static func linkTarget(_ path: String) -> String? {
        try? FileManager.default.destinationOfSymbolicLink(atPath: path)
    }
}

// MARK: - Sheets

extension SheetDriver {
    /// Types `text` into the editable field number `index` of the newest sheet.
    func type(_ text: String, into index: Int = 0, sourceLocation: SourceLocation = #_sourceLocation) throws {
        let fields = fields()
        try #require(fields.indices.contains(index), "no field \(index); have \(fields.count)", sourceLocation: sourceLocation)
        Self.type(text, into: fields[index])
    }

    /// Types into the field with this accessibility label.
    func type(_ text: String, labelled label: String, sourceLocation: SourceLocation = #_sourceLocation) throws {
        let field = try #require(control(labelled: label) as? NSTextField, "no field “\(label)”", sourceLocation: sourceLocation)
        Self.type(text, into: field)
    }

    /// Sets a check box or radio (by title) to `on`, as a click does when it isn't already.
    func check(_ title: String, _ on: Bool = true, sourceLocation: SourceLocation = #_sourceLocation) throws {
        let box = try #require(button(title), "no check box “\(title)”; have \(buttons().map(\.title))",
                               sourceLocation: sourceLocation)
        if (box.state == .on) != on { Self.press(box) }
    }

    /// Picks segment `index` of the segmented control labelled `label`, as a click does.
    func segment(_ index: Int, labelled label: String, sourceLocation: SourceLocation = #_sourceLocation) throws {
        let control = try #require(control(labelled: label) as? NSSegmentedControl, "no segmented control “\(label)”",
                                   sourceLocation: sourceLocation)
        control.selectedSegment = index
        if let action = control.action { NSApp.sendAction(action, to: control.target, from: control) }
    }

    /// All the newest sheet's text (labels and informative text), for "does it say…".
    var text: String { labels().joined(separator: "\n") }
}

// MARK: - Drag and drop

/// What AppKit hands a drop destination, for a drag this test builds: a private pasteboard, the dragging source
/// (one of the window's lists, or nil for another app) and what the source allows. Only the drop handling runs (the
/// pane's `validateDrop` / `acceptDrop`); no drag session, no events.
@MainActor
final class FakeDrag: NSObject, @preconcurrency NSDraggingInfo {
    let draggingPasteboard: NSPasteboard
    let draggingSource: Any?
    let draggingSourceOperationMask: NSDragOperation
    var draggingLocation: NSPoint = .zero
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1

    /// Items of a server tab, written by the pane's own pasteboard writer (the file promise and the private type).
    init(rows: [Int], of pane: PaneViewController, mask: NSDragOperation = [.copy, .move]) {
        draggingPasteboard = NSPasteboard(name: NSPasteboard.Name("afm-test-drag-" + UUID().uuidString))
        draggingPasteboard.clearContents()
        let writers = rows.compactMap { pane.tableView(pane.table, pasteboardWriterForRow: $0) }
        draggingPasteboard.writeObjects(writers)
        draggingSource = pane.table
        draggingSourceOperationMask = mask
    }

    /// Local files: from a pane of this window (`source`), or from another app (nil: Finder offers Copy).
    init(files: [URL], from source: PaneViewController?, mask: NSDragOperation? = nil) {
        draggingPasteboard = NSPasteboard(name: NSPasteboard.Name("afm-test-drag-" + UUID().uuidString))
        draggingPasteboard.clearContents()
        draggingPasteboard.writeObjects(files.map { $0 as NSURL })
        draggingSource = source?.table
        draggingSourceOperationMask = mask ?? (source == nil ? .copy : [.copy, .move])
    }

    /// The private pasteboard goes away (call when done).
    func release() { draggingPasteboard.releaseGlobally() }

    var draggingDestinationWindow: NSWindow? { nil }
    var draggedImageLocation: NSPoint { .zero }
    var draggedImage: NSImage? { nil }
    var draggingSequenceNumber: Int { 1 }
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    func resetSpringLoading() {}
    func enumerateDraggingItems(options enumOpts: NSDraggingItemEnumerationOptions = [], for view: NSView?,
                                classes classArray: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:],
                                using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
}

extension AppRig {
    /// Releases `drag` on `pane`'s list: on row `row` (a folder row), or on the list itself (-1), as AppKit's
    /// `acceptDrop` does after the hover.
    @discardableResult
    func drop(_ drag: FakeDrag, on pane: PaneViewController, row: Int = -1) -> Bool {
        _ = pane.tableView(pane.table, validateDrop: drag, proposedRow: row, proposedDropOperation: .on)
        return pane.tableView(pane.table, acceptDrop: drag, row: row, dropOperation: .on)
    }
}
