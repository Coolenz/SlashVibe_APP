import Foundation

/// Admission + observation owner (exactly one per provider): consumes all of this provider's manifest streams,
/// builds cards through the admission pipeline and follows-reads for observation. The time criterion is unified across the whole chain as "real turn activity" —
/// admission (manifest activity time), renewal (turn-boundary rows) and eviction share the same semantics; load touches
/// (session context rows such as thread_settings_applied / turn_context) do not count as activity.
/// Rendering policy (how many to show, how to order) does not enter this protocol surface and belongs to the presentation layer.
///
/// Manifest re-delivery updates to already-tracked sessions (title / activity time / record path) are not intercepted by the tool-reachability
/// gate — the gate only blocks newly discovered card building. The title is a live value (a user's manual rename arrives with re-delivery,
/// per the `SessionManifestEntry` semantic convention); if the gate blocked updates, a rename that had not yet arrived
/// before the tool was turned off would be lost permanently.
public protocol PersistedSessionOwner: MonitoringLifecycle, AgentObservationSource, RolloutSessionLocationSource {

    /// Whether the user is running an agent program of this provider: a desktop app, or a session in a terminal.
    /// It gates discovery and eviction: a persisted record alone cannot prove a session is alive.
    func isAgentProgramRunning() async -> Bool

    /// Every tracked session with its most recent real activity, covering every tracked state, including a session with manifest
    /// membership but no followable record.
    ///
    /// Empty while deactivated. The eviction round is registered globally by the engine and does not start or stop with the plane;
    /// an empty set is what keeps that round idle and probe-free after the provider is turned off.
    func trackedActivities() async -> [TrackedActivity]

    /// Stop reading the session and drop it from tracking. Nothing reaches the reduction layer: hiding an out-of-window session is
    /// the display formula's freshness term, and the session retires by a liveness miss. A session that is no longer tracked is ignored.
    func stopTracking(_ sessionID: SessionID) async
}

extension PersistedSessionOwner {

    /// Engine 10s over-age eviction, one implementation for every owner (design/read-layer.md "Unified admission and lifecycle").
    /// The decision is `SessionAdmission.evicting`. The agent-program state is read only when something is tracked, so a
    /// deactivated owner probes nothing.
    public func evictStaleSessions(now: Date) async {
        let tracked = await trackedActivities()
        guard !tracked.isEmpty else { return }
        let agentProgramRunning = await isAgentProgramRunning()
        for sessionID in SessionAdmission.evicting(tracked, agentProgramRunning: agentProgramRunning, now: now) {
            await stopTracking(sessionID)
        }
    }
}
