---
doc_type: architecture
status: accepted
project: slashvibe
scope: system
module: SlashVibeApplication
tags:
  - device-initialization
  - pairing
  - calibration
---

# Online device initialization and wireless Hall settings

The Mac Settings page provides two entries. **Device initialization** pairs TX/RX and calibrates the Hall sensor through the USB/POGO connection between TX and P4; **Wireless Hall and remote settings** use the paired, online 2.4 GHz link for calibration, settings and capture. Wireless operations do not require connecting TX over USB.

Both reserve the same CDC connection of the P4 through `ScreenFirmwareUpdateCoordinator.withPeripheralMaintenance`, are mutually exclusive with recording (including queued starts), OTA and other maintenance operations, and check for unconverged firmware activation records. Closing the page only ends the subscription; an accepted operation continues to run, and the lease is released when it finishes.

## Wired pairing and calibration

In "Settings → Device → Device initialization", click "Check device", close the joystick area so the magnet is in the closed position, then click "Start initialization". Sampling takes about 1 second, during which the device must stay still.

1. **Pre-check.** Within the same maintenance session, first request the maintenance capabilities of address 5, then read the TX running version through a controller status query and confirm the revision is within `0x0101006F...0x010100FF` (from 1.1.0 build 111), then confirm with `SVDBG:TXUSB PAIR_STATUS` that there is no active transaction. A custom range requires build 114 or later, and the P4 returns `requested_hall_range_mv`.
2. **Start.** By default one `SVDBG:TXUSB PAIR` is sent; a custom range sends `SVDBG:TXUSB PAIR <R>`. `queued=1 result=ESP_OK` means the request was accepted. The P4 writes the range only into the value of TX channel 4 START, and the values of RX START and both QUERYs stay 0.
3. **Confirm.** Poll every 500 ms, wait at most 3 seconds per poll, and observe at most 35 seconds from the start. It succeeds only if this round's status simultaneously satisfies `COMPLETE`, `active=0`, TX/RX both sides confirmed, `failure=NONE`, `bridge_error=0` and `result=ESP_OK`. A supported-version TX has by then written the baseline and range into VM and read them back. A historical COMPLETE and the cumulative `queue_drops` cannot determine this round's result.
4. **Handle an uncertain result.** If a disconnect, timeout or contradictory readback happens after the start, the UI shows "Result unconfirmed". The values already written may remain; the Mac does not resend PAIR automatically, and re-runs the pre-check at the next explicit start.

The wired R is the deviation of the normalized ADC voltage from the closed baseline, in mV. Enter a decimal integer 0-3290; blank or 0 uses the 15 mV preset. It is closed when the deviation `d <= R`, open when `d > R+10`, and keeps the previous state in between. The UI keeps this request's value separately. When idle it echoes 0; a custom request must echo the same R on every poll, and a default request may omit it only when the P4 lacks this field.

## Wireless calibration and remote settings

The Settings page and the CLI share `WirelessHallCalibrationCoordinator`. It first reads the state with QUERY; firmware that supports extended readings also returns the current R, the normal LED and the Hall voltage reporting switch STREAM. Over the wireless link the closed baseline can be recaptured, and R, LED or STREAM can also be saved individually.

- **Calibration range.** A parameterless `hall start` first queries the current R. If a valid R is returned, the Mac starts with that value; when the firmware provides only a basic response it sends a parameterless START. An explicit range can be 1-3290 mV, and an explicit 0 selects the TX firmware default. The 15 mV preset of the wired entry applies only to pairing initialization.
- **Transport.** The Mac goes through the P4's `SVDBG:HALL` interface, via MicControl, the RX UART and the UUID S wireless link to TX. Basic QUERY/START/CANCEL use four-byte wireless commands, the P4 assigns a non-zero u16 transaction for each call, the same request is retried up to three times within the same transaction, and the total wait is 2250 ms. It returns `transport=ESP_OK` once the matching RESULT/FLAGS two packets are both received.
- **Receive.** A basic response carries `op`, `transport`, `transaction`, `result`, `state`, `calibrated`, `sample_valid` and `position`; on a transport failure it contains only op/transport. The Mac validates the required fields, ranges and transaction number. When the P4 returns UNKNOWN it reports unsupported, and no response is handled as a timeout.
- **Start and cancel.** If the pre-check finds a capture or save transaction it returns busy. The Mac sends START only once (waiting at most 5 seconds), then sends a new QUERY every 250 ms, waiting at most 3 seconds each, with an overall limit of 35 seconds. CANCEL is serialized with QUERY, and cancellation is confirmed when it returns result 0 or 6 and the state is idle or ready. TX may return BUSY while writing VM; a result already saved may remain.

## CLI commands

Use the locally built helper from the repository root. It connects to the private socket of the running App. The following are independent operation examples; choose as needed.

```sh
SV_BRIDGE=./dist/SlashVibe.app/Contents/Resources/Helpers/slashvibe-device-bridge

"$SV_BRIDGE" hall query
"$SV_BRIDGE" hall start        # keeps the current R when it is read, and waits for a new QUERY to confirm the save
"$SV_BRIDGE" hall start 30     # saves R=30 mV when calibration completes
"$SV_BRIDGE" hall start 0      # uses the TX firmware default R (90 mV in TX firmware 1.1.0.114)
"$SV_BRIDGE" hall cancel
"$SV_BRIDGE" hall range 20     # saves R=20 mV only, without recapturing the baseline
"$SV_BRIDGE" hall stream 1     # persistently enables Hall voltage reporting
"$SV_BRIDGE" hall stream 0     # persistently disables it, without affecting battery level reporting
"$SV_BRIDGE" hall led 1        # normal LED indication on
"$SV_BRIDGE" hall led 0        # normal LED indication off; battery prompts are unaffected
"$SV_BRIDGE" hall capture 120  # returns immediately once accepted; captures for at most 120 seconds
"$SV_BRIDGE" hall label transition
"$SV_BRIDGE" hall label docked_closed
"$SV_BRIDGE" hall label docked_open
"$SV_BRIDGE" hall label detached_closed
"$SV_BRIDGE" hall label detached_open
"$SV_BRIDGE" hall capture-stop # stops and waits for the STREAM setting from before entering to be restored
"$SV_BRIDGE" hall status       # reads the App snapshot only, sends no device command
```

`range` accepts 1-3290 mV and only updates the range; `led` and `stream` accept 0/1, and the settings are persisted. `capture [seconds]` accepts 1-120 and defaults to 120 when omitted. Every command can take `--socket-path <absolute-path>` at the end; the socket must belong to the current user with permissions 0600, and the parent directory permissions 0700.

## Result determination for wireless operations

| Operation | Completion evidence |
| --- | --- |
| Calibration | A new QUERY after this START returns `result=0`, `state=4` (READY) and `calibrated=1` together, with `phase=succeeded`. The old READY at pre-check time is only the initial reading. |
| Save R, LED or STREAM | `phase=settingsSaved`, and the value the device reads back matches the request. |
| Capture and stop | `capture` is accepted asynchronously; track it with `status`. After stopping, check `capture.restorationConfirmed` to confirm the STREAM setting from before the capture has been restored or did not need changing. |
| Result unconfirmed | If a timeout, disconnect or contradictory readback occurs after writing or restoring settings, it may enter `phase=outcomeUnknown`. QUERY first to check the device, and avoid replaying write operations. |

Normally received CLI responses are JSON, containing `ok` and `hallSnapshot` or `error`. Exit code 0 means the request succeeded or was accepted, 1 means failure, and 64 means a parameter error. `status` only reads the App snapshot; to get a new device reading use `query`.

During capture you can view status, label conditions or stop; other operations return busy. Label `transition` before moving, and label the corresponding condition once stable. Capture keeps TX's no-operation shutdown behavior. Each capture holds at most 2048 records, and the next capture replaces the previous one, so export JSONL first. Capture is snapshot sampling, and high-frequency telemetry may drop samples.

`observation.remote` contains `flags`, `normalizedMV`, `physicalMV`, `rawADC`, `supplyMV`, `baselineMV`, `rangeMV`, `deviceTimeMS`, `receivedMS`, `ageMS`. 0xffff is reserved as an invalid value. `capture.records` additionally contains the condition and the App receive time; in CLI JSON, Date is seconds since 2001-01-01 UTC, while the JSONL exported by the App uses ISO-8601 with milliseconds, and both keep the device and P4 UInt32 clocks.

## Implementation and firmware basis

The [initialization and Hall contract](../../../Sources/SlashVibeDeviceProtocols/Initialization/), the [application coordinator](../../../Sources/SlashVibeApplication/Initialization/) and the [CDC session adapter](../../../Sources/SlashVibeDeviceClient/Initialization/) respectively define the data, the operation state and the transport; the Settings page subscribes to the coordinator's snapshots.

Wired initialization is based on the PAIR/PAIR_STATUS implementation in TX `75f57e1cd3666561ab3cd559d3b0f453ec4b316f` and P4 `ab3527b675200c39e9b53fec838eeb3f80d51b27`; the range extension requires TX 1.1.0.114 and RX 1.0.0.38 or later.

Wireless settings are verified at compile level for the App, the P4 Host and V6; firmware identity and fault-injection evidence are in the P4 repository `docs/evidence/P4_TX_RX_Hall_LED_2026-10-08.md`. RF link-loss notification, the actual LED, VM power-loss save, audio coexistence and the effect under the four conditions have not yet been verified on a real board.

## Related

- Related: [[modules/EmbeddedSystemIntegration/device-firmware-update]]
- Related: [[modules/EmbeddedSystemIntegration/overview]]
