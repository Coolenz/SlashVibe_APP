import Foundation

/// Ordering stream of observations: when the same fact has multiple async sources whose times are not comparable across sources, the producer tags a stream,
/// and the reducer compares and advances the clock only within a stream (`SessionObservationState.orderingStreams`);
/// untagged observations are compared against the whole-session clock (`latestAcceptedOccurredAt`).
public enum OrderingStream: String, Sendable, Hashable, Codable {
    /// Approval-mode snapshot: the policy record of a Codex rollout can arrive later than the IPC real-time event,
    /// is not comparable with the whole-session clock, and is compared only with the previous policy record.
    case approvalPolicy
}
