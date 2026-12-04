import Foundation

// 030: secrets without a TTY (research R7). `ssh` runs the app's own executable as `SSH_ASKPASS`; in helper
// mode it is `AskPassClient`, which asks the running app over a private Unix socket (`AskPassServer`).
// One JSON line each way (contracts/sftp-transport.md "Askpass wire protocol"). Event-driven: dispatch
// read sources, no polling.

/// One question from `ssh`.
public struct AskPassRequest: Sendable, Equatable {
    public let token: String
    public let prompt: String
    /// `SSH_ASKPASS_PROMPT` (`confirm` for yes/no), or empty.
    public let kind: String

    public init(token: String, prompt: String, kind: String) {
        self.token = token
        self.prompt = prompt
        self.kind = kind
    }
}

/// The app's answer.
public enum AskPassReply: Sendable, Equatable {
    case answer(Data)
    case cancel
}

/// The app's end of the socket. Each accepted peer must be the user's own uid and send a live token, or it
/// is dropped without a reply. Every request is answered at most once.
public final class AskPassServer: @unchecked Sendable {
    public typealias Handler = @MainActor @Sendable (AskPassRequest, @escaping @MainActor @Sendable (AskPassReply) -> Void) -> Bool

    public static let maxRequestBytes = 64 * 1024

    public let socketPath: String
    private let queue = DispatchQueue(label: "afm.askpass")
    private let peerUID: @Sendable (Int32) -> uid_t?
    private let handler: Handler
    private var listenFD: Int32 = -1
    private var acceptSource: DispatchSourceRead?
    private var clients: [Int32: Client] = [:]
    private var closed = false

    private final class Client: @unchecked Sendable {
        let fd: Int32
        var buffer = Data()
        var source: DispatchSourceRead?
        var answered = false
        init(fd: Int32) { self.fd = fd }
    }

    public enum Failure: Error, Equatable {
        case socket(Int32)
        case pathTooLong
    }

    /// The uid of a connected peer (`getpeereid`).
    public static let realPeerUID: @Sendable (Int32) -> uid_t? = { fd in
        var uid: uid_t = 0
        var gid: gid_t = 0
        return getpeereid(fd, &uid, &gid) == 0 ? uid : nil
    }

    /// Binds `socketPath` (0600, its folder should be 0700) and starts accepting. `peerUID` is injected in
    /// tests to simulate another user.
    public init(socketPath: String, peerUID: @escaping @Sendable (Int32) -> uid_t? = AskPassServer.realPeerUID,
                onRequest: @escaping Handler) throws {
        self.socketPath = socketPath
        self.peerUID = peerUID
        self.handler = onRequest
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(socketPath.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { throw Failure.pathTooLong }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw Failure.socket(errno) }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        unlink(socketPath)
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            for (index, byte) in bytes.enumerated() { raw[index] = byte }
            raw[bytes.count] = 0
        }
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard bound == 0 else {
            let code = errno
            Darwin.close(fd)
            throw Failure.socket(code)
        }
        chmod(socketPath, 0o600)
        guard listen(fd, 8) == 0 else {
            let code = errno
            Darwin.close(fd)
            unlink(socketPath)
            throw Failure.socket(code)
        }
        listenFD = fd
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in self?.acceptAll() }
        acceptSource = source
        source.resume()
    }

    deinit {
        closeNow()
    }

    /// Stops accepting, drops every peer (they get no answer, so `ssh` sees a cancel) and removes the socket.
    public func close() {
        queue.sync { closeNow() }
    }

    private func closeNow() {
        guard !closed else { return }
        closed = true
        acceptSource?.cancel()
        acceptSource = nil
        if listenFD >= 0 { Darwin.close(listenFD) }
        listenFD = -1
        for client in clients.values {
            client.source?.cancel()
            Darwin.close(client.fd)
        }
        clients.removeAll()
        unlink(socketPath)
    }

    private func acceptAll() {
        while !closed {
            let fd = accept(listenFD, nil, nil)
            guard fd >= 0 else { return }
            _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
            AskPassSocket.noSigPipe(fd)
            guard peerUID(fd) == getuid() else {
                Darwin.close(fd)
                continue
            }
            _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
            let client = Client(fd: fd)
            clients[fd] = client
            let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
            source.setEventHandler { [weak self] in self?.readable(client) }
            client.source = source
            source.resume()
        }
    }

    private func readable(_ client: Client) {
        var chunk = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = read(client.fd, &chunk, chunk.count)
            if count > 0 {
                client.buffer.append(contentsOf: chunk[0..<count])
                if client.buffer.count > Self.maxRequestBytes { return drop(client) }
                continue
            }
            if count < 0, errno == EAGAIN { break }
            // End of input before a full line: nothing to answer.
            if client.buffer.firstIndex(of: 0x0A) == nil { return drop(client) }
            break
        }
        guard let newline = client.buffer.firstIndex(of: 0x0A) else { return }
        let line = client.buffer[client.buffer.startIndex..<newline]
        client.source?.cancel()
        client.source = nil
        guard let object = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
              let token = object["token"] as? String, let prompt = object["prompt"] as? String else {
            return drop(client)
        }
        let request = AskPassRequest(token: token, prompt: prompt, kind: object["kind"] as? String ?? "")
        let handler = self.handler
        weak let server = self
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                let reply: @MainActor @Sendable (AskPassReply) -> Void = { answer in server?.reply(answer, to: client) }
                if handler(request, reply) == false {
                    server?.queue.async { server?.drop(client) }
                }
            }
        }
    }

    private func reply(_ reply: AskPassReply, to client: Client) {
        queue.async { [weak self] in
            guard let self, !client.answered, self.clients[client.fd] != nil else { return }
            client.answered = true
            var object: [String: Any]
            switch reply {
            case .answer(let data): object = ["answer": data.base64EncodedString()]
            case .cancel: object = ["cancel": true]
            }
            var bytes = (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
            bytes.append(0x0A)
            _ = fcntl(client.fd, F_SETFL, fcntl(client.fd, F_GETFL) & ~O_NONBLOCK)
            bytes.withUnsafeBytes { raw in
                var offset = 0
                while offset < raw.count {
                    let written = write(client.fd, raw.baseAddress! + offset, raw.count - offset)
                    if written <= 0 { break }
                    offset += written
                }
            }
            AskPassWipe.wipe(&bytes)
            object.removeAll()
            self.drop(client)
        }
    }

    private func drop(_ client: Client) {
        client.source?.cancel()
        client.source = nil
        guard clients.removeValue(forKey: client.fd) != nil else { return }
        Darwin.close(client.fd)
    }
}

/// Best-effort wiping of secret buffers (Swift may have copied them; R7).
public enum AskPassWipe {
    public static func wipe(_ data: inout Data) {
        let count = data.count
        data.withUnsafeMutableBytes { raw in
            if let base = raw.baseAddress { _ = memset_s(base, count, 0, count) }
        }
    }
}

/// The helper's whole body (`App.main` in helper mode): one request, one answer on stdout.
public enum AskPassClient {
    public static let exitAnswered: Int32 = 0
    public static let exitCancelled: Int32 = 1
    public static let exitFailed: Int32 = 2

    /// Whether the process was started as `ssh`'s askpass helper: the socket variable is set and there is
    /// exactly one argument (the prompt). `arguments` excludes the program name.
    public static func isHelperMode(environment: [String: String], arguments: [String]) -> Bool {
        environment[AskPassEnv.socketVariable] != nil && arguments.count == 1
    }

    /// Exit 0 with the answer written to `output` (plus a newline), 1 on cancel, 2 when the app can't be
    /// reached or answered nonsense.
    public static func run(environment: [String: String], arguments: [String],
                           output: (Data) -> Void = { FileHandle.standardOutput.write($0) }) -> Int32 {
        guard let path = environment[AskPassEnv.socketVariable], let prompt = arguments.first else { return exitFailed }
        let token = environment[AskPassEnv.tokenVariable] ?? ""
        let kind = environment["SSH_ASKPASS_PROMPT"] ?? ""
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return exitFailed }
        defer { Darwin.close(fd) }
        AskPassSocket.noSigPipe(fd)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { return exitFailed }
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            for (index, byte) in bytes.enumerated() { raw[index] = byte }
            raw[bytes.count] = 0
        }
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard connected == 0 else { return exitFailed }
        guard var request = try? JSONSerialization.data(withJSONObject: ["token": token, "prompt": prompt, "kind": kind])
        else { return exitFailed }
        request.append(0x0A)
        let sent = request.withUnsafeBytes { raw -> Bool in
            var offset = 0
            while offset < raw.count {
                let written = write(fd, raw.baseAddress! + offset, raw.count - offset)
                if written <= 0 { return false }
                offset += written
            }
            return true
        }
        // The app dropped the request (another user, a stale token): no answer, as a cancel.
        guard sent else { return exitCancelled }
        var reply = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while reply.firstIndex(of: 0x0A) == nil, reply.count <= AskPassServer.maxRequestBytes {
            let count = read(fd, &chunk, chunk.count)
            if count <= 0 { break }
            reply.append(contentsOf: chunk[0..<count])
        }
        defer {
            AskPassWipe.wipe(&reply)
            chunk.withUnsafeMutableBytes { raw in _ = memset_s(raw.baseAddress!, raw.count, 0, raw.count) }
        }
        guard let newline = reply.firstIndex(of: 0x0A),
              let object = try? JSONSerialization.jsonObject(with: reply[reply.startIndex..<newline]) as? [String: Any]
        else { return reply.isEmpty ? exitCancelled : exitFailed }
        if object["cancel"] as? Bool == true { return exitCancelled }
        guard let encoded = object["answer"] as? String, var answer = Data(base64Encoded: encoded) else { return exitFailed }
        answer.append(0x0A)
        output(answer)
        AskPassWipe.wipe(&answer)
        return exitAnswered
    }
}

/// A peer that went away makes a write fail with EPIPE instead of killing the process with SIGPIPE.
enum AskPassSocket {
    static func noSigPipe(_ fd: Int32) {
        var on: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    }
}
