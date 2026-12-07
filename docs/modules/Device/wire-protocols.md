# SlashVibeDeviceProtocols

`SlashVibeDeviceProtocols` is the Mac-side Swift implementation of the host–device communication contract: Screen USB CDC and Vendor codecs, local device-runtime IPC frames, firmware-update DTOs, plugin frames, and Screen debug parsers. It implements the contract separation in [ADR 0010](../../adr/0010-host-device-contract-separation.md): both the host (`SlashVibeDeviceClient`) and the device subprocess (`SlashVibeDeviceRuntimeCore`) depend on it, while it depends only on `Foundation` and `SlashVibeDomain` (see [Device overview](overview.md#screen-link-and-application-workflows)).

## Directory and boundaries

| Directory | Contents | Owning contract doc |
| --- | --- | --- |
| `USBHDLC/` | Screen V6 wire codecs: `pw_hdlc` framing (`USBHDLCFrame`, `USBHDLCFrameDecoder`); **address-1 device business bodies** (`USBDeviceBusinessType`: session binding `USBDeviceSession`, snapshot transactions `USBSnapshot*`, input and navigation `USBInputReport`/`USBNavigationChange`, user actions and results `USBUserAction`/`USBUserActionResult`, Other dictation results `USBOtherDictationResult`, recording state `USBRecordingState`, host display state `USBHostDisplayStatePayload`); **address-2 control messages** (`USBControlMessage`, `USBFirmwareInspection`, `USBScreenSettingsControl`, `USBTXBattery`, `USBDisplayMode`); **address-5 maintenance frames** (`USBMaintenanceFrame`); **Vendor Bulk OUT display frames** (`USBDisplayStreamFrame`); encoding helpers (`USBBinaryCodec`, `UTF8SafeTruncator`, `CRC32`) | [CDC Screen downlink](links/SV-cdc-display-downlink.md) |
| `DeviceRuntimeIPC/` | Host ↔ device-subprocess IPC frames, hello and capability snapshot, op catalog, request/response envelopes, and error model | [Device runtime IPC v1](runtime/device-runtime-ipc-v1.md) |
| `FirmwareUpdate/` | Cross-process firmware install shapes: maintenance session, per-target update and workflow snapshots, Screen image layout manifest, and OTA page control (`DeviceOTAUICommand`) | [Device firmware update](device-firmware-update.md) |
| `ScreenDebug/` | Address-4 debug line parser (`ScreenDebugLine`), board LED, TX shipping state, health snapshot, and TX battery contracts | [Device firmware update](device-firmware-update.md), [Device settings](device-settings.md) |
| `DevicePlugins/` | PluginLink messages: hello and capabilities, display session, input events, mic subscription, page and badge, lifecycle, and access point | [PluginLink v1](../Plugins/plugin-link-v1.md) |
| `Display/` | Shared Screen port protocols and value types: projection snapshots (`DisplaySnapshot`, `TaskBoard`, `TaskCardWaiting`, `TokenMetrics`), `VoiceTarget`, host scroll, settings, and debug transport ports | [Device overview](overview.md) |
| `Initialization/` | Wired device initialization and wireless Hall calibration shapes | [Online device initialization](device-initialization.md) |
| `DeviceEndpoint/` | Device endpoint and projection port shapes | [Device overview](overview.md) |

Boundaries:
- [`CDCTransport`](../../../Sources/SlashVibeDeviceRuntimeCore/Transport/CDCTransport.swift) in the device subprocess owns Screen USB CDC I/O exclusively; this module holds only codecs and DTOs and never opens a serial port ([Device bridge](overview.md#device-bridge)).
- Snapshot encoding lives here, while the in-flight snapshot, latest pending content, and confirmed baseline live in the host's [`DeviceRuntimeIPCProjectionPublisher`](../../../Sources/SlashVibeDeviceClient/Display/DeviceRuntimeIPCProjectionPublisher.swift); the subprocess only writes fragments and forwards device results.
- Cross-target types are `public`, and internal helpers default to `internal`; reusable byte checksums (such as CRC) may be public with scope limited to checksum computation.
- Fields that may contain local paths, command lines, or credentials never enter regular Screen payloads.

## Wire format and shared test vectors

- **Protocol ownership.** This module implements `usb-pw-hdlc-v1` on Mac. [SlashVibe Screen main](https://github.com/SlashVibeTeam/SlashVibe_Screen/tree/main) owns the firmware side. See the [Screen V6 cross-device protocol](https://github.com/SlashVibeTeam/SlashVibe_Screen/blob/main/docs/development/cross_device_protocol.md) for task snapshots, speaker volume, firmware admission and rollback, and UAC2.
- **Lockstep changes.** Any wire format change lands on both ends together and updates the three shared vector files registered in [Tests/Fixtures/DeviceProtocols](../../../Tests/Fixtures/DeviceProtocols/README.md) (`usb-pw-hdlc-v1-vectors.json`, `usb-pw-hdlc-v1-screen-v6-vectors.json`, `host-display-state-v1-vectors.json`). Both the Mac Swift contract tests and the Screen SDK's `tools/verify_sdk.sh` host suite pass before merge. Host policies above the wire (send timing, retries, deduplication, arbitration) live in the owning documents under `docs/modules/Device/`.

## Local screen debugging

`slashvibe-device-bridge` injects input or reads diagnostics through the device subprocess's `screen-debug.sock`, reusing the app-owned CDC connection (for version, health, and shipping commands, see [Device firmware update](device-firmware-update.md#shipping-mode-and-device-inspection)):

```sh
slashvibe-device-bridge debug screen input switchBoardNext
slashvibe-device-bridge debug screen inspect
```

While an OTA maintenance session holds CDC, the runtime rejects debug input. `screen-debug.sock` checks caller UID, enforces `0700` directory mode and `0600` socket/lock permissions, and caps requests at 4 KiB with bounded read and write timeouts.

## Related

- Related: [[adr/0010-host-device-contract-separation]]
- Related: [[modules/Device/overview]]
- Implemented by: `Sources/SlashVibeDeviceProtocols/`
