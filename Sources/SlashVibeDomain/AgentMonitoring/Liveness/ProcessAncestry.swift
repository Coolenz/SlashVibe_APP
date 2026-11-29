import Foundation

/// One link in the ancestry chain (design/reduction.md "Pipeline and Observation"):
/// process identity + matching material for origin determination. `command` is the full command line — agents like claude
/// run as node scripts, so the executable name is only node, and the origin profile
/// calibrates by command-line substring.
public struct AncestorProcess: Sendable, Equatable {
    public let pid: Int32
    public let launchTime: Date?
    public let executable: String
    public let command: String

    public init(
        pid: Int32,
        launchTime: Date? = nil,
        executable: String,
        command: String
    ) {
        precondition(pid > 0, "process PID must be positive")
        precondition(!executable.isEmpty, "executable must be named")
        self.pid = pid
        self.launchTime = launchTime
        self.executable = executable
        self.command = command
    }
}

/// The parent-process chain of the hook sender process, going up from the sender process itself; shared by origin determination (`OriginProfile`)
/// and the emitter heartbeat (the emitterHeartbeat probe channel). The anchor is the kernel process table, not
/// any self-reported field.
public struct ProcessAncestry: Sendable, Equatable {
    /// Chain depth limit: the cost of walking the chain is bounded; if too deep, stop at the chain already collected.
    public static let maximumDepth = 12

    /// Chain head = the sender process itself (hook relay), followed by each parent process level by level.
    public let chain: [AncestorProcess]

    public init(chain: [AncestorProcess]) {
        precondition(!chain.isEmpty, "ancestry must contain at least the emitter")
        precondition(chain.count <= Self.maximumDepth, "ancestry exceeds the bounded walk depth")
        self.chain = chain
    }
}

extension ProcessAncestry: CustomStringConvertible {
    /// Compact rendering for lineage diagnostic logs: node = pid/executable name/command line (command line truncated to 160 characters),
    /// nodes joined by " <- ". The origin-calibration corpus greps this rendering directly.
    public var description: String {
        chain.map { node in
            let command = node.command.count > 160
                ? String(node.command.prefix(160)) + "…"
                : node.command
            return "\(node.pid)/\(node.executable)/\(command)"
        }
        .joined(separator: " <- ")
    }
}
