import Foundation

/// Contract by which an observation source delivers ordered `[AgentObservation]` to Application (design/reduction.md "Pipeline and Observation").
///
/// Both `AgentMonitorBridgeIngress` and the rollout ingresses (`CodexRolloutIngress` / `ClaudeTranscriptIngress`) conform: the former additionally exposes the
/// `routeUnavailable` surface (`BridgeIngressSource`), while the latter has only `batches`.
/// The Coordinator subscribes to each source's `batches` and reduces in arrival order; arbitration among multiple sources is done automatically by the
/// reducer using `AgentObservationEvidence` and `ObservationPriority` (design/reduction.md "A4 General reduction invariants").
///
/// Placed in Domain: the contract depends only on `AgentObservation` (Domain) and `AsyncStream` (Foundation),
/// so Infra's rollout ingress and Application's bridge ingress can both conform without a cross-layer dependency.
public protocol AgentObservationSource: Sendable {
    var batches: AsyncStream<[AgentObservation]> { get }
}
