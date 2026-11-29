---
doc_type: architecture
status: accepted
project: slashvibe
scope: module
module: SlashVibeDeviceProtocols
tags:
  - protocol
  - wire
  - codec
  - device
---

# SlashVibeDeviceProtocols

The Mac-side Swift implementation of the host–device communication contract: wire codecs for the Screen USB CDC link, the local device-runtime IPC frames, firmware-update shapes, device-plugin frames, and screen-debug parsers. It is the contract layer of [ADR 0010](../../adr/0010-host-device-contract-separation.md): the host (`SlashVibeDeviceClient`) and the device subprocess (`SlashVibeDeviceRuntimeCore`) both depend on it, and it depends only on `SlashVibeDomain`. The in-project dependency and module boundaries are in the [protocol module row of the embedded overview](../EmbeddedSystemIntegration/overview.md#cdc-runtime-state-ownership).

## Wire format

- Protocol: this module is the Mac-side implementation of `usb-pw-hdlc-v1`; the Screen side is in [SlashVibe_Screen](https://github.com/SlashVibeTeam/SlashVibe_Screen) (`components/sv_usb_hdlc/`, `components/sv_hostlink/`), and the shared test vectors in `Tests/Fixtures/DeviceProtocols/` check both sides.
- Firmware implementation: [SlashVibeTeam/SlashVibe_Screen](https://github.com/SlashVibeTeam/SlashVibe_Screen), the public Screen V6 firmware repository; its source and docs are the reference for the address 2 method table and V6 interface behavior.

Any change to the wire format lands on both sides together, with the shared test vectors updated in the same change. Mac-side rules that live on top of the wire (send timing, retries, deduplication, arbitration) are documented in the owning documents under [EmbeddedSystemIntegration](../EmbeddedSystemIntegration/overview.md), not here.

## Directory

| Directory | Contents | Mac-side contract doc |
| --- | --- | --- |
| `USBHDLC/` | The USB CDC carrier of Screen V6: `pw_hdlc` frame encoding and streaming decoding (`USBHDLCFrame`, `USBHDLCFrameDecoder`); address 1 bodies for session binding (`USBDeviceSession`), snapshot transactions (`USBSnapshotTransaction`, `USBSnapshotFragmenter`, `USBSnapshotTransactionChain`, `USBSnapshotResult`), input state and navigation changes (`USBInputReport`, `USBNavigationChange`), user actions and results (`USBUserAction`, `USBUserActionResult`), Other dictation results (`USBOtherDictationResult`), recording state (`USBRecordingState`), host display state (`USBHostDisplayStatePayload`), screen settings (`USBScreenSettingsControl`), sound assets (`USBSoundAssetTransaction`), TX battery samples (`USBTXBattery`), display mode and Vendor streaming frames (`USBDisplayMode`, `USBDisplayStreamFrame`); address 2 control messages and firmware inspection queries (`USBControlMessage`, `USBFirmwareInspection`); address 5 maintenance frames (`USBMaintenanceFrame`); shared encoding helpers (`USBBinaryCodec`, `UTF8SafeTruncator`, `CRC32`) | [CDC Screen downlink](../EmbeddedSystemIntegration/links/SV-cdc-display-downlink.md) |
| `DeviceRuntimeIPC/` | IPC frames, hello and capability snapshot, op catalog, request/response envelopes and the error model between the host and the device subprocess | [Device runtime IPC v1](../EmbeddedSystemIntegration/runtime/device-runtime-ipc-v1.md) |
| `FirmwareUpdate/` | Cross-process shapes of firmware installation: the maintenance session, per-target upgrade and batch workflow shapes, the UI resource bundle descriptor (`ScreenUIResourceBundleCodec`), and OTA page control (`DeviceOTAUICommand`) | [Device firmware update](../EmbeddedSystemIntegration/device-firmware-update.md) |
| `ScreenDebug/` | Address 4 debug line parsing (`ScreenDebugLine`), LED control, shipping state, health snapshot, and the TX battery source | [Device firmware update](../EmbeddedSystemIntegration/device-firmware-update.md) |
| `DevicePlugins/` | PluginLink messages: hello and capabilities, display session, input events, microphone subscription, page and badge, lifecycle, and the access point | [PluginLink v1](../EmbeddedSystemIntegration/plugin-link-v1.md) |
| `Display/` | Port protocols and value types shared by the screen port contracts: projection snapshots (`DisplaySnapshot`, `TaskBoard`, `TaskCardWaiting`, `TokenMetrics`), voice target, host scroll, settings and debug transport ports | [Embedded system overview](../EmbeddedSystemIntegration/overview.md) |
| `Initialization/` | Device initialization and wireless Hall calibration shapes | [Online device initialization](../EmbeddedSystemIntegration/device-initialization.md) |
| `DeviceEndpoint/` | Device endpoint shapes | [Embedded system overview](../EmbeddedSystemIntegration/overview.md) |

## Boundaries

- The Screen USB CDC is sent and received by [`CDCTransport`](../../../Sources/SlashVibeDeviceRuntimeCore/Transport/CDCTransport.swift) in the device subprocess; this target holds only codecs and DTOs and never opens a serial port. [Hardware bridge](../EmbeddedSystemIntegration/overview.md#hardware-bridge)
- The snapshot transaction encoding lives here; the in-flight snapshot, the latest pending content, and the confirmed baseline are held by the host's [`DeviceRuntimeIPCProjectionPublisher`](../../../Sources/SlashVibeDeviceClient/Display/DeviceRuntimeIPCProjectionPublisher.swift), and the subprocess only writes fragments and forwards device results.
- Types used across targets are `public`, and helper types inside the module default to `internal`. CRC functions reusable by external encoders may be public, with responsibility limited to byte checksums.

## Shared test vectors

The cross-end contract is pinned by the shared vectors in [Tests/Fixtures/DeviceProtocols](../../../Tests/Fixtures/DeviceProtocols/README.md): the upstream vector file decoded byte for byte by `USBHDLCFrameCodecTests`, per-business codec tests (`USBSnapshotCodecTests`, `USBInputCodecTests`, `USBUserActionCodecTests`, `USBOtherDictationCodecTests`, `USBSoundAssetTransactionTests`, `USBTXBatteryTests`, `USBDisplayModeControlTests`, `USBDisplayStreamFrameTests`, `USBRecordingStateCodecTests`, `USBScreenSettingsControlTests`, `USBMaintenanceFrameTests`), and transport-level behavior tests (`CDCTransportTests`, `CDCControlMessageClientTests`, `USBDeviceSessionTests`). The firmware side runs the same vectors from its own checkout (`tests/host.sh`).

## Local screen debugging

`slashvibe-device-bridge` injects input or reads diagnostics through the device subprocess's `screen-debug.sock`, reusing the screen's CDC connection:

```sh
slashvibe-device-bridge debug screen input switchBoardNext
slashvibe-device-bridge debug screen inspect
```

While an OTA maintenance session holds CDC, the runtime rejects debug input. The debug socket checks the caller's UID, the parent directory permission is `0700`, the socket and lock file permission is `0600`, and requests are bounded by a size limit and an absolute timeout.

## Related

- Related: [[adr/0010-host-device-contract-separation]]
- Related: [[adr/0012-usb-pw-hdlc-link]]
- Related: [[modules/EmbeddedSystemIntegration/overview]]
- Implemented by: `Sources/SlashVibeDeviceProtocols/`
