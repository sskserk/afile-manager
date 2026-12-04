import Foundation
import Testing
@testable import BrowserCore
@testable import SSHTestSupport

// 030 follow-up (full SFTP test coverage, matrix row 61): Open SSH Terminal Here's command line (031) run over a real
// connection's master. The window itself is a terminal window on screen, so the app-level test stops at its menu
// item; here the same `ssh` invocation the window starts runs without a terminal, its input piped.

@Suite("SFTP real server: SSH terminal") @MainActor
struct SFTPServerTerminalTests {
    @Test func terminalCommandRunsInTheFolderOverTheMaster() async throws {
        let server = try await LocalSSHServer.sharedOrSkip()
        let folder = try server.makeFolder("it's a folder")
        let rig = try SessionRig(server: server)
        defer { rig.close() }
        try await rig.connected()
        let mastersBefore = rig.liveProcesses.count
        let invocation = SSHCommandLine.terminal(paths: rig.paths, host: server.host, folder: folder,
                                                 base: LocalSSHServer.clientEnvironment(home: rig.home))
        // A client of the master only: no config, no TCP connection of its own if the master is gone.
        #expect(invocation.arguments.contains("ControlMaster=no"))
        #expect(invocation.arguments.contains("ProxyCommand=/usr/bin/false"))
        #expect(invocation.arguments.contains("-t"))
        let output = await LocalSSHServer.offTheMainActor {
            try? LocalSSHServer.runTool(invocation.executable, invocation.arguments, stdin: "pwd\nexit\n",
                                        environment: invocation.environment)
        }
        let result = try #require(output)
        // The shell started in the folder (its name quoted for the shell: a space and an apostrophe).
        #expect(result.stdout.contains(folder), "stdout: \(result.stdout)\nstderr: \(result.stderr)")
        // It went over the master: no new master, the master still up.
        #expect(rig.session.state.isConnected)
        #expect(rig.liveProcesses.count == mastersBefore)
    }
}
