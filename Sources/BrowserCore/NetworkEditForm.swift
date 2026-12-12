import Foundation

/// 048 FR-030–FR-032: the edit form of a computer or a share as data: what its fields start with, what is wrong with
/// them, and what Save changes. The fields start with the values in use, the found ones included; a Name, Host or Port
/// left as found (or emptied) isn't saved as a change. The app only draws it.
public struct NetworkEditForm: Sendable, Equatable {
    public enum Subject: Sendable, Equatable {
        /// F7: a computer by address.
        case newComputer
        case computer(NetworkComputer)
        case share(NetworkShare, computer: NetworkComputer)
    }

    public enum Connect: Sendable, Equatable, Hashable, CaseIterable { case sameAsComputer, guest, user }

    public enum Problem: Sendable, Equatable { case host, port, user, kind }

    public let subject: Subject
    /// Where the computer answers now, as found (nil: not looked up yet), or a share's address.
    public private(set) var found: NetworkEndpoint?
    public var name = ""
    public var host = ""
    public var port = ""
    public var kind = NetworkKind.smb
    public var connect = Connect.guest
    public var user = ""
    public var readOnly = false
    public var pinned = false

    public init(_ subject: Subject, found: NetworkEndpoint? = nil) {
        self.subject = subject
        self.found = found
        switch subject {
        case .newComputer:
            break
        case .computer(let computer):
            kind = computer.preferred
            name = computer.title
            defer { fillFound() }
            guard let record = computer.record else { return }
            host = record.host ?? ""
            port = record.port.map(String.init) ?? ""
            pinned = record.pinned
            setConnect(record.connectAs)
        case .share(let share, _):
            connect = .sameAsComputer
            name = share.record?.name ?? share.name
            guard let record = share.record else { return }
            readOnly = record.readOnly
            pinned = record.pinned
            if let connectAs = record.connectAs { setConnect(connectAs) }
        }
    }

    /// The empty address fields take the found values. A port belongs to its protocol.
    private mutating func fillFound() {
        guard isFound, let found, Self.trimmed(host).isEmpty else { return }
        host = found.host
        if Self.trimmed(port).isEmpty, found.kind == kind { port = found.port.map(String.init) ?? "" }
    }

    /// The computer was looked up while the form shows; what was typed stays.
    public mutating func lookedUp(_ endpoint: NetworkEndpoint) {
        found = endpoint
        fillFound()
    }

    /// Another protocol: the found port goes with the protocol it was found for.
    public mutating func choose(_ kind: NetworkKind) {
        guard kind != self.kind else { return }
        self.kind = kind
        guard isFound, let found, let foundPort = found.port, hostIsFound else { return }
        if kind == found.kind {
            if Self.trimmed(port).isEmpty { port = String(foundPort) }
        } else if Self.trimmed(port) == String(foundPort) {
            port = ""
        }
    }

    private mutating func setConnect(_ connectAs: ConnectAs) {
        switch connectAs {
        case .guest: connect = .guest
        case .user(let name): (connect, user) = (.user, name)
        }
    }

    public var isShare: Bool { if case .share = subject { true } else { false } }

    /// A computer Bonjour found: its address may stay empty, and "Use found values" is offered.
    public var isFound: Bool {
        if case .computer(let computer) = subject { computer.record?.isAdded != true } else { false }
    }

    public var choices: [Connect] { isShare ? Connect.allCases : [.guest, .user] }

    /// The host is the computer's own: emptied, or the one found.
    private var hostIsFound: Bool {
        let host = NetworkEndpoint.normalized(Self.trimmed(host))
        return isFound && (host.isEmpty || host == found?.host)
    }

    /// The protocols on offer: what the computer offers, or both once another address is typed.
    public var kinds: Set<NetworkKind> {
        if case .computer(let computer) = subject, hostIsFound { return computer.kinds }
        return Set(NetworkKind.allCases)
    }

    /// A share that is mounted now: the changes apply at its next mount (FR-021).
    public var isMounted: Bool { if case .share(let share, _) = subject { share.isMounted } else { false } }

    /// "Use found values" has something to put back.
    public var hasOwnAddress: Bool {
        var reset = self
        reset.useFoundValues()
        return isFound && (Self.trimmed(host) != reset.host || Self.trimmed(port) != reset.port || kind != reset.kind)
    }

    public mutating func useFoundValues() {
        guard isFound, case .computer(let computer) = subject else { return }
        host = ""
        port = ""
        kind = computer.offered
        fillFound()
    }

    // MARK: Rules (FR-032)

    static func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// A name as it is saved: one line, bounded; nil when empty.
    static func cleanName(_ text: String) -> String? {
        let line = text.components(separatedBy: .newlines).joined(separator: " ")
        let clean = String(trimmed(line).prefix(SavedPlaces.maxNameLength))
        return clean.isEmpty ? nil : clean
    }

    /// A host name or an IPv4 address: no scheme, port, user or path.
    static func isHost(_ text: String) -> Bool {
        !NetworkEndpoint.normalized(text).isEmpty && text.count <= 253
            && !text.contains { $0.isWhitespace || "/:@?#%\\[]".contains($0) }
    }

    /// The first thing that keeps Save off.
    public var problem: Problem? {
        if !isShare {
            let host = Self.trimmed(host), port = Self.trimmed(port)
            if host.isEmpty ? !isFound : !Self.isHost(host) { return .host }
            if !port.isEmpty, !(Int(port).map { (1...65535).contains($0) } ?? false) { return .port }
            if !kinds.contains(kind) { return .kind }
        }
        if connect == .user {
            let user = Self.cleanName(user)
            // A colon would read as a password in the address.
            if user == nil || user!.contains(":") { return .user }
        }
        return nil
    }

    // MARK: Save

    private var connectAs: ConnectAs? {
        switch connect {
        case .sameAsComputer: nil
        case .guest: .guest
        case .user: Self.cleanName(user).map(ConnectAs.user) ?? .guest
        }
    }

    /// The change Save makes. False when there is no room (FR-004) or the form has a problem.
    public func apply(to places: inout SavedPlaces) -> Bool {
        guard problem == nil else { return false }
        switch subject {
        case .newComputer:
            var record = SavedComputer()
            fill(&record)
            return places.add(record)
        case .computer(let computer):
            return places.change(computer, endpoint: found) { record in
                fill(&record)
                return true
            }
        case .share(let share, let computer):
            return places.change(computer, endpoint: found) { record in
                record.changeShare(share.name) {
                    $0.rename(to: name)
                    $0.connectAs = connectAs
                    $0.readOnly = readOnly
                    $0.pinned = pinned
                }
            }
        }
    }

    private func fill(_ record: inout SavedComputer) {
        // Its own name (an added computer's is its host) is not a change.
        if case .computer(let computer) = subject, Self.cleanName(name) == computer.name {
            record.rename(to: "")
        } else {
            record.rename(to: name)
        }
        record.host = hostIsFound ? nil : NetworkEndpoint.normalized(Self.trimmed(host))
        record.port = Int(Self.trimmed(port))
        if hostIsFound, record.port == found?.port { record.port = nil }
        // The protocol found is not a change; with an address of its own the protocol is always said.
        if case .computer(let computer) = subject, isFound, record.host == nil, kind == computer.offered {
            record.kind = nil
        } else {
            record.kind = kind
        }
        record.connectAs = connectAs ?? .guest
        record.pinned = pinned
    }
}
