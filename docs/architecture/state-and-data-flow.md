# State and data flow

Business truth lives in Application coordinators; everything else is a projection of it. A coordinator publishes one consolidated snapshot per mutation, over one of two publication channels, and every business flow survives interruption.

## Business truth

- Runtime business truth lives in **Application coordinators**, not in SwiftUI views or Infrastructure adapters. The decision and its reasons are in [ADR 0001](../adr/0001-macos-app-as-business-source.md).
- Cross-module callers do not bypass a coordinator: state changes come from events, protocol callbacks, or the coordinator's public methods.
- A coordinator is injected what it does not control and constructs what it owns ([Testability](testability.md)).

## One mutation, one publish

One mutation produces **one consolidated publish** of a snapshot struct, never several independent fields updated in the same call stack. Subscribers see a new snapshot once per mutation. The channel follows the coordinator's isolation:

- **`@Published` snapshot on a `@MainActor` coordinator** (`ObservableObject`): App-layer stores subscribe directly. Reference: `VoiceSessionCoordinator.snapshot`.
- **Subscription method on an actor coordinator**: `makeSnapshotStream()` returns a fresh `AsyncStream` per call, replays the latest snapshot, and fans out each publish; the fan-out rules are in [layer guidance, Stream shape](layer-guidance.md#stream-shape). References: `AgentMonitorCoordinator`, `AgentQuotaCoordinator`, `DeviceFirmwareWorkflowCoordinator`.

In both forms, a high-frequency signal that is not business state, such as the audio level, uses a separate channel and stays out of the snapshot. An App-layer screen model only projects the snapshot into view state; the screen-model contract is in [SlashVibeApp overview](../modules/SlashVibeApp/overview.md#view-state-and-observation).

## Effects do not block the publish

Reduce a mutation to its new state, run the effects it requests, then publish once: a slow effect never delays a publish that is not waiting on it, and subscribers never see a half-applied mutation. Reference: `AgentMonitorCoordinator.ingest` reduces a whole batch, awaits `executeEffects`, then calls `publishSnapshot`.

In App, where a publish can trigger SwiftUI layout, an effect must not synchronously cascade observable updates through the layout path; [SlashVibeApp overview](../modules/SlashVibeApp/overview.md#view-state-and-observation) covers `Task { @MainActor in ... }` deferral and which stores `AppServices` forwards.

## Flows are re-entrant and recoverable

A business flow with several steps survives interruption without a restart.

- A flow whose effect is **irreversible across restarts** records its intent durably before the effect; every other flow converges from what it observes. Both converge after an interruption from the device, the journal, or the file, never from memory of the earlier attempt.
- Every non-terminal state has an exit: complete, cancel, time out, or reconcile.
- Stale work is discarded by a generation or identity check taken before an `await` and validated after it ([layer guidance, section 6](layer-guidance.md#6-concurrency-and-task-lifecycle)), so a superseded attempt cannot write back old state.
- A component behind a suspend/resume gate is usable again once the gate reopens; the stream rules are in [layer guidance, Stream shape](layer-guidance.md#stream-shape).

Two references: the device firmware update workflow writes an activation journal before END, refuses any further install while the journal is pending, and reconciles the pending target from what the device reports ([Device firmware update](../modules/EmbeddedSystemIntegration/device-firmware-update.md)). Agent Monitor writeback records no intent: `CodexIPCApprovalIngress` bumps a generation on every activate and deactivate, drops work whose epoch no longer matches, and rebuilds pending approvals from the coordinator's latest snapshot and the IPC stream.

## Related

- Related: [[adr/0001-macos-app-as-business-source]]
- Related: [[architecture/layer-guidance]]
- Related: [[architecture/testability]]
- Related: [[modules/SlashVibeApplication/overview]]
- Implemented by: `Sources/SlashVibeApplication/AgentMonitoring/AgentMonitorCoordinator.swift`
- Implemented by: `Sources/SlashVibeApplication/Stats/AgentQuotaCoordinator.swift`
- Implemented by: `Sources/SlashVibeApplication/AgentMonitoring/Writeback/CodexIPCApprovalIngress.swift`
- Implemented by: `Sources/SlashVibeApplication/FirmwareUpdate/DeviceFirmwareWorkflowCoordinator.swift`
