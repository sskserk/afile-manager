import AppKit
import BrowserCore

/// Entry point: a plain AppKit application built in code (no storyboard, no nib).
@main
@MainActor
enum FileManagerMain {
    static func main() {
        // 030: `ssh`'s askpass helper mode answers and exits before any AppKit object exists.
        AskPassMode.runIfRequested()
        // 030: a child (`sftp`) may end before reading all of its script; its closed pipe must not end the app.
        signal(SIGPIPE, SIG_IGN)
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) {
            app.run()
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var windowController: MainWindowController?
    /// 014: the Settings window while it is open (released when it closes).
    private var settingsController: SettingsWindowController?
    /// 015: writes the session file, coalesced; created at launch.
    private var saver: SessionSaver?
    /// 017: the favourites, loaded at launch (seeded once, saved at once on every change).
    private var favorites: FavoritesBook?
    /// 030: the saved connections and the ones in use; every connection ends at quit.
    private var connections: ConnectionManager?
    /// 042: this run's temporary folder (`<tmp>/afm/<run>`), made on first use, removed at quit.
    private let run = AppTempRun()
    /// 015 extension: the Settings pane to open on (saved with the session).
    private var settingsPane: SettingsPane = .general
    /// 026: Settings › General › Language's Relaunch Now asked to open the app again after quitting.
    private var relaunchRequested = false

    /// 026: the language choice in effect for this run (macOS reads `AppleLanguages` at launch only), so
    /// Settings can tell whether a relaunch is needed. Read once, before anything can change it.
    static let languageAtLaunch: String? = LanguageSettings.chosen(
        appDomain: UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier ?? FileSessionStore.fallbackBundleID))

    func applicationWillFinishLaunching(_ notification: Notification) {
        // 015 restores the session from its own file; AppKit's window restoration stays off.
        // `register` keeps this in memory only; it writes nothing to disk.
        UserDefaults.standard.register(defaults: ["NSQuitAlwaysKeepsWindows": false])
        _ = Self.languageAtLaunch
        // 043: the app colour theme (and the appearance it forces) before any window is made.
        Theme.apply(force: true)
        // 045: caches are emptied when macOS runs low on memory.
        MemoryRelief.start()
        NSApp.mainMenu = MainMenu.make()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // 015: keys AppKit's open panel left in our defaults domain (research R9).
        AppKitLeftovers.clean()
        // 042: run folders a crashed run left behind (012 hooks, 030 sockets and copies), once the window is up;
        // only the app's own `afm` folder is looked at. Nothing connects and no shell starts at launch.
        DispatchQueue.main.async { MainActor.assumeIsolated { ConnectionManager.cleanUpStaleRuns() } }
        let saver = makeSaver()
        self.saver = saver
        let home = FileManager.default.homeDirectoryForCurrentUser
        let session = saver.load(home: home)
        // 017: favourites have their own file beside the session's; restore-off doesn't affect them.
        let favorites = FavoritesBook.load(
            store: FileSessionStore(folder: stateFolder, fileName: FavoritesBook.fileName), home: home)
        self.favorites = favorites
        FavoriteMenus.goMenuFiller.book = favorites
        // 030: the connections file beside the session's; restore-off doesn't affect it.
        let connections = ConnectionManager(book: ConnectionsBook.load(folder: stateFolder), secrets: KeychainSecretStore(),
                                            run: run)
        self.connections = connections
        let controller = MainWindowController(session: session, saver: saver, favorites: favorites,
                                              connections: connections)
        settingsPane = session?.settingsPane ?? .general
        saver.snapshot = { [weak self, weak controller] in
            guard var state = controller?.sessionSnapshot() else { return nil }
            state.settingsPane = self?.settingsPane ?? .general
            return state
        }
        windowController = controller
        #if DEBUG
        // 017: the app's own appearance for one run (screenshots), never the system's.
        switch ProcessInfo.processInfo.environment["FM_DEBUG_APPEARANCE"] {
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        default: break
        }
        // Debug builds only (specs/014 and 015 quickstarts): verification opens Settings, and may drive
        // it, or runs session steps, for window screenshots with no keystrokes, no clicks and no
        // activation: the windows stay behind the user's windows and the app never asks to become active.
        let environment = ProcessInfo.processInfo.environment
        if environment["FM_DEBUG_BACKGROUND"] == "1" {
            controller.window?.orderBack(nil)
            controller.restoreFocus()
            if let script = environment["FM_DEBUG_ACTIONS"] {
                DebugProbe.install(environment: environment)
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                    MainActor.assumeIsolated { controller.runDebugActions(script) }
                }
            }
            return
        }
        if environment["FM_DEBUG_SHOW_SETTINGS"] == "1" {
            controller.window?.orderBack(nil)
            let settings = SettingsWindowController(saver: saver, favorites: favorites, pane: settingsPane)
            settings.onPaneChange = { [weak self] pane in self?.settingsPaneChanged(pane) }
            settingsController = settings
            settings.window?.orderBack(nil)
            if let script = environment["FM_DEBUG_SETTINGS"] {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                    MainActor.assumeIsolated { settings.terminalPane?.debugApply(script) }
                }
            }
            return
        }
        #endif
        controller.showWindow(nil)
        NSApp.activate()
    }

    /// FileManager › Settings… (⌘,): opens the Settings window, or brings it to the front (014).
    @objc func showSettings(_ sender: Any?) {
        if settingsController == nil, let saver, let favorites {
            let controller = SettingsWindowController(saver: saver, favorites: favorites, pane: settingsPane)
            controller.onPaneChange = { [weak self] pane in self?.settingsPaneChanged(pane) }
            // Released after the close has finished, with its preview terminal.
            controller.onClose = { [weak self] in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.settingsController = nil } }
            }
            settingsController = controller
        }
        settingsController?.showWindow(sender)
    }

    /// 015 extension: the Settings pane the user picked; one coalesced save.
    private func settingsPaneChanged(_ pane: SettingsPane) {
        guard pane != settingsPane else { return }
        settingsPane = pane
        saver?.changed()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    /// Unsaved edits are asked about first (010 FR-005); then a running copy is cancelled, so no
    /// half-written file is left behind (003 FR-047).
    /// Then a command still running in the terminal is asked about (012).
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // 049 FR-031: running work is asked about too (once; not again after Stop and Close).
        guard let controller = windowController,
              controller.hasUnsavedEdits || controller.shell.isCommandRunning
                || (!controller.activities.isEmpty && !controller.workStopConfirmed) else {
            return stopCopies()
        }
        controller.confirmBeforeClosing { [weak self] proceed in
            guard proceed, let self else { return self?.cancelQuit() ?? NSApp.reply(toApplicationShouldTerminate: false) }
            controller.confirmStopShell { proceed in
                guard proceed else { return self.cancelQuit() }
                controller.confirmStopWork(quitting: true) { proceed in
                    guard proceed else { return self.cancelQuit() }
                    if self.stopCopies() == .terminateNow { NSApp.reply(toApplicationShouldTerminate: true) }
                }
            }
        }
        return .terminateLater
    }

    /// The user kept the app open after all: a requested relaunch is dropped with the quit.
    private func cancelQuit() {
        relaunchRequested = false
        NSApp.reply(toApplicationShouldTerminate: false)
    }

    /// 026: quit the usual way (015's session is saved; unsaved edits, a running command and copies
    /// are asked about first), then open the app again. Nothing reopens when the quit is cancelled.
    func relaunch() {
        relaunchRequested = true
        NSApp.terminate(nil)
    }

    /// Opens the app again once this process has ended: a detached `/bin/sh` waits for our pid to go,
    /// then asks LaunchServices to open the bundle. It does nothing else and ends with the open.
    private func startRelauncher() {
        // `swift run` has no app bundle to open.
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        let task = Process()
        task.executableURL = URL(filePath: "/bin/sh")
        task.arguments = ["-c", "while /bin/kill -0 \"$1\" 2>/dev/null; do /bin/sleep 0.2; done; /usr/bin/open \"$2\"",
                          "relaunch", String(ProcessInfo.processInfo.processIdentifier), Bundle.main.bundlePath]
        try? task.run()
    }

    /// The session is written (015), then the shell ends with the app and its hook folder is
    /// removed (012).
    /// 045 FR-004: hidden, the app keeps only what its views hold.
    func applicationDidHide(_ notification: Notification) {
        MemoryRelief.emptyCaches()
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Quitting: sudden termination is not re-enabled now, so the shell's cleanup below still runs.
        saver?.onPendingChange = nil
        saver?.flush()
        // 029: a running search is cancelled.
        windowController?.cancelFind()
        windowController?.shell.stop()
        // 030: every connection ends and the run folder (with temporary copies) is removed.
        connections?.closeAll()
        // 042: the run folder goes last, with anything still in it.
        run.remove()
        if relaunchRequested { startRelauncher() }
    }

    /// The session file in Application Support, saving only while Settings › General allows it
    /// (015). A pending write keeps macOS from ending the app suddenly (research R8).
    /// The app's Application Support folder: `session.json` (015) and `favorites.json` (017).
    private var stateFolder: URL {
        var folder = FileSessionStore.defaultFolder(
            applicationSupport: URL.applicationSupportDirectory, bundleID: Bundle.main.bundleIdentifier)
        #if DEBUG
        // Debug builds only: verification keeps the user's real session and favourites untouched.
        if let debugFolder = ProcessInfo.processInfo.environment["FM_DEBUG_SESSION_DIR"], debugFolder.hasPrefix("/") {
            folder = URL(filePath: debugFolder, directoryHint: .isDirectory)
        }
        #endif
        return folder
    }

    private func makeSaver() -> SessionSaver {
        let store = FileSessionStore(folder: stateFolder)
        let enabled = GeneralSettingsStore.restoreSession(in: UserDefaults.standard)
        // Off means nothing on disk, even a file left from before the switch (SC-005).
        if !enabled { store.remove() }
        let saver = SessionSaver(store: store, enabled: enabled)
        saver.onPendingChange = { pending in
            if pending {
                ProcessInfo.processInfo.disableSuddenTermination()
            } else {
                ProcessInfo.processInfo.enableSuddenTermination()
            }
        }
        return saver
    }

    /// Cancels a running copy (or 022 delete) before quitting; `.terminateLater` replies once it has
    /// stopped.
    private func stopCopies() -> NSApplication.TerminateReply {
        guard let controller = windowController else { return .terminateNow }
        if controller.deleter.isBusy {
            let stopped = controller.deleter.stopForQuit { NSApp.reply(toApplicationShouldTerminate: true) }
            if !stopped { return .terminateLater }
        }
        guard controller.copier.isBusy else { return .terminateNow }
        let stopped = controller.copier.stopForQuit { NSApp.reply(toApplicationShouldTerminate: true) }
        return stopped ? .terminateNow : .terminateLater
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
        true
    }

    func applicationShouldSaveApplicationState(_ app: NSApplication) -> Bool {
        false
    }

    func applicationShouldRestoreApplicationState(_ app: NSApplication) -> Bool {
        false
    }
}
