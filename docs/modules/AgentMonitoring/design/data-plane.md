# The data plane: what an agent registers

The Application monitoring pipeline knows no agent name. Adding an agent means that Infrastructure implements the interface bundle below and Composition appends one registration. This chapter is the authoritative text for that bundle.

## Data-plane bundle

The monitoring runtime holds one `ProviderDataPlane` per agent. Its fields are Domain protocols. Composition assembles a plane in that agent's branch of `AgentRegistration.make`, an exhaustive switch over `AgentProduct`, and the runtime receives one per registered agent. The product registers every case of `AgentProduct.allCases`:

| Field | Type | Role |
|---|---|---|
| `provider`, `product` | `String`, `AgentProduct` | Identity of the plane |
| `persistedIngress` | `PersistedSessionOwner` | Discovery and observation from the agent's session records |
| `manifestSources` | `[SessionManifestSourceOwner]` | The agent's session lists |
| `viewedSources` | `[SessionViewedSource & MonitoringLifecycle]` | The viewed signal. It may be the same implementation as a manifest owner, so `activate` is idempotent. |
| `evidenceOwner` | `LivenessEvidenceOwner` | Liveness evidence |
| `scanner` | `SessionLivenessScanner` | Stamps and delivers the evidence batches |
| `readOnlySwitch` | optional closure | A read-only agent outside the hook consent set; nil means the consent set decides |
| `attachConsumers`, `activateExtras`, `deactivateExtras`, `shutdownExtras` | closures | Agent-specific wiring. The IPC lane and the quota source go through them. |

- The runtime fails its precondition on a duplicate `provider` id or `product`.
- Consent starts and stops a plane as a whole. `attachConsumers` runs for every plane, consented or not: consumers are wired first, and the producers of a plane start only when it is consented.
- Activation runs in this order: `persistedIngress`, `scanner`, `manifestSources`, `evidenceOwner`, `viewedSources`, extras. Deactivation runs in reverse.
- Claude's branch takes where Claude Code keeps its state, and what it asks the OS about its processes, as inputs (`ClaudeComposition.Inputs`), so a scenario runs the same branch on a sandbox.

## Liveness evidence owner

`LivenessEvidenceOwner` is the evidence family's capability surface: the three-phase lifecycle plus `probeOnce()`, a direct-drive entry for an immediate probe outside the probing cycle. The stream port stays on `SessionLivenessEvidenceSource`. Every plane's evidence owner is one `MergingEvidenceSource`, built on the agent's channel probe ([Liveness evidence source protocol](mechanisms.md#liveness-evidence-source-protocol)).

Zombie-turn death detection does not depend on the evidence owner. The agent process recorded on the turn comes from the hook frame's ancestor chain (`AncestryExecutor`), the process-existence query (`ProcessLaunchTimeQuery`) is injected by the coordinator closure, and the evidence owner only carries probe-binding facts.

## Hook lane declarations

Composition declares three things per agent, and the bridge ingress consumes them without knowing a product name:

- **Adapter**: `HookObservationAdapter`.
- **Yield policy**: `HookLanePolicy` (`Transport/`), the approval yield rule per surface, `[SessionSurface: always | autoDecidedOnly | never]`, default `never`. What each agent declares is in its Live events section.
- **Pairing mechanisms**: `Set<HookPairingMechanism>`. `.toolPermission` is `HookToolPermissionBinder`, one shared instance for all lanes. `.elicitationBatch` is `HookElicitationPairer`, whose per-session and per-turn batch state is held per lane by `AgentMonitorBridgeIngress`.

A blocking release is a transport invariant, decided by `deliveryMode` and never by a product name: a blocking frame that is rejected, that carries no write-back request, or whose write-back request is already bound to another live connection (a route conflict) abandons its connection, so no relay is left waiting. In a route conflict the connection holding the route answers the request; the duplicate connection is released without a decision.

## Ordering stream

When one fact has several sources whose times are not comparable, the producer attaches an in-stream ordering label (`OrderingStream`), and the reducer compares and advances within that stream only (`SessionObservationState.orderingStreams`). An unlabeled observation is compared with the whole-session clock (`latestAcceptedOccurredAt`).

The only value today is `.approvalPolicy`: a policy record read from an agent's session file may arrive later than a live event of the same agent. The reducer therefore carries no branch on the agent for the policy clock.

## Where an agent is registered

Most code that treats agents differently does it in a `switch` over `AgentProduct`, so a new case fails to compile until every such switch handles it. Composition is held the same way: `AgentRegistration.make(product:in:)` has one branch per agent, and the hook specs, hook lanes, data planes, evidence owners and tick registrations are built from `AgentProduct.allCases`. The places below take the agent from a string or a list instead, and an agent missing there builds without a complaint:

| Place | What it holds for an agent | When a new agent is missing |
|---|---|---|
| `RelaySource` and `translate(source:)` in `RelayResponseSerializer` (`SlashVibeAgentBridge`) | The relay's own name of each agent that has hooks, and the reply format for it. `translate` is an exhaustive `switch` over `RelaySource` | The relay refuses the `--source` before it connects and names it on stderr, and the hook ends with the agent's own default behavior. The bridge imports no Domain type, so a `switch` over `AgentProduct` cannot reach it. `AgentHookBridgeRelayTests` runs the relay with the source string of every agent that has hooks, so the miss fails a test. |
| `Provider` in `HookIntegrationStore` | Membership in the consent set. The settings rows are built from `AgentProduct.connection` (`AgentConnectionsCard`), which maps every product to a row with hooks, a read-only row or no row. OpenCode has hooks and no row, because the device dashboard shows none of its sessions | An agent with hooks that is left out has no switch: the plane waits for a consent the user cannot give. A read-only agent needs no entry: it brings its own `readOnlySwitch` |
| `ScreenTaskProviderCode`, selected by `providerCode(for:)` in `AgentMonitorDisplayProjection+AgentEncoding.swift` | The icon identity of a device card, encoded using the [Screen task provider table](../../Device/links/SV-cdc-display-downlink.md#snapshot-downlink-and-acknowledgement) | The switch is exhaustive, so the compiler stops here. The agent needs an existing icon or a new encoding agreed with the firmware. New encodings start with an issue |

The lists that are exhaustive switches over `AgentProduct`, where the compiler stops, are the hook specs and lanes, the data planes, the settings rows (`AgentProduct.connection`), whether the device dashboard shows an agent, which agent the two top slots can show, and `ConformanceHarness.binding`, the adapter of each agent in the shared scenarios.

The shared scenarios run for every agent with a hook lane. `ConformanceHarness.hookScenarioAgents` derives that list, and an agent is left out only by an entry in `hookScenarioExemptions` that states the reason; a test fails when an exemption for a missing sample set meets samples on disk.

## Onboarding criterion

Onboarding a third agent of the hook + file + probe form leaves `SlashVibeApplication/**` with zero diff, and the monitoring path has zero `product ==` or `provider ==` hits outside the Writeback cluster. Today the code meets the criterion for the monitoring path: the three `product ==` checks in `SlashVibeApplication/AgentMonitoring` are all in the write-back files. Two places are not held to it and carry agent differences as code: `HookToolPermissionBinder` maps the product to the lane name (Domain), and the display layers switch on the agent for names, quota ids and prompt display (`SlashVibeApplication/Display`, `SlashVibeApp/Overlays`). `Scripts/checks/check_agent_onboarding.sh` enforces the criterion and runs with the pre-checks of the test runner: one such comparison fails the run. The onboarding flow is in [the process](process.md#how-to-add-an-agent); the declared values of each agent are in [the agent matrix](../agent-matrix.md).

## Related

- Related: [[modules/AgentMonitoring/design]]
- Related: [[modules/AgentMonitoring/agent-matrix]]
- Implemented by: `Sources/SlashVibeApp/Composition/AgentMonitorComposition.swift` (the hook lane, the installer and the shared runtime objects), `Sources/SlashVibeApp/Composition/AgentMonitoringRuntime.swift` (the plane and its lifecycle), `Sources/SlashVibeApp/Composition/AgentRegistration.swift` (one branch per agent: its plane, hooks and resident reads), `Sources/SlashVibeApp/Composition/AgentMonitoringRuntimeComposition.swift` (the runtime and the Island), `Sources/SlashVibeApp/Composition/DisplayComposition.swift` (the display side)
