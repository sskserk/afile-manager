import AppKit
import BrowserCore
import UniformTypeIdentifiers

/// The system actions behind the context menus and their menu-bar twins (002 research R3–R6).
/// None of them changes anything on disk; failures come back as short messages (FR-020).
@MainActor
enum ItemActions {
    typealias Report = @MainActor (String) -> Void

    // MARK: Open, Open with

    static func open(_ url: URL, report: @escaping Report) {
        let name = url.lastPathComponent
        NSWorkspace.shared.open(url, configuration: NSWorkspace.OpenConfiguration()) { _, error in
            guard error != nil else { return }
            Task { @MainActor in
                if NSWorkspace.shared.urlForApplication(toOpen: url) == nil {
                    report(L10n.tr("actions.noApp", name))
                } else {
                    report(L10n.tr("actions.couldNotOpen", name))
                }
            }
        }
    }

    /// Apps that can open `url`, the default first (FR-009).
    static func openWithApps(for url: URL) -> [(url: URL, isDefault: Bool)] {
        let workspace = NSWorkspace.shared
        return MenuTargets.openWithOrder(apps: workspace.urlsForApplications(toOpen: url),
                                         defaultApp: workspace.urlForApplication(toOpen: url))
    }

    static func appName(_ app: URL) -> String {
        let name = FileManager.default.displayName(atPath: app.path)
        return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
    }

    /// Opens `urls` (one, or the selection, 006) in `app`.
    static func open(_ urls: [URL], with app: URL, report: @escaping Report) {
        guard let first = urls.first else { return }
        let appName = appName(app)
        let message = urls.count == 1 ? L10n.tr("actions.appCouldNotOpenOne", appName, first.lastPathComponent)
            : L10n.plural("actions.appCouldNotOpenMany", urls.count, appName)
        NSWorkspace.shared.open(urls, withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration()) { _, error in
            guard error != nil else { return }
            Task { @MainActor in report(message) }
        }
    }

    /// "Other…": pick any app, then open `urls` in it.
    static func chooseAppAndOpen(_ urls: [URL], window: NSWindow?, report: @escaping Report) {
        guard let url = urls.first else { return }
        let panel = NSOpenPanel()
        panel.title = urls.count == 1 ? L10n.tr("actions.chooseAppOne", url.lastPathComponent) : L10n.plural("actions.chooseAppMany", urls.count)
        panel.prompt = L10n.tr("common.open")
        panel.directoryURL = URL(filePath: "/Applications", directoryHint: .isDirectory)
        panel.allowedContentTypes = [.application]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        let done: (NSApplication.ModalResponse) -> Void = { response in
            // 015 FR-014: the panel's own keys (last folder, size) never stay in our defaults. The
            // panel may save after calling back, so once more on the next turn.
            AppKitLeftovers.clean()
            DispatchQueue.main.async { MainActor.assumeIsolated { AppKitLeftovers.clean() } }
            guard response == .OK, let app = panel.url else { return }
            open(urls, with: app, report: report)
        }
        if let window { panel.beginSheetModal(for: window, completionHandler: done) } else { done(panel.runModal()) }
    }

    // MARK: Finder, Terminal

    static func showInFinder(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    /// Finder's Get Info window, through `osascript` (research R5). The path is an argument,
    /// never part of the command text.
    static func getInfo(_ url: URL, report: @escaping Report) {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/osascript")
        process.arguments = [
            "-e", "on run argv",
            "-e", "tell application \"Finder\"",
            "-e", "activate",
            "-e", "open information window of (POSIX file (item 1 of argv) as alias)",
            "-e", "end tell",
            "-e", "end run",
            url.path,
        ]
        let errors = Pipe()
        process.standardError = errors
        process.standardOutput = FileHandle.nullDevice
        let name = url.lastPathComponent
        process.terminationHandler = { finished in
            let status = finished.terminationStatus
            let text = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            guard status != 0 else { return }
            Task { @MainActor in
                if text.contains("-1743") {
                    report(L10n.tr("actions.automation"))
                } else {
                    report(L10n.tr("actions.infoFailed", name))
                }
            }
        }
        do {
            try process.run()
        } catch {
            report(L10n.tr("actions.infoFailed", name))
        }
    }

    static func openTerminal(in folder: URL, report: @escaping Report) {
        guard let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else {
            return report(L10n.tr("actions.noTerminal"))
        }
        let name = MenuTargets.folderName(of: folder)
        NSWorkspace.shared.open([folder], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration()) { _, error in
            guard error != nil else { return }
            Task { @MainActor in report(L10n.tr("actions.terminalFailed", name)) }
        }
    }

    // MARK: Clipboard

    static func copy(_ text: String) {
        let board = Clipboard.board
        board.clearContents()
        board.setString(text, forType: .string)
    }
}

/// The pasteboard the app's Copy commands write and its Paste commands read: the general one. Tests put a private
/// pasteboard here so they never touch the user's clipboard (030 follow-up, full SFTP coverage).
@MainActor
enum Clipboard {
    static var board: NSPasteboard = .general
}

/// Keys AppKit's standard panels write into the app's own defaults domain on their own
/// (`NSOSPLastRootDirectory`, `NSNavPanelExpandedSizeForOpenMode`, …): removed (015 FR-014).
@MainActor
enum AppKitLeftovers {
    static func clean() {
        guard let domain = Bundle.main.bundleIdentifier,
              let keys = UserDefaults.standard.persistentDomain(forName: domain)?.keys else { return }
        DefaultsLeftovers.clean(UserDefaults.standard, domainKeys: keys)
    }
}
