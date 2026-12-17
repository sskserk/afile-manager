#if DEBUG
import AppKit
import BrowserCore
import Darwin

// 052 T002: the memory probe's debug actions (spec FR-001, FR-005). Debug builds only, and only while the app runs a
// `FM_DEBUG_ACTIONS` script in the background (the memory tests): without that variable nothing here is installed,
// no signal is caught and no file is written. No timer: the test process sends SIGUSR1 when it wants a sample and
// SIGUSR2 to end a `pause`; each signal does its one piece of work and nothing runs in between.
//
// Files (named by the environment, written only when set):
// - FM_DEBUG_HEAP     one line per SIGUSR1: epoch, footprint, live malloc bytes, live allocations, allocated bytes
// - FM_DEBUG_MARKS    one line per `mark` / `pause`: epoch, name
// - FM_DEBUG_OBJECTS  one JSON line per `objects`: the app's live tab objects

@MainActor
enum DebugProbe {
    /// What a probe action asks of the script runner.
    enum Step {
        /// Not a probe action.
        case unknown
        /// Done; go on after this many seconds.
        case next(Double)
        /// Wait for SIGUSR2 before going on.
        case pause
    }

    private static var sources: [DispatchSourceSignal] = []
    /// The rest of the script while paused.
    static var resume: (() -> Void)?
    /// `alloc` keeps this (the sampler's check against a known allocation).
    private static var held: UnsafeMutableRawPointer?

    static var isInstalled: Bool { !sources.isEmpty }

    /// Catches SIGUSR1 (sample) and SIGUSR2 (resume) when a debug script runs. Returns whether it did.
    @discardableResult
    static func install(environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        guard environment["FM_DEBUG_ACTIONS"] != nil, sources.isEmpty else { return false }
        if let path = environment["FM_DEBUG_HEAP"] {
            sources.append(sampleSource(writingTo: path))
        }
        signal(SIGUSR2, SIG_IGN)
        let go = DispatchSource.makeSignalSource(signal: SIGUSR2, queue: .main)
        go.setEventHandler {
            MainActor.assumeIsolated {
                let next = resume
                resume = nil
                next?()
            }
        }
        go.resume()
        sources.append(go)
        // The test starts signalling after this line (a signal before it would end the app).
        mark("probe-ready", environment: environment)
        return true
    }

    /// SIGUSR1 → one sample line, on the probe's own queue (not the main thread: a busy main thread doesn't delay it).
    nonisolated private static func sampleSource(writingTo path: String) -> DispatchSourceSignal {
        signal(SIGUSR1, SIG_IGN)
        let sample = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: DispatchQueue(label: "afm.debug-probe"))
        let handler: @Sendable () -> Void = { append(sampleLine(), to: path) }
        sample.setEventHandler(handler: handler)
        sample.resume()
        return sample
    }

    /// One sample: `epoch \t footprint \t live bytes \t live allocations \t allocated bytes`.
    nonisolated static func sampleLine() -> String {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return String(format: "%.3f\t%llu\t%llu\t%u\t%llu\n", Date().timeIntervalSince1970, footprint(),
                      UInt64(stats.size_in_use), stats.blocks_in_use, UInt64(stats.size_allocated))
    }

    nonisolated static func footprint() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? info.phys_footprint : 0
    }

    nonisolated static func append(_ text: String, to path: String) {
        let data = Data(text.utf8)
        if let handle = FileHandle(forWritingAtPath: path) {
            handle.seekToEndOfFile()
            handle.write(data)
            try? handle.close()
        } else {
            FileManager.default.createFile(atPath: path, contents: data)
        }
    }

    /// `mark:<name>`: a step marker with the time (nothing without FM_DEBUG_MARKS).
    static func mark(_ name: String, environment: [String: String] = ProcessInfo.processInfo.environment) {
        guard let path = environment["FM_DEBUG_MARKS"] else { return }
        append(String(format: "%.3f\t%@\n", Date().timeIntervalSince1970, name), to: path)
    }

    /// `objects:<label>`: the app's live tab objects, as one JSON line (nothing without FM_DEBUG_OBJECTS). Read from
    /// the collections that hold them; nothing is counted between calls.
    static func objects(_ label: String, environment: [String: String] = ProcessInfo.processInfo.environment) {
        guard let path = environment["FM_DEBUG_OBJECTS"] else { return }
        var object: [String: Any] = ["t": Date().timeIntervalSince1970, "label": label]
        let controllers = MainWindowController.live.allObjects
        let panes = controllers.flatMap { [$0.left, $0.right] }
        object["windows"] = controllers.count
        object["tabs"] = panes.map(\.tabs.list.count).reduce(0, +)
        object["closedTabs"] = panes.map(\.tabs.list.closed.count).reduce(0, +)
        object["paneModels"] = panes.count
        object["listingEntries"] = panes.map { $0.model.listing?.entries.count ?? 0 }.reduce(0, +)
        object["rows"] = panes.map(\.model.rows.count).reduce(0, +)
        object["treeFolders"] = panes.map { $0.model.tree?.children.count ?? 0 }.reduce(0, +)
        object["treeEntries"] = panes.map { $0.model.tree?.children.values.map(\.count).reduce(0, +) ?? 0 }.reduce(0, +)
        object["treeRows"] = panes.map(\.model.treeInfo.count).reduce(0, +)
        object["watchers"] = panes.map(\.model.watcherCount).reduce(0, +)
        object["thumbnailPreviews"] = ThumbnailLoader.shared.cachedPreviewCount
        object["thumbnailBytes"] = ThumbnailLoader.shared.cachedPreviewBytes
        object["ribbonPictures"] = RibbonImageLoader.shared.cachedCount
        object["ribbonBytes"] = RibbonImageLoader.shared.cachedBytes
        object["folderCounts"] = FolderCountLoader.shared.cachedCount
        object["icons"] = IconProvider.shared.cachedCount
        object["archiveListings"] = ArchiveSessions.shared.keptCount
        object["archiveEntries"] = panes.compactMap(\.model.archiveListing).map(\.count).reduce(0, +)
        object["archivePasswords"] = ArchiveSessions.shared.passwords.count
        object["archiveTempItems"] = ArchiveTemp.base.map { (try? FileManager.default.contentsOfDirectory(atPath: $0.path).count) ?? 0 } ?? 0
        object["activities"] = controllers.map(\.activities.items.count).reduce(0, +)
        object["fileViews"] = controllers.filter { $0.fileView != nil }.count
        object["sidePanels"] = controllers.filter { $0.sidePanel != nil }.count
        guard var data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return }
        data.append(0x0A)
        append(String(decoding: data, as: UTF8.self), to: path)
    }

    /// `alloc:<MB>` keeps that many megabytes, written (so they are live and resident); `free` lets them go. Only to
    /// check the sampler against a known allocation.
    static func alloc(megabytes: Int) {
        free()
        let bytes = megabytes * 1_048_576
        guard let block = malloc(bytes) else { return }
        memset(block, 0x5A, bytes)
        held = block
    }

    static func free() {
        if let held { Darwin.free(held) }
        held = nil
    }

    /// `password:<text>`: types `text` into the password sheet the window shows, and presses Open (050 FR-082), as
    /// the user would; nothing when no such sheet is up.
    static func typePassword(_ text: String, in window: NSWindow?) {
        guard let window, let sheet = window.attachedSheet,
              let field = sheet.contentView.flatMap({ firstSecureField(in: $0) }) else { return }
        field.stringValue = text
        window.endSheet(sheet, returnCode: .alertFirstButtonReturn)
    }

    private static func firstSecureField(in view: NSView) -> NSSecureTextField? {
        if let field = view as? NSSecureTextField { return field }
        for child in view.subviews { if let found = firstSecureField(in: child) { return found } }
        return nil
    }
}

extension MainWindowController {
    /// 052: the probe's script steps (`runDebugActions` hands over the steps it doesn't know).
    func probeAction(_ parts: [String], target: PaneViewController) -> DebugProbe.Step {
        let argument = parts.count > 2 ? parts[2] : (parts.count > 1 ? parts[1] : "")
        switch parts[0] {
        case "mark":
            DebugProbe.mark(parts.dropFirst().joined(separator: ":"))
            return .next(0.05)
        case "objects":
            DebugProbe.objects(parts.dropFirst().joined(separator: ":"))
            return .next(0.05)
        case "pause":
            DebugProbe.mark("pause:" + parts.dropFirst().joined(separator: ":"))
            return .pause
        case "alloc":
            DebugProbe.alloc(megabytes: Int(argument) ?? 0)
            return .next(0.2)
        case "free":
            DebugProbe.free()
            return .next(0.2)
        case "expandall":
            // 035 ⌥→ on the first folder row.
            if let index = target.model.rows.firstIndex(where: { $0.entry?.kind.isFolderLike == true }) {
                target.model.moveCursor(to: index)
            }
            target.model.expandAllInside()
            return .next(0.6)
        case "openarchive":
            // 050 ⌘↓ on a file.
            if parts.count > 2 { target.model.openArchive(URL(filePath: parts[2])) }
            return .next(0.6)
        case "archivein":
            // A folder inside the archive the pane shows (`archivein:L:a/b/c`; empty: its top).
            if let ref = target.model.archiveRef {
                target.model.open(folder: ArchiveURL.make(ref.with(inner: parts.count > 2 ? parts[2] : "")))
            }
            return .next(0.6)
        case "password":
            DebugProbe.typePassword(parts.dropFirst().joined(separator: ":"), in: window)
            return .next(0.6)
        case "copy":
            // `copy:L:<from>|<into>`: F5's dialog for one item; `confirmcopy` presses its default button.
            let paths = argument.split(separator: "|").map(String.init)
            if paths.count == 2, let window {
                let other = target === left ? right : left
                copier.start(sources: [URL(filePath: paths[0])], into: URL(filePath: paths[1], directoryHint: .isDirectory),
                             panes: CopyCoordinator.Panes(source: target.model, destination: other.model, refocus: {}),
                             window: window)
            }
            return .next(1)
        case "confirmcopy":
            copier.dialog?.confirmForTesting()
            return .next(1)
        default:
            return .unknown
        }
    }
}
#endif
