import Foundation
import Network
import Testing

// 047: the network target (Tests/NetworkTarget, scripts/network-target.sh) for the network test suite.
//
// HOW TO USE
//
//     @Suite(.serialized, .enabled(if: NetworkTarget.enabled, NetworkTarget.disabledReason))
//     struct SomeNetworkTests {
//         @Test func listsShares() async throws {
//             try await NetworkTarget.ensureUp()                 // starts the target once; FAILS (never skips) on trouble
//             let shares = try NetworkTarget.shares(of: .nas)    // real SMB, by host name
//             let mount = try NetworkTarget.mount(.nas, share: "public")   // into a temporary folder
//             defer { mount.unmount() }
//         }
//     }
//
// - The suite runs only with FM_NETWORK_TESTS=1 (scripts/network-tests.sh sets it); plain `swift test` stays offline.
// - With the flag set, a target that can't start fails the test with the script's output: a regression run can't pass
//   by skipping.
// - Mounts go only into temporary folders the helper makes, and are always unmounted.

/// One computer of the network target.
struct NetworkComputer: Sendable, Equatable {
    let name: String
    let host: String
    let port: Int
    /// The account that may list its shares (nil: guest).
    let user: String?
    let password: String?

    static let nas = NetworkComputer(name: "AFM Dev NAS", host: "afm-dev-nas.local", port: 14450, user: nil,
                                     password: nil)
    static let studio = NetworkComputer(name: "AFM Dev Studio", host: "afm-dev-studio.local", port: 14451,
                                        user: "dev", password: "dev-pass")
    /// As the Studio, but no test ever signs in to it: a refusal measured here can't ride on another test's session.
    static let vault = NetworkComputer(name: "AFM Dev Vault", host: "afm-dev-vault.local", port: 14452,
                                       user: "dev", password: "dev-pass")
    static let offline = NetworkComputer(name: "AFM Dev Offline", host: "afm-dev-offline.local", port: 14459,
                                         user: nil, password: nil)

    /// `//[user[:password]@]host:port[/share]`, the form `smbutil` and `mount_smbfs` take.
    func address(share: String? = nil, user: String? = nil, password: String? = nil, guest: Bool = false) -> String {
        var who = ""
        if guest {
            who = "guest@"
        } else if let user {
            who = password.map { "\(user):\($0)@" } ?? "\(user)@"
        }
        return "//\(who)\(host):\(port)" + (share.map { "/\($0)" } ?? "")
    }
}

struct NetworkTargetUnavailable: Error, CustomStringConvertible {
    let description: String
}

enum NetworkTarget {
    static let enabled = ProcessInfo.processInfo.environment["FM_NETWORK_TESTS"] == "1"
    static let disabledReason: Comment = "network suite: set FM_NETWORK_TESTS=1 (scripts/network-tests.sh)"

    static let root: URL = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent()
    static let script = root.appending(path: "scripts/network-target.sh").path
    static let advertiser = root.appending(path: ".build/network-target/advertise").path

    private static let started: Result<Void, NetworkTargetUnavailable> = {
        do {
            let out = try LocalSSHServer.runTool("/bin/bash", [script, "up"])
            guard out.status == 0 else {
                return .failure(NetworkTargetUnavailable(description: "network-target.sh up failed (\(out.status)):\n"
                    + out.stdout + out.stderr))
            }
            return .success(())
        } catch {
            return .failure(NetworkTargetUnavailable(description: "can't run network-target.sh: \(error)"))
        }
    }()
    private static let startQueue = DispatchQueue(label: "afm.test-network-target")

    private static let mountGate = MountGate()

    /// Runs `body` while no other test mounts a target share or signs in to a target server: macOS mounts a share
    /// only once (a second mount is EEXIST), and it shares one SMB session per server, so a guest try while another
    /// test is signed in (or has a share mounted with a password) measures something else. Suites run side by side.
    static func exclusively<T>(isolation: isolated (any Actor)? = #isolation,
                               _ body: () async throws -> T) async throws -> T {
        await mountGate.acquire()
        do {
            let result = try await body()
            await mountGate.release()
            return result
        } catch {
            await mountGate.release()
            throw error
        }
    }

    /// Starts the target once per process. Throws (the test fails) when it can't come up.
    static func ensureUp() async throws {
        let result = await withCheckedContinuation { continuation in
            startQueue.async { continuation.resume(returning: started) }
        }
        try result.get()
    }

    // MARK: SMB through macOS's own tools

    /// The disk shares `smbutil view` lists for `computer` (by host name: research R3).
    static func shares(of computer: NetworkComputer, user: String? = nil, password: String? = nil,
                       guest: Bool? = nil) throws -> [String] {
        let user = user ?? computer.user
        let password = password ?? computer.password
        let asGuest = guest ?? (user == nil)
        var arguments = ["view"]
        if asGuest { arguments.append("-g") }
        arguments.append(computer.address(user: asGuest ? nil : user, password: password))
        let out = try LocalSSHServer.runTool("/usr/bin/smbutil", arguments)
        guard out.status == 0 else { throw ToolFailure(tool: "smbutil view", output: out) }
        return out.stdout.split(separator: "\n").compactMap { line in
            let columns = line.split(separator: " ", omittingEmptySubsequences: true)
            guard columns.count >= 2, columns[1] == "Disk" else { return nil }
            return String(columns[0])
        }.sorted()
    }

    /// Mounts `share` of `computer` into a fresh temporary folder (guest unless a user is given).
    static func mount(_ computer: NetworkComputer, share: String, user: String? = nil,
                      password: String? = nil) throws -> NetworkMount {
        let point = FileManager.default.temporaryDirectory
            .appending(path: "afm-net-\(LocalSSHServer.randomTag(8))", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: point, withIntermediateDirectories: true)
        let address = computer.address(share: share, user: user, password: password, guest: user == nil)
        var arguments = [address, point.path]
        if user == nil || password == nil { arguments.insert("-N", at: 0) }
        let out = try LocalSSHServer.runTool("/sbin/mount_smbfs", arguments)
        guard out.status == 0 else {
            try? FileManager.default.removeItem(at: point)
            throw ToolFailure(tool: "mount_smbfs", output: out)
        }
        return NetworkMount(point: point)
    }

    /// Whether `point` is an smbfs mount now (from the mount table, no network).
    static func isMounted(_ point: URL) -> Bool {
        var stats = statfs()
        guard statfs(point.path, &stats) == 0 else { return false }
        let type = withUnsafeBytes(of: stats.f_fstypename) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        let on = withUnsafeBytes(of: stats.f_mntonname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return type == "smbfs" && URL(filePath: on).standardizedFileURL.resolvingSymlinksInPath().path
            == point.standardizedFileURL.resolvingSymlinksInPath().path
    }

    // MARK: Bonjour

    /// Advertises one more computer on this Mac only, for as long as the returned process runs.
    static func advertise(name: String, host: String, port: Int) throws -> Process {
        let process = Process()
        process.executableURL = URL(filePath: advertiser)
        process.arguments = ["\(name)=\(host):\(port)"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        return process
    }
}

struct ToolFailure: Error, CustomStringConvertible {
    let tool: String
    let output: LocalSSHServer.ToolOutput
    var description: String { "\(tool) exited \(output.status): \(output.stderr)\(output.stdout)" }
}

/// A share mounted by `NetworkTarget.mount`; `unmount()` undoes it and removes the folder.
final class NetworkMount: @unchecked Sendable {
    let point: URL
    private var done = false

    init(point: URL) { self.point = point }

    func unmount() {
        guard !done else { return }
        done = true
        if (try? LocalSSHServer.runTool("/sbin/umount", [point.path]))?.status != 0 {
            _ = try? LocalSSHServer.runTool("/usr/sbin/diskutil", ["unmount", "force", point.path])
        }
        try? FileManager.default.removeItem(at: point)
    }

    deinit { unmount() }
}

/// A live Bonjour browse (Network framework, the API the app will use), for tests.
final class BonjourWatch: @unchecked Sendable {
    private let browser: NWBrowser
    private let lock = NSLock()
    private var names: Set<String> = []

    init(type: String = "_smb._tcp") {
        browser = NWBrowser(for: .bonjour(type: type, domain: "local."), using: .tcp)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            let found = Set(results.compactMap { result -> String? in
                if case .service(let name, _, _, _) = result.endpoint { return name }
                return nil
            })
            self?.lock.withLock { self?.names = found }
        }
        browser.start(queue: DispatchQueue(label: "afm.test-bonjour"))
    }

    var current: Set<String> { lock.withLock { names } }

    /// Waits up to `limit` for `condition` on the names seen; true when it held.
    func wait(_ limit: Duration = .seconds(10), until condition: (Set<String>) -> Bool) async -> Bool {
        let clock = ContinuousClock()
        let end = clock.now + limit
        while clock.now < end {
            if condition(current) { return true }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return condition(current)
    }

    func cancel() { browser.cancel() }

    deinit { browser.cancel() }
}

/// One holder at a time, first come first served (`NetworkTarget.exclusively`).
actor MountGate {
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func acquire() async {
        guard busy else {
            busy = true
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    func release() {
        if waiters.isEmpty { busy = false } else { waiters.removeFirst().resume() }
    }
}
