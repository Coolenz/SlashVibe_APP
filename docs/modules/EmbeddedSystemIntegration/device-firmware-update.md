---
doc_type: architecture
status: accepted
project: slashvibe
tags:
  - firmware-update
  - device
  - usb-cdc
  - ota
---

# P4 / TX / RX firmware installation and recovery

This document starts from the point where the firmware artifacts are already ready locally, and records the installation order, device readback, failure recovery and engineering commands. For the Settings page's check, "Update now", download and button states see [update distribution](update-distribution.md#settings-page-entry-and-download).

## Installation order and connection conditions

`DeviceFirmwareWorkflowCoordinator` orchestrates the batch, and `DeviceFirmwareUpdateCoordinator` provides per-end pre-check, check, install and reconciliation. P4 uses the screen CDC, TX goes through the P4 USB Host/POGO, and RX goes through the P4 UART. The remotely staged artifacts handed over by the Settings page and the built-in engineering package share this executor. [Batch workflow](../../../Sources/SlashVibeApplication/FirmwareUpdate/DeviceFirmwareWorkflowCoordinator.swift) · [Per-end executor](../../../Sources/SlashVibeApplication/FirmwareUpdate/DeviceFirmwareUpdateCoordinator.swift)

1. **Pre-check.** After obtaining the targets in the current firmware catalog, first check the pending activation record; even if the catalog is empty or does not list the pending target, the last commit must be verified. With nothing pending and an empty catalog it returns to idle; otherwise the image and companion resources are pre-checked end by end.
2. **Ordering.** Normally install TX → RX → P4 in turn, so that the P4 carrying the two peripheral links restarts last. When the P4 lacks the unified OTA page capability (no bit 4 of `0x85`), an installable P4 artifact is required: first upgrade the P4 through the firmware's own screen OTA page, reconfirm the page is available, and then continue with the peripherals.
3. **Check and write.** Before writing each end, the running state is read again, and a same or higher version is recorded in `alreadyCurrentTargets`. Installation is allowed when connected but the running version is unknown. The P4 application and UI resources are companion artifacts, and a resource change requires raising the application version. TX must satisfy `state=READY usb_now=1 enum=1 protocol=1`, waiting up to 5 seconds for USB Host enumeration; RX is judged independently through a UART query. Neither P4 nor RX needs TX to be present.
4. **Wrap-up.** When TX enumeration times out or a peripheral is unreadable it is recorded in `unavailableTargets` and the batch continues; the batch stops when the P4 check fails, the maintenance channel is busy, a pending transaction exists, or an actual install fails. If all targets are unreachable and there is no same-version confirmation it fails explicitly. Targets already installed stay in `completedTargets`, and later retries read the device again.

The whole-batch snapshot gives `plannedTargets`, `currentTarget`, three result sets, `phase`, `currentUpdate` and `failure`. The per-end snapshot contains the operation ID, target artifact, phase, progress and device observations; verification is still required after transferred bytes reach 100%. It can be cancelled while waiting for the controller to enumerate, and writing and confirmation share an exclusive maintenance session. During installation, querying status reads the in-memory snapshot, and the device state is based on observations within the maintenance session.

The P4 shows the current target, sequence number and progress on the unified OTA page, and restores the regular page 5 seconds after a normal finish. On an explicit failure it shows the failure; while waiting for a restart or self-verification it restores the regular page, and the host continues to verify. [OTA page control](#ota-page-control)

## Built-in engineering package

**The repository and the default build ship no firmware**: `targets` in `catalog.json` is empty and `provenance.json` is `{}`, so the App contains only these three metadata files. An empty set of available targets is not a fault -- the user update page only goes through post-sign-in remote distribution anyway (`DeviceFirmwareRemoteUpdateFlow` fetches the manifest, and after staging installs into the remote slot of `MergedDeviceFirmwareCatalog`); when not signed in, offline or on a server fault it shows "Online check unavailable", and when the remote has no new version it shows "Already up to date". First-time initialization, repair and Hall calibration do not read the firmware package and are unaffected.

The engineering catalog source is [DeviceFirmware.bundle](../../../Resources/DeviceFirmware.bundle). Xcode copies the whole bundle into the App's `Contents/Resources/` and includes it in signing. `catalog.json` version 1 supports any subset of P4, TX and RX, with each file bound to a SHA256. P4 can attach UI assets, and TX/RX each need their own manifest. The composition root locates the resources from `Bundle.main`, `BundledDeviceFirmwareCatalog` checks file boundaries and digests, and the per-end pre-check returns the version, product and digest.

If a build needs built-in firmware, write the image, companion files, catalog digest and [provenance.json](../../../Resources/DeviceFirmware.bundle/Contents/Resources/provenance.json) together. At build time `check_device_firmware.py` verifies that the manifest files are tracked by Git, and the packaging stage checks the contents of the App, DMG staging, ZIP and the notarized DMG: declared files must be byte-identical, and a file in the bundle that is not in the manifest (for example an old image left in DerivedData) also fails; an empty manifest passes and prints "this build ships no device firmware". The Screen engineering baseline `AC710_Adaption` at `eb9b6c8e075eff379583f6f904fe0d5fbd92c36d` corresponds to the P4 bridge and `send_tx_usb_ota.py`, `send_rx_uart_ota.py`.

## Manual commands

Use the helper from the same build product as the running App; the App must already be enabled and connected to the device. To push an image to the P4 without the App, use the firmware repo's `scripts/send_usb_ota.py` (it takes the serial port exclusively, so the running App must quit first).

The P4's maintenance transactions go over address 5, with bytes implemented in `USBMaintenanceFrame`: the request header is 7 bytes (operation, non-zero sequence number, parameter), with at most 512 bytes of data; the reply header is 4 bytes (type, original operation, original sequence number), echoing the request it belongs to. `0x80` is ACK (parameter, accepted data length), `0x81` is an error (esp_err code and reason), `0x82` is the Screen OTA state, `0x83` is DONE, `0x84` is the TX/RX bridge state, `0x85` is the maintenance capabilities, and `0x86` is the UI resource transaction state.

The engineering command `ota update` directly calls `workflowCoordinator.startBundledUpdate()`; when the remote slot is empty the App's built-in package is used; the default build's built-in package is empty, so the command returns to idle, and the remote firmware must first be staged through the update page, or the single-target command `--image` used to specify an image. [Control command entry](../../../Sources/SlashVibeApplication/FirmwareUpdate/ScreenFirmwareUpdateControlHandler.swift)

```sh
HELPER=./dist/SlashVibe.app/Contents/Resources/Helpers/slashvibe-device-bridge

"$HELPER" ota update             # starts the batch in the current local catalog
"$HELPER" ota workflow-status    # queries whole-batch progress and skipped/completed targets
"$HELPER" ota cancel-waiting     # only valid while waiting for a connection
"$HELPER" ota workflow-reconcile # after confirming the pending target, continues verifying the whole batch plan
"$HELPER" ota reset-failed      # ends the local failed task: archives the pending journal and allows retry

# Engineering single-target check and image pre-check
"$HELPER" ota inspect --target tx
"$HELPER" ota preflight --target tx
```

Engineering debugging can still pass `--image /absolute/file.bin` explicitly, using the file specified by the caller; without an image, no partial override of manifest/assets is accepted.
In explicit-path mode, when `--manifest` is omitted for TX/RX, `<image>.manifest.json` is looked up; without a manifest the install is refused.
P4 can take `--assets /absolute/ui_assets.bin`, TX/RX do not accept assets; P4 does not accept a manifest.
`ota inspect` and `ota preflight` without `--target` target the P4; the `ota txusb` diagnostic command is likewise available.

If a timeout or App exit happens after END, check status first, then run:

```sh
"$HELPER" ota reconcile --target tx
```

The single-target `ota reconcile --target …` only confirms the install corresponding to the existing journal, does not retransmit, and does not replay END.
The batch `workflow-reconcile` continues the remaining plan after confirmation.
`reset-failed` only ends the local failed task: the pending journal is moved as-is into `Archived/` in the same directory, no
BEGIN/END or restart is sent to the device, and the upgrade is not recorded as successful; it suits an explicit user exit when confirmation cannot proceed.
The product works with one set of devices per computer; after an App restart the pending install is queried and confirmed through the existing P4 flow, with no manual identity confirmation added.
The maintenance reservation itself changes the ordinary HostLink binding and makes it degraded, so during installation the validity of the connection is judged by the exclusive maintenance session's
disconnect events and write ownership, and cannot be judged by the ordinary connection's ready state.

The helper uses the App's private `screen-ota.sock`, keeping owner, request ID, length and timeout validation.
Batch commands do not accept a target/path override, and the response uses workflowSnapshot. The single-target request fields are `target`, `manifestPath`; the response for an explicit target adds
`deviceSnapshot`.
A failure returns a JSON error and a non-zero exit code. A CLI exit does not mean the install was cancelled; the App may still continue processing a submitted request.

If, on a macOS development build, reading a Desktop path is blocked by the system file-access mechanism, first stage the image and the same-named manifest
under `~/Library/Application Support/SlashVibe/FirmwareUpdate/`, then pass the absolute path to the helper.
Do not start an install when the pre-check has not returned success.

## Image, transfer and result confirmation

| Target | manifest protocol | product_id | Image limit |
|---|---|---|---|
| TX | sv-tx-usb-ota-v1 | AW366TX | 232 KiB |
| TX | sv-tx-usb-ota-v1 | AC710TX | 1004 KiB |
| RX | sv-rx-uart-ota-v1 | AC710RX | 0xFB000 |

The revision, SHA256 and declared size are verified; RX must declare CRC16-XMODEM, and when TX declares it, it must match.
When TX has both size/image_size, both must be correct. The verified immutable bytes are used for transfer.
The RX revision is a non-zero UInt32; TX accepts an integer, a hexadecimal string and an A.B.C.D string.

The capability query (`0x01`, replying only `0x85`) must set capability bit 1 for TX and capability bit 2 for RX, with a chunk size limit of at least 192 bytes.
TX uses 0x20…0x24 and RX uses 0x50…0x54, in order BEGIN, DATA, END, ABORT, query. DATA window=1, at most 192 B.
The BEGIN body of AW366TX is CRC16 plus revision, 6 bytes in total; AC710 appends an 8-byte NUL-containing productID, 14 bytes in total.

A bridge request first replies with zero or more intermediate states, and the last state is followed by an ACK or an error; every reply echoes the request's operation and sequence number. Take the last state before the ACK, and require the ACK's parameter to equal its offset and the accepted length to equal the request's data length; the offset does not exceed `0xFB000`, and the chunk size is 192. After a failure, continuing BEGIN / DATA / END is forbidden, and only queries and conditional pre-commit cleanup are allowed.

Ordinary commands wait 9 seconds, BEGIN 10 seconds, END 11 seconds; an error code of `ESP_ERR_TIMEOUT`, or a reason containing `tx ota response timeout` or `RX response timeout`, maps to a Domain timeout; `tx usb not ready`, `RX UART send failed` and `RX status queue or UART fault` map to unavailable; the rest are device rejections, with the state and reason given by the device included in the diagnostics.
Before END, `FirmwareUpdate/mic-activation.json` is atomically written and synced; if the write fails END is not sent.
After END is attempted, only queries the result, and even on failure does not automatically ABORT or restart. A temporary query rejection within the confirmation window resets the stable timer and continues querying, consistent with the Windows sender; a device rejection in the transfer phase still fails immediately.
The target revision, idle, next=0, detail=0 must be confirmed by queries continuously for at least 12 seconds before it succeeds and clears the pending state.
In the confirmation phase TX uses a new query admission window of 90 seconds and RX 45 seconds; an issued query has an independent 9-second limit.
Disconnects, device rejections in the transfer phase, a corrupted log or an exhausted confirmation window all explicitly return an error, and failure is not masked by 100% progress.

### P4 application and UI resources

The application is installed only when capability bit 0 of `0x85` is set; with resources, capability bit 3 must also be set, and the slot limits, layout digest and hardware profile attached to `0x85` must match `ScreenUIResourceBundleCodec`. The chunk size is the smaller of the device limit and the local limit.

1. **Clean up leftover sessions.** After the capability query and before any BEGIN, send one ABORT. It is idempotent: it also replies ACK when the device has no receiving session; when a resource transaction is unreconciled it may reply with an error, which is left for BEGIN to report.
2. **UI resources.** First read `0x86` once, requiring the device to be idle and the running partition to match the observation before install; then BEGIN (the body is a 192-byte descriptor, the ACK echoes the resource byte count and 192), DATA, END (the ACK echoes the resource byte count). After END re-read `0x86`, and continue only after reading `verified` with the accepted, persisted and expected byte counts and the bundle ID all matching.
3. **Application.** BEGIN (the body is the image's 32-byte digest, the ACK echoes the image length and 32), DATA, STATUS. STATUS must report that the receiving session is still present, the written and expected byte counts both equal the image length, and the partition is `ota_0` or `ota_1`.
4. **Activation.** END replies with an ACK and a DONE in no fixed order, and it ends only when both have arrived. The partition and byte count of DONE must match this install.

**Recovery when a DATA reply is lost.** When a chunk's DATA gets no reply, first send STATUS to verify the written offset: if it equals the end of this chunk, only the ACK was lost, and the next chunk is sent; if it equals the start of this chunk, the chunk did not arrive, and this chunk is resent; any other offset, or a receiving session that is gone, fails. An install recovers at most 6 times, consistent with the firmware repo's `scripts/send_usb_ota.py`. DATA of UI resources has no such recovery.

All maintenance requests wait 10 seconds by default. When writing stalls for 15 seconds the device replies to the last DATA chunk with `ESP_ERR_TIMEOUT` (`OTA write stalled`), which is handled as a device rejection.

### OTA page control

During a firmware upgrade the Mac makes the Screen show an OTA page: hidden, waiting for connection, transferring, verifying, done or failed, and which target is currently in progress. The message only controls the display; it does not send, or stand in for, the firmware's END, ABORT, reboot or reconciliation.

- It is a maintenance request at address 5, operation number `0x70` (`workflowDisplay`); the parameter is the phase and the body is a fixed 4 bytes: target (`0` whole batch, `1` P4, `2` TX, `3` RX), ordinal, total, reserved `0`. The byte layout is implemented in `DeviceOTAUICommand`.
- The phase takes 0 to 5: 0 hidden, 1 waiting for connection, 2 transferring, 3 verifying, 4 done, 5 failed. `total` takes 0 to 3 and `ordinal` takes 0 to `total`; when the target is a specific target, `ordinal` must be non-zero, and the transfer and verify phases must carry a specific target.
- Availability comes from the maintenance capability: the Mac requests capabilities (`0x85`) first and sends only when flag bit 4 is set; without that bit it is treated as unsupported.
- The ACK must match the sequence number, operation number, phase and `len=4`; otherwise it is treated as a mismatched response.

Selective OTA and all targets share the gate on the current P4 → TX USB/POGO connection, and the product normally runs TX → RX → P4. When the receiver lacks the page capability, the in-package receiver upgrade may first be completed with the existing P4 OTA within the same click, followed by the remaining targets; this still requires the current TX USB to be ready and adds no firmware commit code.

## Observation-driven convergence

After END of any target has been attempted, only query, verify or confirm the restart. When the journal shows a pending commit, a refresh or reconnect re-reads the device. A corrupted record is archived to `Archived/` in the same directory. A P4 bootstrap upgrade can be verified on an old receiver; TX reconciliation still requires the controller USB to be ready.

The journal records the commit intent issued by the host. The install conclusion is derived from the target image and the device's current observations; when it cannot be confirmed for the moment the journal is kept and the next observation is awaited.

Minimum observed facts needed for determination:

| Fact | Device source | Use in determination |
| --- | --- | --- |
| `running` / `configured` partition | `maint.ota.inspect` | Whether END committed, whether it is already running in the new slot |
| Application name and version | `maint.ota.inspect` | Whether the target version is in place |
| `state` / `pending_verify` / `recovered` / `last_invalid` | `maint.ota.inspect` | Whether healthy, whether rolled back |
| `elf_sha256` | `diag.firmware.read` | Whether the application is the target image |
| UI resource / UI slot metadata | `SVDBG:UI_ASSETS` / `SVDBG:UI_OTA` in the `SVDBG:STATUS OTA` reply | Whether application and resources are paired in place |
| revision | TX/RX query | Whether the controller and receiver are in place |

`ota_written` / `ota_expected` / `ota_partition` and `next` of `SVDBG:PART` are diagnostics only and do not take part in determination.
Neither control query reports `ota_active`, so this item in the inspection result is always empty, and determination does not depend on it.
The P4 install conclusion is derived by a pure function from the commit record and live device observations. [Activation determination implementation](../../../Sources/SlashVibeApplication/FirmwareUpdate/ScreenFirmwareActivationVerifier.swift)

After transfer ends, errors, times out or disconnects, the next step is decided by the device facts that can be obtained.

| Observed device facts | Conclusion | Next step |
| --- | --- | --- |
| New version running, target slot, `state=valid`, `pending_verify=0` | Done | None |
| `running` = target slot, but the version or resource evidence does not match | App-only: not in effect; bundle: indeterminate | Reinstall / read again later |
| `configured` = target slot, `running` = old slot | Committed, not restarted | Restart and verify |
| `configured` = old slot, `running` = old slot | Not committed | Reinstall directly |
| `running` = old slot, `recovered=1`, `last_invalid` = target slot | Rolled back | Reinstall directly |
| Unreachable, or the device is still self-verifying | Result unconfirmed | Keep the journal, read again after the connection recovers or self-verification ends |

The conclusion is derived and not persisted; after an App restart, observing once more gives the same conclusion. Interruption recovery:

| Interruption point | Observation after restart | Conclusion | Action |
| --- | --- | --- | --- |
| Before BEGIN | Old version, no receiving session | Not started | Reinstall |
| During DATA (App crashed, device not powered off) | Version unchanged; the ABORT before the next install's BEGIN clears the leftover receiving session | Leftover session | Reinstall after ABORT |
| During DATA (device also restarted) | Version unchanged, partition unchanged | Not committed | Reinstall directly |
| Before END | `configured` = old slot | Not committed | Reinstall directly |
| After END, before restart | `configured` = target slot, `running` = old slot | Committed | Restart and verify |
| Restart verification failed | `recovered=1`, `last_invalid` = target slot | Rolled back | Reinstall directly |

Boundaries:

- The success criterion for TX/RX is a stable revision match; these two ends do not provide a running-image digest, the host does not claim to have proven the running image, and determination goes only to the revision level.
- Install and reconciliation rely on the device's current readings. When the device is offline the pending state is kept, and the local install record cannot prove that the device switched slots or is running the new version.
- When a batch fails midway, targets already completed are not reflashed, and targets not completed are retried according to the observation conclusion.

## Failure diagnostics presentation

A firmware upgrade failure is a low-frequency event, and the reader on the failure path is a developer: the UI must let **one screenshot** answer "which device, which step it is stuck at, what error, what the device itself says, and what to use to look up logs". The success path faces the user -- a one-sentence confirmation, localized, jargon-free, dismissible. Both paths share the same page with different content organization; the failure page may be longer and more technical.

The failure page shows a diagnostic block with a fixed key order (`key: value`, copyable into a ticket):

| Field | Source | Question it answers | When missing |
| --- | --- | --- | --- |
| `stage` | Workflow `currentTarget` + per-end phase | Stuck in transfer, commit or restart verification | Shows `unknown` |
| `error` | `String(reflecting: error)` at capture time | Error type and associated values, directly greppable in code | Required |
| `cause` | The error other than the reconciliation conclusion (usually a transport-layer error) | See the conclusion and the underlying cause separately | Omit the line when the same as `error` |
| `device` | The device's original text in the error's associated values (error code and reason of `0x81`, bridge state) | What the device itself said | Omit the line |
| `operation` | The snapshot's `operationID` | Match against app logs | Omit the line |
| `target` | Image metadata + target partition | Which image was installed and which slot it was written to | Omit the line |
| `running` | Device observation: partition, version, health | Whether rolled back, self-verification timed out, or never committed | Omit the line |
| `app` | App version, release channel and current time injected by Composition | Judge whether it is an old package or a channel problem | Required |

Rules:

- Facts that can be read from the device always come from the device; when a field is missing the whole line is omitted, and no "unknown" placeholder is written.
- A failure record must save `String(reflecting: error)`; `localizedDescription` is used only for the human-facing one-sentence message. The case name is a stable grep key, and adding an error type does not require maintaining a copy mapping in sync.
- `ScreenFirmwareUpdateFailure` carries an optional `diagnostic` field, the four-layer snapshots share the same type, and control-plane responses carry the same field, so the terminal report matches the screenshot.
- Pending intent and explicit failure are reported separately. When boot already points to the target slot, the device is self-verifying or is temporarily unreadable, the pending evidence is kept; for the UI mapping see [firmware page states and buttons](update-distribution.md#firmware-page-states-and-buttons).
- The user-facing text states only conclusions and facts ("This update did not take effect", "The device is still on 0.3.143") and does not guess causes; the technical block keeps the original English, untranslated and uncut; the message must not attribute causes unrelated to the error (USB, network, system version), unless that cause is the detected error type.
- Covers P4 transfer / commit / activation / restart verification and the bundle resource phase; TX/RX use the same diagnostic block, with the fields replaced by their own revision and observation; the engineering channel `slashvibe-device-bridge ota status` uses the same field names as the UI.

## OTA failure regression coverage

Faults are injected through controllable session, device response, restart port and persistence port, and verify the actual coordinator / address 5 maintenance driver's
results, the number of subsequent writes, session release and the journal. A software disconnect and restart recovery are not equivalent to a real-device power-cut experiment.

| Phase | Faults covered | Required outcome |
|---|---|---|
| Package and connection pre-check | Artifact missing, corrupted or mismatched with the target | Pre-check fails, and the batch stops before BEGIN |
| Package and connection pre-check | TX enumeration timeout, RX query unreachable | The peripheral is marked unavailable and the other targets continue; if all are unavailable the whole batch explicitly fails |
| TX/RX session, BEGIN, first/middle/last data packets | Timeout, USB disconnect, device rejection; BEGIN/DATA errors in state, detail, offset and chunk limit | END is not sent; ABORT is attempted once only when a query proves the pre-commit state; the session is released, and after a link break the device must be recovered and a new session established before retrying |
| P4 capability query, BEGIN, first/middle/last data chunks, STATUS, END | Timeout, disconnect, device rejection, ACK field mismatch | Subsequent frames stop; END at most once; a repeated release does not release the serial port again |
| P4 DATA reply lost | ACK lost (written to chunk end), chunk lost (stopped at chunk start), offset mismatch, receiving session gone, recovery attempts exhausted | The first two recover via STATUS with a complete image; the rest fail without sending END |
| P4 resource BEGIN/DATA/END and application BEGIN/DATA/STATUS/END | Timeout, disconnect, Flash rejection, underlying write failure | The bundle journal is kept; no automatic ABORT; new installs are blocked and cannot be implicitly replayed |
| Persistence | Record unreadable, sync failure after write, cleanup failure at confirmation | Explicit failure; existing pending evidence is kept; END cannot be authorized again |
| After END | Disconnect during TX/RX END or query, confirmation task cancelled; P4 restart timeout / generation change / write failure / not ready / cancel | An already committed install is not revoked; the pending state is kept; recovery only queries to confirm and does not resend END |
| Startup and stable running | Old version, wrong partition, pending verify, missing health info, no connection, non-idle, wrong offset; a brief query failure during confirmation | No false success report; the continuous stable timer restarts after an interruption; with insufficient evidence the journal is kept |
| Batch recovery | Any end fails, App restart, the package lacks the pending target / is empty, P4 without the unified page, TX USB not ready during recovery | Remaining targets stop; each end is re-verified; ends that succeeded are not reflashed; the TX/RX connection detection cannot be bypassed |

The main tests are `MicFirmwareUpdateTests`, `ScreenFirmwareMaintenanceTransferTests`,
`ScreenFirmwareBundleTests` and `ScreenFirmwareUpdateCoordinatorTests`, with the existing activation,
bundle abort, version policy and batch recovery tests covering the persistence and retry boundaries. The information about a failed recovery query or ABORT
must be kept in the final single-target failure and must not be overwritten by the outer original transport error.

The P4 transfer uses an idempotent ABORT after the capability query and before BEGIN to clean up receiving sessions left behind by a crash; when a bundle is unreconciled the device may refuse the cleanup. The ABORT here and the read-only reconciliation after END has committed belong to different phases.

## Shipping mode and local navigation commands

While the App is running, operate through the private control socket of the bundled `slashvibe-device-bridge`, reusing the App-owned CDC:

```sh
slashvibe-device-bridge debug screen version
slashvibe-device-bridge debug screen health
slashvibe-device-bridge debug screen shipping query
slashvibe-device-bridge debug screen shipping arm
slashvibe-device-bridge debug screen shipping cancel
slashvibe-device-bridge debug screen shipping status
```

Shipping commands keep using the P4's `SVDBG:TXUSB SHIP_*` text-compatible entry and add no shipping opcode.
`status` passively reads the P4's current request record and does not require TX to be ready; the other commands first wait for TX USB READY.
`queued=1` only means admission; the Mac waits for the final result by operation type and state generation,
ARM must confirm ARMED,
CANCEL must confirm NORMAL and the gate lifted. ARM is not resent automatically; after a timeout or disconnect, query the state first.
After ARMED is confirmed, TX still has to be manually removed from the powered charging dock; a successful command does not prove transport current or the final shutdown.

The shipping state fields follow the firmware-side `SVDBG:TXUSB` text command implementation, and the table below fixes the values the Mac currently depends on:

| Field | Values | Mac determination |
| --- | --- | --- |
| `op` | 0 query, 1 arm, 2 cancel | Must match this command |
| `outcome` | 1, 2 in progress; 3 done; 4 timeout | Only 3 can complete; other parseable values do not constitute success |
| `state` | 0 NORMAL; 1 ARMED; 255 no state produced | ARM requires 1; CANCEL requires 0 and `guarded=0` |
| `result` | 0 success; 255 no result produced; others are failures | Only 0 can complete |
| `pending` / `confirmed` / `guarded` | 0 or 1 | When `confirmed=1`, `pending=0`, `outcome=3`, `result=0` |
| `generation` | UInt32 | Differs from before the operation, used to confirm that what was read is this operation |

The acceptance receipt of `SHIP_*` is `SVDBG:TXUSB SHIP queued=<0|1> op=<n> result=<ESP_OK|...> confirmed=0`;
only `queued=1` with `result=ESP_OK` counts as accepted. Shipping goes over the `SVDBG` text channel and is not an address 1 device business type.
When fields or values change, update this table and `TXShippingCommandTests` together.

Among the debug entries only `shipping arm` first confirms there is no pending screen firmware activation record; `status`, `query` and `cancel`
are not affected by that record, so TX state can still be viewed or recovered when the screen firmware upgrade result is unclear.

TX/RX OTA queries, starting an upgrade and reading the P4's shipping gate are available before wired pairing: a pending/guarded state refuses maintenance,
and shipping mode is not cancelled automatically. A timeout or abnormal response must not be treated as unsupported;
a P4 without the shipping commands returns an error to an explicit shipping operation. The in-memory record after a P4 restart is not proof of TX's persistent state.

The standalone `debug screen version` returns the `fw` the device reports in the handshake `sys.protocol.hello`, producing no wire traffic.
Device inspection requests `maint.ota.inspect` and `diag.firmware.read` in turn on address 2, obtaining the application name, version,
partition, health and ELF digest. A normal application additionally sends a batch of text commands on address 4: the reply of `SVDBG:STATUS OTA` provides
the resource evidence, and `SVDBG:ID` comes last, its reply closing out the batch of queries. The standalone Recovery registers only control messages, and the inspection sends no text.
Replies are matched by request number; with no reply within the deadline it fails as a timeout, and when the device replies with an error or the ok members do not match the contract it reports an explicit error.

`debug screen health` is a single `maint.ota.inspect` on address 2, does not wait for text STATUS/ID,
and does not trigger OTA confirmation or clear the recovery notification. `state=valid` with `pending_verify=false` is recorded as health confirmation complete,
and other states are shown as they are. The health response does not replace the existing OTA success gates of version, target partition, resource pairing and the activation journal.

## Related

- Related: [[modules/EmbeddedSystemIntegration/update-distribution]]
- Related: [[modules/EmbeddedSystemIntegration/overview]]
- Implemented by: `Sources/SlashVibeApplication/FirmwareUpdate/DeviceFirmwareUpdateCoordinator.swift`
