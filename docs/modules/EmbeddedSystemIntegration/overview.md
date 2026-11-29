---
doc_type: architecture
status: accepted
project: slashvibe
scope: module
module: EmbeddedSystemIntegration
tags:
  - embedded
  - endpoint
  - transport
---

# Mac Embedded Domain

## Authority and entry points

| Topic | Where to start |
| --- | --- |
| Communication protocol | The cross-endpoint wire format is `usb-pw-hdlc-v1`. The [protocol module overview](../SlashVibeDeviceProtocols/overview.md) records the Mac-side implementation, and the [CDC Screen downlink](links/SV-cdc-display-downlink.md) covers the Mac-side link rules. |
| Device link and input | Start from the [hardware bridge](#hardware-bridge); for the display downlink see [CDC Screen downlink](links/SV-cdc-display-downlink.md). For keys, joystick and audio see [Screen input and feedback](links/controller-input-interface.md); for where text goes after recording see the [hardware dictation flow](links/controller-input-interface.md#hardware-dictation). |
| Device runtime | The device runtime is isolated into a subprocess per [ADR 0009](../../adr/0009-device-runtime-process-isolation.md). See the [isolation implementation record](runtime/device-runtime-isolation-plan.md), the [local IPC contract](runtime/device-runtime-ipc-v1.md) and the [latency baseline and acceptance results](runtime/device-runtime-isolation-plan.md#performance-acceptance). |
| Module boundary between host and device | [ADR 0010](../../adr/0010-host-device-contract-separation.md) defines the responsibilities of the shared contract, the host device client and the device runtime. The module table is in [isolation and contract layering](runtime/device-runtime-isolation-plan.md#contract-layering). |
| Settings and initialization | The [device settings page](../DeviceSettings/design.md) describes what users can do. [Device online initialization](device-initialization.md) records wired pairing, [wireless calibration and remote settings](device-initialization.md#wireless-calibration-and-remote-settings), CLI commands and result criteria. |
| Session list ordering | Session list ordering: the rules of the three strategies, diagnostics for the real device not changing after a switch, and current firmware status. |
| Update and installation | [Update distribution](update-distribution.md) describes the manifests and version selection for software and firmware. [Device firmware update](device-firmware-update.md) describes installation, result confirmation, failure diagnosis and manual commands for P4, TX and RX. |
| Third-party plugin SDK | [SDK architecture](third-party-sdk-architecture.md): the three-part split into plugin management, plugin connection and device service, and the source of truth and home of each module. Three contracts: for processes see [plugin-process-lifecycle](plugin-process-lifecycle.md) (enabled state, launch, stop, crash restart); for messages between host and plugin see [plugin-link-v1](plugin-link-v1.md); for the asset package format and install/uninstall see [plugin-package-v1](plugin-package-v1.md). Decisions are in [ADR 0007](../../adr/0007-third-party-integration-sdk.md) (integration, configuration and processes) and [ADR 0008](../../adr/0008-source-switching-and-audio-session.md) (display and microphone). |

## Responsibilities and layering

The Mac App is the source of truth for Agent, voice session, Waiting interaction and Screen display content. The embedded domain only projects
these business states to the hardware, and converts hardware input, audio and device state into existing Application intents.

| Layer | Owns | Does not own |
| --- | --- | --- |
| Domain | Endpoint facts, binding generation, capability/profile, semantic projection and receipt | CDC, serial port, CRC, MTU, retry |
| Application | Agent/Token/Waiting/Voice projection, input reduction, settings and OTA orchestration | wire encoding and physical ports |
| DeviceClient | Host-side IPC client for the six device ports, projection publishing and maintenance session driving | opening the Screen serial port |
| DeviceRuntimeCore | Screen CDC transport, sessions and the six capability port implementations inside the subprocess | App business orchestration |
| Infrastructure | Firmware package catalog and staging, UAC2 audio capture and output, display state reading | Screen CDC physical connection |
| Composition | Creates and shares the IPC client and helper supervisor, wires ports for business coordinators | opening the Screen serial port |

Code lives in the same-named business-domain subdirectories of `SlashVibe{Domain,Application,Infrastructure}` and in the device-side `SlashVibeDevice*` family;
no new Swift package is required, and embedded implementations must not spread into unrelated business modules.

## Endpoint model

Screen text fields have fixed receive limits. The Mac truncates on whole-character boundaries, and delta comparison, encoding and result summaries
use the same visible text: title 64 UTF-8 bytes, progress 128, hint 160, reply 4096. For the bytes see `Sources/SlashVibeDeviceProtocols/USBHDLC/`.

- `LogicalEndpointID` denotes the business endpoint; `DeviceInstanceIdentity` denotes the current physical instance.
- identity, trust, role, binding generation, status and capabilities are independent facts.
- `nil trust` means unknown; `nil features` means the current binding has no capability evidence; a non-`nil` empty set means
  the device explicitly reported zero capabilities.
- A disconnect or a new binding invalidates the ACKs, input, status and projection receipts of the old connection/session/generation.
- Even if a new binding reports READY directly, the Screen snapshot must be rebuilt and sent; it cannot inherit content published on the old connection. A READY refresh within the same binding keeps the original completion-time boundary.
- Application consumes semantic receipts. Screen CDC ACK timeouts and transport retries are handled by the device subprocess.

## Hardware bridge

The device subprocess `slashvibe-device-runtime` creates a single `CDCTransport` at its entry point and passes the same instance to the six ports of the IPC service: runtime, projection, settings, debug, maintenance and pluginDisplay. The six ports share one Screen connection, one read loop and one serial writer. The `CDCTransport` inside the subprocess holds the current connection and is responsible for discovery, opening and reconnecting; the underlying file descriptor is managed by `POSIXCDCConnection`. [Subprocess wiring](../../../Sources/SlashVibeDeviceRuntime/main.swift) · [CDC transport implementation](../../../Sources/SlashVibeDeviceRuntimeCore/Transport/CDCTransport.swift)

The host App's `AppDependencies` creates `DeviceRuntimeIPCClient` and `DeviceRuntimeHelperSupervisor`. The former provides device ports to business coordinators; the latter starts, restarts and shuts down the helper. Without a Screen, device discovery runs independently and the host can still handle voice and Agent events. A helper crash is treated as a device disconnect; after the supervisor restarts it with backoff, the client replays `runtime.start` on the new session. [App wiring](../../../Sources/SlashVibeApp/Composition/AppDependencies.swift) · [Local IPC contract](runtime/device-runtime-ipc-v1.md)

| Link and direction | Transport path | Receiver |
| --- | --- | --- |
| Display snapshot, Token, Waiting and voice state downlink | `DisplayCoordinator` → `DeviceRuntimeIPCProjectionPublisher` → projection port → Screen CDC | ESP32-P4 Screen |
| Screen key, joystick and interaction action uplink | Screen CDC → inbound event stream of the runtime port | `DisplayCoordinator` dispatches by event to key routing, host scrolling, and session open/return handling |
| Screen 32 kHz mono microphone audio | V6 UAC2 microphone `SV Mic` → CoreAudio (`UACAudioInputSource`) | Host dictation pipeline (`VoiceSessionCoordinator`) and plugin microphone distribution (`DeviceMicStreamFanout`) |
| Plugin speaker PCM downlink | device slot holder → PluginLink (binary `0x03`) → `UACSpeakerOutput` → CoreAudio | V6 UAC2 speaker `SV Speaker` |
| P4 application firmware OTA | device settings page or CLI → host update coordinator → maintenance port → Screen CDC | P4 receives the firmware; the device settings page or CLI reads the update status |

`AgentComposition` wires the projection, Screen input and update coordinators; `HardwareComposition` wires the hardware event sources and audio sources. The maintenance session used for updates holds the Screen connection exclusively: all runtime writes are voided during the session. External tools that need the serial port must wait until the App releases it.

> [!NOTE]
> **Audio troubleshooting: read the device counters**: send `SVDBG:HOSTLINK AUDIO_DIAGNOSTICS` on address 4 to see microphone supply (`i2s_frames`, `underflows`, `mic_data_packets`, etc.); send `SVDBG:STATUS AUDIO` to receive three consecutive lines `SVDBG:MIC`, `SVDBG:MIC_PCM` and `SVDBG:MIC_SPEAKER`, which are the send/receive counters of the microphone runtime, the PCM frame pool and the UAC speaker respectively. While the Mac has the device open it holds the serial port, so quit the App before sending.

## Carrying business messages

Between the Mac and Screen only `usb-pw-hdlc-v1` is spoken; the decision is in [ADR 0012](../../adr/0012-usb-pw-hdlc-link.md). Handshake, firmware version, dashboard snapshot, Screen input and navigation, open and return session, answering questions and Other inline dictation, host Screen state, Screen settings, sound resources, TX battery, address 4 debug commands, device inspection and firmware update all ride on this link. The dashboard, Token metrics and dashboard metadata are sent by the snapshot transaction on address 1, with no confirmation timer, and the device reports commit or rejection with `0x7e/0x7f`. The device's key, joystick and page changes are reported on address 1 by `0x19` and `0x1a`; answering, going back to the previous question and Other inline dictation go through `0x1d`, `0x28` and `0x29`; sound resources are uploaded and cleared through `0x34`–`0x38`. App name, version, partition, health and ELF digest are read by control messages on address 2; Screen settings are read and written through `settings.screen.read` and `settings.screen.apply`; TX battery is read through `TX/status.battery.read` and notified by `status.battery.changed`. Plugin on-screen display switches display mode through `display.mode.read` and `display.mode.set` on address 2, full-screen images go over Vendor Bulk OUT, and during streaming the device's keys and joystick are handed to the holder plugin. The four kinds of update (P4 application, UI resources, TX, RX) are sent and received as maintenance frames on address 5. The Screen microphone is captured over UAC2, with both dictation and plugin listening connected, and the speaker PCM of the device slot holder is sent to the device speaker through CoreAudio. Language configuration, onboarding replay and local navigation lock have no wire messages on Screen V6.

## Verification status

Plugin display and Vendor streaming are connected (firmware source baseline `71f6b584`): when a display session opens, the device switches to `streaming` through address 2, full-screen images go over Vendor Bulk OUT, and input goes to the holder plugin during streaming. The user cycles between the built-in source and enabled plugins with device KEY4; switching changes only the holder and the device session is not rebuilt ([plugin-link-v1](plugin-link-v1.md), "Display source switching"; device-side behavior in [SlashVibe_Screen](https://github.com/SlashVibeTeam/SlashVibe_Screen) `components/sv_streaming/`). The full-screen image path has V6 bench evidence, and microphone capture and speaker output are backed by device counters (see the audio troubleshooting note under "Hardware bridge"); KEY4 switching and the name screen have not yet been exercised on a real device, and the remaining business areas (binding, projection, keys and joystick, open/return, answering and Other, settings read/write, sound upload, battery, UAC2) have so far been verified only on the software side.

Reading order for newcomers: this file for responsibilities and wiring; the [display downlink](links/SV-cdc-display-downlink.md) and [IPC v1](runtime/device-runtime-ipc-v1.md) for the Mac implementation; the [protocol module overview](../SlashVibeDeviceProtocols/overview.md) for the Swift package. For the address 2 CTL1 method catalog, the method registration source of [SlashVibe_Screen](https://github.com/SlashVibeTeam/SlashVibe_Screen) is authoritative.

## Screen link

`CDCSessionBinding` is an independent session/generation/source value object. Each capability handler
uses it only as the immutable identity of a single operation and does not cache or copy the runtime's session or generation truth.
`CDCRuntimeGateway.acquireLease()` atomically validates
ready, maintenance and binding inside the runtime lock and assigns the global report sequence; a handler
can hold only a short-lived `RuntimeLease` and must not touch the serial connection, IOKit, POSIX, reader or writer.

`SlashVibeDeviceProtocols` keeps only wire DTOs, payload codecs, CRC and pw_hdlc framing
(`USBHDLC/`); its dependency on `SlashVibeDomain` is limited to business values visible on both sides of a port contract, such as provider and Token metrics.
Input state (`USBInputReport`) and navigation changes (`USBNavigationChange`) are decoded at the protocol layer; comparing two adjacent input states is done by
`CDCInboundChannel` in the device subprocess. `ScreenDeviceInfo` is built directly from the handshake reply. The snapshot transaction encoding
(`USBSnapshotCodec`) lives at the protocol layer; the in-flight snapshot, the latest pending content and the confirmed baseline are held by the host's
`DeviceRuntimeIPCProjectionPublisher`, and the subprocess only writes out the fragments and forwards device results.

On the Application side, `DisplayCoordinator` keeps the façade and business validity checks; the PTT pairing and single/double-click detection of Screen
keys are owned by `ScreenInputRouter`, and the async races of Open/Return Host Session and external app recovery are owned by `HostSessionHandoffCoordinator`. The Screen question-answer draft and
submission compensation are owned by `ScreenQuestionWorkflow`, and snapshot debounce, minimum rebuild interval and send
drain are owned by `DisplaySnapshotScheduler`. The Coordinator only orchestrates these workflows.

## CDC runtime state ownership

[ADR 0009](../../adr/0009-device-runtime-process-isolation.md) isolates the Screen CDC into the device runtime subprocess. The host side owns the helper lifecycle and the IPC session.

| Host-side owner | Exclusive state | Explicitly does not own |
| --- | --- | --- |
| `DeviceRuntimeHelperSupervisor` | helper process start / backoff restart / coupling with host exit | device session and connection truth (in the helper) |
| `DeviceRuntimeIPCClient` | `runtime.start` lifecycle memo (replayed once the session is established, which settles the race where a start request precedes session establishment), in-flight requests of the six ports | device connection, binding and capability truth |

The helper is stateless (first connection and crash restart are isomorphic); `SlashVibeDeviceRuntimeCore.framework` ships with the bundle
and is loaded by the subprocess via `@executable_path/../../Frameworks`. Owners inside the subprocess:

| Owner | Exclusive state | Explicitly does not own |
| --- | --- | --- |
| `CDCTransport` | discovery, the single connection/FD, read loop and frame decoding, lifecycle/ownership epoch, session/generation, global report sequence, discovery reconnect, maintenance ownership transition | business pending registry, Snapshot retry, settings response stream |
| `CDCControlMessageClient` | control messages on one serial connection: request IDs, in-flight requests, event stream | truth and lifecycle of the serial connection (reset with the connection of `CDCTransport`) |
| `CDCRuntimeGateway` | no independent business state; only issues/validates immutable leases, and performs fenced writes or requests a reconnect | wire mapping, retry policy, pending, OTA workflow |
| `CDCSettingsHandler` | Settings response stream, CONFIG command send entry | session/generation, connection state |
| `CDCInspectionHandler` | inspection/restart pending response | serial port or reconnect |
| `CDCProjectionHandler` | batched writing of snapshot fragments and yielding between fragments | in-flight snapshot and confirmed baseline (in the host publisher), connection/generation truth |
| `CDCInboundChannel` | input/interaction dedup history and admission | runtime freshness, Application business routing |
| `CDCFirmwareMaintenanceState` | pure state of reservation and borrowed ownership lease | physical close/open, writer transition, OTA workflow |

Production code must not let handlers reference each other. A handler lock protects only its own short-lived state and must not nest another handler
lock; event admission completes inside the lock, forms an immutable decision, then unlocks before performing the stream `yield`.

The concurrency lock order is fixed:

```text
ownershipTransitionLock -> short-lived stateLock -> serialized writer
```

No `NSLock` critical section may `await`, call a test hook, run an external closure, publish a callback,
`yield` a stream or resolve a completion. Session reset first revokes the permit, advances the
generation and clears the session inside the runtime lock; after unlocking it settles the waiters of the handshake and sound transactions, invalidates the LED and
inspection handlers, and resets the inbound channel, in that order. This way waiters of the old binding converge to disconnected/bindingChanged/
superseded, and an old retry cannot write into the new connection.

`CDCTransport` keeps a large surface because the single CDC runtime, handshake/discovery reconnect and the maintenance ownership transition share one
physical source of truth; a second opener, read loop, writer or session authority must not be split out just to reduce line count.

Inbound events must carry the current source connection, HostLink session and binding generation. Screen
keys upload only the physical key number, and the Mac application mapping then interprets PTT, confirm or cancel; Screen does not upload
business semantics such as `dismissSelected`. The Screen microphone is captured over CoreAudio from the UAC2 device (`UACAudioInputSource`)
and does not occupy the CDC serial port.

User settings have UI only in the Mac App. Screen stores and executes confirmed configuration such as brightness, orientation mapping and sound,
but does not own a second product settings flow.

The product options for the boot sound are `PS5` and `Mac`, defaulting to `PS5`; on the wire `0` means PS5, `1` means Mac, and any other value is invalid.
Custom audio is uniformly converted to 32 kHz, 16-bit, mono PCM; the boot sound is limited to 5 seconds/320,000 bytes,
and event sounds to 3 seconds/192,000 bytes. The upload entry is gated by the Screen `soundAssetsSupported` capability.

## AW boundary

The P4↔AW parameters are set by the firmware. The Mac does not develop AW firmware directly and does not
classify AW-internal JL_BIS/BIG/LE Audio under the Mac Endpoint transport.

## Screen joystick and Mac chat scrolling

The destination of a recording is frozen when recording starts: a key press without a task target is plain dictation, pasted into the Mac foreground input field captured when recording started; with a task target, delivery follows the [hardware dictation rules](links/controller-input-interface.md#hardware-dictation).
While the host session jump is unfinished or has failed, the Mac defers new recordings for that task; a device recording already started stays under the control of its original recording ID.

On the detail page, when the joystick is pushed up or down, Screen raises a host scroll request in the `0x19` input state, carrying the task and the snapshot number seen; it ends when the joystick returns to center.
The Mac performs scrolling only after the session jump of the corresponding task succeeds, with no renewal: the device does not report again while held, and scrolling continues until the joystick returns to center or it is cancelled.
For tasks with optional questions, Screen scrolls the options itself and does not drive the host session.
Which page Screen returns to is decided by the firmware navigation; the Mac does not decide whether the Screen returns to the list or the detail.

When the Mac receives a navigation change leaving the detail or switching to another task, it immediately revokes the input ownership of that session handoff, stops scrolling and clears the scroll target.
The original handoff identity is kept for a late-arriving ReturnHostSession to restore the original app; re-entering the same detail does not restore the old scroll permission, and a new jump is required.

Gesture state and motion curves are in `Sources/SlashVibeApplication/Display/` (`HostConversationScrollCoordinator`, `HostConversationScrollMotion`), and the OS adapter is in `Sources/SlashVibeInfrastructure/Display/HostConversation/`.
After the Mac completes a Screen-initiated session jump, it immediately auto-locates the chat area, caches the relative landing point within the window,
and subscribes to notifications of window move, resize and focused window change. No manual calibration is needed.

Continuous scrolling only checks that the target process is still in the foreground and sends pixel-level system scroll-wheel events to the cached landing point; it does not query
the AX window or input field geometry frame by frame. A window move only translates the landing point; a window resize first discards the old landing point and then auto-locates again.
A focused window change or window destruction clears the target; a new gesture/new session locates again. Returning to Screen, a new handoff
and device connection rebuild also clear the cache and observers, while an ordinary release keeps the cache for the next light push.
In-window coordinates follow the AX/CGEvent screen coordinate convention, allowing negative coordinates on a secondary display.

The first locating still derives the chat landing point from the only editable input area of the current window, and confirms that the landing point belongs to a
scrollable area of the same window. When locating or notification registration fails, no guessed coordinates are used; a later new gesture can retry. The existing short-push
distance, long-push acceleration and release braking are not changed by the locating method.

## TX battery (host app settings only)

TX battery uses control messages on address 2: `TX/status.battery.read` reads the current sample, and when the sample facts change the device sends the
`TX/status.battery.changed` event; both have the same body. A sample carries freshness `freshness`, whether the measurement is valid
`valid`, charging and external power flags, and the sample age `age_ms` at the time the device fetched it; a percentage exists only when the measurement is valid.
The battery method reports no fully-charged, low-battery or low-voltage flags, so the settings and home pages do not show them.
Events reach the Application `TXPowerCoordinator` through the inbound observation of the current binding. The settings page subscribes to an
independent snapshot; battery UI is not projected to P4, and TX USB OTA QUERY is not borrowed.

- **Read timing**: read once when the Screen binding becomes ready, then only consume events; read once when the settings page opens, and re-read when the reading is missing or
  expired; there is no periodic full query. If the device's `sys.protocol.list` does not contain this method, no request is sent
  and the display shows unavailable.
- **Validity period**: the freshness window of a sample is 15 seconds. Display only when `fresh` and `valid` hold and percent is within 0…100;
  the remaining validity is `15000 - age_ms` milliseconds. The expiry of a read is computed from the moment the request was sent, so round-trip time counts
  toward the sample age.
- **State**: no sample shows unavailable, an invalid measurement shows invalid data. Expiry, disconnect and binding switch clear the percentage
  and the charging flag. During CDC maintenance the reading display is paused, and the device also sends no events during maintenance; a new notification takes precedence over a concurrent
  read result.

The Dashboard's "device connected" requires at the same time that the P4 endpoint is ready, that there is a valid TX battery sample for the current binding, and that its
remaining validity has not run out. This sample travels back along TX → RX → P4 → Mac and serves to prove control-area communication; P4 USB
being online alone cannot substitute for it. When P4 is online but the sample is missing, invalid or past the 15-second validity, red text "Check control area" is shown; when P4 is offline it shows
"Device not connected", and during maintenance pause it shows "Checking device". This check reuses the existing battery data, does not query TX USB OTA,
and adds no new serial port or firmware protocol. It cannot separately locate whether the TX or RX segment failed; firmware that has not registered the battery method will not
show "device connected".

## Screen OTA

The GUI and `slashvibe-device-bridge ota` share the single `ScreenFirmwareUpdateCoordinator`. Transport reuses the existing owner through the
`CDCTransport` maintenance reservation; the private Unix sockets the CLI connects to
(`~/Library/Application Support/SlashVibe/Runtime/screen-ota.sock`, `screen-debug.sock`)
are served by the device runtime helper at fixed paths, and requests are delivered back to the App-side handler through IPC
(reverse requests in [device-runtime-ipc-v1](runtime/device-runtime-ipc-v1.md)); the CLI side has no serial
discovery, IOKit, CDC opener or read loop, and the paths and semantics stay stable.

`slashvibe-device-bridge ota txusb` borrows the CDC maintenance reservation through the same private socket,
sends `SVDBG:TXUSB STATUS`, waits 3 seconds for enumeration/handshake, then reads the raw STATUS and TEST evidence.
Whether the query succeeds, times out or disconnects, the reservation is released and normal HostLink resumes; P4 is not flashed or restarted.
The `ok` in the returned JSON means the diagnostic exchange succeeded; whether TX is connected must be read from `present`, `cdc` and `protocol`
in `diagnostics`; `ESP_ERR_NOT_SUPPORTED` must not be interpreted as TX not being plugged in.

Success requires confirming the image version, the running/configured partition and
`OTA_HEALTH state=valid pending_verify=0` together. END ACK, `SVOTA:DONE` or a USB re-enumeration are only intermediate
evidence; `outcomeUnknown` must persist the activation journal and reconcile, and blindly replaying END is forbidden.

The Mac is not responsible for P4 firmware build, factory flash or hardware design qualification.

## Related

- Depends on: [[adr/0001-macos-app-as-business-source]]
- Related: [[modules/VoiceInput/speech-runtime]]
- Implemented by: the `SlashVibeDevice*` family and the corresponding business-domain directories of `SlashVibe{Domain,Application,Infrastructure}`
- Tests: `Tests/SlashVibeTests/Device/`, `Tests/SlashVibeLogicTests/Device/`
