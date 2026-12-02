import Foundation

/// Keeps the terminal's shell in the active pane's folder, Far's way (016, data-model.md ShellFollow;
/// 012's logic, back after 015 removed it).
///
/// - The shell follows the pane only after its hook announced the follow (OSC 7701), while it is idle
///   at its prompt, with no full-screen program, nothing typed into the terminal directly since that
///   prompt, and no other request in flight.
/// - The pane follows a folder the shell reports that the app did not ask for (a `cd` the user ran).
///   A new shell's first report is only noted: the shell is sent back to the pane instead.
/// - The newest change wins; a folder the shell could not enter is not asked for again until the
///   pane moves.
public struct ShellFollow: Sendable {
    /// What the window should do after an event.
    public enum Output: Sendable, Equatable {
        /// Ask the shell (through its hook's channel) to change to this folder.
        case sendFollow(String)
        /// Open this folder in the active pane.
        case movePane(String)
    }

    /// The folder the shell last reported (OSC 7); nil until a new shell's first report.
    public private(set) var shellFolder: String?
    /// The active pane's folder: where the shell should be.
    public private(set) var wanted: String?
    /// The folder asked for and not yet answered (at most one).
    public private(set) var inFlight: String?
    /// A folder the shell could not enter; not asked for again until the pane moves.
    public private(set) var failed: String?
    public private(set) var atPrompt = false
    /// Whether a command started (from a mark, or a Return) and has not ended.
    public private(set) var commandRunning = false
    /// A full-screen program has the alternate screen.
    public private(set) var fullScreen = false
    /// A key was typed into the terminal itself since the last prompt (the shell may be in a history
    /// search or a completion menu, where a redraw would disturb the user).
    public private(set) var typedInTerminal = false
    /// Something was typed into the line from the panes since the last prompt.
    public private(set) var lineHasText = false
    /// The shell announced its follow handler (zsh hook, OSC 7701); until then it never follows.
    public private(set) var canFollow = false
    private let same: @Sendable (String, String) -> Bool

    public init(same: @escaping @Sendable (String, String) -> Bool = ShellFollow.sameFolder) {
        self.same = same
    }

    /// Two paths name the same folder (symlinks resolved: `/tmp` and `/private/tmp`).
    public static func sameFolder(_ a: String, _ b: String) -> Bool {
        if a == b { return true }
        let resolvedA = URL(filePath: a).resolvingSymlinksInPath().path(percentEncoded: false).trimmingTrailingSlash
        let resolvedB = URL(filePath: b).resolvingSymlinksInPath().path(percentEncoded: false).trimmingTrailingSlash
        return resolvedA == resolvedB
    }

    private func equal(_ a: String?, _ b: String?) -> Bool {
        guard let a, let b else { return a == nil && b == nil }
        return same(a, b)
    }

    // MARK: Events

    /// The active pane shows `folder` (it moved, or the other pane became active).
    public mutating func paneFolder(_ folder: String) -> Output? {
        wanted = folder
        if !equal(failed, folder) { failed = nil }
        return trySend()
    }

    /// OSC 133 A: a new prompt; the shell is idle.
    public mutating func prompt() -> Output? {
        atPrompt = true
        commandRunning = false
        typedInTerminal = false
        lineHasText = false
        return trySend()
    }

    /// OSC 133 C, or Return sent to the shell: a command (maybe) starts.
    public mutating func commandStarted() {
        atPrompt = false
        commandRunning = true
        lineHasText = false
    }

    /// OSC 133 D: the command ended (the prompt follows).
    public mutating func commandEnded() {
        commandRunning = false
    }

    /// A full-screen program took (`true`) or left the screen. Nothing is sent while it has it.
    public mutating func fullScreen(_ on: Bool) -> Output? {
        fullScreen = on
        return on ? nil : trySend()
    }

    /// OSC 7701 `follow=1`: the shell's follow handler is in place.
    public mutating func followSupported() -> Output? {
        canFollow = true
        return trySend()
    }

    /// The channel could not take the request (no reader: the shell was replaced). Nothing more is
    /// sent until the hook announces the follow again.
    public mutating func sendFailed() {
        inFlight = nil
        canFollow = false
    }

    /// The user typed into the terminal itself.
    public mutating func typedIntoTerminal() {
        typedInTerminal = true
    }

    /// Characters were forwarded to the shell's line from the panes.
    public mutating func forwardedText() {
        lineHasText = true
    }

    /// The line was cleared from the panes (Esc, ⌃Y, ⌃C).
    public mutating func lineCleared() {
        lineHasText = false
    }

    /// The shell ended. The next one starts in the pane's folder, and its first report is noted.
    public mutating func shellEnded() {
        canFollow = false
        shellFolder = nil
        atPrompt = false
        inFlight = nil
        failed = nil
        fullScreen = false
        typedInTerminal = false
        lineHasText = false
        commandRunning = false
    }

    /// OSC 7: the shell is in `folder`.
    public mutating func folderReported(_ folder: String) -> Output? {
        if let target = inFlight {
            // The answer to the request: the newest wanted folder may go next.
            inFlight = nil
            shellFolder = folder
            if !same(folder, target) { failed = target }
            return trySend()
        }
        guard let previous = shellFolder else {
            // A new shell's start folder (or wherever the user's dotfiles went): noted only. The pane
            // is the master (Far), so the shell is sent back to it once it can follow.
            shellFolder = folder
            return trySend()
        }
        guard !same(previous, folder) else { return nil }
        shellFolder = folder
        // The shell moved by itself: the newest change wins, so the pane follows it.
        guard !equal(wanted, folder) else { return nil }
        wanted = folder
        failed = nil
        return .movePane(folder)
    }

    private mutating func trySend() -> Output? {
        guard canFollow, atPrompt, !fullScreen, !typedInTerminal, inFlight == nil, let wanted,
              !equal(wanted, shellFolder), !equal(wanted, failed),
              ShellIntegration.followRequest(folder: wanted) != nil else { return nil }
        inFlight = wanted
        return .sendFollow(wanted)
    }
}
