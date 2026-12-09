import AppKit
import BrowserCore
@preconcurrency import SwiftTerm

/// The window's one shell (012): started lazily, with the session hooks (zsh, bash) from a private
/// folder in the app's run folder (042); the user's dotfiles are sourced, never changed. 016 (Far's model): the shell has
/// no folder of its own. It starts in the active pane's folder, and zsh follows the active pane
/// through the hook's private pipe, invisibly, at its idle prompt. Turns the shell's reports into
/// `ShellFollow` events and the window's callbacks.
@MainActor
final class ShellSession: LocalProcessTerminalViewDelegate {
    // 014: starts with the saved Settings; the window applies later changes.
    let terminal = TerminalPane(settings: TerminalSettingsStore.load(from: UserDefaults.standard))
    private(set) var follow = ShellFollow()
    /// A shell process runs.
    private(set) var isRunning = false
    private var integrationFolder: URL?
    /// 042: the run whose folder takes the hook folder (set by the window).
    var tempRun: AppTempRun?

    /// The active pane's folder: where a new shell starts, and what the placeholder shows.
    var activePaneFolder: (() -> String?)?
    /// The shell moved by itself (`cd` typed): open this folder in the active pane.
    var onMovePane: ((String) -> Void)?
    /// OSC 133 C (or a Return the app sent).
    var onCommandStarted: (() -> Void)?
    /// OSC 133 D after a command, with its status.
    var onCommandEnded: ((Int?) -> Void)?
    var onAlternateScreen: ((Bool) -> Void)?
    /// Started (`true`) or ended.
    var onRunningChange: ((Bool) -> Void)?

    init() {
        terminal.processDelegate = self
        terminal.onReport = { [weak self] code, text in self?.report(code: code, text: text) }
        terminal.onAlternateScreen = { [weak self] on in
            self?.fullScreenChanged(on)
            self?.onAlternateScreen?(on)
        }
    }

    // MARK: - State

    /// A command runs (between OSC 133 C and D), or a full-screen program has the screen.
    var isCommandRunning: Bool { isRunning && (follow.commandRunning || terminal.isAlternateScreen) }
    /// The shell waits at its prompt with no full-screen program: ⌃O may come back to the panes.
    var isIdleAtPrompt: Bool { isRunning && follow.atPrompt && !terminal.isAlternateScreen }
    var lineHasText: Bool { isRunning && follow.lineHasText }

    // MARK: - Start and stop

    /// Starts the shell if none runs. Returns whether one runs now.
    @discardableResult
    func startIfNeeded() -> Bool {
        if isRunning { return true }
        let environment = ProcessInfo.processInfo.environment
        let shell = ShellLaunch.shellPath(environment: environment)
        // 016 FR-006: the active pane's folder; one that is gone falls back (015 FR-011).
        let home = FileManager.default.homeDirectoryForCurrentUser
        let paneFolder = activePaneFolder?()
        let folder = Self.path(SessionFolders.shellStart(folder: paneFolder, home: home))
        // Without the hooks the shell still runs; it just doesn't report its folder.
        integrationFolder = ShellKind(path: shell).hasHooks ? installHooks() : nil
        let plan = ShellLaunch.plan(shell: shell, integrationFolder: integrationFolder, environment: environment)
        follow = ShellFollow()
        _ = follow.paneFolder(paneFolder ?? folder)
        terminal.clearPlaceholder()
        terminal.setAccessibilityValue(nil)
        isRunning = true
        terminal.startProcess(executable: plan.executable, args: plan.args, environment: plan.environment,
                              execName: plan.execName, currentDirectory: folder)
        announce(CommandLineText.shellStarted)
        onRunningChange?(true)
        return true
    }

    /// Ends the shell (Restart Shell, quit): hangup and terminate, then the folder is removed.
    func stop() {
        guard isRunning else { return removeIntegration() }
        terminal.terminate()
        ended()
    }

    private func ended() {
        guard isRunning else { return }
        isRunning = false
        follow.shellEnded()
        removeIntegration()
        terminal.feed(text: "\r\n\u{1B}[2m" + CommandLineText.shellEnded + "\u{1B}[0m\r\n")
        showPlaceholder()
        onRunningChange?(false)
    }

    private func installHooks() -> URL? {
        guard let folder = try? tempRun?.folder() else { return nil }
        return try? ShellIntegration.install(in: URL(filePath: folder, directoryHint: .isDirectory))
    }

    private func removeIntegration() {
        if let integrationFolder { ShellIntegration.remove(integrationFolder) }
        integrationFolder = nil
    }

    /// Far's dim `$p>` while no shell runs: the active pane's folder, shortened to the terminal's
    /// width (016 FR-008). VoiceOver gets the whole folder.
    func showPlaceholder() {
        guard !isRunning else { return }
        let home = Self.path(FileManager.default.homeDirectoryForCurrentUser)
        let folder = activePaneFolder?()
        let width = terminal.columns - 1
        terminal.showPlaceholder(CommandLineText.placeholderPrompt(folder: folder, home: home, width: width),
                                 accessibility: CommandLineText.placeholderPrompt(folder: folder, home: home))
    }

    static func path(_ url: URL) -> String {
        var path = url.path(percentEncoded: false)
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return path
    }

    // MARK: - Input from the panes

    /// Sends bytes to the shell, starting it first.
    /// Tests only: takes what would go to the shell, so no test starts the developer's own shell.
    var sendOverride: (([UInt8]) -> Void)?

    func send(_ bytes: [UInt8]) {
        if let sendOverride { return sendOverride(bytes) }
        guard startIfNeeded() else { return }
        terminal.send(bytes)
    }

    /// Typed characters or an insertion: the line now holds text.
    func type(_ text: String) {
        send(Array(text.utf8))
        follow.forwardedText()
    }

    func sendEditing(_ bytes: [UInt8], marksText: Bool) {
        send(bytes)
        if marksText { follow.forwardedText() }
    }

    /// Return from the panes: run the line.
    func run() {
        send([0x0D])
        follow.commandStarted()
        onCommandStarted?()
    }

    func clearLine() {
        send(CommandLineAction.clearBytes)
        follow.lineCleared()
    }

    func interrupt() {
        guard isRunning else { return }
        terminal.send(CommandLineAction.interruptBytes)
        follow.lineCleared()
    }

    /// The user typed into the terminal itself (they may be in the shell's history search): the
    /// follow waits for the next prompt.
    func typedIntoTerminal(isReturn: Bool) {
        follow.typedIntoTerminal()
        // bash has no preexec: a Return at the prompt is the start of a command.
        if isReturn, follow.atPrompt { follow.commandStarted() }
    }

    // MARK: - Follow (016)

    /// The active pane shows `folder` (it moved, or became active).
    func paneFolder(_ folder: String) {
        if isRunning {
            perform(follow.paneFolder(folder))
        } else {
            showPlaceholder()
        }
    }

    /// A full-screen program took or left the screen (nothing is sent while it has it).
    func fullScreenChanged(_ on: Bool) {
        guard isRunning else { return }
        perform(follow.fullScreen(on))
    }

    private func perform(_ output: ShellFollow.Output?) {
        switch output {
        case .sendFollow(let folder):
            guard let integrationFolder, let request = ShellIntegration.followRequest(folder: folder),
                  FollowChannel.send(request, to: integrationFolder.appending(path: ShellIntegration.followPipeName))
            else { return follow.sendFailed() }
        case .movePane(let folder):
            onMovePane?(folder)
        case nil:
            break
        }
    }

    private func report(code: Int, text: String) {
        guard isRunning else { return }
        switch code {
        case 7:
            if let path = OSC7.path(fromPayload: text) { perform(follow.folderReported(path)) }
        case 133:
            switch PromptMark(payload: text) {
            case .promptStart:
                perform(follow.prompt())
            case .commandStart:
                let wasRunning = follow.commandRunning
                follow.commandStarted()
                if !wasRunning { onCommandStarted?() }
            case .commandEnd(let status):
                guard follow.commandRunning else { return }
                follow.commandEnded()
                onCommandEnded?(status)
            case nil:
                break
            }
        case ShellIntegration.followCapabilityCode:
            if FollowCapability.isSupported(payload: text) { perform(follow.followSupported()) }
        default:
            break
        }
    }

    private func announce(_ text: String) {
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [
            .announcement: text,
            .priority: NSAccessibilityPriorityLevel.medium.rawValue,
        ])
    }

    // MARK: - LocalProcessTerminalViewDelegate

    /// The placeholder is fitted to the new width.
    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {
        showPlaceholder()
    }
    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {}
    /// The folder comes from the OSC 7 observer (`report`), in order with the prompt marks.
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

    func processTerminated(source: TerminalView, exitCode: Int32?) {
        ended()
    }

    func processFailedToStart(source: TerminalView, error: LocalProcessError) {
        ended()
    }
}
