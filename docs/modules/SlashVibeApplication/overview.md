---
doc_type: architecture
status: accepted
project: slashvibe
scope: module
module: SlashVibeApplication
tags:
  - application-layer
  - coordinators
---

# SlashVibeApplication

## Responsibilities

`SlashVibeApplication` is the orchestration layer. It organizes the input, transcription, publishing, memory and Agent observation provided by domain protocols into testable state machines.

Main responsibilities today:

- `VoiceSessionCoordinator`: voice session lifecycle, single snapshot publishing, delivery and usage-counter writes.
- `AgentMonitorCoordinator`: Agent observation reduction, `AgentPresenceIndex`, permission/Question write-back orchestration.
- `DisplayCoordinator`: projects Mac-side state into `DisplaySnapshot`, publishes it through `DisplayProjectionPort`, and advances the applied version on the device's commit notifications; the production implementation is `DeviceRuntimeIPCProjectionPublisher` of `SlashVibeDeviceClient`, wired up by `AgentComposition` and injected, and `start()` is called unconditionally at app launch.
- `UserDictionaryCoordinator` / `DictationHistoryCoordinator` / `HomeStatsCoordinator` and similar support the orchestration of dictionary entries, dictation history and usage statistics.

## Out of scope

This module is not responsible for:

- System APIs such as macOS permissions, Accessibility, Controller UART/POSIX, AVFoundation.
- HTTP/WebSocket implementations of network providers.
- Infrastructure details such as SQLite and file-system scanning.
- SwiftUI views, the menu bar controller and app lifecycle wiring.

These capabilities are provided by `SlashVibeInfrastructure` or `SlashVibeApp` and injected through protocols.

## Core contract

The core contract of `SlashVibeApplication` is "depend only on abstractions, not on adapters":

- Upstream input enters through protocols such as `HardwareEventSource`, `AudioInputSource` and `AgentCollector`.
- Downstream output is emitted through protocols such as `TranscriptPublishPort`.
- A coordinator exposes `@Published` state for the UI or other coordinators to subscribe to.

Cross-module callers must not bypass a coordinator to modify its state directly. State changes should come from events, protocol callbacks or explicit public methods.

## Key state

- Main voice state: `VoiceSessionState` (6 states) + `VoiceSessionSnapshot` (single snapshot) + `PushToTalkMode` + `SpeechFailure`; the audio level is an independent high-frequency stream and does not enter the snapshot.
- Agent state: `AgentMonitorSnapshot` (the `AgentPresence` collection), pending UserInput, completion notifications.
- Embedded screen state: `DisplayCoordinator.connectionState`, `displayState`, `lastSnapshot` (stays disconnected while the transport is not started).

All of this state is the current runtime fact. The UI may read it but should not write local UI state back as the business source of truth.

## Dependency direction

See the target dependency matrix in the global AGENTS.md "Module Boundaries" (the single copy) and the long-form expansion in [layer-guidance](../../architecture/layer-guidance.md).

## Directory structure

```text
Sources/SlashVibeApplication/
  Voice/              # VoiceSessionCoordinator, VoiceCaptureSessionRunner, VoiceCompletionDecider
  AgentMonitoring/    # AgentMonitorCoordinator, reducer, route runtime
  Display/    # Host-side DisplayCoordinator port adapters (VoiceSessionCoordinator+Display.swift)
  Dictionary/         # UserDictionaryCoordinator
  Records/            # DictationHistoryCoordinator, dictation transcription retry engine
  Stats/              # HomeStatsCoordinator, AgentQuotaCoordinator

Sources/SlashVibeApplication/
  Display/    # DisplayCoordinator, DefaultDisplayProjector, Device port protocols
  DeviceEndpoint/    # Endpoint store / reducer / policy, the simulated device endpoint (SimulatedDevice)
  FirmwareUpdate/     # Screen OTA Application coordinator
```

## Change notes

- When adding a state machine branch, add coordinator tests first, especially for failure, cancellation, timeout and permission paths.
- When adding a cross-module field, update the corresponding `docs/modules/<capability>/` or `docs/architecture/` document at the same time.
- Do not hardcode API keys, paths or provider-private protocols in a coordinator.
- When starting async tasks in an `@MainActor` coordinator, maintain cancellation and re-entry rules so that an old session does not write back into a new session.

## Related

- Related: [[modules/VoiceInput/speech-runtime]]
- Related: [[modules/EmbeddedSystemIntegration/overview#Hardware bridge]]
- Implemented by: `Sources/SlashVibeApplication/Voice/VoiceSessionCoordinator.swift`
- Related: [[modules/AgentMonitoring/overview]]
- Implemented by: `Sources/SlashVibeApplication/AgentMonitoring/AgentMonitorCoordinator.swift`
- Implemented by: `Sources/SlashVibeApplication/Display/DisplayCoordinator.swift`
