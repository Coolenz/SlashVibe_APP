# The data plane: what an agent registers

The Application monitoring pipeline knows no agent name. Adding an agent means that Infrastructure implements the interface bundle below and Composition appends one registration. This chapter is the authoritative text for that bundle.

## Data-plane bundle

The monitoring runtime holds one `ProviderDataPlane` per agent. Its fields are Domain protocols, and `AppDependencies` assembles one plane per agent:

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

## Liveness evidence owner

`LivenessEvidenceOwner` is the evidence family's capability surface: the three-phase lifecycle plus `probeOnce()`, a direct-drive entry for an immediate probe outside the probing cycle. The stream port stays on `SessionLivenessEvidenceSource`.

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

Most code that treats agents differently does it in a `switch` over `AgentProduct`, so a new case fails to compile until every such switch handles it. The places below take the agent from a dictionary, a string or a list instead: an agent missing there builds without a complaint, and fails in the way the last column says.

| Place | What it holds for an agent | When a new agent is missing |
|---|---|---|
| `hookProviderSpecs()` in `AgentComposition` | The install spec: the config file or the plugin files, the managed events, the relay socket | Nothing is installed, and the self-check and the health patrol do not know the agent |
| `sockets` of `HookTransport` | The socket the relay calls for the agent | No listener is opened, so the agent's frames stop at the relay |
| `lanes` of `AgentMonitorBridgeIngress`, declared in `AgentComposition` | The adapter, the yield policy and the pairings | The bridge rejects every frame of the agent |
| `translate(source:)` in `RelayResponseSerializer` (`SlashVibeAgentBridge`) | The reply format, chosen by the source string the relay is started with | The relay writes a diagnostic and exits without a reply, so the hook ends with the agent's own default behavior |
| `Provider` in `HookIntegrationStore`, and the rows of `SettingsContinuousView` | Membership in the consent set, and the switch the user turns | The plane waits for a consent the user cannot give; a read-only agent brings its own `readOnlySwitch` instead |
| `planes` of `AgentMonitoringRuntime`, assembled in `AppDependencies` | The agent's data plane | The runtime does not know the agent |
| `ScreenTaskProviderCode`, selected by `providerCode(for:)` in `AgentMonitorDisplayProjection` | The icon identity of a device card, encoded using the [Screen task provider table](../../Device/links/SV-cdc-display-downlink.md#snapshot-downlink-and-acknowledgement) | The agent needs an existing icon or a new encoding agreed with the firmware. New encodings start with an issue |
| The agent lists of the shared scenarios in `Tests/SlashVibeLogicTests/App/AgentMonitor/Conformance/` | The agents a scenario runs for | The scenario does not run for the agent |

## Onboarding criterion

Onboarding a third agent of the hook + file + probe form leaves `SlashVibeApplication/**` with zero diff, and the monitoring path has zero `product ==` or `provider ==` hits outside the Writeback cluster. Today the code meets the criterion for the monitoring path: the three `product ==` checks in `SlashVibeApplication/AgentMonitoring` are all in the write-back files. Two places are not held to it and carry agent differences as code: `HookToolPermissionBinder` maps the product to the lane name (Domain), and the display layers switch on the agent for names, quota ids and prompt display (`SlashVibeApplication/Display`, `SlashVibeApp/Overlays`). No test enforces the criterion. The onboarding flow is in [the process](process.md#how-to-add-an-agent); the declared values of each agent are in [the agent matrix](../agent-matrix.md).

## Related

- Related: [[modules/AgentMonitoring/design]]
- Related: [[modules/AgentMonitoring/agent-matrix]]
- Implemented by: `Sources/SlashVibeApp/Composition/AgentMonitoringRuntime.swift` (the plane and its lifecycle), `Sources/SlashVibeApp/Composition/AppDependencies.swift` (the four planes), `Sources/SlashVibeApp/Composition/AgentComposition.swift` (hook lanes and owners)
