import Foundation

/// Capability surface of the evidence-family owner: the stream port (`SessionLivenessEvidenceSource`) only carries the evidence stream,
/// and this protocol supplies the other two capabilities the orchestration layer needs — the three-phase lifecycle and an immediate off-cadence probe.
/// Direct-drive paths outside the engine cadence (App activation, Island peek) call
/// `probeOnce()` polymorphically via this protocol; the actor serializes it to be mutually exclusive with the cadence tick.
public protocol LivenessEvidenceOwner: MonitoringLifecycle {
    /// One immediate off-cadence probe; in the deactivated state the implementation idles by itself.
    func probeOnce() async
}
