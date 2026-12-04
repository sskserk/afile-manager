import Foundation
import Testing
@testable import BrowserCore

/// 030 T015: the askpass socket, server and client in one process over a socket in a temporary folder.
@MainActor
@Suite(.serialized) struct AskPassChannelTests {
    /// A short private folder (a Unix socket path must stay under 104 bytes).
    final class SocketFolder {
        let path: String
        init() throws {
            let base = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().path(percentEncoded: false)
            path = (base.hasSuffix("/") ? base : base + "/") + "at-" + String(UUID().uuidString.prefix(6))
            try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        }
        deinit { try? FileManager.default.removeItem(atPath: path) }
        var socket: String { path + "/a" }
    }

    final class Output: @unchecked Sendable {
        var data = Data()
    }

    /// Runs the blocking client off the main actor.
    func ask(_ socket: String, token: String, prompt: String = "deploy@h's password: ") async -> (Int32, String) {
        await Task.detached {
            let output = Output()
            let status = AskPassClient.run(environment: [AskPassEnv.socketVariable: socket, AskPassEnv.tokenVariable: token,
                                                         "SSH_ASKPASS_PROMPT": ""],
                                           arguments: [prompt], output: { output.data.append($0) })
            return (status, String(decoding: output.data, as: UTF8.self))
        }.value
    }

    @Test func answerReachesTheClient() async throws {
        let folder = try SocketFolder()
        var seen: [AskPassRequest] = []
        let server = try AskPassServer(socketPath: folder.socket) { request, reply in
            seen.append(request)
            guard request.token == "live" else { return false }
            reply(.answer(Data("s3cret pass".utf8)))
            return true
        }
        defer { server.close() }
        let mode = try FileManager.default.attributesOfItem(atPath: folder.socket)[.posixPermissions] as? Int
        #expect(mode == 0o600)
        let (status, text) = await ask(folder.socket, token: "live")
        #expect(status == AskPassClient.exitAnswered)
        #expect(text == "s3cret pass\n")
        #expect(seen == [AskPassRequest(token: "live", prompt: "deploy@h's password: ", kind: "")])
    }

    @Test func cancelExitsOne() async throws {
        let folder = try SocketFolder()
        let server = try AskPassServer(socketPath: folder.socket) { _, reply in
            reply(.cancel)
            // A second answer is ignored: each request is answered once.
            reply(.answer(Data("late".utf8)))
            return true
        }
        defer { server.close() }
        let (status, text) = await ask(folder.socket, token: "t")
        #expect(status == AskPassClient.exitCancelled)
        #expect(text.isEmpty)
    }

    @Test func unknownTokenIsDropped() async throws {
        let folder = try SocketFolder()
        let server = try AskPassServer(socketPath: folder.socket) { request, _ in request.token == "live" }
        defer { server.close() }
        let (status, text) = await ask(folder.socket, token: "stale")
        #expect(status == AskPassClient.exitCancelled)
        #expect(text.isEmpty)
    }

    @Test func anotherUserIsDropped() async throws {
        let folder = try SocketFolder()
        var called = false
        let server = try AskPassServer(socketPath: folder.socket, peerUID: { _ in 12345 }) { _, reply in
            called = true
            reply(.answer(Data("x".utf8)))
            return true
        }
        defer { server.close() }
        let (status, _) = await ask(folder.socket, token: "live")
        #expect(status == AskPassClient.exitCancelled)
        #expect(!called)
    }

    @Test func clientExitCodes() async throws {
        #expect(AskPassClient.run(environment: [:], arguments: ["p"], output: { _ in }) == AskPassClient.exitFailed)
        #expect(AskPassClient.run(environment: [AskPassEnv.socketVariable: "/nonexistent/sock"], arguments: ["p"],
                                  output: { _ in }) == AskPassClient.exitFailed)
        #expect(AskPassClient.isHelperMode(environment: [AskPassEnv.socketVariable: "/x"], arguments: ["prompt"]))
        #expect(!AskPassClient.isHelperMode(environment: [AskPassEnv.socketVariable: "/x"], arguments: []))
        #expect(!AskPassClient.isHelperMode(environment: [AskPassEnv.socketVariable: "/x"], arguments: ["a", "b"]))
        #expect(!AskPassClient.isHelperMode(environment: [:], arguments: ["prompt"]))
    }

    @Test func closeRemovesTheSocket() throws {
        let folder = try SocketFolder()
        let server = try AskPassServer(socketPath: folder.socket) { _, _ in true }
        #expect(FileManager.default.fileExists(atPath: folder.socket))
        server.close()
        #expect(!FileManager.default.fileExists(atPath: folder.socket))
    }
}
