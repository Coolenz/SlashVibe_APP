# System collaboration

Agent Monitor spans five targets: `SlashVibeAgentBridge`, `SlashVibeDomain`, `SlashVibeInfrastructure`, `SlashVibeApplication` and `SlashVibeApp`. The business source of truth is the `AgentPresenceIndex` held by `AgentMonitorCoordinator` (an actor); every mutation publishes one consolidated `AgentMonitorSnapshot`.

## Module responsibility table

Paths are relative to `Sources/`; a row that starts with `AgentMonitoring/` is under `SlashVibeInfrastructure/`.

| Module | Responsibility |
|---|---|
| `SlashVibeAgentBridge` | The hook relay (product `agent-hook-bridge`, deployed as `hook-relay`): stdin JSON → Unix socket; a frame that needs a decision blocks until the reply |
| `SlashVibeDomain/Host/AgentMonitoring` | The observation and presence model and the ports; the cross-frame pairing (`HookToolPermissionBinder`, `HookElicitationPairer`); the async-question envelope parser (`CodexAsyncQuestionParser`) |
| `AgentMonitoring/Transport` | `HookTransport` and the hook frame types |
| `AgentMonitoring/Providers/{Claude,Codex,OpenCode}` | Payload parsing, validation and identity normalization → `AgentObservation`. Text is trimmed and cut to 1,200 characters (`HookText.sanitized`); nothing is redacted |
| `AgentMonitoring/Hooks` | Hook installation, health checks, relay deployment |
| `AgentMonitoring/ReadLayer` | Persisted ingress for the Codex rollout, the Claude transcript, the OpenCode database and the Grok cache; the reachability detectors, each also its agent's channel probe; and `MergingEvidenceSource`, the evidence source of every agent. The root holds the shared primitives: the tail pool, `RolloutFileLocator`, the directory watchers, the tick engine and the reachability memo |
| `AgentMonitoring/Navigation` | `JumpAnchorExecutor`, the platform implementation of `JumpAnchorExecutionPort` (NSWorkspace / Process / osascript) |
| `AgentMonitoring/IPC` | The Codex IPC reply client and the snapshot, approval and elicitation parsers |
| `AgentMonitoring/Liveness` | `AgentAppRunningDetector`, the platform implementation of `AgentAppRunStateSource` (the `NSRunningApplication` GUI-open signal and the host process identity), and `CodexCLIWindowDetector` |
| `SlashVibeApplication/AgentMonitoring` | `Ingress/`, `Observation/` (the reducers), `Presence/`, `Liveness/`, `Registry/` (`AgentPresenceIndex`), `Projection/`, `Writeback/` |
| `SlashVibeApp/Composition` | Assembly: `AgentMonitorComposition` (the shared runtime objects, the hook lane among them), `AgentRegistration` (one branch per agent: its plane, hooks and resident reads), `AgentMonitoringRuntime`, `AgentMonitoringRuntimeComposition` (the runtime and the Island), `DisplayComposition` (the display side), `AppDependencies` |
| `SlashVibeApp/Overlays/AgentIsland` | The Agent Island and its snapshot projection |

## Bridge ingress (live hook)

```text
Provider hook (CLI or IDE)
        ↓
hook-relay (SlashVibeAgentBridge)
        ↓
HookTransport (Infrastructure) → HookIngestFrame stream
        ↓
AgentMonitorBridgeIngress (Application):
    lane validation → provider adapter → approval yield → cross-frame pairing → route registration
        ↓
AgentMonitorCoordinator.ingest → AgentObservationReducer → AgentPresenceIndex
```

- The adapter (`HookObservationAdapter`) is a pure function that the bridge ingress calls. It parses, validates and normalizes identity, and holds no session state.
- The Permission → Tool binding runs in the bridge ingress through `HookToolPermissionBinder` (see [Activity](reduction.md#activity)).
- A blocking frame that the bridge ingress rejects, or that carries no write-back request, releases its connection (see [the data plane](data-plane.md)).

## Persisted ingress (Codex rollout / Claude transcript)

The agent details are in [codex.md](agents/codex.md) and [claude.md](agents/claude.md). For the same field, the observation with the newer `occurredAt` wins; at equal times a direct event wins over a persisted record (`ObservationPriority`). A terminal turn accepts no second outcome, except the rejudge from `.completed` to `.aborted` (see [Abort](perception.md#abort)).

## Outbound (writeback / jump / completion)

```text
The user submits a decision (approval, answer, plan approval or reminder dismissal)
        ↓
AgentMonitorCoordinator.submit → AgentWritebackCoordinator → UserInputWritebackPort
        ↓
Infrastructure writes back (hook relay reply / Codex IPC follower method)
        ↓
success → the coordinator records the resolution on the request → one snapshot
```

- A Codex native desktop approval is resolved by the source: a successful submit only records that the decision was sent, and the request closes when the desktop snapshot no longer lists it (see [codex-contracts.md](agents/codex-contracts.md)).
- A Codex CLI question has no response route and is `.sourceOnly` from its first display; a Codex desktop question can be upgraded to `.writeBack` by the IPC lane.
- For a Claude `AskUserQuestion`, the hook reply carries the whole tool input: the relay echoes the original `tool_input.questions` and merges the answers in, because Claude rejects the answers alone.
- When a write-back returns `.routeUnavailable`, Application revokes the write-back capability within the same user action and publishes one consolidated snapshot.
- `JumpAnchorExecutionPort` jumps to a terminal tab or pane, a VS Code window, Codex.app, Claude Desktop, the Grok Bot app or an OpenCode TUI (see [JumpAnchor](perception.md#jumpanchor)).
- Completion notifications are one-way: `CompletionNotificationAdapter` feeds `IslandUnreadTracker`. `removeCompletion` is produced when a new main turn replaces the old one, or when a session whose turn is terminal leaves the display set.

## Quota and usage observation (side channel)

Quota and token usage stay out of `AgentMonitorSnapshot`. The types are in `SlashVibeDomain/Host/Stats/` and `SlashVibeApplication/Display/`, the sources in `SlashVibeInfrastructure/Stats/`, the token-usage counter in `AgentMonitoring/ReadLayer/SessionTokenUsageTracker.swift`, and the hardware projection types in `SlashVibeDeviceProtocols/Display/`.

- **Shared reduction.** `AgentQuotaCoordinator` (an actor) keeps the latest `observedAt` per agent id; an older value does not overwrite, and one ingest publishes once. `AgentQuotaWindow` carries `usedPercent`, `windowMinutes` and `resetsAt`, so the UI hardcodes no 5-hour or weekly copy.
- **Sources.** Codex reads the app-server `account/rateLimits/read`; Claude uses the statusLine push plus the Desktop cache. A failed read does not end the stream. Codex yields a windowless snapshot, which reads as unavailable; Claude keeps its unexpired windows and writes its cache to `claude-quota-cache.json`. The two chains are in [codex.md](agents/codex.md) and [claude.md](agents/claude.md).
- **Agent Island card header.** The end of a card's header row shows the account quota, looked up in the quota map by agent.
- **Device projection.** `AgentQuotaTokenMetricsProjection` converts `AgentQuotaSnapshot` into `TokenProviderMetricSnapshot` (`SlashVibeDeviceProtocols`), the data the hardware display shows, so the app-server process and its protocol stay out of the embedded domain. When Codex yields a windowless snapshot, the projection keeps sending the last quota with `isStale` set and clears it on recovery; a windowless Claude snapshot is an authoritative unavailable and is shown as such.
- **The two top slots.** `TokenWidgetRuntimeCoordinator` reads the run signals every 3 seconds through the tick engine and picks what the two slots show. Both agents running: the two accounts' quotas in turn. One running: its quota in the first slot and its monthly usage in the second. Neither running: the two monthly usages in turn, and the brand icons are hidden. Running means consent on and an agent program running, read from the agent's reachability detector: for Claude a `claude` process or the desktop app, for Codex a CLI window or the desktop app. A consent change removes that agent at once and voids in-flight probes. Usage reads only the local statistics and starts no session collection.

## Current constraints

- Heartbeat and collector health are not disguised as a session observation: `SessionObservation` has only `started`, `descriptor`, `jumpAnchor`, `surface`, `approvalPolicy` and `ended`.
- The bridge never auto-denies a permission because of a timeout: a blocking frame waits for the reply and exits without one after 24 hours.

## Related

- Related: [[modules/AgentMonitoring/design]]
- Implemented by: `Sources/SlashVibeApplication/AgentMonitoring/AgentMonitorCoordinator.swift`
- Implemented by: `Sources/SlashVibeApp/Composition/AgentMonitorComposition.swift`
- Implemented by: `Sources/SlashVibeApp/Composition/AgentRegistration.swift`
- Implemented by: `Sources/SlashVibeApp/Composition/DisplayComposition.swift`
- Implemented by: `Sources/SlashVibeApp/Composition/AgentComposition.swift`
