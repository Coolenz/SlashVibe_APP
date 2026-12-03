---
kind: reference
---

# Device Runtime IPC v1

Local IPC contract between the host app (client) and the device runtime subprocess `slashvibe-device-runtime` (server). For the hosting model and motivation see [ADR 0009](../../../adr/0009-device-runtime-process-isolation.md); for the latency and recovery targets the subprocess must hold see [Device runtime performance](device-runtime-performance.md). Codecs live in `Sources/SlashVibeDeviceProtocols/DeviceRuntimeIPC/`.

This is a host-internal contract, and this document is the authority; the cross-device wire protocol it carries is `usb-pw-hdlc-v1` (`Sources/SlashVibeDeviceProtocols/USBHDLC/`). Update this specification and version policy first, then sync the client, server, and contract tests (`DeviceRuntimeIPCCodecTests`, `DeviceRuntimeIPCContractTests`).

## Connection and Handshake

- **Transport and permissions.** Uses a Unix domain socket. On each helper launch, the host creates a random directory (`$TMPDIR/sv-drtr-<12 hex>`, mode `0700`, staying within the 104-byte `sun_path` limit) and passes `--socket-path <dir>/runtime.sock`; the helper binds and sets the socket file mode to `0600`. Both endpoints set `SO_NOSIGPIPE` and a 10-second `SO_SNDTIMEO` on the connected socket.
- **Handshake.** After connecting, the host sends `op: "hello"` carrying `DeviceRuntimeIPCHello`. On validation, the server returns `DeviceRuntimeIPCHelloAck` (with a capability snapshot) and starts stream pumps. A non-`hello` first message receives `notReady` (`detail: "hello required"`) and disconnects; a version mismatch or invalid `hello` payload receives `unsupportedVersion` and disconnects. No other message is accepted before handshake completion.
- **Single-session lifecycle and reconnect.** The helper serves one connection; when either side disconnects or exits, the session ends and the helper exits. On the host, in-flight requests fail with `connClosed`, the capability cache clears, `connectionStates` emits `disconnected`, and exposed client streams stay open (closing only on explicit `shutdown()`). `DeviceRuntimeHelperSupervisor` restarts the helper with `0.5 / 1 / 2 / 4 / 8 / 10 s` backoff (5-second attach timeout polled every 50 ms; 3 consecutive launch failures invoke the unhealthy callback), re-handshakes on a new socket path, and replays memoized `runtime.start`. A helper crash is equivalent to a device disconnect ([ADR 0009](../../../adr/0009-device-runtime-process-isolation.md)). On explicit host shutdown, the host closes the session before terminating the helper.

## Frame Format

Little-endian binary outer frame with a fixed 8-byte header:

```text
offset  size  field
0       4     payloadLength (excludes header; 1 MiB cap; exceeding drops the connection)
4       1     channel (0 = control, 1 = events)
5       1     kind (currently only 0 = message)
6       2     reserved (must be 0)
8       …     payload (UTF-8 JSON envelope)
```

Any header validation error (oversize payload, unknown `channel` or `kind`, nonzero `reserved`) is treated as stream misalignment and immediately closes the connection without recovery. All envelopes encode as JSON; inner `args`, `result`, and `payload` fields are Swift `Data?` holding Domain `Codable` JSON bytes, so they serialize on the wire as base64 strings (omitted when `nil`). Live microphone capture and speaker playback use UAC2 and do not cross this IPC.

## control Channel: Request / Response

```json
{"id":"<uuid>","op":"runtime.start"}
{"id":"<uuid>","op":"cli.screenOta","args":"<base64-encoded JSON>"}
{"id":"<uuid>","ok":true,"result":"<base64-encoded JSON>"}
{"id":"<uuid>","ok":false,"error":{"code":"timeout","domainTag":"…","detail":"…"}}
```

Both directions share the same envelope, distinguished by side and mutually exclusive fields (`op` on requests, `ok` on responses); each side generates independent UUIDs. The server defaults to 64 concurrent requests (`capacityExceeded` beyond that). Default client timeout budgets: `20 s` general, `60 s` for `acquireSession`, `otaSession.send*`, and `inspectScreenDebug`, `300 s` for `uploadSoundAsset`, `2 s` (`2.5 s` semaphore cap) for the synchronous `projection.currentProjectionContext` bridge, and `600 s` for reverse CLI forwarding.

Reverse requests (subprocess → host; sending these host → subprocess returns `invalidPayload`):

| op | Args → result (Domain type) | Purpose |
| --- | --- | --- |
| `cli.screenOta` | `ScreenFirmwareUpdateControlRequest` → `ScreenFirmwareUpdateControlResponse` | Forwards CLI OTA control requests from fixed-path `screen-ota.sock` to the host business handler |
| `cli.screenDebug` | `ScreenDebugControlRequest` → `ScreenDebugControlResponse` | Forwards CLI debug control requests from fixed-path `screen-debug.sock` to the host business handler |

Field schemas are authoritatively the `Codable` representations of the referenced Domain types; this specification registers the op catalog and type bindings only.

### op Catalog

| op | Args → result (Domain type) | Corresponding port or call surface |
| --- | --- | --- |
| `runtime.start` / `runtime.stop` | — | `ScreenRuntimeTransport` (host memoizes started state for replay after helper restart) |
| `runtime.sendInputCommand` | `ScreenInputEventKind` | `ScreenRuntimeTransport` |
| `runtime.sendHostDisplayState` | `HostDisplayPowerState` + `expectedGeneration` | Direct surface (`DeviceRuntimeIPCHostStateRelay`, address-1 `0x33`) |
| `runtime.sendUserActionResult` | `USBUserActionResult` + `expectedGeneration` | `ScreenUserActionResultPort` (address-1 `0x28`, generation-fenced) |
| `runtime.sendOtherDictationResult` | `USBOtherDictationResult` + `expectedGeneration` | `ScreenOtherDictationResultPort` (address-1 `0x29`, generation-fenced) |
| `runtime.sendRecordingState` | `USBRecordingState` + `expectedGeneration` | Direct surface (`DeviceRuntimeIPCRecordingStateRelay`, address-1 `0x2A`, generation-fenced) |
| `projection.currentProjectionContext` | `EndpointBindingGeneration` → `CDCProjectionContext?` | `DisplayProjectionTransport` (synchronous bridge) |
| `projection.publishProjection` | `[ScreenPacketFrame]` + context → `DisplayProjectionReceipt` | `DisplayProjectionTransport` (returns once fragments are written; does not await device commit) |
| `settings.sendSettingsCommand` | `ScreenSettingsCommand` | `ScreenSettingsTransport` |
| `settings.uploadSoundAsset` | `ScreenSoundSlot` + `pcm: Data` (≤ 320 KB, single op) + `requestID` | `ScreenSettingsTransport` |
| `settings.clearSoundAsset` | `ScreenSoundSlot` + `requestID` | `ScreenSettingsTransport` |
| `debug.queryRunningFirmwareHealth` / `.queryRunningFirmwareVersion` / `.sendInputCommand` / `.inspectScreenDebug` | See `ScreenDebugTransport` | `ScreenDebugTransport` |
| `debug.readTXBattery` | — → `TXBatteryObservation` | `TXBatterySource` (address-2 `TX/status.battery.read`; returns `unsupportedCapability` when omitted from `sys.protocol.list`) |
| `debug.requestInputDiagnostics` | — | Tutorial polling call (response arrives on `inputDiagnostics`) |
| `debug.requestBoardLED` | `enabled: Bool?` → `ScreenLEDObservation` | `ScreenLEDPort` |
| `maintenance.acquireSession` | — → `sessionId: String` | `FirmwareMaintenanceSessionStarter` |
| `maintenance.inspectCurrentDevice` / `.restartCurrentDevice` | See `ScreenFirmwareDeviceInspector` / `ScreenFirmwareDeviceRestartPort` | Maintenance port |
| `maintenance.queryRunningFirmwareVersion` | — → `String` | `DeviceLightMaintenanceSource` (address-2 `diag.firmware.read`, no maintenance session) |
| `maintenance.queryControllerUSB` | — → `ControllerUSBObservation` | `DeviceLightMaintenanceSource` (address-4 `SVDBG:TXUSB STATUS`) |
| `maintenance.queryMicStatus` | `DeviceFirmwareTarget` → `MicFirmwareObservation` | `DeviceLightMaintenanceSource` (address-5 `0x24`/`0x54` lightweight status) |
| `otaSession.sendRequest` | `sessionId` + `USBMaintenanceRequest` (≤ 519 B including header, single op) | `FirmwareMaintenanceSession.send(_:)` (address 5) |
| `otaSession.sendDebugCommand` | `sessionId` + `command: String` (no newline) | `FirmwareMaintenanceSession.send(debugCommand:)` (address 4) |
| `otaSession.release` | `sessionId` | `FirmwareMaintenanceSession.release()` |
| `pluginDisplay.startSession` | — | `PluginDisplaySessionLifecycle` (address-2 `display.mode.set(streaming)`, returns after confirmation; failures return `domainError`) |
| `pluginDisplay.submitFrame` | `jpeg: Data` (≤ 320 KiB, single op) | `PluginDisplaySessionLifecycle` (returns after Vendor Bulk write completes) |
| `pluginDisplay.stopSession` | — | `PluginDisplaySessionLifecycle` (drains in-flight writes and switches back to `agent_monitor`; unconfirmed switch logs only) |

Capability properties (`supportsFragmentation`, `supportsBidirectionalEvents`, `hasCurrentProjectionBinding`) have no polling op: they initialize from `helloAck.capabilities` and update via the `capabilities` event stream.

The wire `context` of `projection.*` carries only `sessionID + generation + deviceInfo` without in-process `CDCSessionBinding.source`: the client reconstructs a local binding with its connection proxy identity, and the server validates `sessionID + generation` against its live `currentProjectionContext` on `projection.publishProjection`, returning `.unavailable` on any mismatch (including contexts predating a helper restart). In-flight snapshots, pending content, and the confirmed baseline live exclusively in the host publisher.

## events Channel: Stream Events

```json
{"stream":"connectionStates","payload":"<base64-encoded JSON>"}
{"stream":"inboundEvents","payload":"<base64-encoded JSON>","dropped":3}
```

| stream | payload (Domain type) | Server queue / client buffering policy |
| --- | --- | --- |
| `connectionStates` | `ScreenConnectionState` | Server latest-wins; client `retainsLatest` + `bufferingNewest(1)` |
| `capabilities` | `DeviceRuntimeIPCCapabilities` | Server latest-wins; client `retainsLatest` + capability cache update |
| `inboundEvents` | `ScreenInboundObservation` | Server 64-frame drop-oldest; client `bufferingOldest(1024)`. Carries key edges, joystick directions, host scroll, navigation changes, input invalidation, user actions, TX battery changes, and KEY4 switch requests |
| `settingsResponses` | `ScreenSettingsResponse` | Server 64-frame drop-oldest; client `bufferingOldest(256)` |
| `firmwareSessionEvents` | `sessionId` + `FirmwareMaintenanceSessionEvent` | Server 64-frame drop-oldest; client filters by `sessionId`, `bufferingOldest(256)` per session |
| `projectionResults` | `DisplaySnapshotResult` | Server 64-frame drop-oldest; client `bufferingOldest(256)`; forwards `0x7e`/`0x7f` verbatim |
| `inputDiagnostics` | `ScreenDebugInputDiagnosticsObservation` | Server 64-frame drop-oldest; client `bufferingOldest(256)`; emitted only after `debug.requestInputDiagnostics` |
| `pluginInputEvents` | `DevicePluginDisplayInputEvent` | Server 64-frame drop-oldest; client `bufferingOldest(256)`; emitted only during `streaming` (starting with `reset`) |
| `displayChannelStates` | `DisplayChannel` | Server latest-wins; client `retainsLatest` + `bufferingNewest(1)`. Emits `plugin` or `monitor` on confirmed mode change and post-handshake recovery |

The server writes from a dedicated sender task and never blocks the CDC read loop. Drop-oldest streams record overflow counts in `dropped` on the next delivered envelope, which `DeviceRuntimeIPCConnection` logs as a persisted `notice` (`ipc.events dropped`). Unknown stream names are ignored for forward compatibility.

## Error Model

| code | Semantics |
| --- | --- |
| `timeout` | Request exceeded its IPC timeout budget without a reply |
| `connClosed` | Helper exited or socket closed; all in-flight requests fail |
| `capacityExceeded` | Server concurrent request limit reached (default 64) or CDC writer queue full (`waiterCapacityExceeded`) |
| `unsupportedVersion` | `hello` version mismatch or invalid payload; server disconnects immediately |
| `unknownOp` / `invalidPayload` | Unknown op (or unregistered reverse handler) / argument decode failure or invalid request direction |
| `notReady` | Port or handshake not ready (such as a non-`hello` request before handshake, or a non-IPC error from a reverse handler) |
| `domainError` | Forwarded Domain error; `domainTag` holds the error case name and `detail` the full description. The helper's `DeviceRuntimeIPCGlue` mints the tag from the error case name, and the host restores typed errors through `DeviceRuntimeIPCClientMapping` and each port adapter; the tag set is a two-sided contract pinned by `DeviceRuntimeIPCContractTests` |

## Logging and Troubleshooting

Session lifecycle and restart logs on both sides share subsystem `com.slashvibe.desktop`, category `devicePlugin`:

- Live: `./Scripts/dev/dev_log.sh devicePlugin`
- Retrospective: `/usr/bin/log show --last 1d --predicate 'subsystem == "com.slashvibe.desktop" AND category == "devicePlugin"'`

Evidence lines use `notice` or above (`notice` persists as the os_log default level; `error` records failure; `info` stays in the in-memory ring buffer and is unavailable to `log show`; see [unified log CLI quirks](../../../pitfalls/unified-log-cli-quirks.md)).

> [!WARNING]
> **`LogLevel.warning` persists as error, not default**: os_log has no separate warning type, so `Logger.warning` and `Logger.error` record identically. Use `notice` for persisted non-failure facts.

| Log line | Side | Level | Meaning |
| --- | --- | --- | --- |
| `deviceRuntime.helper boot` | helper | notice | Process entry point, anchoring startup crashes |
| `ipc.session start side=helper` | helper | notice | `hello` accepted; session active |
| `ipc.handshake rejected side=helper reason=…` | helper | error | Missing `hello` or unsupported version; disconnects immediately |
| `ipc.accept failed side=helper errno=…` | helper | error | Listening socket `accept` failed |
| `ipc.session start side=host session=#n` | host | notice | Handshake succeeded on the n-th connection in this process |
| `ipc.handshake failed side=host session=#n reason=…` | host | error | Handshake failed (timeout or disconnect) |
| `ipc.session end side=<host\|helper> …` | both | see below | Exactly one per session per side (host non-shutdown appends `write_inflight_max=…`) |
| `ipc.write failed` / `ipc.write slow` | both | error / notice | Write failure; single write ≥ 100 ms |
| `ipc.write overlap` | host | warning | Concurrent write detected on the same fd (should never occur under serialization) |
| `ipc.events dropped side=host session=#n stream=… count=…` | host | notice | Server-side drop-oldest queue overflow reported by `envelope.dropped` |
| `deviceRuntime.helper started pid=… attempt=#n` | host supervisor | notice | n-th helper launch and handshake succeeded |
| `deviceRuntime.helper stopped pid=…` | host supervisor | info | Explicit host-initiated helper stop |
| `deviceRuntime.helper exited unexpectedly pid=… exit=… attempt=#n next_in_ms=…` | host supervisor | error | Unexpected helper exit (`signal(9) "Killed: 9"` or `code(1)`) |
| `deviceRuntime.helper launch failed pid=… attempt=#n reason=… next_in_ms=…` | host supervisor | error | Launch or handshake timed out |
| `deviceRuntime.helper stderr pid=… <raw text>` | host supervisor | notice | Verbatim helper stderr (startup failures and CLI socket contention fallback notices) |

`cause` values on `ipc.session end`:

| cause | Level | Meaning |
| --- | --- | --- |
| `peerClosed` | notice | Peer closed the socket |
| `readFailed errno=N` | notice | Socket read error |
| `frameDecode` | error | Header validation failed; stream misaligned |
| `controlFrameUndecodable` | error | Control payload is neither a valid request nor a valid response |
| `unexpectedChannel` / `orphanResponse` | error | Helper received a non-control frame or a response matching no pending reverse request |
| `senderClosed` | error | Helper sender write failure (logged before closing fd) |
| `writeFailed label=…` | error | Host write failure |
| `shutdown` | info | Explicit host shutdown (app quit) |

When the helper terminates via a signal, macOS writes a crash report to `~/Library/Logs/DiagnosticReports/slashvibe-device-runtime-*.ips`.

## Version

`protocolVersion = 1`. Adding ops, stream names, or error codes is backwards-compatible; changing frame layout, channel semantics, or envelope structure requires a major version bump updated on both sides together.

## Related

- Depends on: [[adr/0009-device-runtime-process-isolation]]
- Related: [[modules/Device/runtime/device-runtime-performance]]
- Related: [[pitfalls/unified-log-cli-quirks]]
- Implemented by: `Sources/SlashVibeDeviceProtocols/DeviceRuntimeIPC/`
