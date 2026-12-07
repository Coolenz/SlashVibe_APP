import Foundation

/// The rules an ingress follows to start and stop tracking a discovered session. Pure decisions shared by every agent
/// (design/read-layer.md "Unified admission and lifecycle"): the ingress supplies the facts and carries out the result.
public enum SessionAdmission {

    /// What an ingress does with a session entry its index delivers.
    public enum Decision: Sendable, Equatable {
        /// The session is tracked: apply the re-delivered values.
        case refreshTracked
        /// The session is new and an agent program is running: judge the agent's own discovery condition.
        case discover
        /// The session is new and no agent program is running: nothing is built, and the next re-delivery decides again.
        case wait
    }

    /// The agent-program-running gate. A persisted record alone cannot prove a session is alive, so a new session is discovered
    /// only while the user runs an agent program; a tracked session is refreshed whatever the agent programs do.
    ///
    /// `agentProgramRunning` is read only for an entry that is not tracked, so refreshing tracked sessions never probes.
    public static func decide(
        isTracked: Bool,
        agentProgramRunning: @Sendable () async -> Bool
    ) async -> Decision {
        if isTracked { return .refreshTracked }
        return await agentProgramRunning() ? .discover : .wait
    }

    /// The sessions whose reading stops in an over-age round: past the activity window, and only while an agent program is running.
    /// A persisted record alone cannot prove a session is alive, so with no agent program running nothing stops reading.
    public static func evicting(
        _ tracked: [TrackedActivity],
        agentProgramRunning: Bool,
        now: Date,
        freshness: SessionFreshnessPolicy = SessionFreshnessPolicy()
    ) -> [SessionID] {
        guard agentProgramRunning else { return [] }
        return tracked.compactMap { activity in
            guard let lastActivityAt = activity.lastActivityAt,
                  freshness.windowStale(lastActivityAt, now: now) else { return nil }
            return activity.sessionID
        }
    }
}
