import Foundation

/// Domain types for Agent quota observation. A source observation (host-side IPC source of truth), distinct from the embedded
/// hardware display's projection `TokenProviderMetricSnapshot` (CDC projection, a separate concern). See
/// `docs/modules/AgentMonitoring/design/agents/codex.md` "Side channels" for details.
///
/// Read from the Codex app-server (`account/rateLimits/read`); the parser also accepts the desktop
/// `account/rateLimits/updated` broadcast. No fallback, and with no data it is hidden.

/// A single quota window (primary = 5h, secondary = weekly, Codex semantics).
/// `windowMinutes` carries the real duration, and the UI does not hard-code 5h/weekly copy.
public struct AgentQuotaWindow: Sendable, Equatable {
    /// 0...100 (rate_limits `used_percent`).
    public var usedPercent: Double
    public var windowMinutes: Int?
    public var resetsAt: Date?

    public init(usedPercent: Double, windowMinutes: Int? = nil, resetsAt: Date? = nil) {
        self.usedPercent = usedPercent
        self.windowMinutes = windowMinutes
        self.resetsAt = resetsAt
    }
}

/// A quota observation of an agent at a point in time. An all-optional field being nil = unavailable (no subscription / no IPC push /
/// parse failure); the UI hides it directly and does not send a degraded value.
public struct AgentQuotaSnapshot: Sendable, Equatable {
    public var agentId: String
    public var observedAt: Date
    public var primary: AgentQuotaWindow?
    public var secondary: AgentQuotaWindow?
    public var credits: Double?
    public var planType: String?

    public init(
        agentId: String,
        observedAt: Date,
        primary: AgentQuotaWindow? = nil,
        secondary: AgentQuotaWindow? = nil,
        credits: Double? = nil,
        planType: String? = nil
    ) {
        self.agentId = agentId
        self.observedAt = observedAt
        self.primary = primary
        self.secondary = secondary
        self.credits = credits
        self.planType = planType
    }
}

/// A collection of snapshots indexed by agentId (the payload of the Coordinator's single consolidated publish).
public struct AgentQuotaSnapshotMap: Sendable, Equatable {
    public var byAgent: [String: AgentQuotaSnapshot]

    public init(_ byAgent: [String: AgentQuotaSnapshot] = [:]) {
        self.byAgent = byAgent
    }

    public subscript(agentId: String) -> AgentQuotaSnapshot? {
        byAgent[agentId]
    }

    public static let empty = AgentQuotaSnapshotMap()
}

/// Push semantics: the source keeps producing snapshots; failure = stream termination, and the consumer hides the badge.
public protocol AgentQuotaSource: Sendable {
    var snapshots: AsyncStream<AgentQuotaSnapshot> { get }
}

/// Boundary failure vocabulary (the Infra adapter maps connection/decoding failures at the boundary for diagnostics; the stream does not throw).
public enum AgentQuotaError: Error, Sendable, Equatable {
    case connectionLost
    case decodeFailed
    case authRequired
}
