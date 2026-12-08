# Device Settings (Mac ↔ Screen)

This page defines the structure of the Mac Device settings chapter, the Screen configuration and custom cue sound sync contracts, and the TX battery and end-to-end device communication gate. Wire field definitions live in the protocol codecs, and visual tokens follow `Sources/SlashVibeApp/DesignSystem/Theme.swift`.

## Page structure and ownership

The Screen provides no local production settings page; Mac is the only user-facing configuration surface (Screen V6 also carries no wire command to replay device onboarding). Agent, Voice, OTA, and Screen settings operate independently, and a missing capability degrades only the item that depends on it.

The Device settings chapter separates everyday controls from developer-only controls ([Device chapter](../../../Sources/SlashVibeApp/Features/Settings/SettingsContinuousView.swift), [developer panel](../../../Sources/SlashVibeApp/Features/Settings/Device/DevicePageView.swift)):

| Area | Audience | Source of truth and delivery |
| --- | --- | --- |
| Device overview (connection state, running version, firmware update check/entry, repair) | All users (developer mode adds device ID, TX battery, last-received time) | Live reads from `DisplayCoordinator`, `UpdateBadgeStore`, and `TXPowerCoordinator` |
| Screen brightness (20%–100%) | All users | Host-persisted (`AppPreferenceKeys.DeviceScreen.brightness`); `ScreenSettingsCoordinator` pushes it idempotently on write and on reconnect |
| Speaker volume (0%–100%) | All users | The connected Screen owns the value on supported firmware; Mac applies the host gain only on legacy firmware or the simulated device |
| Device session list ordering | All users | Host preference (`AgentSessionOrdering`) projected down to the Screen; builds with the firmware renderer show a live five-session firmware preview |
| Audio input, full Screen settings, board LED, TX battery details, wired initialization, wireless Hall calibration | Developer mode only | Dedicated coordinators communicating through the single CDC owner |

## Screen configuration sync and board LED

Persisted Screen configuration uses address-2 control methods `settings.screen.read` and `settings.screen.apply` (`USBScreenSettingsControl.swift`), enabled only when the device advertises both methods at handshake (`supportsConfigSyncV2`). Configurable fields are joystick orientation (8 rotation/mirror transforms), brightness (20–100), sound effects toggle, startup sound toggle, and startup sound preset.

- **Optimistic concurrency and read-back:** `ScreenSettingsCoordinator` holds the device's `authoritative` snapshot (with `revision`) and a local `draft`. Saving sends only changed fields with `expected_revision`, and succeeds only when the Screen returns `ok` with a new snapshot. Each send waits up to 2 seconds and retries up to 3 attempts with 100 ms backoff.
- **Sync phases (`ScreenSettingsSyncPhase`):** `reconnecting`, `unsupported`, `loaded`, `saving`, `error`, and `outcomeUnknown`. A `revisionConflict` updates `authoritative` while keeping the user's draft. Transport failure, timeout, disconnect, `busy`, `applyFailed`, or `persistFailed` enters `outcomeUnknown`, preserving the draft without replaying the patch until a subsequent `read` reconciles live device state.
- **Host brightness convergence:** `ScreenSettingsCoordinator` stores the host's desired brightness through `BrightnessStore`. When the device is unreachable, a request is in flight, or an unsaved settings draft exists, it records the value and delivers it after the next read-back or acknowledgement; on `revisionConflict`, it resends once against the new revision. When an earlier patch outcome is unknown (`hasUncertainPatch`), reconnect only reconciles and adopts the device value instead of overwriting it.
- **Startup preset encoding:** writes encode `PS5` (default) as `0` and `Mac` as `1`; decoding device replies accepts `0` and `2` as `PS5` and `1` as `Mac`, rejecting all other wire values as malformed.
- **Board LED:** `ScreenLEDCoordinator` reads and writes LED state on demand over address-4 debug text while the panel is visible and the binding is ready. It never applies optimistic toggles; disconnect, timeout, or failure clears the cached state and reports an explicit status (`available`, `working`, `unknown`, `disconnected`, `busy`, `unsupported`, `failed`).

## Screen speaker volume

On firmware that advertises unified volume, address 2 `settings.screen.read` returns both `speaker_volume_bps` (0–10000) and `speaker_volume_state` (`unset`, `set`, or `unavailable`). Its linear gain applies to cues, startup sound and streaming audio. Mac uses `settings.screen.apply` with the current `expected_revision` and a `changes` object containing only `speaker_volume_bps`. Volume and other Screen settings share one request lane. The slider displays the latest requested value and keeps only the newest queued target. A completed or failed volume write releases the lane so the next target can be sent. A revision conflict refreshes the settings snapshot for subsequent writes.

Initialization sends the previous host gain, including mute, when the live reply reports `unset` and `ok.persistence=stored`. Playback continues with host gain until a settings reply reports that Screen owns gain. If initialization times out, later slider changes can still be sent. Older firmware and the simulator use the host slider's square-law gain. See the [Screen speaker-volume specification](https://github.com/SlashVibeTeam/SlashVibe_Screen/blob/main/docs/development/cross_device_protocol.md#device-speaker-volume).

## TX battery and connection status

TX battery readings travel over address-2 control messages: `TX/status.battery.read` for on-demand reads and `TX/status.battery.changed` for change notifications. Both share the same payload: `freshness` (`fresh`, `stale`, or `no_sample`), `valid`, `percent` (present only when `valid` is true, in `0...100`), `charging`, `external_power`, and `age_ms` (`nil` with both power flags false on `no_sample`). The protocol reports no full, low-battery, or low-voltage flags.

- **Sampling and expiry:** `TXPowerCoordinator` subscribes to inbound events for the current binding, performs one read when a Screen binding becomes ready and one when Settings opens, and skips requests when `sys.protocol.list` omits the method. The coordinator itself runs no timer, while `TXPowerIndicator` (in the Dashboard header and developer overview) calls `load()` every 5 seconds whenever `snapshot.state != .available` so notifications missed during startup or maintenance recover automatically. Freshness lasts 15 seconds (`USBTXBattery.freshWindowMilliseconds = 15_000`), with remaining validity computed as `15000 - age_ms` from request send time so RTT counts toward age. Expiry, disconnect, or binding change clears percentage and charging state; CDC maintenance pauses display; a newer event supersedes an in-flight read reply.
- **End-to-end device communication gate (`TXPowerCoordinator.hasVerifiedDeviceCommunication`):** requires both a ready P4 endpoint and a fresh, valid TX battery sample for the current binding, proving TX → RX → P4 → Mac control-area communication. Dashboard, the status-bar menu, and onboarding all read this gate (loopback simulated devices bypass it on Dashboard and onboarding): an online P4 with a missing, invalid, or expired sample shows "Check control area" on Dashboard, an offline P4 shows "Device not connected", and a maintenance pause shows "Checking device".

## Implementation boundaries

- SwiftUI views hold no transport, file handles, or transaction retries: the view model publishes UI state, Application coordinators handle import, conversion, sync, and reconciliation, and `CDCTransport` in DeviceRuntimeCore owns the serial descriptor and write queue exclusively.
- Screen Detail → Host session focus handoff and return match by `taskID + operationNumber` in `HostSessionHandoffCoordinator`; see [Controller input and audio interface](links/controller-input-interface.md).

## Related

- Related: [[modules/Device/overview#Device bridge]]
- Related: [[modules/Device/links/SV-cdc-display-downlink]]
- Related: [[modules/Device/links/controller-input-interface]]
- Implemented by: `Sources/SlashVibeApp/Features/Settings/Device/`
- Implemented by: `Sources/SlashVibeApplication/Display/ScreenSettingsCoordinator.swift`
- Implemented by: `Sources/SlashVibeApplication/ScreenDebug/TXPowerCoordinator.swift`
- Implemented by: `Sources/SlashVibeApplication/ScreenDebug/ScreenLEDCoordinator.swift`
- Implemented by: `Sources/SlashVibeInfrastructure/Display/AVFoundationScreenSoundAssetPreparer.swift`
