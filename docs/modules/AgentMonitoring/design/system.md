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

# Part C System collaboration and end-to-end flow

## Current implementation

Agent Monitor works across four targets. The business source of truth is the `AgentPresenceIndex` held by
`AgentMonitorCoordinator` (actor); every mutation publishes a consolidated
`AgentMonitorSnapshot`.

| Module | Responsibility |
|------|------|
| `SlashVibeAgentBridge` | Hook helper executable: stdin JSON → Unix socket; Permission/Question block until resolution |
| `SlashVibeInfrastructure/AgentMonitoring/Transport` | `HookTransport`, `HookJSON` frame parsing |
| `.../Providers/{Claude,Codex}` | Payload parsing, redaction, identity normalization → `AgentObservation` |
| `.../Hooks` | Hook installation, health checks, relay deployment |
| `.../ReadLayer` | Persistent ingress for Codex rollout / Claude transcript and probe evidence sources (`Codex/`, `Claude/` = owner + ingress + `CodexEvidenceSource` / `ClaudeEvidenceSource`); the root = shared primitives such as the tail pool and manifest readers |
| `.../Navigation` | `JumpAnchorExecutor` — the platform implementation of `JumpAnchorExecutionPort` (NSWorkspace / Process / osascript) |
| `.../IPC` | Codex IPC reply client and snapshot / approval / question parsing |
| `.../Liveness` | `*AppRunningDetector` — the platform implementation of `AgentAppRunStateSource` (`NSRunningApplication` GUI-open signal + host process identity) |
| `SlashVibeApplication/AgentMonitoring` | `Ingress/` (bridge ingress, hook lane assembly), `Observation/` (`AgentObservationReducer`, etc.), `Liveness/` (`SessionLivenessScanner` + `LivenessReducer`), `Registry/` (`AgentPresenceIndex` and session bookkeeping), `Projection/` (display gating, snapshots), `Writeback/` |
| `SlashVibeApp/Overlays/AgentIsland` | Island UI and snapshot projection |

Assembly entry: [`AgentComposition.swift`](../../../../Sources/SlashVibeApp/Composition/AgentComposition.swift).

## Bridge ingress (live hook)

```text
Provider CLI/IDE hook
        ↓
agent-hook-bridge (SlashVibeAgentBridge)
        ↓
HookTransport → *ObservationAdapter
        ↓
(if any) register response route
        ↓
AgentMonitorBridgeIngress → AgentMonitorCoordinator
        ↓
AgentObservationReducer → AgentPresenceIndex
```

The adapter is a pure-function boundary: parse, validate, redact, normalize identity; it does **not** hold Session business state.
The Permission→Tool binding is done at the adapter layer (see [A4 Activity](reduction.md#activity)).

## Persisted ingress (Codex rollout / Claude transcript)

For implementation details see [B1](codex.md) / [B2](claude.md). When persisted and live conflict:
a direct event takes precedence over persisted; at the same level failed takes precedence over completed.

## Outbound (writeback / jump / completion)

```text
User Approval / Question submission
        ↓
UserInputWritebackPort (Writeback coordinator)
        ↓
Infrastructure writes back to the Agent (hook relay / Codex IPC follower)
        ↓
writeback succeeds → reducer records resolution → snapshot commit

JumpAnchorExecutionPort → precise jump to terminal / IDE / Codex.app
CompletionNotifier → completion card upsert / remove (user has handled it)
```

- A Codex CLI question: with no response route it is `.sourceOnly` from first display.
  A Codex.app question can be upgraded to `.writeBack` via the IPC lane
  (see [B1](codex.md)).
- The `decision.updatedInput` of Claude AskUserQuestion is a full tool input replacement:
  the relay echoes the original `tool_input.questions`, then merges `answers`; returning only answers is
  rejected by the Claude schema.
- When Writeback returns `.routeUnavailable`, the Application revokes the writeback capability
  within the same user action and publishes a consolidated snapshot.

## Quota and usage observation (side channel)

Quota and token usage do not enter `AgentMonitorSnapshot`; they are a separate side channel; the source of truth in code is
`Sources/**/Stats/` and `Device/Application/Display/`.

- **Shared reduction**: `AgentQuotaCoordinator` (actor) keeps the latest `observedAt` per agentId;
  out-of-order older values do not overwrite; one ingest, one consolidated publish. Domain shapes
  (`SlashVibeDomain/Stats/AgentQuota.swift`): `AgentQuotaWindow` (usedPercent +
  windowMinutes / resetsAt — the UI does not hardcode 5h/weekly copy), `AgentQuotaSource`
  (push protocol, failure = stream termination) + `AgentQuotaError`.
- **Sources**: Codex = app-server `account/rateLimits/read` ([B1](codex.md));
  Claude = statusLine push + Desktop cache ([B2](claude.md)). Failure = all nil, unavailable;
  no balance is fabricated.
- **Island card header row**: the end of the session card's header path row shows the account quota (remaining-balance semantics); data is
  looked up in the quota map by provider, and a snapshot with no main window = the row does not appear (silent contract; the desktop has no prior slot).
- **Embedded projection**: `TokenProviderMetricSnapshot` (`Device/Domain`) is the projection data for the CDC hardware
  display, converted from `AgentQuotaSnapshot` by `AgentQuotaTokenMetricsProjection`,
  so the app-server process and protocol details do not enter the embedded domain. A brief disconnect gets
  stale-while-revalidate at the projection boundary: on failure the old values are still sent, only `isStale` is set (grayed on the screen), and recovery
  clears it automatically; the cache is not written to disk.
- **Runtime-state selection of the two top slots**: `TokenWidgetRuntimeCoordinator` checks run signals every 3s through the unified read
  engine — both running → show both accounts' quotas in turn; only one → its quota
  in the first slot and its monthly usage in the second; neither running → show both monthly usages in turn and hide the brand icons.
  Effective running condition = consent on ∧ process running (either Claude Desktop or CLI counts;
  Codex reuses GUI/CLI detection); a consent change immediately removes the corresponding provider and voids in-flight probes.
  Usage reads only the local statistics that are allowed to be kept and does not activate Session collection.

## Current constraints

- Domain does not read raw JSON, socket offsets, or provider-specific field names.
- Heartbeat / collector health is not disguised as a Session business observation.
- The bridge **must not** auto-deny a Permission because of a timeout.
- When a terminal jump target is invalid, it must not silently fall back to just opening the app.

## Related

- Related: [[modules/AgentMonitoring/design]]
- Implemented by: `Sources/SlashVibeApplication/AgentMonitoring/AgentMonitorCoordinator.swift`
- Implemented by: `Sources/SlashVibeApp/Composition/AgentComposition.swift`
