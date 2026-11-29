---
doc_type: architecture
status: accepted
project: slashvibe
scope: system
module: EmbeddedSystemIntegration
tags:
  - hardware
  - cdc
  - embedded-display
  - protocol
---

# CDC Display Downlink

The Mac talks to the ESP32-P4 Screen over a single USB CDC link: display snapshots go downlink, and input, acknowledgements, and debug text go uplink. The host assembles the projection, and `CDCTransport` in the device subprocess `slashvibe-device-runtime` owns the Screen serial port, the read loop, and the serial writer. [Hardware bridge](../overview.md#hardware-bridge)

The wire format is `usb-pw-hdlc-v1`, implemented in `Sources/SlashVibeDeviceProtocols/USBHDLC/`; this page covers the Mac-side implementation choices. The decision behind it is in [ADR 0012](../../../adr/0012-usb-pw-hdlc-link.md).

## Carrier

- **Dispatch by address.** The read loop hands received bytes to `USBHDLCFrameDecoder` to assemble frames, then passes each frame to its handler by frame address.
- **The serial layer only sends and receives bytes.** `CDCConnection` handles open, read/write, and close; frame assembly and validation are all done in the `CDCTransport` read loop.
- **Bad frames are dropped.** Frames with a failed FCS check, a body over the limit, or an invalid address are dropped directly, continuing from the next frame boundary, with one log entry per drop. Bad frames do not trigger reconnection.
- **No keep-alive.** When idle, both directions are silent. Link failures surface through serial end, device removal, terminal I/O errors, and actual operation failures.

| Address | Content | Mac-side handling |
| --- | --- | --- |
| 1 Device business | Session identity, snapshot fragments and results, input state and navigation changes, user actions and results, host screen state, sound asset transactions | `0x02` completes session binding; `0x7e/0x7f` are decoded and sent to `snapshotResults` with the current generation; `0x19` and `0x1a` are sent to `inboundEvents` with the current generation, and `0x1d` is sent likewise after deduplication; `0x38` completes sound asset transactions by slot and request ID. `0x18`, `0x28`, `0x33`, and `0x34`–`0x37` are write directions |
| 2 Control messages | One JSON object per frame | `CDCControlMessageClient` matches replies and dispatches events; Screen settings, firmware identity, device inspection, and display mode all go through here |
| 3 Audio | Original-design real-time audio | Frames are accepted but not processed; recording and playback on Screen V6 go over UAC2 |
| 4 Debug | One `SVDBG:` command or reply per frame | LED control, device inspection, input diagnostics |
| 5 Maintenance | Requests and replies for maintenance transactions such as OTA | `handleMaintenanceFrame` decodes and forwards to the current maintenance session; with no maintenance session or a non-conforming reply, only a log is written |

## Handshake

When choosing a port, an explicitly configured serial port or a still-existing verified path takes priority, and the remaining candidates are tried one by one. Before opening, a cross-process lock is taken on the normalized path; after opening, `TIOCEXCL` is set and raw mode and DTR/RTS are configured; on configuration failure the file descriptor is closed and the lock is released. DTR is held high, and neither the maintenance handoff nor rebinding the device business session pulls it low.

Every serial connection establishment allocates a new generation and a random nonzero session ID, then a three-step handshake follows. [Mac handshake implementation](../../../../Sources/SlashVibeDeviceRuntimeCore/Transport/CDCTransport.swift)

1. **`sys.protocol.hello`.** The request number is fixed at 1. CDC enumeration happens before the Screen's control messages are ready, so on the same connection it is resent every 500 ms, up to 10 times, reusing the same request bytes. The reply gives `mode`, `board`, and `fw`.
2. **`sys.protocol.list`.** Pages through the methods registered by the device and records them in the device info's `controlMethods`.
3. **Bind the device business session.** Send `0x01` to bind on address 1; after receiving a `0x02` identity echoing this session ID, record the task capacity and verified path, then publish `ready` and `helloAck`. An identity echoing another session ID comes from an earlier binding and does not complete the handshake; a task capacity of 0 is treated as a handshake failure.

When the reply's `mode` is `recovery`, the last two steps are skipped and the connection goes straight to `degraded`, where firmware can be installed.

**The control message session follows the serial connection.** The device only resets the control message session when DTR is pulled low or USB disconnects, so the request number only returns to zero when the serial connection changes. The maintenance handoff and rebinding the device business session both reuse the same connection and do not resend `hello`. [Control message client](../../../../Sources/SlashVibeDeviceRuntimeCore/Transport/CDCControlMessageClient.swift)

**Handshake timeout.** Clear that candidate's verified mark, back off 250 ms, 500 ms, 1 s, 2 s, up to 5 s, then reselect the port, open, and handshake again.

## Discovery and reconnection

Candidate serial ports are traced from the serial node to the USB device they belong to: they are collected by VID/PID (`303A:40A2`), and the product string distinguishes the normal app (`SlashVibe V1`) from standalone Recovery (`SlashVibe-Recovery`), with the normal app first. Legacy firmware whose serial path name contains `SLASHVIBE` uses name matching as a fallback, appended after the traced results. [Discovery implementation](../../../../Sources/SlashVibeDeviceRuntimeCore/Transport/CDCConnection.swift)

The device subprocess checks the connection once per second: with no connection it rediscovers devices, and with an existing connection it does no probing. Serial end, terminal I/O errors, write failures, and handshake timeouts all trigger reconnection.

On reconnection, the old write permit is revoked first, the generation is advanced, and the session is cleared; then each handler ends its pending commands and waiters; in-flight control message requests end with a disconnect and the request number returns to zero. After reopening, the handshake restarts from `sys.protocol.hello`. The old connection's ACKs, retries, and write permits cannot complete transactions of the new session. [CDC runtime state ownership](../overview.md#cdc-runtime-state-ownership)

## Device info

The handshake replies directly form `ScreenDeviceInfo`: `firmwareVersion` comes from `fw`, `board` and `mode` from `hello`, `taskCapacity` from the session identity, and `controlMethods` from `list`. Task capacity limits how many tasks a single downlinked dashboard can hold.

There is no capability-bit negotiation: to tell whether the device supports a method, check `controlMethods`. On the normal app, Screen projection, Token metrics, and input return are always available and do not differ by device; Recovery is only for installing firmware and cannot project. The host does not maintain a product-level capability-bit model; behavioral differences are decided only by `mode` and `controlMethods`.

## Settings sync

Settings treat the device as the sole source of truth, and both reads and writes use control messages on address 2:

- **Read.** `settings.screen.read`, `args={}`. The reply's `ok` carries `revision`, `values`, and `persistence`; `values` contains `brightness_percent`, `joystick_transform`, `sound_effects`, `startup_sound_enabled`, `startup_preset`.
- **Write.** `settings.screen.apply`, with `args` being `expected_revision` plus `changes` containing only changed items. A successful reply is the full updated snapshot; the device's action deadline is 3000 ms, and the subprocess waits 4 s.
- **Conflict and failure.** `conflict` carries only the current `revision`. The subprocess issues another read to get the full snapshot and hands it to the coordinator as `revisionConflict`; `busy`, `io_error`, `outcome_unknown`, and `unavailable` are also read back first, with the first three entering the unknown-outcome merge path, and automatic replay of the write is forbidden.
- **Capability.** When `sys.protocol.list` announces both methods, the device info's `supportsConfigSyncV2` is true; the settings coordinator starts based on this, otherwise it reports `unsupported`.

The read/write mapping is in [`USBScreenSettingsControl`](../../../../Sources/SlashVibeDeviceProtocols/USBHDLC/USBScreenSettingsControl.swift), and request/reply pairing reuses `CDCControlMessageClient`.

## Sound assets

Upload and clear go through `0x34`–`0x37` on address 1, and the device replies with the terminal state using `0x38`:

- **Transaction.** All frames of one transaction share the slot and request ID. BEGIN carries the file byte count and SHA-256, DATA carries a start offset and 1–512 bytes, and END has the device verify length and digest before switching; CLEAR empties a single slot.
- **Result.** On BEGIN/DATA success the device stays silent. On END/CLEAR or failure the device replies `0x38` (slot, request ID, i32 error code); the subprocess matches by slot and request ID, stops writing the remaining fragments if it sees a failure before END, and ends the wait with `notConnected` on disconnect.
- **Capability.** Address 1 on Screen V6 always carries sound asset transactions; the normal app's device info announces `soundAssetsSupported` accordingly, and the settings page shows the upload entry.

The mapping is in [`USBSoundAssetTransaction`](../../../../Sources/SlashVibeDeviceProtocols/USBHDLC/USBSoundAssetTransaction.swift), and the wait slot is in `CDCTransport`.

## Address 4 debug commands

One frame carries one UTF-8 command, with no newline inside the frame. Simulated key presses, input diagnostics, LED control, device inspection, and restart all go through this address. The device's replies and the diagnostic lines it emits on its own are likewise one line per frame, dispatched by prefix in `CDCTransport`; during a maintenance session, all lines on address 4 are forwarded to the upgrade coordinator as maintenance events.

Device inspection first sends a batch of text commands on address 4 (`SVDBG:STATUS OTA`, diagnostic commands, `SVDBG:ID`), each in its own frame; `SVDBG:ID` is last, and its reply closes out this batch of text queries. App name, version, partitions, and health are not taken from the text: the inspection then requests `maint.ota.inspect` and `diag.firmware.read` on address 2, with replies matched by request number.

## Maintenance session

The upgrade coordinator obtains an exclusive maintenance session through `acquireFirmwareUpdateSession()`: it reuses the same serial connection, the same read loop, and the same serial writer, all runtime write permits are voided, and the generation is incremented. The session has two kinds of writes.

- **Maintenance requests go over address 5.** One transaction per frame: operation, nonzero sequence number, parameters, and up to 512 bytes of data. The device's reply echoes the request it belongs to by "type, original operation, original sequence number"; the subprocess decodes it and forwards it to the upgrade coordinator as a `.result` event; only the maintenance session of this connection and this generation receives it, and structurally non-conforming replies are only logged.
- **Debug commands go over address 4.** One per frame, with no newline in the frame. Commands containing CR, LF, or NUL are rejected before writing, because the device would drop such frames. During maintenance, all lines on address 4 are forwarded to the upgrade coordinator as `.line` events.

The maintenance handoff does not touch the control message session; the request number keeps incrementing. For request and reply bytes see `Sources/SlashVibeDeviceProtocols/USBHDLC/`; for the upgrade flow see [Firmware install and recovery](../device-firmware-update.md).

## Snapshot downlink and acknowledgement

A snapshot is one transaction on address 1: a 22-byte header (version, full or incremental, snapshot number, start version, target version, result digest), several operations of "type u8, length u32, body", and an overall CRC32 at the end. There are seven operations: add task, modify task, delete task, reorder, select, Token metrics, dashboard metadata. For bytes see `Sources/SlashVibeDeviceProtocols/USBHDLC/`.

1. **Encoding.** The host's `DeviceRuntimeIPCProjectionPublisher` generates the transaction. With no confirmed baseline it sends a full snapshot; afterwards it uses the device's last confirmed state as the baseline and writes only changed fields as an increment. A full and an incremental snapshot reaching the same state have the same result digest. Text is truncated at encoding time to the device's receive limit, landing on a complete UTF-8 character: title 64 bytes, progress 128, hint 160, reply 4096. [Transaction encoding](../../../../Sources/SlashVibeDeviceProtocols/USBHDLC/USBSnapshotTransaction.swift)
2. **Fragmentation.** Each fragment is `0x18` plus a 16-byte fragment header (snapshot number, fragment index, fragment count, total length). Every non-final fragment is exactly 256 bytes, and a whole transaction is at most 256 KiB.
3. **Sending.** The publisher hands the fragments of a transaction to the subprocess. The subprocess requests the currently bound write permit for each fragment and writes a batch in order, with no other writes interleaved between fragments, yielding 1 ms every 4 fragments. It returns once written, without waiting for the device result.
4. **In flight and resend.** Only one transaction is in flight at a time, with no confirmation timer. New content during that time keeps only the latest one. When new content needs sending while the previous transaction is still unconfirmed, it is resent once as-is with the original snapshot number and original fragments; if it has already been resent, only the pending content is updated. A missing confirmation alone does not trigger a query, a full snapshot, or reconnection.
5. **Confirmation.** The device replies `0x7e` (snapshot number, committed version, result digest, duplicate flag). The subprocess decodes it and sends it to `snapshotResults` with the current generation, and the host matches the in-flight transaction by generation, snapshot number, target version, and digest. After a match it advances the baseline and notifies the app layer that this snapshot is committed; if there is pending content, it generates the next increment directly from the just-confirmed version. A late confirmation advances as usual.
6. **Rejection.** The device replies `0x7f` (snapshot number, reason) and keeps the last committed state.
   - Reason 1, baseline mismatch: clear the baseline and send the latest content as a full snapshot.
   - Reason 2, invalid data: start a separate transaction for the latest content and retry once; if rejected again, only report.
   - Reason 3 insufficient capacity, reason 4 digest mismatch: only report.

   An internal device lock timeout also replies with reason 2, so it gets one retry. Giving up applies only to the rejected content: it is not sent again until it changes, and the retry allowance is restored with the content; content behind it that has not been sent yet is sent as usual.

[Publisher](../../../../Sources/SlashVibeDeviceClient/Display/DeviceRuntimeIPCProjectionPublisher.swift) · [Fragment writing](../../../../Sources/SlashVibeDeviceRuntimeCore/Transport/CDCProjectionHandler.swift)

The app layer treats only committed content as displayed on the device: it uses this to update the send-deduplication baseline and to register the interactions the device can act on.

## Input and navigation

The device's keys, joystick, and page changes are two kinds of uplink messages on address 1, with no ACK and no keep-alive. For bytes see `Sources/SlashVibeDeviceProtocols/USBHDLC/`.

- **`0x19` input state.** A report is the full state of four keys and a five-state joystick. The subprocess keeps the previous state per session, compares it with the new one to derive the facts to send, and sends them to `inboundEvents` with the current generation: key edges (pressed then released within the same report), joystick direction, and host scroll requests (direction and target). KEY4 is the device's own confirm key and produces no event. While the device displays a plugin screen (display mode `streaming`), key edges and joystick direction are instead sent to the holder of the plugin display session (`pluginInputEvents`) and do not enter `inboundEvents`; on each entry to or exit from streaming, `inboundEvents` receives one input-state invalidation.
- **Baseline and source invalidation.** A baseline only registers the starting point and produces no events. Source invalidation ends held input: when there is a held key, a deflected direction, or a scroll in progress, one input-state invalidation is sent, which is not the user releasing. Device state is cleared accordingly, and later changes are compared against the zero state.
- **`0x1a` navigation change.** Decoded into the current page, detail task, and seen snapshot number, and sent to `inboundEvents`. Focus on the list page is not included.
- **Belongs only to the current session.** Both messages are only processed when the device business session binding is valid and held by the runtime, and are dropped during a maintenance session.
- **Non-conforming reports.** Reports with a non-conforming length, reserved bits, or values are logged and dropped, and the session continues as usual.

[Input state tracking](../../../../Sources/SlashVibeDeviceRuntimeCore/Transport/CDCInboundChannel.swift) · [Host-side handling](controller-input-interface.md#input-and-navigation-via-p4)

## User actions and results

Opening and returning to a host session are two kinds of exchanged messages on address 1, also with no ACK. For bytes see `Sources/SlashVibeDeviceProtocols/USBHDLC/`.

- **`0x1d` user action.** One frame carries the action, a nonzero operation number, the task, and the seen snapshot number; action 2 opens a session, action 3 returns to the list, action 1 submits an answer and action 4 goes back to the previous question. The subprocess decodes it and deduplicates by connection, action, and operation number, and sends it to `inboundEvents`; the host dispatches it and rejects actions that do not match the current business.
- **`0x28` operation result.** The host returns to the device the original action, original operation number, task, and a result byte; operation results only go in the write direction. A successful takeover for open session replies 1 and a failure replies 0; the device hands the joystick to the host only after receiving 1. A submit whose referenced Other dictation round is no longer available replies 2, and the device stays on the question. Return needs no result.
- **Belongs only to the current session.** As with input state, an operation is only processed when the device business session binding is valid and held by the runtime; the result is written by the connection generation that received the operation, and rejected after a generation change.

[User action codec](../../../../Sources/SlashVibeDeviceProtocols/USBHDLC/USBUserAction.swift) · [Result codec](../../../../Sources/SlashVibeDeviceProtocols/USBHDLC/USBUserActionResult.swift) · [Host-side handling](controller-input-interface.md#p4-semantic-action-reporting-interface)

## Host display state

The Mac reports whether its own displays are asleep: with all displays asleep it sends asleep, otherwise awake. This is a fact about the Mac, not an instruction to sleep — the device records it and decides by its own display policy whether to turn its screen off. The message is `0x33` on address 1 with a 5-byte body (layout in `USBHostDisplayState`); it has no reply and no capability negotiation.

- **Source of state.** The Mac listens to `NSWorkspace`'s `screensDidSleep` / `screensDidWake`, reads the system state once at startup, and reads again after a display topology change (for example a display plugged or unplugged during sleep). With multiple displays, all must be asleep to count as asleep; with the screen locked but the displays still lit it is still awake.
- **When to send.** The latest state is sent when the binding becomes ready and afterwards only on change. At startup, when a new session becomes ready, and when firmware maintenance ends and ready is restored, only the latest state is synchronized — changes made while offline are not replayed. Only one send is in flight at a time; changes during the in-flight period wait, and only the latest one is sent.
- **Send failure.** Device business on address 1 has no generic ACK: a normal return from sending only means the frame has been handed to the serial writer. A temporarily-unable-to-write failure (device runtime connection interrupted, request timeout, writer queue full, device unconnected, runtime paused during firmware maintenance, invalid write permit) is resent after 250 ms, 500 ms, 1 s, 2 s, at most four times. When the window is exhausted, or the error is not retryable (for example the device runtime process cannot be reached), one error log is written and no further automatic send happens until the next ready (including ready recovered within the same binding generation) or the next state change. A state change, a binding generation change or stopping synchronization cancels a pending resend.
- **No skipping on a stale confirmation.** At the start of each send the previous confirmation is invalidated: the result of a failed send is unknown and the device may already have applied the new state, so a reversed state is never skipped based on the earlier confirmation.
- **USB suspend.** Suspend may precede delivery of this frame, so a send at screen-off is not guaranteed to arrive. The Mac synchronizes the latest state both when the screen lights up and when ready again.

[State relay](../../../../Sources/SlashVibeDeviceClient/HostState/DeviceRuntimeIPCHostStateRelay.swift) · [System state reading](../../../../Sources/SlashVibeInfrastructure/HostEnvironment/HostDisplayPowerMonitor.swift)

## Related

- Related: [[modules/EmbeddedSystemIntegration/overview#Hardware bridge]]
- Related: [[modules/EmbeddedSystemIntegration/overview#CDC runtime state ownership]]
- Related: [[modules/EmbeddedSystemIntegration/links/controller-input-interface#Audio]]
- Implemented by: `Sources/SlashVibeDeviceProtocols/USBHDLC/`
- Implemented by: `Sources/SlashVibeDeviceRuntimeCore/Transport/`
