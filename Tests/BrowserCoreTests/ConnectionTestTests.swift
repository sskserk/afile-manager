import Foundation
import Testing
@testable import BrowserCore

/// 030 T071: Test connection with the fake process runner (no process, no network): it signs in the same way as
/// a connect, reports inline, and always ends its master.
@MainActor
@Suite(.serialized) struct ConnectionTestTests {
    static let paths = try! SessionPaths(runFolder: "/tmp/afm-test0001", tag: "TTTTTT", askPassSocket: "/tmp/afm-test0001/a-T")

    func settle() async { for _ in 0..<30 { await Task.yield() } }

    func make(_ runner: FakeRunner, _ watcher: FakeWatcher) -> ConnectionTest {
        let connection = Connection(name: "prod", host: "prod.example.com", user: "deploy",
                                    auth: .password(storage: .ask))
        let session = SFTPSession(connection: connection, paths: Self.paths, askPassExecutable: "/app/FileManager",
                                  runner: runner, watcher: watcher, environment: ["HOME": "/Users/u"],
                                  makeToken: { "token-t" })
        return ConnectionTest(session: session)
    }

    func standardRunner() -> FakeRunner {
        let runner = FakeRunner()
        runner.respond = { process in
            if process.isResolve { process.finish(["user deploy", "port 22"]) }
            if process.isCheck { process.finish() }
            if process.isClient, process.script.hasPrefix("pwd") {
                process.finish(["sftp> pwd", "Remote working directory: /home/deploy", "sftp> version",
                                "SFTP protocol version 3"])
            }
        }
        return runner
    }

    @Test func successReportsTheHomeFolderAndEndsTheMaster() async throws {
        let runner = standardRunner()
        let watcher = FakeWatcher()
        let test = make(runner, watcher)
        let prompter = ScriptedPrompter()
        prompter.answers = [.answer(Data("pw".utf8))]
        let task = Task { await test.run(prompter: prompter) }
        await settle()
        #expect(test.isRunning)
        // The password question goes through the same prompter as a connect.
        var reply: AskPassReply?
        #expect(test.session.handle(AskPassRequest(token: "token-t", prompt: "deploy@prod.example.com's password: ",
                                                   kind: "")) { reply = $0 })
        #expect(reply == .answer(Data("pw".utf8)))
        watcher.fire()
        let result = await task.value
        #expect(try result.get().home == "/home/deploy")
        #expect(!test.isRunning)
        let master = try #require(runner.masters.first)
        #expect(master.terminated)
        #expect(test.session.state == .notConnected)
        #expect(test.session.users.isEmpty)
        let text = ConnectionTest.text(result, context: test.session.context())
        #expect(text == "Connected. Home folder /home/deploy.")
    }

    @Test func stopEndsItAsCancelled() async throws {
        let runner = standardRunner()
        let watcher = FakeWatcher()
        let test = make(runner, watcher)
        let task = Task { await test.run(prompter: ScriptedPrompter()) }
        await settle()
        test.stop()
        let result = await task.value
        #expect(result == .failure(.cancelled))
        #expect(try #require(runner.masters.first).terminated)
        #expect(ConnectionTest.text(result, context: test.session.context()) == "Connection canceled")
    }

    @Test func failureIsReportedInPlainWords() async throws {
        let runner = FakeRunner()
        runner.respond = { process in
            if process.isResolve {
                process.finish(status: 255, stderr: "ssh: Could not resolve hostname prod.example.com: nodename nor servname provided, or not known")
            }
        }
        let test = make(runner, FakeWatcher())
        let result = await test.run(prompter: ScriptedPrompter())
        #expect(result == .failure(.unknownHost))
        #expect(runner.masters.isEmpty)
        #expect(ConnectionTest.text(result, context: test.session.context()) == "Can't find the server prod.example.com.")
    }
}
