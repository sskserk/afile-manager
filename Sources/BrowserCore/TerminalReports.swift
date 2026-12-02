import Foundation

/// OSC 7, "the shell's current folder" (012): `file://host/path`, percent-encoded.
public enum OSC7 {
    /// The absolute path in an OSC 7 payload, or nil when it isn't a local file URL.
    public static func path(fromPayload payload: String, localHosts: Set<String> = OSC7.localHosts) -> String? {
        guard payload.hasPrefix("file://") else { return nil }
        let rest = payload.dropFirst("file://".count)
        guard let slash = rest.firstIndex(of: "/") else { return nil }
        let host = String(rest[..<slash]).lowercased()
        guard host.isEmpty || localHosts.contains(host) else { return nil }
        let encoded = String(rest[slash...])
        guard let path = encoded.removingPercentEncoding, path.hasPrefix("/"),
              !path.unicodeScalars.contains(where: ShellQuote.isControl) else { return nil }
        return path.trimmingTrailingSlash
    }

    /// `localhost` and this Mac's names, lowercased (a shell reports `$HOST`, which is
    /// `gethostname`). `ProcessInfo.hostName` is not used: it may resolve names over the network
    /// (Constitution III; found by 013's network grep).
    public static var localHosts: Set<String> {
        var names: Set<String> = ["localhost"]
        var buffer = [CChar](repeating: 0, count: 256)
        if gethostname(&buffer, buffer.count) == 0 {
            let name = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self).lowercased()
            names.insert(name)
            if let short = name.split(separator: ".").first { names.insert(String(short)) }
        }
        return names
    }
}

/// OSC 133 semantic prompt marks (012) sent by the session's shell hooks.
public enum PromptMark: Sendable, Equatable {
    /// `A`: a prompt is being drawn; the shell is idle.
    case promptStart
    /// `C`: a command started.
    case commandStart
    /// `D[;status]`: the command ended.
    case commandEnd(status: Int?)

    /// Parses an OSC 133 payload (the part after `133;`). `B` and unknown marks give nil.
    public init?(payload: String) {
        let fields = payload.split(separator: ";", omittingEmptySubsequences: false)
        switch fields.first {
        case "A": self = .promptStart
        case "C": self = .commandStart
        case "D":
            let status = fields.count > 1 ? Int(fields[1]) : nil
            self = .commandEnd(status: status)
        default: return nil
        }
    }
}

/// The zsh hook's private report (OSC 7701, `follow=1`): the follow handler is in place (012, 016).
public enum FollowCapability {
    public static func isSupported(payload: String) -> Bool {
        payload.split(separator: ";").contains("follow=1")
    }
}
