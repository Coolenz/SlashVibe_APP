# 0008 Display Source Switching and Microphone Subscription

Display, device input, and speaker output share one exclusive occupation surface arbitrated by the host; the microphone is a shared subscription service that runs in parallel with official dictation.

## Context

[0007](0007-third-party-integration-sdk.md) established the plugin integration surface, packaging, and process lifecycle. Running multiple resident plugins against one physical device still requires clear arbitration rules for screen, keys, speaker, and microphone—especially because plugins should switch cleanly like monitor inputs while background audio listeners coexist with official dictation.

The device screen, keys, and audio reach the host over the `usb-pw-hdlc-v1` link (USB streaming display for plugin frames, CoreAudio UAC2 for device microphone and speaker). Full wire and state-machine contracts live in [plugin-link-v1](../modules/EmbeddedSystemIntegration/plugin-link-v1.md) and [third-party-sdk-architecture](../modules/EmbeddedSystemIntegration/third-party-sdk-architecture.md).

## Decision

1. **One exclusive display/input/speaker surface; shared microphone subscription**: Screen, KEY1–KEY3, joystick, and speaker PCM share one exclusive holder arbitrated by the host's display session (`DevicePluginDisplayCoordinator`). The microphone is a shared subscription service with no preemption: multiple plugins may subscribe concurrently to either `deviceMic` (device UAC2 input) or `systemMic` (Mac default input), and official dictation runs in parallel. The Plugins page lists active microphone subscribers and their sources.
2. **Host-driven display switching**: The device exposes only two display modes (`agent_monitor` for built-in content and `streaming` for the single plugin display slot). The host owns holder arbitration and switches between built-in and enabled plugins via device KEY4; a second plugin requesting the occupied device slot receives `busy`. System events (device local menu, OTA, maintenance, disconnect, Mac display sleep) take priority over plugin display sessions.
3. **Device services follow connections, not processes**: Display occupation and microphone subscriptions live and die with the plugin's WebSocket connection. Plugin management and device services do not call each other; stopping a plugin drops its connection and both services reclaim resources automatically.
4. **Non-destructive inspection surface**: Selecting a plugin on the Plugins page can open a host-side logical display surface for read-only preview without competing for or disturbing the real device slot. The inspection surface receives no device input and discards speaker PCM; when the device slot frees up and the device endpoint is ready, the plugin transitions to the device slot.
5. **Mutually exclusive device endpoints, real device first**: The real device and the developer "simulated device" are mutually exclusive endpoints (`ActiveDeviceEndpoint` / `ActiveDeviceAudio`), with the real device always taking priority. Switching endpoints reclaims active device services first, then readies the new endpoint. Both endpoints share the same input dispatch rules (`DeviceInputDispatch`).
6. **Thin SDK library**: The official SDK libraries (`sdk/node`, `sdk/swift`) carry only protocol transport, lifecycle hooks, and config reading. They do not bundle runtimes or hide the protocol, so other languages can integrate directly.

## Consequences

- **Positive**: Background listening works naturally alongside official dictation without preemption conflicts.
- **Positive**: Stopping or crashing a plugin automatically reclaims display and microphone state via connection teardown.
- **Positive**: Plugin preview is non-destructive, and the simulated device exercises the same display and input paths as real hardware.
- **Negative**: Only one plugin can occupy the device screen at a time, and switching currently has only device KEY4 as an entry (no in-app switch button yet).
- **Negative**: While a plugin holds the screen, KEY1–KEY3 and the joystick go exclusively to that plugin.
- **Negative**: `systemMic` accesses the Mac's default input under the host's microphone permission; per-plugin microphone authorization and a one-click stop-all are not yet built.
- **Negative**: Web playback inside a plugin's embedded `page` routes to the Mac's default audio output rather than the device speaker (WebKit has no per-page output device API).

## Alternatives Considered

- **Single active source wrapping screen, input, and audio**: Rejected. Prevents background audio plugins and breaks independent voice lifecycles.
- **Four independent authorizations (screen, input, microphone, speaker)**: Rejected. Forces users to manage four separate concepts instead of one display switch plus shared mic listening.
- **Exclusive microphone session**: Rejected. Preemption silently breaks background listeners, while busy rejection breaks dictation.
- **Shared plugin runtime host (e.g., bundled Electron)**: Rejected. Turns runtime upgrades, signing, and packaging into a host maintenance burden.
- **Device-side multi-slot plugin switching**: Rejected. The device only renders the host's streaming channel; keeping switching in the host avoids firmware slot state.
- **Switch macOS default output to the device speaker while a plugin is on screen**: Rejected. Hijacks audio for all other macOS apps.

## Related

- Depends on: [[adr/0007-third-party-integration-sdk]]
- Depends on: [[adr/0001-macos-app-as-business-source]]
- Related: [[modules/EmbeddedSystemIntegration/overview]]
- Related: [[modules/EmbeddedSystemIntegration/third-party-sdk-architecture]]
- Related: [[modules/EmbeddedSystemIntegration/plugin-link-v1]]
