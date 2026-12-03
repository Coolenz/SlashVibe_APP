# Online device initialization and wireless Hall settings

Mac Settings provides two device-setup workflows. **Device initialization** pairs TX and RX and calibrates the Hall sensor over the wired TX ↔ P4 USB/POGO link (regular users trigger it with default parameters from Settings → Device → Overview → Repair; developer mode exposes custom range entry). **Wireless Hall and remote settings** live in developer mode and calibrate, configure, or sample TX over the paired 2.4 GHz link without a wired TX USB connection.

Both workflows borrow the P4 CDC link through `ScreenFirmwareUpdateCoordinator.withPeripheralMaintenance` and are mutually exclusive with voice recording (including queued starts), firmware OTA, and other maintenance work. Wired initialization checks both P4 and TX/RX pending activation journals plus the TX shipping gate; wireless Hall checks only the TX/RX activation journal and is not blocked by a pending P4 journal. Closing the page lets an accepted pairing or calibration finish before releasing the lease, while wireless capture calls `stopCapture()` on view disappearance to restore the `STREAM` setting.

## Wired pairing and Hall initialization

Regular users run with the 15 mV default range; in developer mode, open Settings → Device → Device initialization, click "Check device", close the joystick area so the magnet sits in the closed position, and click "Start initialization". Sampling takes about 1 second, during which the device must stay still.

1. **Pre-check.** Within one maintenance session, query address-5 capabilities and read TX status to confirm `revision` is in `0x0101006F...0x010100FF` (1.1.0 build 111+), verify TX shipping state is neither pending nor guarded, and confirm via `SVDBG:TXUSB PAIR_STATUS` that no transaction is active. Custom range requires TX build 114+ and a P4 reply carrying `requested_hall_range_mv`.
2. **Start.** Default range sends `SVDBG:TXUSB PAIR`; custom range sends `SVDBG:TXUSB PAIR <R>`. Only `queued=1 result=ESP_OK` counts as accepted. P4 writes `<R>` only into TX channel 4 START; RX START and both QUERY values stay 0.
3. **Confirm.** Poll `PAIR_STATUS` every 500 ms (3-second per-poll limit, 35-second overall limit). Completion requires `COMPLETE`, `active=0`, `rx_confirmed=1`, `tx_confirmed=1`, `failure=NONE`, `bridge_error=0`, and `result=ESP_OK` together (on supported TX firmware, baseline and range are persisted to VM and read back by this point). Historical `COMPLETE` states and cumulative `queue_drops` do not prove completion.
4. **Uncertain outcomes.** After `PAIR` enters `running`, timeout lands in `timedOut`, while disconnect, malformed readback, cancellation, or transport errors land in `outcomeUnknown` (explicit rejections or device errors land in `failed`). Written values may persist on the device; Mac never auto-resends `PAIR` and re-runs pre-check on the next explicit start.

Wired `R` is normalized ADC voltage deviation from the closed baseline in mV (`0...3290` decimal integer; blank or `0` selects the 15 mV default). Deviation `d <= R` reads closed, `d > R + 10` reads open, and values in between keep the prior state. Idle echoes `requested_hall_range_mv=0`; custom requests require an exact echo on every poll, while default requests allow omission only on older P4 firmware lacking the field.

## Wireless calibration and remote settings

Settings and the CLI share `WirelessHallCalibrationCoordinator`. It reads device state with `QUERY`; firmware supporting extended `version=2` replies also returns current `R`, normal `LED`, and Hall voltage reporting (`STREAM`). Over wireless, the host can recapture the closed baseline or save `R`, `LED`, or `STREAM` individually.

- **Calibration range.** Parameterless `hall start` queries first: when a valid `R` (`1...3290`) is returned, Mac starts with that value; on basic-response firmware it sends parameterless `START`. An explicit range accepts `1...3290` mV, and explicit `0` selects the TX firmware default (the 15 mV wired default applies only to wired initialization).
- **Transport and validation.** Commands go over address-4 `SVDBG:HALL <cmd>` through P4, MicControl, RX UART, and the wireless link to TX. Basic replies carry `op`, `transport`, `transaction`, `result`, `state`, `calibrated`, `sample_valid`, and `position` (transport failures carry only `op`/`transport`). Extended `version=2` replies add `flags` and electrical readings; Mac cross-checks `flags` against the standalone fields and rejects any set reserved bit (bit 7, bits 11–15). Every non-`SAMPLE` reply requires a non-zero `transaction` distinct from the previous request. `SVDBG:UNKNOWN HALL` or `ESP_ERR_NOT_SUPPORTED` reports unsupported; missing replies time out.
- **Start and cancel.** Pre-check returns busy if capture or saving is active. `START` sends once (5-second timeout), then polls `QUERY` every 250 ms (3-second per-poll limit, 35-second overall limit). `CANCEL` serializes with `QUERY` and confirms when `result` is `0` or `6` and `state` is `idle` or `ready` (cancelling after VM write completes does not roll back saved calibration).

## CLI commands

Run `slashvibe-device-bridge` from the same build against the running app's private `screen-ota.sock` (45-second response timeout, 2 MiB response limit; override with `--socket-path <absolute-path>`, which enforces current-user ownership, socket mode `0600`, and directory mode `0700`):

```sh
SV_BRIDGE=./dist/SlashVibe.app/Contents/Resources/Helpers/slashvibe-device-bridge

"$SV_BRIDGE" hall query
"$SV_BRIDGE" hall start        # preserves read R when valid, then polls QUERY to confirm save
"$SV_BRIDGE" hall start 30     # saves R=30 mV upon calibration completion
"$SV_BRIDGE" hall start 0      # uses the TX firmware default R
"$SV_BRIDGE" hall cancel
"$SV_BRIDGE" hall range 20     # saves R=20 mV (1...3290) without recapturing baseline
"$SV_BRIDGE" hall stream 1     # persistently enables Hall voltage reporting (0 disables; battery unaffected)
"$SV_BRIDGE" hall led 1        # toggles normal LED indication (0/1; battery cues unaffected)
"$SV_BRIDGE" hall capture 120  # returns once accepted; captures 1...120 seconds (default 120)
"$SV_BRIDGE" hall label <transition|docked_closed|docked_open|detached_closed|detached_open>
"$SV_BRIDGE" hall capture-stop # stops capture and waits to restore prior STREAM setting
"$SV_BRIDGE" hall status       # reads in-memory app snapshot without talking to the device
```

## Wireless result determination and capture

| Operation | Completion evidence |
| --- | --- |
| Calibration (`start`) | A post-`START` `QUERY` returns `result=0`, `state=4` (READY), and `calibrated=1` together, with `phase=succeeded` (re-verified by the CLI). A pre-check READY does not count. |
| Save `range` / `led` / `stream` | `phase=settingsSaved` with readback matching the requested value. |
| Capture and stop | `capture` starts asynchronously; track with `status`. After stopping, check `capture.restorationConfirmed` to verify `STREAM` was restored or needed no change. |
| Unconfirmed result | Timeout, disconnect, or contradictory readback after writing or restoring settings enters `outcomeUnknown`; run `query` first instead of replaying writes. |

CLI responses are JSON containing `ok` plus `hallSnapshot` or `error`, exiting `0` on success/acceptance, `1` on failure, and `64` (`EX_USAGE`) on invalid arguments.

Capture reads `streamEnabled` first, sends `STREAM 1` if needed, then polls `SVDBG:HALL SAMPLE` every 80 ms (2-second timeout; `ESP_ERR_TIMEOUT` maps to `noSample` without aborting capture) and deduplicates records by `receivedMS`. Readings with `ageMS > 240` or `!measurementValid` mark `stale=true`. While capturing, only `status`, `label`, and `capture-stop` are accepted; other commands return busy. Each capture stores at most 2048 records and the next capture replaces them, so export JSONL first.

`observation.remote` carries `sampleSequence`, `flags`, `normalizedMV`, `physicalMV`, `rawADC`, `supplyMV`, `baselineMV`, `rangeMV`, `deviceTimeMS`, `receivedMS`, and `ageMS` (`0xffff` is reserved for invalid readings, never 0 mV). `capture.records` adds `condition` and `hostReceivedAt`: CLI JSON encodes dates with Swift's default `JSONEncoder` (seconds since 2001-01-01 UTC), while app-exported JSONL uses ISO-8601 with fractional seconds; both preserve the device and P4 `UInt32` clocks.

## Related

- Related: [[modules/Device/device-firmware-update]]
- Related: [[modules/Device/overview]]
- Implemented by: `Sources/SlashVibeDeviceProtocols/Initialization/`
- Implemented by: `Sources/SlashVibeApplication/Initialization/`
- Implemented by: `Sources/SlashVibeDeviceClient/Initialization/`
