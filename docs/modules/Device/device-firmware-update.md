# P4 / TX / RX firmware installation and recovery

This document covers firmware installation once packages are staged locally: batch order, wire transfer protocols, observation-driven recovery, failure diagnostics, and engineering CLI commands. For Settings-page update checks, remote downloads, and button states, see [update distribution](update-distribution.md#settings-page-entry-and-download).

## Installation order and connection conditions

`DeviceFirmwareWorkflowCoordinator` orchestrates a batch, and `DeviceFirmwareUpdateCoordinator` runs per-target preflight, inspection, installation, and reconciliation. P4 (Screen) updates over Screen CDC, TX (Controller) over P4 USB Host/POGO, and RX (Receiver) over P4 UART. The app ships no bundled firmware; remote downloads from Settings and explicit `--image` engineering runs share this executor ([batch workflow](../../../Sources/SlashVibeApplication/FirmwareUpdate/DeviceFirmwareWorkflowCoordinator.swift), [per-target executor](../../../Sources/SlashVibeApplication/FirmwareUpdate/DeviceFirmwareUpdateCoordinator.swift)).

Staged packages travel by value. `DeviceFirmwareRemoteUpdateFlow` passes the batch files to `DeviceFirmwareWorkflowCoordinator.startStagedUpdate(files:)`, and the workflow hands each target its own files at preflight and install through `DeviceFirmwareWorkflowPort` rather than reading from a shared directory. The workflow retains those files for the lifetime of the batch and replaces them on the next start: within one app session, `workflow-reconcile` resumes the remaining plan after confirming the pending target; after an app restart, the batch is gone and reconciliation only verifies the pending target. First-time pairing, repair, and Hall calibration never use staged firmware.

1. **Pre-check.** Before preflighting targets, the workflow checks for a pending activation journal. Even an empty batch or one omitting the pending target must resolve the prior commit first. With no pending record and an empty batch, the workflow returns to idle; otherwise it preflights every target artifact.
2. **Ordering and P4 bootstrap.** A batch normally installs TX → RX → P4 so the P4 hosting both peripheral links restarts last. When P4 lacks unified OTA page support (no bit 4 in `0x85`), the batch requires a newer P4 artifact (same-version packages are rejected for bootstrap): it installs P4 first using the legacy screen OTA page — requiring only Mac↔P4 online, without checking TX USB — confirms the unified OTA page capability, and then continues with the remaining targets.
3. **Per-target version and presence check.** Before writing each target, the workflow inspects its live state. A running version equal to or higher than the candidate is recorded in `alreadyCurrentTargets` and skipped; an online target with an unknown version is allowed to install. P4 application images and UI resource bundles are paired, so changing resources requires bumping the P4 app version. TX must report `state=READY usb_now=1 enum=1 protocol=1` within a 5-second settle window (polled every 1 second); RX is checked independently over UART. Neither P4 nor RX requires TX to be connected.
4. **Wrap-up and interruption.** A TX enumeration timeout or an unreadable peripheral is recorded in `unavailableTargets` and the batch continues. A P4 inspection failure, busy maintenance channel, unresolved activation journal, or actual install failure stops the batch. If every planned target is unreachable with no `alreadyCurrentTargets`, the batch fails explicitly. Completed targets stay in `completedTargets`, and later retries re-inspect live device state.

The workflow snapshot exposes `plannedTargets`, `currentTarget`, the three outcome sets, `phase`, `currentUpdate`, and `failure`; each per-target snapshot carries `operationID`, image metadata, phase, progress, and device observations. Reaching 100% transferred bytes still requires post-transfer verification. Cancellation is supported only while waiting for TX enumeration. Transfer and confirmation hold an exclusive maintenance session; status queries during an active install read the in-memory snapshot.

## Manual commands

Run the `slashvibe-device-bridge` binary from the same build as the running app while the app is active and connected to the Screen. To flash P4 without the app, quit the app first to release the serial port and run `scripts/send_usb_ota.py` from the firmware repository.

Settings starts staged batches; engineering commands observe, cancel waiting, reconcile, or reset a failed batch. Explicit `--target` `preflight` and `install` commands always require an absolute `--image` path because the app carries no fallback firmware ([control handler](../../../Sources/SlashVibeApplication/FirmwareUpdate/ScreenFirmwareUpdateControlHandler.swift)).

```sh
HELPER=./dist/SlashVibe.app/Contents/Resources/Helpers/slashvibe-device-bridge

"$HELPER" ota workflow-status    # batch progress and completed/skipped targets
"$HELPER" ota cancel-waiting     # valid only while waiting for TX enumeration
"$HELPER" ota workflow-reconcile # verify pending target, then resume same-session batch
"$HELPER" ota reset-failed       # end failed task locally: archive journal and allow retry

# Single-target inspection, preflight, and post-END reconciliation
"$HELPER" ota inspect --target tx
"$HELPER" ota preflight --target tx --image /absolute/file.bin
"$HELPER" ota reconcile --target tx
```

- **Arguments.** For TX and RX, omitting `--manifest` looks up `<image>.manifest.json` and fails if absent; TX and RX reject `--assets`. P4 accepts optional `--assets /absolute/ui_assets.bin` and rejects `--manifest`. Without `--target`, `status`, `inspect`, `restart`, `preflight`, `install`, and `reconcile` operate on P4. Start an install only after preflight succeeds.
- **`ota txusb`.** Borrows the CDC maintenance reservation over `screen-ota.sock`, sends `SVDBG:TXUSB STATUS` to wake P4's lazy USB Host, waits 3 seconds, then sends `SVDBG:TXUSB STATUS` and `SVDBG:TXUSB TEST`, finishing on a `SVDBG:TXUSB TEST ` line or `start=0` (8-second overall timeout) without flashing or restarting P4. `ok: true` reports only that the diagnostic exchange completed; judge TX readiness from `state`, `usb_now`, `enum`, `protocol`, and `cdc` in `diagnostics`, and treat `ESP_ERR_NOT_SUPPORTED` as an unsupported probe rather than an unplugged controller.
- **Reconciliation and reset.** Single-target `ota reconcile --target <p4|tx|rx>` reads live device state against the existing journal without retransmitting or replaying END. `reset-failed` moves pending journals verbatim into `Archived/` in the same directory without sending BEGIN, END, or restart and without recording success. The product assumes one device set per Mac; after an app restart, pending installs are verified directly through P4 without manual identity confirmation.
- **Control socket and constraints.** Commands talk to the app's private `screen-ota.sock`, enforcing peer UID, request ID, response size, and timeout checks. Workflow commands reject target and path flags and return `workflowSnapshot`; explicit `--target` commands return `deviceSnapshot`. Errors return JSON and a non-zero exit code; exiting the CLI does not cancel an accepted request. Because a maintenance reservation degrades the regular HostLink binding, connection health during installation follows maintenance disconnect events and write ownership rather than regular HostLink readiness. If macOS blocks a dev build from reading Desktop paths, copy the image and matching manifest into `~/Library/Application Support/SlashVibe/FirmwareUpdate/` first.

## Transfer protocols and confirmation

P4 maintenance runs on HDLC address 5 (`USBMaintenanceFrame.swift`). Each request has a 7-byte header (operation, non-zero sequence, 32-bit argument) and up to 512 bytes of payload. Each reply has a 4-byte header (reply type, echoed operation, echoed sequence): `0x80` ACK, `0x81` error (`esp_err_t` + reason), `0x82` Screen OTA status, `0x83` DONE, `0x84` TX/RX bridge status, `0x85` capabilities, and `0x86` UI resource transaction status.

### TX and RX

| Target | Manifest protocol | `product_id` | Image limit |
| --- | --- | --- | --- |
| TX | `sv-tx-usb-ota-v1` | `AW366TX` | 232 KiB |
| TX | `sv-tx-usb-ota-v1` | `AC710TX` | 1004 KiB |
| RX | `sv-rx-uart-ota-v1` | `AC710RX` | `0xFB000` |

Preflight verifies `revision`, SHA-256, and declared size, and passes the verified immutable bytes to transfer. RX requires `image_size` and CRC16-XMODEM (if `size` is also present, both must match) and a non-zero JSON integer `revision`. TX verifies both `size` and `image_size` when both exist, verifies CRC16 when declared, and accepts a non-zero JSON integer, decimal string, `0x` hex string, or 1-to-4-octet dot string for `revision`.

- **Negotiation and commands.** Query capabilities (`0x01` → `0x85`) and require bit 1 for TX or bit 2 for RX with `maximumBlockLength >= 192`; TX also waits up to 20 seconds for `SVDBG:TXUSB STATUS` to report `state=READY`. TX uses `0x20…0x24` and RX uses `0x50…0x54` for BEGIN, DATA, END, ABORT, and QUERY. DATA uses window 1 with chunks up to 192 bytes. BEGIN carries 6 bytes (`crc16` + `revision`) for `AW366TX`, and 14 bytes (appending NUL-terminated 8-byte `product_id`) for `AC710TX`/`AC710RX`.
- **Replies and error mapping.** Each bridge request receives zero or more `0x84` status frames followed by `0x80` ACK or `0x81` error, all echoing operation and sequence. Validate the final `0x84` before ACK: `nextOffset <= 0xFB000`, `maximumChunkLength == 192`, ACK argument equals `nextOffset`, and accepted length equals payload length. Timeouts are 9 seconds for standard commands, 10 seconds for BEGIN, and 11 seconds for END. `ESP_ERR_TIMEOUT` or reasons containing `tx ota response timeout` / `RX response timeout` map to timeout; `tx usb not ready`, `RX UART send failed`, and `RX status queue or UART fault` map to unavailable; all other rejections report `deviceRejected` with bridge status and reason.
- **Commit and confirmation.** Before sending END, atomically write and fsync `FirmwareUpdate/mic-activation.json`; if writing fails, skip END. After any failure, stop BEGIN/DATA/END: before END is attempted, send one ABORT only when a follow-up QUERY proves pre-commit state (`1`, `2`, or `3`), and append any recovery query/ABORT error to the failure description rather than overwriting it with the outer transport error. Once END is attempted, only QUERY is allowed (never auto-ABORT or restart): poll every 500 ms within a 90-second window for TX or 45-second window for RX (9-second limit per query). Temporary timeout, unavailable, or query rejection inside the confirmation window resets the stability timer and keeps polling, whereas transfer-phase rejections fail immediately. Installation succeeds and resolves the journal only after `state=0, detail=0, next=0` with the target `revision` holds continuously for at least 12 seconds.

### P4 application and UI resources

P4 installation requires `0x85` bit 0; bundled UI resources also require bit 3, `maximumBlockLength >= 192`, and slot limits, layout SHA-256, and hardware profile matching `ScreenUIResourceBundleCodec`. Chunk size is `min(deviceLimit, 512)`. All maintenance requests default to a 10-second timeout; a 15-second write stall yields `ESP_ERR_TIMEOUT` (`OTA write stalled`), handled as a device rejection.

1. **Clear stale session.** After reading `0x85` and before any BEGIN, send one idempotent ABORT. When no receive session exists, P4 still replies ACK; if an unreconciled bundle transaction causes a rejection, let BEGIN surface the error.
2. **UI resources (optional).** Read `0x86` once and require state `idle (0)`, `failed (4)`, or `aborted (5)` with `runningSlot`, `configuredSlot`, and `targetSlot` matching the pre-install inspection. Application then reserves the bundle journal (`screen-activation.json`) before sending `resourceBegin` (192-byte descriptor), `resourceData`, and `resourceEnd`. After `resourceEnd`, poll `0x86` every 20 ms until state leaves `verifying (2)` within 10 seconds, and proceed only when state is `verified (3)` with matching `accepted`, `durable`, `expected`, slots, and `bundleID`. Resource DATA chunks have no timeout recovery.
3. **Application image.** Send `screenBegin` (32-byte image SHA-256), `screenData`, and `screenStatus` (`0x82`). `screenStatus` must report active, unfinished, `written == expected == imageByteCount`, and partition `ota_0` or `ota_1` (matching the bundle's reserved target slot when paired). When a `screenData` chunk times out, send `screenStatus`: if `written` reached chunk end, only the ACK was lost and transfer advances; if `written` stayed at chunk start, resend the chunk; any other offset or missing session fails. At most 6 DATA recoveries are permitted per install, matching `scripts/send_usb_ota.py`.
4. **Activation.** Persist the app-only journal (or mark the bundle journal as END-attempted) and send `screenEnd` once. Wait until both ACK and `0x83` DONE arrive in any order, verifying DONE partition and byte count. Then issue restart and poll inspection for convergence, resending restart at most 2 times if the device remains committed but unrebooted.

### OTA page control

During updates, Mac drives the Screen's unified OTA page through address 5 operation `0x70` (`workflowDisplay`). This command controls display state only and never substitutes for END, ABORT, restart, or reconciliation.

- Send `0x70` only when `0x85` bit 4 is set; otherwise treat it as unsupported. The argument is the phase (`0` hidden, `1` waiting for controller, `2` transferring, `3` verifying, `4` succeeded, `5` failed), and the 4-byte payload (`DeviceOTAUICommand`) is `[target, ordinal, total, 0]` where `target` is `0` batch / `1` P4 / `2` TX / `3` RX, `total` is `0...3`, `ordinal` is `0...total`, specific targets require `ordinal > 0`, and phases `2`/`3` require a specific target. ACK must match sequence, operation, phase, and `len=4`.
- The Mac workflow currently sends `hidden`, `waitingForController`, `transferring`, `succeeded`, and `failed` (Mac does not send `verifying` or per-chunk progress; P4 tracks transfer progress locally). P4 returns to the regular screen 5 seconds after `succeeded`, shows the failure page on `failed`, and restores the regular screen on `outcomeUnknown` while Mac continues reconciling.

## Observation-driven convergence

After END is attempted for any target, Mac only inspects, verifies, or confirms restart. Journals store commit intent; conclusions are derived fresh from live device observations and never persisted. Software disconnect and restart tests verify coordinator behavior but do not replace real-device power-loss testing.

Minimum live facts used for verification (`ota_active` is not reported by either control query and is unused):

| Fact | Device source | Use |
| --- | --- | --- |
| `running` / `configured`, app name, version | Address 2 `maint.ota.inspect` | Commit status, active slot, and running version |
| `health`, `pending_verify`, `recovered`, `last_invalid` | Address 2 `maint.ota.inspect` | Boot health, self-verification, and rollback detection |
| `elf_sha256` | Address 2 `diag.firmware.read` | Exact running image identity (required for bundles) |
| `SVDBG:UI_ASSETS` / `SVDBG:UI_OTA` | Address 4 `SVDBG:STATUS OTA` | App/resource pairing evidence |
| `revision` | Address 5 TX/RX QUERY | Controller and receiver version verification |

P4 conclusions come from the pure function `ScreenFirmwareActivationVerifier.verdict` ([implementation](../../../Sources/SlashVibeApplication/FirmwareUpdate/ScreenFirmwareActivationVerifier.swift)):

| Observed device facts | Verdict | Action and journal |
| --- | --- | --- |
| `running == configured == target`, matching app/version, `health=valid`, `pending_verify=0` (and matching ELF, `uiAssets`, `app_prepared` slot for bundles) | `installed` | Resolve journal; done |
| `configured == target`, `running != target` | `awaitingRestart` | Keep journal; restart and re-verify (up to 2 restarts) |
| `recovered=1` and `!pending_verify`, back on old slot with `last_invalid == target`, or booted into `factory` (`slashvibe_recovery`) | `rolledBack` | Resolve journal; allow reinstall |
| Bundle only: END not attempted, healthy on original slot/ELF, target `uiOTASlots` clean `none` or matching `aborted` | `abortedBeforeActivation` | Resolve journal; allow reinstall |
| App-only: still on old slot uncommitted, or on target slot with mismatched version/evidence | `notApplied` | Resolve journal; allow reinstall |
| `pending_verify=1`, device unreachable, or bundle evidence incomplete/mismatched | `inconclusive` | Keep journal; re-read on reconnect or after self-verification |

Boundaries:
- **Corrupted journals.** On P4 refresh, an unreadable `screen-activation.json` is archived verbatim into `Archived/` so the user can retry. An unreadable `mic-activation.json` returns an error until archived via `reset-failed`.
- **TX/RX proof ceiling.** TX and RX expose no running-image digest; confirmation proves only a stable `revision` match.
- **Mid-batch recovery.** Already completed targets are not reflashed on retry; incomplete targets retry according to live observation. Offline devices retain pending journals because local records cannot prove a slot switch.

## Failure diagnostics

Failure UI targets developers: one screenshot must identify the target, stage, exact error, device text, and log lookup key. Success UI stays a single localized sentence for the user.

`FirmwareFailureDiagnosticsBuilder` formats a fixed-order copyable block on failure ([implementation](../../../Sources/SlashVibeApp/Features/Settings/Device/FirmwareFailureDiagnostics.swift)):

| Field | Source | When absent |
| --- | --- | --- |
| `stage` | `currentTarget` + `workflow.phase` + `device.phase` | Always shown; missing target or device phase prints `none` |
| `error` | First unique `String(reflecting: error)` (falls back to `description`) | Always shown |
| `cause` | Second unique `diagnostic` (separates verdict from transport root cause) | Line omitted |
| `device` | Payload extracted from `deviceRejected("…")` (`0x81` code/reason or bridge state) | Line omitted |
| `operation` | `currentUpdate.operationID ?? workflow.operationID` | Line omitted |
| `target` | Partition, `productID`, version, `revision`, 8-char SHA-256 prefix, byte count | Line omitted |
| `running` | P4 partition/app/version/health or TX/RX bridge observation (missing subfields print `unknown`) | Line omitted |
| `app` | App version, channel, macOS version (`FirmwareDiagnosticsHost`), and ISO-8601 timestamp | Always shown |

- `ScreenFirmwareUpdateFailure` stores optional `diagnostic` (`String(reflecting: error)` as a stable grep key; `localizedDescription` serves user-facing messages). Screen, per-target, workflow snapshots, and `slashvibe-device-bridge` wire DTOs share this type, so CLI JSON exposes the same `failure.diagnostic` value.
- Pending commits (`outcomeUnknown`) and confirmed failures (`failed`) are rendered separately; see [firmware page states and buttons](update-distribution.md#firmware-page-states-and-buttons).
- User-facing copy states only verified conclusions without guessing causes; the technical block stays untranslated and untruncated.

## Shipping mode and device inspection

While the app is running, `slashvibe-device-bridge` talks to the app's private `screen-debug.sock`, reusing the app-owned CDC link:

```sh
slashvibe-device-bridge debug screen version
slashvibe-device-bridge debug screen health
slashvibe-device-bridge debug screen inspect
slashvibe-device-bridge debug screen shipping <query|arm|cancel|status>
```

### Shipping mode

Shipping commands use P4's address 4 `SVDBG:TXUSB SHIP_*` text interface rather than an address 1 business frame. `status` passively reads P4's current record without waiting for TX; `query`, `arm`, and `cancel` first wait for TX USB READY. Acceptance requires `SVDBG:TXUSB SHIP queued=1 op=<n> result=ESP_OK confirmed=0`, followed by polling `SVDBG:TXUSB SHIP_STATUS` every 100 ms (3-second per-command timeout, 4-second total timeout) until `op` matches and `generation` advances to a terminal state. `arm` never auto-resends on timeout or disconnect; query status first, and physically remove TX from the powered dock after `ARMED` is confirmed.

Mac depends on these `SVDBG:TXUSB SHIP_STATUS` fields (update `TXShippingCommandTests` alongside any change):

| Field | Parsed values | Mac rule |
| --- | --- | --- |
| `op` | `0` query, `1` arm, `2` cancel | Must match the issued command |
| `outcome` | `0...6` (`1`/`2` pending, `3` done, `4` timeout) | Only `3` completes; `4` times out; others fail |
| `state` | `0` NORMAL, `1` ARMED, `2`, `255` none | `arm` requires `1`; `cancel` requires `0` and `guarded=0` |
| `result` | `0...4`, `255` none | Only `0` completes |
| `pending` / `confirmed` / `guarded` | `0` or `1` | Completion requires `confirmed=1, pending=0, outcome=3, result=0` |
| `generation` | `UInt32` | Must differ from pre-command generation |

- Only `shipping arm` checks that no Screen firmware activation journal is pending; `status`, `query`, and `cancel` remain available when Screen activation is unresolved.
- TX/RX OTA queries and shipping gate checks work before wired pairing. A `pending` or `guarded` state blocks maintenance without auto-cancelling shipping. Only an explicit `SVDBG:TXUSB usage=` reply means shipping is unsupported; timeouts and malformed replies block maintenance. P4's in-memory record after a P4 reboot does not prove TX's persistent shipping state.

### Version, health, and full device inspection

- **`debug screen version`.** Sends one `diag.firmware.read` control request on address 2 and returns the running version string (supported by both the normal app and standalone Recovery).
- **`debug screen health`.** Sends one `maint.ota.inspect` control request on address 2, sends no address 4 text, and triggers neither OTA reconciliation nor recovery-banner dismissal. `ScreenFirmwareHealthSnapshot.isValid` checks `state == "valid" && !pendingVerify` and does not replace full OTA activation gates.
- **Full inspection (`inspectCurrentDevice` / `debug screen inspect`).** Requests `maint.ota.inspect` and `diag.firmware.read` on address 2 for app name, version, partitions, health, and ELF SHA-256. Normal app sessions also send an address 4 text batch (`SVDBG:STATUS OTA` supplies resource evidence; `SVDBG:ID` closes the batch). Standalone Recovery registers only address 2 control methods, so inspection sends no text. Replies match by request ID; timeouts, error replies, or contract mismatches fail explicitly.

## Related

- Related: [[modules/Device/update-distribution]]
- Related: [[modules/Device/overview]]
- Implemented by: `Sources/SlashVibeApplication/FirmwareUpdate/DeviceFirmwareWorkflowCoordinator.swift`
- Implemented by: `Sources/SlashVibeApplication/FirmwareUpdate/DeviceFirmwareUpdateCoordinator.swift`
- Implemented by: `Sources/SlashVibeApplication/FirmwareUpdate/ScreenFirmwareUpdateCoordinator.swift`
