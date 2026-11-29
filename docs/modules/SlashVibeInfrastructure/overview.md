---
doc_type: architecture
status: accepted
project: slashvibe
scope: module
module: SlashVibeInfrastructure
tags:
  - infrastructure
  - adapters
  - providers
---

# SlashVibeInfrastructure

## Responsibilities

`SlashVibeInfrastructure` implements the domain protocols and connects macOS, local files, hardware, and external services to the application layer.

Current main responsibilities:

- Audio and input adapters: the built-in microphone, the V6's UAC2 microphone (identified by USB identity), the device speaker's CoreAudio output (`UACSpeakerOutput`), file audio, and hotkeys.
- Text publishing: writing into the focused input field driven by Accessibility and CGEvent.
- Agent monitor adapters: Unix socket transport, provider hook lifecycle / normalizer, response route registry, session/process persistence, and terminal jump executor. Reduction and display projection do not belong to this layer.
- Cloud speech adapters: `SpeechCapabilitiesClient` (capability discovery), `CloudSpeechSessionStarter` / `CloudSpeechSessionClient` (ASR WebSocket; polish is done inside the server-side session, with no standalone polish client).
- Host-side adapters for the embedded Screen: Screen alert sound asset preparation `AVFoundationScreenSoundAssetPreparer` and display power capture `HostDisplayPowerMonitor` (the data enters the device runtime through the host-state feed line of the device companion layer). The Screen link, projection encoding, and runtime live in the device-side family (ADR 0010, ADR 0012), not in this module.
- Credential adapter: `LocalCredentialStore` (UserDefaults storage of JWT tokens).
- Usage stats adapter: the local SQLite file, schema, and monthly-bucket upsert of `SQLiteUsageStatsStore`; business orchestration is written by the application coordinator and read by the app screen model.
- SlashVibe Cloud auth: `SlashVibeAuthSession` (token source + refresh single-flight) and `AuthenticatedURLSession` (Bearer layer for HTTP/WS handshakes); see [Backend Auth Layer](../Auth/backend-auth.md).

## Non-responsibilities

This module is not responsible for:

- Deciding when a voice session starts or ends.
- Deciding how the Agent dashboard is ordered into user-facing semantics.
- Holding SwiftUI page state.
- Acting as the business orchestration layer for usage stats.

Infrastructure may record adapter-level logs and errors, but it should not become the business source of truth.

## Core Contract

The contract of `SlashVibeInfrastructure` is "implement the protocols and hide external details":

- Expose `SlashVibeDomain` protocols to the application layer.
- Convert external providers' private responses into unified domain events.
- Contain macOS permissions, TCC, hardware connections, and file-system details inside adapters.
- On failure, throw meaningful errors or emit diagnostic events, and never make callers depend on a provider's private error format.

## Key State

Infrastructure may hold adapter-local state, for example:

- Engine state for audio capture and output (`SystemMicCaptureSource`, `UACAudioInputSource`, `UACSpeakerOutput`).
- Collector reader offsets and health stats.
- Local credential read results.

This state is used only for adapter operation and diagnostics. State displayed across modules should be converted into domain types, such as `TranscriptEvent`, `CollectorHealthSnapshot`, and `ScreenConnectionState`.

## Dependency Direction

See the target dependency matrix in "Module Boundaries" of the global AGENTS.md (the only copy) and the long-form expansion in [layer-guidance](../../architecture/layer-guidance.md).

## Directory Structure

Within the target, subdirectories are split by adapter type:

```text
Sources/SlashVibeInfrastructure/
  Voice/           # Cloud speech sessions (CloudSpeechSessionStarter, CloudSpeechSessionClient, SpeechCapabilitiesClient), scene rules, focused input field publishing
    Audio/         # Microphone, file audio, PCM utilities
    SpeechPlugin/  # Process sessions of speech recognition plugins
    SceneRouting/  # Scene rule loading, screen and Accessibility scene capture
  Auth/            # Local credentials, SlashVibeAuthSession, AuthenticatedURLSession
  AgentMonitoring/  # hook transport, provider adapter, hook install, rollout ingress, jump
  Dictionary/      # SQLiteUserDictionaryStore, entry import file reading
  Records/         # Dictation records SQLite store, audio recording / playback / waveform, feedback reporting
  Stats/           # SQLiteUsageStatsStore, usage-stats schema / upsert helpers
  Storage/         # AppSQLiteDatabase and shared schema / migrations (Dictionary / Records / Stats)
  Logging/         # SlashVibeLog, SpeechDebugLog
  Concurrency/     # Concurrency utilities such as StreamFanout
  Hardware/        # Host-side input sources (Screen buttons, global hotkeys, keyboard test source) and the merged hardware event source
  HostEnvironment/ # Permissions, login items, foreground app tracking, host paths and endpoint configuration, display power, file leases
  WindowSwitch/    # System window switching implementation

Sources/SlashVibeInfrastructure/
  Voice/Audio/          # Generic CoreAudio enumeration, UAC product identification, device description and capture
  FirmwareUpdate/       # Bundled firmware catalog, firmware artifact parsing, activation archive and journal
  Display/      # DefaultDisplaySnapshotBuilder, screen alert sound asset preparation, host session jump and session scroll adapters
```

`AudioInputDeviceCatalog` and `SystemMicCaptureSource` are the generic Host implementation, providing CoreAudio
enumeration, device UID lookup, and format reading. `SlashVibeUACDeviceCatalog` consumes the generic catalog and uses a standalone device description
to carry the USB product identity; `UACAudioInputSource` captures using the identification result: the dictation of the Screen's voice key and the plugin microphone distribution
each hold one instance, with output sample rates equal to the voice setting's value and a fixed 16 kHz respectively. `UACSpeakerOutput` uses the same identification result
to find a device with an output stream, and binds the PCM sent by the plugin to it for playback. None of these change the system default microphone,
the system default output, device selection, or the audio fallback policy.

## Notes for Changes

- When adding a provider, first confirm whether it should output prerecorded or live events, then map them into the unified `TranscriptEvent`.
- The existence of an adapter file does not mean the app enables it by default; the default composition is as defined in `Sources/SlashVibeApp/AppShell/SlashVibeApp.swift`.
- When adding a hardware or file bridge, the path, permission, and TCC behavior must be written into the corresponding pitfall or infra document.
- Any field that may contain local paths, command lines, or credentials must not enter the embedded Screen's regular payload.
- The local credential storage keys (service/account) are a stable external boundary, and migration must be assessed before changing them.
- Usage statistics live in [Usage Stats](usage-stats-system.md); there is no separate memory store.
- An adapter's fallback behavior should be explicit: whether it reports an error, degrades, skips, or continues the main flow.

## Related

- Related: [[modules/Auth/backend-auth]]
- Related: [[modules/VoiceInput/speech-runtime]]
- Related: [[modules/EmbeddedSystemIntegration/overview#Hardware bridge]]
- Related: [[modules/SlashVibeInfrastructure/usage-stats-system]]
- Implemented by: `Sources/SlashVibeInfrastructure/`
