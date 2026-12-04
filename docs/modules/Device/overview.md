# Device (Mac Embedded Domain)

## Responsibilities

The Mac app is the single business source of truth for Agent Monitor, voice sessions, waiting interactions, and Screen display content. The Device domain projects those states onto the hardware and converts hardware input, audio, and device status into existing Application intents.

| Layer | Owns | Does not own |
| --- | --- | --- |
| Domain | Endpoint facts, binding generation, capability profile, semantic projection and receipts | CDC, serial port, CRC, MTU, retries |
| Application | Agent/Token/Waiting/Voice projection, input reduction, settings and OTA orchestration | Wire encoding and physical ports |
| DeviceClient | Host-side IPC client for the six device ports, projection publishing, maintenance driving | Opening the Screen serial port |
| DeviceRuntimeCore | Screen CDC transport, sessions, and the six capability port implementations in the subprocess | App business orchestration |
| Infrastructure | Remote firmware staging, UAC2 audio capture/output, host display power monitoring | Screen CDC physical connection |
| Composition | Creating and sharing the IPC client and helper supervisor; wiring ports to coordinators | Opening the Screen serial port |

Code lives in the matching capability folders of `SlashVibe{Domain,Application,Infrastructure}` and in the `SlashVibeDevice*` targets. Outside Mac scope: AW firmware development, classifying AW-internal JL_BIS/BIG/LE Audio under Mac endpoint transport, and P4 firmware builds or factory flashing.

### Document map

| Topic | Where to go |
| --- | --- |
| Wire format (`usb-pw-hdlc-v1`) | [wire-protocols.md](wire-protocols.md) |
| CDC display downlink, snapshot transactions, host state | [SV-cdc-display-downlink.md](links/SV-cdc-display-downlink.md) |
| Keys, joystick, host chat scrolling, UAC2 audio, Screen dictation | [controller-input-interface.md](links/controller-input-interface.md) |
| Subprocess runtime latency and recovery SLOs, and the local IPC v1 contract | [device-runtime-performance.md](runtime/device-runtime-performance.md), [device-runtime-ipc-v1.md](runtime/device-runtime-ipc-v1.md) |
| Device settings, custom cue sounds, TX battery and connection check | [device-settings.md](device-settings.md) |
| Wired pairing and wireless Hall calibration | [device-initialization.md](device-initialization.md) |
| Firmware install, recovery, manifests, and update distribution | [device-firmware-update.md](device-firmware-update.md), [update-distribution.md](update-distribution.md) |

Third-party device plugins (process lifecycle, PluginLink, package format, and KEY4 display source switching) live in [Plugins overview](../Plugins/overview.md). Device session list ordering lives in `AgentSessionOrdering.swift` and `SessionListOrderingMemory.swift`.

## Core Contract

### Endpoint model

- `LogicalEndpointID` identifies the business endpoint; `DeviceInstanceIdentity` identifies the current physical instance. Identity, trust, role, binding generation, status, and capabilities are independent facts.
- `nil trust` means unknown; `nil features` means no capability evidence for the current binding; a non-`nil` empty set means the device explicitly reported zero capabilities.
- A disconnect or new binding invalidates all ACKs, input, status, and projection receipts from the prior connection, session, or generation.
- Even when a new binding reports READY immediately, the Screen snapshot is rebuilt and sent fresh rather than inheriting old content. A READY refresh within the same binding preserves the original completion-time boundary.
- Application consumes semantic receipts; Screen CDC ACK timeouts and transport retries stay inside the device subprocess.

### Device bridge

The device subprocess `slashvibe-device-runtime` constructs one `CDCTransport` at startup and shares it across all six IPC service ports (runtime, projection, settings, debug, maintenance, and pluginDisplay) — one Screen serial connection, one read loop, and one serialized writer, with the underlying file descriptor owned by `POSIXCDCConnection` ([subprocess wiring](../../../Sources/SlashVibeDeviceRuntime/main.swift), [CDC transport](../../../Sources/SlashVibeDeviceRuntimeCore/Transport/CDCTransport.swift)).

In the host app, `AppDependencies` creates `DeviceRuntimeIPCClient` (providing the six ports to coordinators) and `DeviceRuntimeHelperSupervisor` (launching, restarting with backoff, and shutting down the helper). Without a Screen connected, host voice and Agent features continue normally. A helper crash is handled as a device disconnect; after backoff restart, the client replays `runtime.start` on the new session ([App wiring](../../../Sources/SlashVibeApp/Composition/AppDependencies.swift), [IPC v1](runtime/device-runtime-ipc-v1.md)).

| Link and direction | Transport path | Receiver |
| --- | --- | --- |
| Display snapshot, Token, Waiting, voice state downlink | `DisplayCoordinator` → `DeviceRuntimeIPCProjectionPublisher` → projection port → Screen CDC | ESP32-P4 Screen |
| Keys, joystick, and semantic action uplink | Screen CDC → runtime port inbound event stream | `DisplayCoordinator` dispatches key routing, host scrolling, and session open/return |
| Screen 32 kHz mono microphone audio | V6 UAC2 `SV Mic` → CoreAudio (`UACAudioInputSource`) | Host dictation (`VoiceSessionCoordinator`) and plugin mic distribution (`DeviceMicStreamFanout`) |
| Plugin speaker PCM downlink | Device slot holder → PluginLink (`0x03`) → `UACSpeakerOutput` → CoreAudio | V6 UAC2 speaker `SV Speaker` |
| P4 / TX / RX firmware OTA | Device settings page or `slashvibe-device-bridge` CLI → update coordinator → maintenance port → Screen CDC | P4 receives and applies updates; settings page or CLI reads status |

`AgentComposition` wires projection, Screen input, and firmware update coordinators; `PhysicalControlComposition` wires physical-control event sources and audio sources. A maintenance session holds the Screen connection exclusively and voids all runtime writes; external serial tools must wait until the app quits and releases the serial port.

> [!NOTE]
> **Audio troubleshooting (device counters)**: send `SVDBG:HOSTLINK AUDIO_DIAGNOSTICS` on address 4 for microphone supply counters (`i2s_frames`, `underflows`, `mic_data_packets`), or `SVDBG:STATUS AUDIO` for three lines (`SVDBG:MIC`, `SVDBG:MIC_PCM`, `SVDBG:MIC_SPEAKER`). Quit the app first to release the serial port.

### Screen link and Application workflows

- `CDCSessionBinding` is an immutable per-operation session/generation/source token. Capability handlers call `CDCRuntimeGateway.acquireLease()` to validate ready state, maintenance state, and binding inside the runtime lock and obtain a short-lived `CDCRuntimeLease`; handlers never touch the serial connection, IOKit, POSIX, reader, or writer directly.
- `SlashVibeDeviceProtocols` holds wire DTOs, payload codecs (`USBHDLC/`, `USBSnapshotCodec`), CRC, and pw_hdlc framing. In-flight snapshots, latest pending content, and the confirmed baseline live in the host's `DeviceRuntimeIPCProjectionPublisher`; the subprocess only writes fragments and forwards device results.
- `DisplayCoordinator` acts as façade and orchestrator: `ScreenInputRouter` handles key gestures, `HostSessionHandoffCoordinator` handles open/return focus races, `ScreenQuestionWorkflow` handles question drafts and submission compensation, and `DisplaySnapshotScheduler` handles snapshot debounce and drain.

### CDC runtime state ownership

[ADR 0009](../../adr/0009-device-runtime-process-isolation.md) isolates Screen CDC into the stateless device subprocess (first connection and crash restart are isomorphic; the helper loads `SlashVibeDeviceRuntimeCore.framework` via `@executable_path/../../Frameworks`).

| Host-side owner | Exclusive state | Does not own |
| --- | --- | --- |
| `DeviceRuntimeHelperSupervisor` | Helper start, backoff restart, coupling with host exit | Device session and connection truth |
| `DeviceRuntimeIPCClient` | `runtime.start` replay memo and in-flight requests across six ports | Device connection, binding, and capability truth |

| Subprocess owner | Exclusive state | Does not own |
| --- | --- | --- |
| `CDCTransport` | Discovery, single FD/connection, read loop and frame decoding, ownership epoch, session/generation, global sequence, reconnect, maintenance handoff | Business pending table, snapshot retries, settings response stream |
| `CDCControlMessageClient` | Request IDs, in-flight control requests, and event stream on one serial connection | Connection lifecycle (resets with `CDCTransport`) |
| `CDCRuntimeGateway` | Stateless; issues/validates immutable leases and performs fenced writes or reconnect requests | Wire mapping, retry policy, pending state, OTA workflow |
| `CDCSettingsHandler` | Settings response stream and CONFIG send entry | Session/generation and connection state |
| `CDCInspectionHandler` | Pending inspection/restart responses | Serial port or reconnect |
| `CDCProjectionHandler` | Batched snapshot fragment writes with inter-fragment yields | In-flight snapshot and baseline (host publisher), connection truth |
| `CDCInboundChannel` | Input/interaction dedup history and admission | Runtime freshness, Application business routing |
| `CDCFirmwareMaintenanceState` | Pure state for maintenance reservation and borrowed ownership lease | Physical open/close, writer transition, OTA workflow |

- **Fixed lock order:** `ownershipTransitionLock -> short-lived stateLock -> serialized writer`. Handlers never reference each other or nest locks. Inside an `NSLock` critical section, never `await`, call test hooks, invoke external closures, or `yield` a stream — form an immutable decision under lock, unlock, then `yield`.
- **Session reset sequence:** revoke the write permit, advance generation, and clear session inside the runtime lock; after unlocking, settle handshake and sound waiters, invalidate LED and inspection handlers, and reset the inbound channel so old waiters converge cleanly and old retries cannot write to a new connection.
- **Single physical owner:** keep discovery, connection, read loop, writer, and maintenance ownership handoff unified inside `CDCTransport`; never split out a second opener, reader, writer, or session authority to reduce line count.

## Related

- Depends on: [[adr/0001-macos-app-as-business-source]]
- Depends on: [[adr/0009-device-runtime-process-isolation]]
- Depends on: [[adr/0010-host-device-contract-separation]]
- Related: [[modules/VoiceInput/audio-capture]]
- Related: [[modules/Plugins/overview]]
- Implemented by: the `SlashVibeDevice*` targets and matching device subdirectories under `SlashVibe{Domain,Application,Infrastructure}`
- Tests: `Tests/SlashVibeTests/Device/`, `Tests/SlashVibeLogicTests/Device/`
