import Foundation
import Testing
import BrowserCore

// 030 FR-098–FR-102 (research R20a): a real OpenSSH server for ordinary unit tests.
//
// HOW TO USE
//
//     @Test @MainActor func listsAFolder() async throws {
//         let server = try LocalSSHServer.sharedOrSkip()       // one server per test process; skips if sshd can't run
//         let folder = try server.makeFolder()                 // a fresh, empty folder on the server (a local path)
//         try server.seed(folder, ["a.txt": .file("hi"), "sub": .folder, "l": .link("a.txt")])
//         let rig = try SessionRig(server: server)             // SFTPSession + askpass socket + throwaway HOME
//         defer { rig.close() }
//         let connected = try await rig.connect()              // fails the test (never hangs) after a bound
//         let listing = try await rig.list(folder)
//     }
//
// - `LocalSSHServer.sharedOrSkip()` starts `/usr/sbin/sshd -D -e` as the current user on 127.0.0.1 and a free port,
//   once per process, and cancels (skips) the calling test with the reason when sshd can't start.
// - `LocalSSHServer.start()` gives a private server (for tests that stop and restart it: `stop()`, `restart()`).
//   031: `startOrSkip(sftpOnly: true)` gives one with `ForceCommand internal-sftp` (no shell: the probe's "no").
// - The server's files are this Mac's files: seed and check them with `FileManager` (or `seed`).
// - Clients are isolated from the developer's own setup: `-F /dev/null`, `IdentitiesOnly`, the server's own client
//   keys, a throwaway HOME whose `.ssh/known_hosts` already trusts the server (or not: `trustHost: false`), and no
//   ssh agent. Nothing in the real `~/.ssh` or keychain is read or written.
// - `server.clientKey` has no passphrase; `server.passphraseKey` is protected by `LocalSSHServer.passphrase`.
// - `server.sshArguments` gives the options for plain `ssh`/`sftp` command lines against the server.
// - The askpass helper is the built app executable (`.build/<config>/FileManager`) in its helper mode;
//   `LocalSSHServer.appExecutable` is nil when it isn't built (tests that need it skip). Set
//   AFM_TEST_ASKPASS_EXECUTABLE to use another build (the bundled .app's binary).
// - A test that needs no server but real processes can use `FakeSSH` (Support/FakeSSH.swift).

/// Why the server can't run here (the tests are skipped with this text).
struct SSHServerUnavailable: Error, CustomStringConvertible {
    let description: String
}

/// What `seed` creates.
enum SeedItem {
    case file(String)
    case bytes(Int)
    case folder
    case link(String)
}

final class LocalSSHServer: @unchecked Sendable {
    static let sshd = "/usr/sbin/sshd"
    static let passphrase = "correct horse battery"
    let host = "127.0.0.1"
    let user: String
    /// The canonical (symlink-free) root of this server's own files.
    let root: String
    let clientKey: String
    let passphraseKey: String
    let hostKeyPublic: String
    private(set) var port: Int = 0
    private let config: String
    /// 031: `ForceCommand internal-sftp` (an SFTP-only account).
    private let sftpOnly: Bool
    private var wrapper: Process?
    private var wrapperInput: Pipe?
    private let log = ServerLog()
    private var folderCount = 0
    private let lock = NSLock()

    // MARK: Shared server

    private static let shared: Result<LocalSSHServer, SSHServerUnavailable> = {
        do {
            let server = try LocalSSHServer()
            atexit { LocalSSHServer.sharedForExit?.stop() }
            sharedForExit = server
            return .success(server)
        } catch let error as SSHServerUnavailable {
            return .failure(error)
        } catch {
            return .failure(SSHServerUnavailable(description: "\(error)"))
        }
    }()
    nonisolated(unsafe) private static var sharedForExit: LocalSSHServer?

    /// The process's server, started on first use; the calling test is skipped (with the reason) if it can't run.
    /// Started off the main actor: `ssh-keygen` and sshd's start take a while on a busy machine, and every
    /// `@MainActor` test of the process would wait for them (030 follow-up: a ~6 s main-thread block).
    static func sharedOrSkip() async throws -> LocalSSHServer {
        // On a queue of its own, never on the cooperative pool: the first caller starts the server inside the lazy
        // static's dispatch_once; other callers blocking in that once would fill the pool's few threads, and
        // `runTool`'s readers would then never run (a deadlock seen in a full run).
        let result = await withCheckedContinuation { continuation in
            startQueue.async { continuation.resume(returning: shared) }
        }
        switch result {
        case .success(let server): return server
        case .failure(let error): try Test.cancel("Local sshd unavailable: \(error.description)")
        }
    }

    /// `given`, else the shared server.
    static func sharedOrSkip(_ given: LocalSSHServer?) async throws -> LocalSSHServer {
        if let given { return given }
        return try await sharedOrSkip()
    }

    /// A private server for one test (stop / restart). Skips the test when sshd can't run.
    static func startOrSkip(sftpOnly: Bool = false) async throws -> LocalSSHServer {
        let made: Result<LocalSSHServer, SSHServerUnavailable> = await offTheMainActor {
            do {
                return .success(try LocalSSHServer(sftpOnly: sftpOnly))
            } catch let error as SSHServerUnavailable {
                return .failure(error)
            } catch {
                return .failure(SSHServerUnavailable(description: "\(error)"))
            }
        }
        switch made {
        case .success(let server): return server
        case .failure(let error): try Test.cancel("Local sshd unavailable: \(error.description)")
        }
    }

    // MARK: Life

    private init(sftpOnly: Bool = false) throws {
        self.sftpOnly = sftpOnly
        guard FileManager.default.isExecutableFile(atPath: Self.sshd) else {
            throw SSHServerUnavailable(description: "\(Self.sshd) is missing")
        }
        user = NSUserName()
        let base = NSTemporaryDirectory() + "afmt-" + Self.randomTag(6)
        try FileManager.default.createDirectory(atPath: base + "/data", withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        root = Self.canonical(base)
        clientKey = root + "/client_key"
        passphraseKey = root + "/client_pp"
        try Self.keygen(root + "/host_key", passphrase: "")
        try Self.keygen(clientKey, passphrase: "")
        try Self.keygen(passphraseKey, passphrase: Self.passphrase)
        let keys = try [clientKey, passphraseKey].map { try String(contentsOfFile: $0 + ".pub", encoding: .utf8) }
        try keys.joined().write(toFile: root + "/authorized_keys", atomically: true, encoding: .utf8)
        let hostPub = try String(contentsOfFile: root + "/host_key.pub", encoding: .utf8)
        hostKeyPublic = hostPub.split(separator: " ").prefix(2).joined(separator: " ")
        config = root + "/sshd_config"
        try launch(fixedPort: nil)
    }

    deinit { stop() }

    /// Stops the server at once, as a crash would: every session process is killed, then the listener.
    func stop() {
        lock.lock()
        let wrapper = self.wrapper
        let input = wrapperInput
        self.wrapper = nil
        wrapperInput = nil
        lock.unlock()
        guard let wrapper else { return }
        // sshd and every session process under it (the wrapper's descendants), deepest first.
        for child in Self.descendants(of: wrapper.processIdentifier).reversed() { kill(child, SIGKILL) }
        try? input?.fileHandleForWriting.close()
        wrapper.waitUntilExit()
    }

    /// Starts it again on the same port with the same keys (off the main actor: it waits for sshd's ready line).
    func restart() async throws {
        let failure: Error? = await Self.offTheMainActor { [self] in
            stop()
            do {
                try launch(fixedPort: port)
                return nil
            } catch {
                return error
            }
        }
        if let failure { throw failure }
    }

    /// `stop()` off the main actor (it lists processes and waits for them).
    func stopped() async {
        await Self.offTheMainActor { [self] in stop() }
    }

    private static let startQueue = DispatchQueue(label: "afm.test-sshd.shared")

    /// Runs blocking work (process starts and waits) on a global queue thread: neither the main actor nor the
    /// cooperative pool waits for it.
    static func offTheMainActor<T: Sendable>(_ body: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { continuation.resume(returning: body()) }
        }
    }

    var isRunning: Bool { wrapper?.isRunning == true }

    /// The listener's pid (from its pid file).
    var sshdPID: Int32? {
        guard let text = try? String(contentsOfFile: root + "/sshd.pid", encoding: .utf8) else { return nil }
        return Int32(text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// The server's log so far (for failure messages).
    var logText: String { log.text }

    private func launch(fixedPort: Int?) throws {
        var lastError = "no attempt"
        for _ in 0..<(fixedPort == nil ? 5 : 20) {
            let port = try fixedPort ?? Self.freePort()
            try """
            ListenAddress 127.0.0.1
            Port \(port)
            HostKey \(root)/host_key
            PidFile \(root)/sshd.pid
            AuthorizedKeysFile \(root)/authorized_keys
            PasswordAuthentication no
            KbdInteractiveAuthentication no
            UsePAM no
            StrictModes no
            PermitRootLogin no
            MaxStartups 200
            MaxSessions 200
            PerSourcePenalties no
            LoginGraceTime 30
            Subsystem sftp internal-sftp
            LogLevel VERBOSE
            \(sftpOnly ? "ForceCommand internal-sftp" : "")

            """.write(toFile: config, atomically: true, encoding: .utf8)
            try? FileManager.default.removeItem(atPath: root + "/sshd.pid")
            log.reset()
            // The wrapper ends sshd and every session under it when its stdin closes: at `stop()`, or when the test
            // process dies (then the clients' masters see their connection close and end too).
            let process = Process()
            process.executableURL = URL(filePath: "/bin/sh")
            process.arguments = ["-c", """
                killtree() { for c in $(/bin/ps -A -o pid=,ppid= | /usr/bin/awk -v p="$1" '$2==p{print $1}'); do killtree "$c"; done; kill -9 "$1" 2>/dev/null; }
                \(Self.sshd) -D -e -f "$1" & s=$!; read _; killtree $s; wait $s
                """, "afm-test-sshd", config]
            let input = Pipe()
            let errors = Pipe()
            process.standardInput = input
            process.standardOutput = FileHandle.nullDevice
            process.standardError = errors
            let log = self.log
            errors.fileHandleForReading.readabilityHandler = { handle in
                let data = handle.availableData
                if data.isEmpty { handle.readabilityHandler = nil }
                log.append(data)
            }
            process.terminationHandler = { _ in log.ended() }
            try process.run()
            switch log.waitForReady(seconds: 15) {
            case .ready:
                self.port = port
                lock.lock()
                wrapper = process
                wrapperInput = input
                lock.unlock()
                return
            case .failed(let text), .timedOut(let text):
                lastError = text.isEmpty ? "sshd printed nothing" : text
                try? input.fileHandleForWriting.close()
                process.waitUntilExit()
                if fixedPort != nil, !lastError.contains("Address already in use") { break }
            }
        }
        throw SSHServerUnavailable(description: "sshd did not start: " + lastError.prefix(600))
    }

    // MARK: Files

    /// A fresh, empty folder on the server (canonical path).
    func makeFolder(_ name: String = "t") throws -> String {
        lock.lock()
        folderCount += 1
        let path = root + "/data/\(folderCount)-" + name + "-" + Self.randomTag(4)
        lock.unlock()
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        return path
    }

    /// Creates items under `folder` (names may contain `/` for sub-paths; parents are created).
    func seed(_ folder: String, _ items: [String: SeedItem]) throws {
        let files = FileManager.default
        for (name, item) in items.sorted(by: { $0.key < $1.key }) {
            let path = folder + "/" + name
            try files.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            switch item {
            case .file(let text): try Data(text.utf8).write(to: URL(filePath: path))
            case .bytes(let count): try Data((0..<count).map { UInt8($0 % 251) }).write(to: URL(filePath: path))
            case .folder: try files.createDirectory(atPath: path, withIntermediateDirectories: true)
            case .link(let target): try files.createSymbolicLink(atPath: path, withDestinationPath: target)
            }
        }
    }

    /// Creates `count` empty files in `folder` off the main actor (thousands of files take seconds on a busy
    /// machine; on the main actor they would stall every other `@MainActor` test of the process).
    func makeFiles(_ folder: String, count: Int, name: @escaping @Sendable (Int) -> String) async {
        await Self.makeFiles(folder, count: count, name: name)
    }

    static func makeFiles(_ folder: String, count: Int, name: @escaping @Sendable (Int) -> String) async {
        await offTheMainActor {
            for index in 0..<count { FileManager.default.createFile(atPath: folder + "/" + name(index), contents: nil) }
        }
    }

    // MARK: Clients

    /// A connection to this server signing in with `key` (default: the key without a passphrase).
    func connection(name: String = "Local test server", key: String? = nil, startFolder: String? = nil,
                    timeout: Int = 10) -> Connection {
        Connection(name: name, host: host, port: port, user: user,
                   auth: .keyFile(path: key ?? clientKey, savePassphrase: false), startFolder: startFolder,
                   options: ConnectionOptions(keepAlive: true, compression: false, timeoutSeconds: timeout, useSSHConfig: false))
    }

    /// `[127.0.0.1]:port ssh-ed25519 AAAA…`: the line a known-hosts file trusts this server with.
    var knownHostsLine: String { "[\(host)]:\(port) \(hostKeyPublic)" }

    /// Options for a plain `ssh`/`sftp` against this server (add `-p`/`-P` and the host yourself).
    func sshArguments(knownHosts: String) -> [String] {
        ["-F", "/dev/null", "-o", "UserKnownHostsFile=\(knownHosts)", "-o", "GlobalKnownHostsFile=/dev/null",
         "-o", "IdentitiesOnly=yes", "-o", "BatchMode=yes", "-i", clientKey, "-l", user]
    }

    /// The environment of a client: a throwaway HOME, no agent.
    static func clientEnvironment(home: String) -> [String: String] {
        ["HOME": home, "USER": NSUserName(), "LOGNAME": NSUserName(), "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
         "TMPDIR": NSTemporaryDirectory()]
    }

    /// The built app executable, whose helper mode is the askpass (nil when it isn't built).
    static let appExecutable: String? = {
        // Optional: run the suites with another build of the app, e.g. the bundle from scripts/bundle.sh:
        // AFM_TEST_ASKPASS_EXECUTABLE="build/AFile Manager.app/Contents/MacOS/FileManager" swift test
        if let chosen = ProcessInfo.processInfo.environment["AFM_TEST_ASKPASS_EXECUTABLE"], !chosen.isEmpty {
            return FileManager.default.isExecutableFile(atPath: chosen) ? chosen : nil
        }
        for bundle in Bundle.allBundles where bundle.bundlePath.hasSuffix(".xctest") {
            let candidate = (bundle.bundlePath as NSString).deletingLastPathComponent + "/FileManager"
            if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
        }
        let repo = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        let candidate = repo.appending(path: ".build/debug/FileManager").path(percentEncoded: false)
        return FileManager.default.isExecutableFile(atPath: candidate) ? candidate : nil
    }()

    static func appExecutableOrSkip() throws -> String {
        guard let path = appExecutable else {
            try Test.cancel("The app executable (askpass helper) is not built; run `swift build` first")
        }
        return path
    }

    // MARK: Processes

    /// Every process below `pid`, parents first.
    static func descendants(of pid: Int32) -> [Int32] {
        let table = processTable()
        var result: [Int32] = []
        var frontier = [pid]
        while let next = frontier.popLast() {
            for row in table where row.ppid == next {
                result.append(row.pid)
                frontier.append(row.pid)
            }
        }
        return result
    }

    struct ProcessRow {
        let pid: Int32
        let ppid: Int32
        let command: String
    }

    /// `ps` of every process (tests only).
    static func processTable() -> [ProcessRow] {
        let output = (try? runTool("/bin/ps", ["-A", "-ww", "-o", "pid=,ppid=,command="]).stdout) ?? ""
        return output.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
            guard parts.count >= 2, let pid = Int32(parts[0]), let ppid = Int32(parts[1]) else { return nil }
            return ProcessRow(pid: pid, ppid: ppid, command: parts.count > 2 ? String(parts[2]) : "")
        }
    }

    /// The processes whose command line contains `text` (leak checks).
    static func processes(containing text: String) -> [ProcessRow] {
        let me = getpid()
        return processTable().filter { $0.command.contains(text) && $0.pid != me && !$0.command.hasPrefix("/bin/ps ") }
    }

    struct ToolOutput {
        let status: Int32
        let stdout: String
        let stderr: String
    }

    /// Runs a program to its end (tests only), with an optional stdin text and environment.
    @discardableResult
    static func runTool(_ path: String, _ arguments: [String], stdin: String? = nil,
                        environment: [String: String]? = nil) throws -> ToolOutput {
        let process = Process()
        process.executableURL = URL(filePath: path)
        process.arguments = arguments
        if let environment { process.environment = environment }
        let out = Pipe(), err = Pipe(), input = Pipe()
        process.standardOutput = out
        process.standardError = err
        process.standardInput = stdin == nil ? FileHandle.nullDevice : input
        let outBox = DataBox(), errBox = DataBox()
        let group = DispatchGroup()
        for (pipe, box) in [(out, outBox), (err, errBox)] {
            group.enter()
            DispatchQueue.global().async {
                box.data = pipe.fileHandleForReading.readDataToEndOfFile()
                group.leave()
            }
        }
        try process.run()
        if let stdin {
            try? input.fileHandleForWriting.write(contentsOf: Data(stdin.utf8))
            try? input.fileHandleForWriting.close()
        }
        process.waitUntilExit()
        group.wait()
        return ToolOutput(status: process.terminationStatus, stdout: String(decoding: outBox.data, as: UTF8.self),
                          stderr: String(decoding: errBox.data, as: UTF8.self))
    }

    private final class DataBox: @unchecked Sendable { var data = Data() }

    // MARK: Helpers

    static func randomTag(_ count: Int) -> String {
        let alphabet = Array("abcdefghijklmnopqrstuvwxyz0123456789")
        return String((0..<count).map { _ in alphabet.randomElement()! })
    }

    static func canonical(_ path: String) -> String {
        guard let real = realpath(path, nil) else { return path }
        defer { free(real) }
        return String(cString: real)
    }

    private static func keygen(_ path: String, passphrase: String) throws {
        let result = try runTool("/usr/bin/ssh-keygen", ["-q", "-t", "ed25519", "-N", passphrase, "-C", "afm-test",
                                                         "-f", path])
        guard result.status == 0 else {
            throw SSHServerUnavailable(description: "ssh-keygen failed: \(result.stderr)")
        }
    }

    private static func freePort() throws -> Int {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw SSHServerUnavailable(description: "no socket") }
        defer { close(fd) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard bound == 0 else { throw SSHServerUnavailable(description: "can't bind 127.0.0.1") }
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) }
        }
        return Int(UInt16(bigEndian: address.sin_port))
    }
}

/// sshd's stderr, and the wait for its "Server listening" line (a bounded wait on its output, not a poll).
private final class ServerLog: @unchecked Sendable {
    enum Outcome {
        case ready
        case failed(String)
        case timedOut(String)
    }

    private let lock = NSLock()
    private var data = Data()
    private var isReady = false
    private var hasEnded = false
    private var signal = DispatchSemaphore(value: 0)

    func reset() {
        lock.lock()
        data = Data()
        isReady = false
        hasEnded = false
        signal = DispatchSemaphore(value: 0)
        lock.unlock()
    }

    func append(_ chunk: Data) {
        lock.lock()
        data.append(chunk)
        let ready = !isReady && String(decoding: data, as: UTF8.self).contains("Server listening on")
        if ready { isReady = true }
        let signal = self.signal
        lock.unlock()
        if ready { signal.signal() }
    }

    func ended() {
        lock.lock()
        hasEnded = true
        let signal = self.signal
        lock.unlock()
        signal.signal()
    }

    var text: String {
        lock.lock()
        defer { lock.unlock() }
        return String(decoding: data, as: UTF8.self)
    }

    func waitForReady(seconds: Double) -> Outcome {
        lock.lock()
        let signal = self.signal
        lock.unlock()
        let waited = signal.wait(timeout: .now() + seconds)
        lock.lock()
        defer { lock.unlock() }
        let text = String(decoding: data, as: UTF8.self)
        if isReady { return .ready }
        return waited == .timedOut ? .timedOut(text) : .failed(text)
    }
}
