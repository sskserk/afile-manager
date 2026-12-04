import AppKit
import BrowserCore
@preconcurrency import SwiftTerm

/// 031 (⌥⌘T, research R9): a shell on the server in its own window. `/usr/bin/ssh -t` runs over the connection's
/// master (no second sign-in); the remote command that opens the shell in the folder is an argument, nothing is
/// typed (Constitution III). The window holds the connection while it is open and never touches the local shell.
@MainActor
final class SSHTerminalWindow: NSObject, NSWindowDelegate, LocalProcessTerminalViewDelegate {
    static let limit = 5
    /// The open windows (the limit, and closing them at quit).
    private(set) static var open: [SSHTerminalWindow] = []

    let window: NSWindow
    private let terminal = TerminalPane(settings: TerminalSettingsStore.load(from: UserDefaults.standard))
    private let session: SFTPSession
    private let hold = UserToken()
    private let title: String
    private var ended = false

    private init(session: SFTPSession, title: String, folder: String) {
        self.session = session
        self.title = title
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 460),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        super.init()
        window.title = title
        window.subtitle = folder
        window.isRestorable = false
        window.tabbingMode = .disallowed
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentView = terminal
        terminal.processDelegate = self
        terminal.setAccessibilityLabel(L10n.tr("sftp.term.ax.tab", title))
        session.retain(hold)
        let invocation = SSHCommandLine.terminal(paths: session.paths, host: session.connection.host, folder: folder,
                                                 base: ProcessInfo.processInfo.environment)
        terminal.startProcess(executable: invocation.executable, args: invocation.arguments,
                              environment: invocation.environment.map { "\($0.key)=\($0.value)" },
                              execName: nil, currentDirectory: NSHomeDirectory())
    }

    /// Opens a window on `folder` of `session`'s server, or says why not (the limit) through `refuse`.
    static func open(session: SFTPSession, title: String, folder: String, refuse: (String) -> Void) {
        guard open.count < limit else { return refuse(L10n.tr("sftp.term.limit")) }
        let terminal = SSHTerminalWindow(session: session, title: title, folder: folder)
        open.append(terminal)
        terminal.window.center()
        terminal.window.makeKeyAndOrderFront(nil)
        terminal.window.makeFirstResponder(terminal.terminal)
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [
            .announcement: L10n.tr("sftp.term.ax.opened", title), .priority: NSAccessibilityPriorityLevel.medium.rawValue,
        ])
    }

    /// Quit: every session ends.
    static func closeAll() {
        for terminal in open { terminal.window.close() }
    }

    // MARK: Window

    func windowWillClose(_ notification: Notification) {
        if !ended { terminal.terminate() }
        ended = true
        session.release(hold)
        Self.open.removeAll { $0 === self }
    }

    // MARK: LocalProcessTerminalViewDelegate

    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}
    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

    func processTerminated(source: TerminalView, exitCode: Int32?) {
        sessionEnded()
    }

    func processFailedToStart(source: TerminalView, error: LocalProcessError) {
        sessionEnded()
    }

    /// The window stays (its text can still be read and copied) and says the session ended.
    private func sessionEnded() {
        guard !ended else { return }
        ended = true
        window.title = title + " — " + L10n.tr("sftp.term.ended")
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [
            .announcement: L10n.tr("sftp.term.ax.closed", title), .priority: NSAccessibilityPriorityLevel.medium.rawValue,
        ])
    }
}
