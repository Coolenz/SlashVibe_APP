---
doc_type: architecture
status: accepted
project: slashvibe
scope: module
module: AgentMonitoring
tags:
  - agent-monitor
  - domain
---

# Part A7 Provider monitoring contract (provider plane)

## A7 Provider monitoring contract (provider plane)

> Goal: the Application monitoring pipeline has zero awareness of provider names; adding a new provider =
> Infrastructure implements the interface bundle + Composition appends one registration. This section is the authoritative text.

- **Monitoring data-plane bundle** (Composition `ProviderDataPlane`, field types = Domain protocols):
  `product` + `persistedIngress: PersistedSessionOwner` +
  `manifestSources: [SessionManifestSourceOwner]` +
  `viewedSources: [SessionViewedSource & MonitoringLifecycle]` (read signal;
  may be the same implementation as the manifest owner, activate is idempotent) + `evidenceOwner:
  LivenessEvidenceOwner` + `scanner` + attach/extras closures (provider-specific
  wiring; the IPC lane and quota source still go through closures). Runtime holds the `planes`
  registry (duplicate product / provider id `preconditionFailure`), and consent starts and stops
  the bundle as a whole.
- **`LivenessEvidenceOwner`** (`Liveness/`): evidence-family capability surface = three-phase lifecycle +
  `probeOnce()` (a direct-drive entry for an immediate probe outside the probing cycle). The stream port is still carried by
  `SessionLivenessEvidenceSource`; orchestration polymorphism uses this protocol, and the App layer no longer patches the protocol with a
  retroactive extension. Zombie-turn death detection does not depend on the evidence owner: the agent
  process recorded on the turn comes from the hook frame ancestor chain (the bridge ingress's `AncestryExecutor`), and the process existence
  query (`ProcessLaunchTimeQuery`) is injected by the coordinator closure; the evidence owner only carries
  probe-binding facts.
- **Three hook lane declarations** (declared per provider by Composition, consumed generically by the bridge ingress,
  and the ingress does not know product names):
  - adapter: `HookObservationAdapter`;
  - `HookLanePolicy` (`Transport/`): the approval yield rule matrix
    `[SessionSurface: always | autoDecidedOnly | never]`, default never. Codex
    declares `{gui: always, unknown: always, cli: autoDecidedOnly}`, and Claude is all
    never (B4: only Codex has this policy);
  - `pairingMechanisms: Set<HookPairingMechanism>`: `.toolPermission` =
    `HookToolPermissionBinder`, `.elicitationBatch` = `HookElicitationPairer`
    (Domain pairs the batch; Application's `ClaudeElicitationTracker` maintains the per-session/turn batch state).
  - **Blocking release is a transport invariant**: a frame with `deliveryMode == .blocking`
    that is rejected or has no writeBack request always abandons the connection (no ownerless relay may be left waiting), decided by
    `deliveryMode` and not by product name.
- **Observation ordering stream `OrderingStream`** (`Observation/`): when the same fact has multiple sources and cross-source
  times are not comparable, the producer attaches an in-stream ordering label, and the reducer compares and advances only within the stream
  (`SessionObservationState.orderingStreams`); unlabeled observations are compared against the whole-session clock
  (`latestAcceptedOccurredAt`). The current value is `.approvalPolicy` (Codex rollout
  policy records may arrive later than IPC real-time events), so the reducer carries no
  `product == .codex` policy-clock branch.
- **Onboarding criterion**: when a hypothetical third provider (hook + file + probe form) is onboarded,
  `SlashVibeApplication/**` has zero diff; `product ==` / `provider ==` inside the monitoring path
  has zero hits (except the Writeback cluster). For the onboarding flow and per-provider declared values see
  [providers.md](../providers.md).

## Related

- Related: [[modules/AgentMonitoring/design]]
- Related: [[modules/AgentMonitoring/providers]]
- Implemented by: `Sources/SlashVibeApp/Composition/AgentComposition.swift`
