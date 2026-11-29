---
doc_type: adr
status: accepted
project: slashvibe
tags:
  - hardware
  - embedded-display
  - macos
---

# Mac App as the Business Source of Truth

## Status

Accepted.

## Context

SlashVibe includes a macOS menu bar app, the MC v1 physical control board, an optional embedded screen end, and a multi-Agent monitor. The hardware side can capture input, transmit audio and (in the future) render display snapshots, but it cannot stably access the macOS focused input field, local AI agent files, Keychain credentials, transcription providers and permission state.

If the screen end or the control board each maintains its own business state, multiple sources of truth appear: whether an Agent is waiting for authorization, whether voice is finalizing, whether text has been published, whether a provider is available can all conflict with each other.

## Decision

The Mac app is the sole source of truth for SlashVibe's current business state.

- `VoiceSessionCoordinator` holds the voice session source of truth.
- `AgentMonitorCoordinator` holds the Agent dashboard source of truth.
- `DisplayCoordinator` only projects Mac-side state into Screen snapshots.

The controller and the Screen end are responsible for input, forwarding, rendering and necessary caching. They do not re-infer Agent state and do not keep an independent business state machine.

## Consequences

Benefits:

- There is only one copy of business state, and debugging and replay both follow the Mac side.
- The Screen-end protocol can stay small and stable, receiving only semantic snapshots.
- The hardware link can be replaced, and the Mac-side coordinators and domain model need not be rewritten accordingly.

Costs:

- When the Mac app is not running, the Screen end can only show cached or offline/recovering state.
- Complex interactions on the Screen end must be sent back to the Mac app for execution, and business decisions cannot be completed locally.
- Integration testing with the device must watch both the Mac-side logs and the transport state.

## Alternatives Considered

- The Screen end maintains the Agent state machine: rejected. It cannot reliably read the local agent's raw data, and would introduce privacy and protocol complexity.
- The control board drives voice business directly: rejected. The control board can only provide low-latency input and audio, and is unsuited to handling providers, permissions and publishing.
- All three ends each maintain state and then sync: rejected. Sync conflicts are costly, and the current MVP has no offline business requirement.

## Related

- Authority: [[modules/EmbeddedSystemIntegration/overview#Hardware bridge]]
- Related: [[modules/VoiceInput/speech-runtime]]
- Implemented by: `Sources/SlashVibeApplication/Display/DisplayCoordinator.swift`
- Implemented by: `Sources/SlashVibeApplication/AgentMonitoring/AgentMonitorCoordinator.swift`
- Implemented by: `Sources/SlashVibeApplication/Voice/VoiceSessionCoordinator.swift`
