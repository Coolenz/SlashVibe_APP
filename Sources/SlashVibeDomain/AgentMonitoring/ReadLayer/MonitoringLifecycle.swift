import Foundation

/// Three-phase lifecycle of the monitoring components (single definition across the repo):
/// - **activate**: activate or resume. Idempotent; resume = reattach the driver, with in-memory state already present and not rebuilt;
///   already-tracked sessions reattach observation by "replay on discovery" (idempotent for the same turnKey, no duplicate events).
/// - **deactivate**: gated pause. Stops all IO drivers (FSEvents / manifest consumption / tail),
///   keeping in-memory state and the outward stream for resumption. Idempotent.
/// - **shutdown**: process-level termination. Stops drivers + releases resources (watcher / tasks / stream
///   finish). Terminal state; activate cannot be called again.
///
/// Assembly-order constraint (design/mechanisms.md "Startup, pause and exit"): start the stream consumers first, then activate the producers — cold-start batches
/// go into the buffer without loss. The orchestration layer uses a generation number to recognize and discard stale deactivation requests, so that
/// an old deactivation does not harm a new round of activation.
public protocol MonitoringLifecycle: Sendable {
    func activate() async
    func deactivate() async
    func shutdown() async
}

/// Engine-cadence reconciliation: idempotently re-deliver all manifest entries / fallback re-read. Dual mission: self-healing for FSEvents
/// dropped events; the carrier of gate re-evaluation when the tool is opened later (gated-out entries are re-evaluated on re-delivery).
public protocol ManifestReconciliation: Sendable {
    func reconcile() async
}
