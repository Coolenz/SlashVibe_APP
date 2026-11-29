import Foundation
import SlashVibeDomain

/// Observation processing record Application keeps for one Session (content-side reconciliation bookkeeping).
///
/// Business content exists only in `AgentPresence`; this keeps the information needed to judge how new or old the content is. Presence facts
/// (presence facts, probe binding) are not here — they live in the presence table (`SessionPresenceRecord`),
/// joined to the content table by sessionID (design/perception.md "A2.1 Bookkeeping").
/// turnStates is synced with the keys of `AgentPresence.turns` — one entry per turn (main turn + subagent turns).
public struct SessionObservationState: Sendable, Equatable {
    /// Fact time of the most recently accepted observation (content ordering: an earlier event is treated as stale).
    public var latestAcceptedOccurredAt: Date

    public var titlePriority: ObservationPriority?
    public var workingDirectoryPriority: ObservationPriority?
    public var jumpAnchorPriority: ObservationPriority?
    /// In-stream clock: observations carrying the `orderingStream` marker are each compared and advanced on their own (times across sources
    /// are not comparable — a rollout policy record can arrive later than an IPC real-time event).
    public var orderingStreams: [OrderingStream: Date]

    /// Observation processing records of all turns; keys are synced with AgentPresence.turns.
    public var turnStates: [TurnID: TurnObservationState]

    public init(
        latestAcceptedOccurredAt: Date,
        titlePriority: ObservationPriority? = nil,
        workingDirectoryPriority: ObservationPriority? = nil,
        jumpAnchorPriority: ObservationPriority? = nil,
        orderingStreams: [OrderingStream: Date] = [:],
        turnStates: [TurnID: TurnObservationState] = [:]
    ) {
        self.latestAcceptedOccurredAt = latestAcceptedOccurredAt
        self.titlePriority = titlePriority
        self.workingDirectoryPriority = workingDirectoryPriority
        self.jumpAnchorPriority = jumpAnchorPriority
        self.orderingStreams = orderingStreams
        self.turnStates = turnStates
    }
}
