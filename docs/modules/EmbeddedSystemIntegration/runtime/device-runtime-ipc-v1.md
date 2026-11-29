---
doc_type: architecture
status: draft
project: slashvibe
scope: module
module: EmbeddedSystemIntegration
tags:
  - device-runtime
  - process-isolation
  - ipc
---

# Device Runtime IPC v1

Local IPC contract between the host app (client) and the device runtime subprocess `slashvibe-device-runtime` (server). For the hosting model and motivation see [ADR 0009](../../../adr/0009-device-runtime-process-isolation.md); for the process isolation and module layout see the [isolation plan](device-runtime-isolation-plan.md). The implementation is in `Sources/SlashVibeDeviceProtocols/DeviceRuntimeIPC/`.

This is a host-internal contract, and this repo (this file) is the authority; the cross-device wire it transports is `usb-pw-hdlc-v1`, implemented in `Sources/SlashVibeDeviceProtocols/USBHDLC/`. Change discipline follows the Protocols process: update this spec and the version record first, then the Swift implementation, and keep the test vectors in sync.

## Connection and Handshake

- Transport: Unix domain socket. When the host starts the subprocess, it injects this run's socket path as a launch argument; the path is random, and the directory and socket permissions are 0600.
- After connecting, the host sends `hello` first; the subprocess replies `helloAck` (carrying a capability snapshot), or replies with an `unsupportedVersion` error and closes the connection. No other message is accepted before the handshake completes.
- If either side's process exits: the socket closes, in-flight requests fail with `connClosed`, and the `connectionStates` stream additionally emits `disconnected`. The host supervisor restarts the subprocess with backoff and reconnects with a new socket path (`hello` re-handshake, `runtime.start` replayed from the host-side record); streams exposed by the client survive helper restarts and end only on an explicit shutdown. A helper crash is equivalent to a device disconnect, and consumers take the existing disconnect/reconnect path (ADR 0009, "lifecycle bound to the host, no resident service"). On an explicit host shutdown, sessions are closed first and then the process is terminated; the helper exits on its own via the normal path.

## Frame Format

Binary outer frame, little-endian, 8-byte header:

```text
offset  size  field
0       4     payloadLength (excludes the header; limit 1 MiB; exceeding it is a protocol error and the connection is dropped)
4       1     channel
5       1     kind
6       2     reserved (must be 0)
8       …     payload
```

| channel | Purpose | Encoding |
|---|---|---|
| 0 control | Request / response (JSON envelope), bidirectional: host→subprocess is op calls, subprocess→host is `cli.*` reverse requests | JSON |
| 1 events | Stream events from subprocess → host (JSON envelope) | JSON |

Everything is JSON-encoded (binary payloads are already base64 strings at the Domain Codable layer); localhost bandwidth is not a concern, and the trade-off buys directly readable packet captures. The device's live recording and playback go over UAC2; audio does not pass through this IPC.

## control Channel: Request / Response

```json
{"id":"<uuid>","op":"runtime.start","args":{…}}          // host → subprocess
{"id":"<uuid>","op":"cli.screenOta","args":{…}}          // subprocess → host (reverse request)
{"id":"<uuid>","ok":true,"result":{…}}                    // response (back to the initiating side)
{"id":"<uuid>","ok":false,"error":{"code":"timeout","domainTag":"…","detail":"…"}}
```

The envelope structure is the same in both directions; the direction is distinguished by the sender/receiver side (a frame carrying `op` received on the control channel is a reverse request). Request ids are minted independently by each side (UUID) and do not collide. The reverse-request catalog has a single family:

| op | Args / result (Domain type) | Purpose |
|---|---|---|
| `cli.screenOta` | `ScreenFirmwareUpdateControlRequest` → `ScreenFirmwareUpdateControlResponse` | Forwarding of the CLI OTA control plane (the helper serves the socket on a fixed path; the business handler is on the host App side) |
| `cli.screenDebug` | `ScreenDebugControlRequest` → `ScreenDebugControlResponse` | Forwarding of the CLI debug control plane (same as above) |

The field schema of `args` / `result` is authoritatively the Codable encoding of the Domain types; this spec only registers the op catalog and the referenced Domain types, and does not duplicate field tables.

### op Catalog

| op | Args / result (Domain type) | Corresponding port method |
|---|---|---|
| `runtime.start` / `runtime.stop` | — | `ScreenRuntimeTransport` |
| `runtime.sendInputCommand` | `ScreenInputEventKind` | Same as above |
| `runtime.sendHostDisplayState` | state + `expectedGeneration` | Merged into the original direct call of the port family (HostStateRelay) |
| `runtime.sendUserActionResult` | `USBUserActionResult` + `expectedGeneration` | `ScreenUserActionResultPort`: results of opening a session, answering, and going back to the previous question are returned to the device via address 1; writes are rejected after a generation change |
| `runtime.sendOtherDictationResult` | `USBOtherDictationResult` + `expectedGeneration` | `ScreenOtherDictationResultPort`: the round-start confirmation and final state of Other inline dictation are sent back via `0x29` on address 1; writes are rejected after a generation change |
| `runtime.sendRecordingState` | `USBRecordingState` + `expectedGeneration` | A direct call outside the port family (the sending end of RecordingStateRelay): the start and stop of dictation capture are notified to the device via `0x2A` on address 1; writes are rejected after a generation change |
| `projection.currentProjectionContext` | `EndpointBindingGeneration` → `CDCProjectionContext?` | `DisplayProjectionTransport` |
| `projection.publishProjection` | `[ScreenPacketFrame]` (fragments of one snapshot, already-encoded opaque bytes) + context → `DisplayProjectionReceipt` | Same as above. Returns once the fragments are written, without waiting for the device result |
| `settings.sendSettingsCommand` | `ScreenSettingsCommand` | `ScreenSettingsTransport` |
| `settings.uploadSoundAsset` | slot + pcm (≤ 320 KB, single op, not chunked) + requestID | Same as above |
| `settings.clearSoundAsset` | slot + requestID | Same as above |
| `debug.queryRunningFirmwareHealth` / `.queryRunningFirmwareVersion` / `.inspectScreenDebug` | See `ScreenDebugTransport` | `ScreenDebugTransport` |
| `debug.readTXBattery` | → `TXBatteryObservation` (`USBTXBattery` sample + binding generation) | `TXBatterySource`: `TX/status.battery.read` on address 2. If the device's `sys.protocol.list` does not include this method, it ends with `unsupportedCapability` and no request is sent |
| `debug.requestInputDiagnostics` | — | The tutorial polling call of the original direct transport (the response flows back via the events channel) |
| `debug.requestBoardLED` | `enabled: Bool?` → `ScreenLEDObservation` | LED control of the original direct transport (`ScreenLEDPort`) |
| `maintenance.acquireSession` | → sessionId | `FirmwareMaintenanceSessionStarter` |
| `maintenance.inspectCurrentDevice` / `.restartCurrentDevice` | See `ScreenFirmwareDeviceInspector` / `Restarting` | Maintenance port |
| `maintenance.queryRunningFirmwareVersion` | — → version string | `DeviceLightMaintenanceSource`: a single `diag.firmware.read` on address 2, completed under the runtime write permit, without creating a maintenance session |
| `maintenance.queryControllerUSB` | — → `ControllerUSBObservation` | Same as above: one `SVDBG:TXUSB STATUS` line on address 4 |
| `maintenance.queryMicStatus` | `DeviceFirmwareTarget` → `MicFirmwareObservation` | Same as above: a single `controllerStatus` / `receiverStatus` on address 5 |
| `otaSession.sendRequest` | sessionId + `USBMaintenanceRequest` (with data up to 519 bytes, single op, not chunked) | `FirmwareMaintenanceSession.send`: one maintenance request on address 5 |
| `otaSession.sendDebugCommand` | sessionId + command (one per frame, no newline inside the frame) | `FirmwareMaintenanceSession.send(debugCommand:)`: one debug command on address 4 |
| `otaSession.release` | sessionId | `FirmwareMaintenanceSession.release` |
| `pluginDisplay.startSession` | — | `PluginDisplaySessionLifecycle`: `display.mode.set(streaming)` on address 2; returns only after the device confirms; on failure it ends with `domainError`, with `domainTag` being the case name of `PluginDisplaySessionError` |
| `pluginDisplay.submitFrame` | jpeg (≤ 320 KiB, single op, not chunked; the response comes after the vendor bulk write completes) | Same as above: one full-screen image is written out through the Vendor interface |
| `pluginDisplay.stopSession` | — | Same as above: after wrapping up in-flight writes, switches the device back to `agent_monitor`; if the switch is not confirmed by the device, only a log is written |

Capability-type properties (`supportsFragmentation`, `supportsBidirectionalEvents`, `hasCurrentProjectionBinding`) have no op: they go into `helloAck.capabilities`, and changes are delivered through the `capabilities` stream on the events channel.

The cross-wire representation of the `context` of the two projection ops is a glue DTO (`sessionID` + `generation` + `deviceInfo`) and does not carry `CDCSessionBinding.source` (in-process identity): the client side rebuilds the binding from the proxy object identity, and after a helper restart the new proxy invalidates every old context, with semantics consistent with in-process. The in-flight snapshot, the latest pending content, and the confirmed baseline all live in the host's publisher; the helper keeps no snapshot state.

## events Channel: Stream Events

```json
{"stream":"connectionStates","payload":{…}}
{"stream":"inboundEvents","payload":{…},"dropped":3}
```

| stream | payload (Domain type) | Client rebuild policy |
|---|---|---|
| `connectionStates` | `ScreenConnectionState` | latest-wins |
| `capabilities` | Capability snapshot (same as helloAck) | latest-wins |
| `inboundEvents` | `ScreenInboundObservation` | Bounded drop-oldest; `dropped` is the server-side overflow gap count. The device's key edges, joystick directions, host scroll requests, navigation changes, input-state invalidation, user actions, TX battery change notifications and KEY4 display source switch requests are all in this one stream |
| `settingsResponses` | `ScreenSettingsResponse` | Bounded drop-oldest |
| `firmwareSessionEvents` | sessionId + `FirmwareMaintenanceSessionEvent` (text lines on address 4, maintenance results on address 5, connection events) | Bounded drop-oldest per sessionId |
| `projectionResults` | `DisplaySnapshotResult` (`USBSnapshotResult` + binding generation) | Bounded drop-oldest; the device's commit (`0x7e`) or rejection (`0x7f`) of an already-sent snapshot is forwarded as-is by the subprocess, and the host matches the in-flight one by generation, snapshot number, target version and digest |
| `inputDiagnostics` | `ScreenDebugInputDiagnosticsObservation` | Bounded drop-oldest; the device reports only after the host requests `debug.requestInputDiagnostics`, with no steady-state traffic |
| `pluginInputEvents` | `DevicePluginDisplayInputEvent` | Bounded drop-oldest; the payload carries no session identity. Produced only while the device is showing a plugin screen: key edges of KEY1-3 and joystick direction changes in the address 1 input state, with one reset sent first when entering streaming. The plugin input routing consumes them in order (for semantics see "Input event channel" in plugin-link-v1) |
| `displayChannelStates` | `DisplayChannel` | latest-wins; the device's current display channel: `plugin` when the display mode is `streaming`, otherwise `monitor`. Sent once when the display mode is confirmed by the device and differs from the previous one; after the handshake the current channel is sent once more, which the host relies on to re-establish a channel it invalidated when the device was lost |

The server maintains a bounded send queue per channel: events overflow is dropped according to that stream's policy and `dropped` is filled back. Sending on any channel of the server never blocks the CDC read loop.

## Error Model

| code | Semantics |
|---|---|
| `timeout` | The request exceeded the IPC-layer time limit (in flight at the subprocess with no reply) |
| `connClosed` | The subprocess exited or the socket disconnected; in-flight requests are terminated |
| `capacityExceeded` | The pending queue on the subprocess side is full (aligned with the existing `waiterCapacityExceeded` semantics) |
| `unsupportedVersion` | hello version mismatch; the connection is closed immediately |
| `unknownOp` / `invalidPayload` | The op does not exist / payload decoding failed |
| `notReady` | The port is semantically not ready (e.g. no device connected) |
| `domainError` | A forwarded Domain error, with `domainTag` carrying the error case name; each side maintains its own tag ↔ Domain error mapping table |

## Logging and Troubleshooting

Logs for session lifecycle and restarts land on the same filter on both sides: subsystem `com.slashvibe.desktop`, category `devicePlugin` (shared with the plugin display surface).

- Live: `./Scripts/dev/dev_log.sh devicePlugin`
- After the fact: `/usr/bin/log show --last 1d --predicate 'subsystem == "com.slashvibe.desktop" AND category == "devicePlugin"'`

Evidence lines are notice and above. `notice` is the default level of os_log; it is persisted to disk and denotes facts that must leave a trace; `error` denotes failure. `info` goes only into the in-memory ring buffer and cannot be found after the fact (see unified log CLI pitfalls).

> [!WARNING]
> **The persisted type of `LogLevel.warning` is error, not default**: os_log has no warning level, and `Logger.warning` and `Logger.error` write the same type. To "persist but not count as a failure" only `notice` works.

| Log line | Side | Level | Meaning |
|---|---|---|---|
| `deviceRuntime.helper boot` | helper | notice | Process entry; the starting point when it dies during startup |
| `ipc.session start side=helper` | helper | notice | hello validation passed, session usable |
| `ipc.handshake rejected side=helper reason=…` | helper | error | hello missing or version mismatch; the connection is closed immediately |
| `ipc.accept failed side=helper errno=…` | helper | error | accept on the listening socket failed |
| `ipc.session start side=host session=#n` | host | notice | Handshake complete; `session` is the n-th connection within this process |
| `ipc.handshake failed side=host session=#n reason=…` | host | error | The handshake request failed (timeout or connection closed) |
| `ipc.session end side=<host\|helper> …` | both sides | see table below | Exactly one per session on each side |
| `ipc.write failed` / `ipc.write overlap` / `ipc.write slow` | both sides | error / warning / notice | Write failure; concurrent writes on the same fd; a single write exceeding 100 ms |
| `deviceRuntime.helper started pid=… attempt=#n` | host supervisor | notice | The n-th launch and handshake succeeded; `attempt` is the launch sequence number within this process |
| `deviceRuntime.helper exited unexpectedly pid=… exit=… attempt=#n next_in_ms=…` | host supervisor | error | The helper from the n-th launch exited unexpectedly; `exit=signal(9) "Killed: 9"` or `exit=code(1)` |
| `deviceRuntime.helper launch failed pid=… attempt=#n reason=… next_in_ms=…` | host supervisor | error | The handshake did not complete within the time limit after the n-th launch |
| `deviceRuntime.helper stderr pid=… <raw text>` | host supervisor | notice | The helper's stderr forwarded verbatim; the cause of a startup failure is here, as well as by-design fallback notes |

`cause` of `ipc.session end`:

| cause | Level | Meaning |
|---|---|---|
| `peerClosed` | notice | The peer closed the socket |
| `readFailed errno=N` | notice | Read error |
| `frameDecode` | error | Frame header validation failed: the byte stream is corrupted or misaligned, and this connection can no longer locate frame boundaries |
| `controlFrameUndecodable` | error | The control frame payload is neither a request nor a response |
| `unexpectedChannel` / `orphanResponse` | error | Protocol violation on the helper side |
| `senderClosed` | error | Write failure on the helper send side; helper side only, traced before the fd is closed |
| `writeFailed label=…` | error | Host write failure |
| `shutdown` | info | Explicit host shutdown (app quit) |

When the helper is killed by a signal, the crash report is at `~/Library/Logs/DiagnosticReports/slashvibe-device-runtime-*.ips`.

## Version

`protocolVersion = 1`. Adding ops, stream names or error codes is a compatible change (minor version bump); changes to frame layout, channel semantics or envelope structure are major versions, updated on both sides together.

## Related

- Depends on: [[adr/0009-device-runtime-process-isolation]]
- Related: [[modules/EmbeddedSystemIntegration/runtime/device-runtime-isolation-plan]]
- Implemented by: `Sources/SlashVibeDeviceProtocols/DeviceRuntimeIPC/`
