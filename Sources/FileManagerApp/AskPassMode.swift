import Foundation
import BrowserCore

/// 030 (research R7): when `ssh` runs this executable as its `SSH_ASKPASS`, the app answers one question
/// over its private socket and exits. Checked first in `main`, before `NSApplication` exists, so there is
/// no Dock icon, no window and no LaunchServices registration.
enum AskPassMode {
    /// Runs the helper and exits when this process is `ssh`'s askpass; returns otherwise.
    static func runIfRequested() {
        let environment = ProcessInfo.processInfo.environment
        let arguments = Array(CommandLine.arguments.dropFirst())
        guard AskPassClient.isHelperMode(environment: environment, arguments: arguments) else { return }
        exit(AskPassClient.run(environment: environment, arguments: arguments))
    }
}
