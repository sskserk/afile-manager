import Foundation
import Testing
@testable import BrowserCore
@testable import SSHTestSupport

// 030 T129: the live process runner delivers every exit, even with many processes at once (found against a real
// server: the end of a pipe was lost under load and a connect or listing never finished).

@Suite("Live process runner") @MainActor
struct ProcessRunnerTests {
    @Test func everyExitArrivesWithManyProcessesAtOnce() async throws {
        let runner = LiveProcessRunner()
        let count = 60
        let finished: [ProcessExit]? = await within(30) {
            await withCheckedContinuation { (continuation: CheckedContinuation<[ProcessExit], Never>) in
                var exits: [ProcessExit] = []
                for index in 0..<count {
                    _ = runner.start(SSHInvocation(executable: "/bin/sh", arguments: ["-c", "echo out\(index); echo err >&2; exit \(index % 3)"],
                                                   environment: [:]),
                                     stdin: nil, onStdoutLine: { _ in },
                                     onExit: { exit in
                                         exits.append(exit)
                                         if exits.count == count { continuation.resume(returning: exits) }
                                     })
                }
            }
        }
        #expect(finished?.count == count)
        #expect(finished?.allSatisfy { $0.stderr == "err\n" } == true)
    }

    @Test func linesInOrderThenExitWithStdin() async throws {
        let runner = LiveProcessRunner()
        var lines: [String] = []
        let exit: ProcessExit? = await within(10) {
            await withCheckedContinuation { continuation in
                _ = runner.start(SSHInvocation(executable: "/bin/cat", arguments: [], environment: [:]),
                                 stdin: Data("a\nb\r\nc".utf8), onStdoutLine: { lines.append($0) },
                                 onExit: { continuation.resume(returning: $0) })
            }
        }
        #expect(exit?.status == 0)
        #expect(lines == ["a", "b", "c"])
    }

    @Test func missingProgramEndsWith127() async throws {
        let runner = LiveProcessRunner()
        let exit: ProcessExit? = await within(10) {
            await withCheckedContinuation { continuation in
                _ = runner.start(SSHInvocation(executable: "/nonexistent/ssh", arguments: [], environment: [:]),
                                 stdin: nil, onStdoutLine: { _ in }, onExit: { continuation.resume(returning: $0) })
            }
        }
        #expect(exit?.status == 127)
    }
}
