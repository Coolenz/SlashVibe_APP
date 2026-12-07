import Foundation
import SlashVibeDomain

/// A session the evidence of one round covers: the session, and the record file the agent follows for it when it follows one.
public struct LivenessProbeTarget: Sendable, Equatable {
    public let sessionID: SessionID
    public let recordURL: URL?

    public init(sessionID: SessionID, recordURL: URL?) {
        self.sessionID = sessionID
        self.recordURL = recordURL
    }

    /// The tracked sessions and records of a location source, for the agents whose evidence covers what the ingress follows.
    public static func tracked(by mapping: any RolloutSessionLocationSource) async -> [LivenessProbeTarget] {
        await mapping.mappedRolloutFiles().map { LivenessProbeTarget(sessionID: $0.key, recordURL: $0.value) }
    }
}

/// The channels of one round for one session, in the order the agent declares them.
public struct SessionProbeResult: Sendable, Equatable {
    public let sessionID: SessionID
    public let channels: [ProbeResult]

    public init(sessionID: SessionID, channels: [ProbeResult]) {
        self.sessionID = sessionID
        self.channels = channels
    }

    /// The one verdict of the session for the round: the channels merged in their declared order.
    public var liveness: MergedLiveness {
        ProbeMerge.merge(channels)
    }
}

/// What an agent supplies to `MergingEvidenceSource` (design/mechanisms.md "Liveness evidence source protocol"): for the sessions of one
/// round, one result per channel, in the order the agent declares. The order is the binding preference: when two channels hold a session,
/// the first one binds it.
///
/// The probe reads the agent's reachability detector and starts no process probe of its own ([Process probes](
/// design/mechanisms.md#process-probes)). It holds no lifecycle state and judges no presence: that is the shell's and the reducer's part.
public protocol ChannelProbe: Sendable {
    /// The channel results of the round, one per target.
    func probe(_ targets: [LivenessProbeTarget]) async -> [SessionProbeResult]
}
