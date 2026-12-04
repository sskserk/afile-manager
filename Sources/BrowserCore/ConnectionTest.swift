import Foundation

/// 030 FR-014 / US3-10 (T071): Test connection. A session of its own, made the same way as a real connect
/// (resolve, master, askpass prompts, `pwd`), that ends as soon as the answer is known. Nothing is saved
/// here: a remembered host key is the caller's (after success), a typed password is never stored.
@MainActor
public final class ConnectionTest {
    public let session: SFTPSession
    private let token = UserToken("test")
    public private(set) var isRunning = false

    public init(session: SFTPSession) {
        self.session = session
    }

    /// Connects, then ends the test master whatever the outcome.
    public func run(prompter: SessionPrompter) async -> Result<ConnectResult, RemoteError> {
        isRunning = true
        session.retain(token)
        let result = await session.connect(prompter: prompter)
        isRunning = false
        session.release(token)
        session.disconnect()
        return result
    }

    /// Stop: the test ends as cancelled.
    public func stop() {
        session.disconnect()
    }

    /// The sheet's result line: "Connected. Home folder /home/deploy." or the plain-language error.
    public static func text(_ result: Result<ConnectResult, RemoteError>, context: RemoteErrorContext) -> String {
        switch result {
        case .success(let connected): RemoteText.testOK(home: connected.home)
        case .failure(let error): RemoteText.message(error, context)
        }
    }
}
