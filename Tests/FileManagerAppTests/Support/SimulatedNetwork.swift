import BrowserCore
@testable import FileManagerApp
import Foundation

/// 048 T-1: a network that exists only in memory, behind every hook the Network list has (discovery, look-up, share
/// list, mounting, the mount table). No Bonjour, no SMB, no Docker, no /Volumes, no keychain, no real host.
///
/// A share "mounts" by making a folder inside `folder`. Sign-ins behave as macOS's do: a guest is refused where
/// guests aren't allowed; with UI allowed, macOS's dialog is played by an account that always knows the password.
/// Every request is recorded, so a test can also say what must not have happened.
@MainActor
final class SimulatedNetwork: ShareMounting {
    struct Share {
        var guests = true
        var users: Set<String> = []
    }

    struct Computer {
        var name: String
        var host: String
        var port: Int? = nil
        var kinds: Set<NetworkKind> = [.smb]
        var shares: [String: Share]
        /// Announces itself (discovery finds it).
        var announced = true
        /// Answers at all.
        var online = true
    }

    struct Mount: Equatable {
        let address: String
        let guest: Bool
        let signIn: Bool
        let readOnly: Bool
    }

    private(set) var computers: [Computer]
    let folder: URL
    private var mountTable: [(share: MountedShare, point: URL)] = []
    private var discoveries: [Discovery] = []

    // What was asked of the network.
    private(set) var searches = 0
    private(set) var lookUps: [String] = []
    private(set) var listings: [String] = []
    private(set) var mounts: [Mount] = []
    private(set) var ejected: [String] = []
    /// Shares that refuse to be ejected (in use).
    var busyShares: Set<String> = []

    init(_ computers: [Computer], folder: URL) {
        self.computers = computers
        self.folder = folder
    }

    var isSearching: Bool { discoveries.contains(where: \.running) }
    /// Nothing at all was asked of the network.
    var isUntouched: Bool { searches == 0 && lookUps.isEmpty && listings.isEmpty && mounts.isEmpty }

    /// Puts `list` on this network.
    func attach(_ list: NetworkListView) {
        list.makeDiscovery = { [self] in
            let discovery = Discovery(self)
            discoveries.append(discovery)
            return discovery
        }
        list.resolve = { [self] service in
            lookUps.append(service.name)
            guard let computer = computers.first(where: { $0.name == service.name && $0.online && $0.kinds.contains(service.kind) })
            else { return nil }
            return NetworkEndpoint(host: computer.host, port: computer.port, kind: service.kind)
        }
        list.listShares = { [self] endpoint, completion in
            listings.append(endpoint.serverURL.absoluteString)
            let answer: Result<[String], NetworkFailure> = if let computer = computer(at: endpoint) {
                computer.shares.values.contains(where: \.guests) ? .success(computer.shares.keys.sorted()) : .failure(.signInNeeded)
            } else {
                .failure(.unreachable)
            }
            return later { completion(answer) }
        }
        list.mounter = self
        list.mountedShares = { [self] in mountTable.map(\.share) }
        // No popover is put on screen in tests.
        list.presentPopover = { _, _, _ in }
    }

    /// Changes a computer (goes offline, moves to another host…) and tells the running searches.
    func change(_ name: String, _ body: (inout Computer) -> Void) {
        guard let index = computers.firstIndex(where: { $0.name == name }) else { return }
        body(&computers[index])
        for discovery in discoveries where discovery.running { discovery.report() }
    }

    private func computer(at endpoint: NetworkEndpoint) -> Computer? {
        computers.first {
            let own = NetworkEndpoint(host: $0.host, port: $0.port, kind: endpoint.kind)
            return $0.online && $0.kinds.contains(endpoint.kind) && own.host == endpoint.host && own.serverURL == endpoint.serverURL
        }
    }

    // MARK: Mounting

    func mount(_ url: URL, guest: Bool, allowUI: Bool, readOnly: Bool,
               completion: @escaping @MainActor (Result<URL, NetworkFailure>) -> Void) -> Cancellable? {
        mounts.append(Mount(address: url.absoluteString, guest: guest, signIn: allowUI, readOnly: readOnly))
        let answer = answer(url, allowUI: allowUI)
        return later { [self] in
            if case .success(let point) = answer, case .success(let address) = ServerAddress.parse(url.absoluteString),
               let share = address.share {
                try? FileManager.default.createDirectory(at: point, withIntermediateDirectories: true)
                let source = "//\(address.endpoint.host)\(address.endpoint.port.map { ":\($0)" } ?? "")/\(share)"
                if let mounted = MountedShare(from: source, on: point) { mountTable.append((mounted, point)) }
            }
            completion(answer)
        }
    }

    private func answer(_ url: URL, allowUI: Bool) -> Result<URL, NetworkFailure> {
        guard case .success(let address) = ServerAddress.parse(url.absoluteString) else { return .failure(.other(22)) }
        guard let computer = computer(at: address.endpoint) else { return .failure(.unreachable) }
        // macOS's share chooser (no share in the address): the user cancels it.
        guard let name = address.share else { return .failure(.cancelled) }
        guard let share = computer.shares[name] else { return .failure(.notFound) }
        let allowed = allowUI ? address.user.map { share.users.contains($0) } ?? true : share.guests
        guard allowed else { return .failure(allowUI ? .signInNeeded : .notFound) }
        return .success(folder.appending(path: "mounts/\(computer.host)/\(name)", directoryHint: .isDirectory))
    }

    func unmount(_ point: URL, completion: @escaping @MainActor (Bool) -> Void) {
        let name = point.lastPathComponent
        let done = !busyShares.contains(name)
        if done {
            mountTable.removeAll { $0.point == point }
            ejected.append(name)
        }
        _ = later { completion(done) }
    }

    /// Answers arrive later, as the real ones do; a cancelled one never does.
    private func later(_ work: @escaping @MainActor () -> Void) -> Cancellable {
        let request = Request()
        DispatchQueue.main.async { MainActor.assumeIsolated { if !request.cancelled { work() } } }
        return request
    }

    private final class Request: Cancellable {
        var cancelled = false
        func cancel() { cancelled = true }
    }

    // MARK: Discovery

    private final class Discovery: NetworkDiscovering {
        var onChange: ((Set<NetworkService>) -> Void)?
        private(set) var running = false
        private weak var network: SimulatedNetwork?

        init(_ network: SimulatedNetwork) { self.network = network }

        func start() {
            running = true
            network?.searches += 1
            DispatchQueue.main.async { MainActor.assumeIsolated { self.report() } }
        }

        func stop() { running = false }

        func report() {
            guard running, let network else { return }
            onChange?(Set(network.computers.filter(\.announced).flatMap { computer in
                computer.kinds.map { NetworkService(name: computer.name, kind: $0) }
            }))
        }
    }
}
