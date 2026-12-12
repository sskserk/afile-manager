import BrowserCore
import Foundation
import NetFS
import Network
import dnssd

// 047 T014: the Network list's work, all through macOS itself (constitution 4.0.0 Principle III):
// - discovery (Network framework, Bonjour), running only while a pane shows the Network list;
// - resolving one computer to its host name (DNS-SD), on Return only;
// - listing an SMB server's shares (`smbutil view`), on Return only;
// - mounting (NetFS) and unmounting a share, on the user's command only.
// The app never handles a password: guest mounts go without UI, the rest through macOS's own sign-in.

// MARK: - Discovery

/// Bonjour discovery of the computers that share files (SMB and AFP). Created when the Network list shows, stopped
/// when it hides; nothing runs in between (Principle II).
/// 047: what the Network list needs of a discovery (tests give a fake: no Bonjour in the offline suite).
@MainActor
protocol NetworkDiscovering: AnyObject {
    var onChange: ((Set<NetworkService>) -> Void)? { get set }
    func start()
    func stop()
}

@MainActor
final class NetworkDiscovery: NetworkDiscovering {
    /// The services seen now, after every change.
    var onChange: ((Set<NetworkService>) -> Void)?
    private(set) var isRunning = false
    private var browsers: [NWBrowser] = []
    private var found: [NetworkKind: Set<NetworkService>] = [:]

    /// How many discoveries run in this process (tests check that none is left after the list hides).
    private(set) static var running = 0

    init() {}

    func start() {
        guard !isRunning else { return }
        isRunning = true
        Self.running += 1
        for kind in NetworkKind.allCases {
            let browser = NWBrowser(for: .bonjour(type: kind.serviceType, domain: nil), using: .tcp)
            browser.browseResultsChangedHandler = { [weak self] results, _ in
                let services = Set(results.compactMap { result -> NetworkService? in
                    guard case .service(let name, _, let domain, _) = result.endpoint else { return nil }
                    return NetworkService(name: name, kind: kind, domain: domain)
                })
                // The browser delivers on the main queue (below).
                MainActor.assumeIsolated { self?.update(kind, services) }
            }
            browser.start(queue: .main)
            browsers.append(browser)
        }
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        Self.running -= 1
        for browser in browsers {
            browser.browseResultsChangedHandler = nil
            browser.cancel()
        }
        browsers = []
        found = [:]
    }

    private func update(_ kind: NetworkKind, _ services: Set<NetworkService>) {
        guard isRunning else { return }
        found[kind] = services
        onChange?(current)
    }

    var current: Set<NetworkService> { found.values.reduce(into: Set()) { $0.formUnion($1) } }

    isolated deinit { stop() }
}

// MARK: - Resolving

/// One computer → its host name and port (DNS-SD), bounded. Run on Return only.
@MainActor
enum NetworkResolver {
    static func resolve(_ service: NetworkService, timeout: Duration = .seconds(5)) async -> NetworkEndpoint? {
        await withCheckedContinuation { continuation in
            let box = ResolveBox(kind: service.kind, continuation: continuation)
            let context = Unmanaged.passRetained(box).toOpaque()
            var ref: DNSServiceRef?
            let error = DNSServiceResolve(&ref, 0, 0, service.name, service.kind.serviceType, service.domain, { _, _, _, error, _, host, port, _, _, context in
                guard let context else { return }
                let box = Unmanaged<ResolveBox>.fromOpaque(context).takeUnretainedValue()
                guard error == kDNSServiceErr_NoError, let host else { return box.finish(nil) }
                box.finish(NetworkEndpoint(host: String(cString: host), port: Int(UInt16(bigEndian: port)), kind: box.kind))
            }, context)
            guard error == kDNSServiceErr_NoError, let ref else {
                Unmanaged<ResolveBox>.fromOpaque(context).release()
                return continuation.resume(returning: nil)
            }
            box.ref = ref
            box.context = context
            DNSServiceSetDispatchQueue(ref, .main)
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(Int(timeout.components.seconds * 1000))) {
                box.finish(nil)
            }
        }
    }

    /// Lives until the first answer or the timeout; every use is on the main queue.
    private final class ResolveBox: @unchecked Sendable {
        let kind: NetworkKind
        var ref: DNSServiceRef?
        var context: UnsafeMutableRawPointer?
        private var continuation: CheckedContinuation<NetworkEndpoint?, Never>?

        init(kind: NetworkKind, continuation: CheckedContinuation<NetworkEndpoint?, Never>) {
            self.kind = kind
            self.continuation = continuation
        }

        func finish(_ endpoint: NetworkEndpoint?) {
            guard let continuation else { return }
            self.continuation = nil
            if let ref { DNSServiceRefDeallocate(ref) }
            ref = nil
            continuation.resume(returning: endpoint)
            if let context { Unmanaged<ResolveBox>.fromOpaque(context).release() }
            context = nil
        }
    }
}

// MARK: - Share lists

/// An SMB server's shares through `smbutil view` as a guest (by host name, research R3). Off the main thread,
/// bounded, cancellable. A server that wants a password says `.signInNeeded`: macOS's own dialog takes over.
@MainActor
final class ShareLister: Cancellable {
    static let tool = "/usr/bin/smbutil"
    private let process = Process()
    private var finished = false

    /// Starts listing `endpoint`'s shares; `completion` runs once on the main actor (never after `cancel()`).
    @discardableResult
    static func list(_ endpoint: NetworkEndpoint, timeout: Duration = .seconds(20),
                     completion: @escaping @MainActor (Result<[String], NetworkFailure>) -> Void) -> ShareLister {
        let lister = ShareLister()
        lister.run(endpoint, timeout: timeout, completion: completion)
        return lister
    }

    /// The same, awaited (tests).
    static func list(_ endpoint: NetworkEndpoint, timeout: Duration = .seconds(20)) async -> Result<[String], NetworkFailure> {
        await withCheckedContinuation { continuation in
            list(endpoint, timeout: timeout) { continuation.resume(returning: $0) }
        }
    }

    private func run(_ endpoint: NetworkEndpoint, timeout: Duration,
                     completion: @escaping @MainActor (Result<[String], NetworkFailure>) -> Void) {
        process.executableURL = URL(filePath: Self.tool)
        process.arguments = ["view", "-g", endpoint.smbutilAddress]
        process.standardInput = FileHandle.nullDevice
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        let process = self.process
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(Int(timeout.components.seconds * 1000))) {
            [weak self] in
            guard let self, !self.finished, process.isRunning else { return }
            process.terminate()
        }
        Task.detached {
            do {
                try process.run()
            } catch {
                await MainActor.run { self.finish(.failure(.other(-1)), completion) }
                return
            }
            let output = out.fileHandleForReading.readDataToEndOfFile()
            let errors = err.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            let result = Self.result(status: process.terminationStatus, reason: process.terminationReason,
                                     output: String(decoding: output, as: UTF8.self),
                                     errors: String(decoding: errors, as: UTF8.self))
            await MainActor.run { self.finish(result, completion) }
        }
    }

    private func finish(_ result: Result<[String], NetworkFailure>,
                        _ completion: @MainActor (Result<[String], NetworkFailure>) -> Void) {
        guard !finished else { return }
        finished = true
        completion(result)
    }

    func cancel() {
        finished = true
        if process.isRunning { process.terminate() }
    }

    /// What `smbutil view` said, as a result (pure; tests feed it the tool's real messages).
    nonisolated static func result(status: Int32, reason: Process.TerminationReason, output: String,
                                   errors: String) -> Result<[String], NetworkFailure> {
        if reason == .uncaughtSignal { return .failure(.unreachable) } // our timeout
        if status == 0 { return .success(ShareListParser.parse(output)) }
        let text = (errors + output).lowercased()
        if text.contains("authentication") || text.contains("permission denied") { return .failure(.signInNeeded) }
        for sign in ["connection refused", "timed out", "no route", "host is down", "server connection failed",
                     "unknown host", "not resolve", "broken pipe"] where text.contains(sign) {
            return .failure(.unreachable)
        }
        return .failure(.other(status))
    }
}

// MARK: - Mounting

/// Mounts and unmounts shares. The app's mounter goes where macOS puts mounts (/Volumes); tests give a folder.
@MainActor
protocol ShareMounting: AnyObject {
    /// Mounts `url`: as a guest without UI, or (allowUI) through macOS's own sign-in and share chooser. `readOnly`
    /// (048 FR-021): nothing can be written to the share through this mount.
    func mount(_ url: URL, guest: Bool, allowUI: Bool, readOnly: Bool,
               completion: @escaping @MainActor (Result<URL, NetworkFailure>) -> Void) -> Cancellable?
    func unmount(_ point: URL, completion: @escaping @MainActor (Bool) -> Void)
}

@MainActor
final class ShareMounter: ShareMounting {
    /// nil: macOS's own place (/Volumes). Tests set a folder they made (constitution 4.0.0 VII).
    let mountDirectory: URL?

    init(mountDirectory: URL? = nil) {
        // NetFS refuses a mount folder reached through a symbolic link (ELOOP, 62: /var → /private/var).
        // Foundation's resolvingSymlinksInPath maps /private/var back to /var, so the real path comes from realpath.
        self.mountDirectory = mountDirectory.map(Self.realPath)
    }

    static func realPath(_ url: URL) -> URL {
        guard let resolved = realpath(url.path, nil) else { return url }
        defer { free(resolved) }
        return URL(filePath: String(cString: resolved), directoryHint: .isDirectory)
    }

    func mount(_ url: URL, guest: Bool, allowUI: Bool, readOnly: Bool,
               completion: @escaping @MainActor (Result<URL, NetworkFailure>) -> Void) -> Cancellable? {
        let open = NSMutableDictionary()
        open[kNAUIOptionKey] = allowUI ? kNAUIOptionAllowUI : kNAUIOptionNoUI
        if guest { open[kNetFSUseGuestKey] = true }
        let options = NSMutableDictionary()
        if mountDirectory != nil { options[kNetFSMountAtMountDirKey] = true }
        if readOnly { options[kNetFSMountFlagsKey] = NSNumber(value: MNT_RDONLY) }
        var request: AsyncRequestID?
        let status = NetFSMountURLAsync(url as CFURL, mountDirectory as CFURL?, nil, nil, open, options, &request,
                                        .main) { status, _, points in
            let first = (points as? [String])?.first
            MainActor.assumeIsolated {
                if status == 0, let first {
                    completion(.success(URL(filePath: first, directoryHint: .isDirectory)))
                } else {
                    completion(.failure(NetworkFailure(status: status == 0 ? -1 : status)))
                }
            }
        }
        guard status == 0 else {
            completion(.failure(NetworkFailure(status: status)))
            return nil
        }
        return request.map(MountRequest.init)
    }

    /// The same, awaited (tests).
    func mount(_ url: URL, guest: Bool, allowUI: Bool, readOnly: Bool = false) async -> Result<URL, NetworkFailure> {
        await withCheckedContinuation { continuation in
            _ = mount(url, guest: guest, allowUI: allowUI, readOnly: readOnly) { continuation.resume(returning: $0) }
        }
    }

    func unmount(_ point: URL, completion: @escaping @MainActor (Bool) -> Void) {
        FileManager.default.unmountVolume(at: point, options: []) { error in
            Task { @MainActor in completion(error == nil) }
        }
    }

    func unmount(_ point: URL) async -> Bool {
        await withCheckedContinuation { continuation in unmount(point) { continuation.resume(returning: $0) } }
    }

    private final class MountRequest: Cancellable {
        let id: AsyncRequestID
        init(_ id: AsyncRequestID) { self.id = id }
        func cancel() { NetFSMountURLCancel(id) }
    }
}

// MARK: - The mount table

/// The network shares mounted now, from the mount table (no network access).
enum MountTable {
    static func networkShares() -> [MountedShare] {
        var stats: UnsafeMutablePointer<statfs>?
        let count = getmntinfo(&stats, MNT_NOWAIT)
        guard count > 0, let stats else { return [] }
        return (0..<Int(count)).compactMap { index in
            var entry = stats[index]
            let type = withUnsafeBytes(of: &entry.f_fstypename) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            guard type == "smbfs" || type == "afpfs" else { return nil }
            let from = withUnsafeBytes(of: &entry.f_mntfromname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            let on = withUnsafeBytes(of: &entry.f_mntonname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            return MountedShare(from: from, on: URL(filePath: on, directoryHint: .isDirectory))
        }
    }
}
