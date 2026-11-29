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

    /// Engine 10s over-age eviction. Contract: idle while deactivated (the eviction beat is registered globally by the engine
    /// and does not start/stop with the plane; the guard is the only read-stop gate for the reachability probe after the provider is turned off);
    /// preceded by the tool-reachability gate (no eviction when all tools are off — persisted records alone cannot prove a session is
    /// alive); criterion = `SessionFreshnessPolicy.windowStale`
    /// (real turn activity: the max of the follow-read boundary renewal value and the manifest activity time), **covering all
    /// tracked states** — including record-less tracking (sessions with manifest membership but no follow-readable record);
    /// a missing activity value = undecidable and not evicted, wait for manifest re-delivery to fill in the value.
    func evictStaleSessions(now: Date) async
}
