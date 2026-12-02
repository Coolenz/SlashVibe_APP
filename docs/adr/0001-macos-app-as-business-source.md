# 0001 Mac App as the Business Source of Truth

The Mac app owns all business state; the SlashVibe device only captures input, streams audio, and renders host-projected snapshots.

## Context

Business state cannot live on the device because the device has no access to the macOS focused input field, local AI agent data, Keychain credentials, transcription providers, or system permissions. If both the Mac app and the device maintained independent business state machines, they would diverge on whether an agent is awaiting approval, whether dictation is finalizing, whether text was inserted, or whether a provider is available.

## Decision

The Mac app is the sole source of truth for SlashVibe's business state.

- `VoiceSessionCoordinator` owns voice session state.
- `AgentMonitorCoordinator` owns agent monitoring state.
- `DisplayCoordinator` projects Mac-side state into device display snapshots.

The device handles physical input, audio I/O, rendering, and display caching. It does not infer agent state or run an independent business state machine.

## Consequences

- **Positive**: One copy of business state keeps debugging and replay anchored on the Mac side.
- **Positive**: The device display protocol stays small and stable, carrying semantic snapshots rather than business logic.
- **Positive**: The hardware link can change without rewriting Mac-side coordinators or domain models.
- **Negative**: When the Mac app is not running, the device can only show cached or offline state.
- **Negative**: Device-initiated interactions must round-trip to the Mac app to execute.

## Alternatives Considered

- **Device-side business state machine**: Rejected. The device cannot read local agent data or macOS state directly, and pushing that data down would add privacy and protocol complexity.
- **Dual-end state with synchronization**: Rejected. Conflict resolution is costly and the device has no offline business requirement.

## Related

- Authority: [[modules/EmbeddedSystemIntegration/overview#Hardware bridge]]
- Related: [[modules/VoiceInput/speech-runtime]]
- Implemented by: `Sources/SlashVibeApplication/Display/DisplayCoordinator.swift`
- Implemented by: `Sources/SlashVibeApplication/AgentMonitoring/AgentMonitorCoordinator.swift`
- Implemented by: `Sources/SlashVibeApplication/Voice/VoiceSessionCoordinator.swift`
