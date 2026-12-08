# Update Distribution (Software + Device Firmware OTA)

Settings decides which updates to offer from the remote manifest, downloads and verifies required packages, and hands staged local artifacts to the install workflow. For device install order, live readback, and interruption recovery, see [firmware installation and recovery](device-firmware-update.md#installation-order-and-connection-conditions).

## Manifest and Version Judgment

`UpdateManifestClient` calls `POST /v1/update/check` with the build channel and app version using the authenticated session. Packages are served from `download.slashvibe.ai` → CloudFront → S3 (the server-side publish and rollback runbook lives in the server repo at `slashvibe_server/docs/update-distribution.md`).

| Manifest entry | Client judgment |
| --- | --- |
| Mac software | `SoftwareUpdateCoordinator` compares the app version and checks the entry's `minMacOS`. |
| Firmware set (`deviceSets`) | `DeviceUpdatePlanner` reads only the first `deviceSets` entry and compares only the targets declared in it; a missing set means up to date. The client has no hardware tier concept: sets that omit TX are defined by operations in the manifest. |
| Target version | P4 uses a three-segment numeric version (`UInt16` each); TX and RX use a four-segment version (`UInt8` each, most-significant byte major to least-significant byte build, e.g. `1.1.0.108` → `16842860`). Each target compares independently; `requiresTxVersion` does not participate in gating today. |
| Update eligibility | Effective version prefers the live device report and falls back to the local install record. If both are absent or the effective version is lower than the manifest version, the target is pending; equal or higher versions are skipped. |
| Screen layout | A P4 release needs a supported `layout_sha256` and one app image. A release that fails the layout check is excluded from the install plan and reported in Settings. Independently eligible TX and RX releases can still proceed if the Screen supports their update workflow. |
| App minimum version | When pending targets exist and the running app is below the set's `minAppVersion`, the plan returns `requiresAppUpdate`; with no pending targets, it returns `upToDate`. |

Planning yields an unordered set of targets, so offline targets keep update reminders. `DeviceFirmwareVersionRecord` persists per-target versions in UserDefaults under `device.firmware.versionRecord.v1` (a corrupt record is cleared and treated as empty), updated only by `recordInstalled` after install success; live probing does not write records, and missing P4 versions or TX/RX revision `0` remain unknown ([planner](../../../Sources/SlashVibeDomain/Device/FirmwareUpdate/DeviceUpdatePlanner.swift), [version readout and record](../../../Sources/SlashVibeApplication/FirmwareUpdate/DeviceFirmwareVersionReadout.swift)).

## Check Gates

- **Background check.** `UpdateRuntime` starts and suspends with `RuntimeActivationGate` on a 24-hour cadence. Firmware `refresh()` checks the manifest against local records without touching the device maintenance channel. Checks activate only after onboarding completes, the user is signed in, and the build sets `SlashVibeSoftwareUpdate=YES` (`build_app.sh --oss` sets `NO`). Sign-out stops scheduled checks while letting active device writes finish.
- **Settings page check.** Initiated by `ScreenFirmwareUpdateModel`. On opening an unchecked page or refreshing manually, it refreshes the workflow snapshot first and then calls `remoteFlow.refreshLive()`. After fetching the manifest, the flow acquires the `.deviceFirmware` activity lock and probes the three targets with lightweight queries (P4 version via address-2 `diag.firmware.read`, TX presence via address-4 text, TX/RX status via address-5 status — none open a CDC maintenance session or tear down the address-1 display session), yielding while voice recording is active. A manifest fetch failure shows "Online check unavailable" without probing the device or consulting local files.
- **Connection and version display.** When P4 is offline, TX/RX probing stops and the page shows "Device not connected". When P4 is online, the version table separates disconnected, connected with unknown version, and known version; the target column shows the remote plan. TX presence comes from P4 USB Host enumeration (up to 5 seconds), and RX presence from UART status. Installable targets are the intersection of pending targets and currently connected targets. Inside the install workflow, presence checks and writes still use a full maintenance session.

## Settings Page Entry and Download

Call chain for clicking "Update now" in Settings:

```text
FirmwarePageContent → perform(.install)
  → ScreenFirmwareUpdateModel.execute(.install)
  → DeviceFirmwareRemoteUpdateFlow.stageAndStart()
  → RemoteDeviceFirmwareStager.stage(...)
  → DeviceFirmwareWorkflowCoordinator.startStagedUpdate(files:)
```

`stageAndStart()` intersects the latest connection snapshot with the pending plan, acquires `.deviceFirmware`, and stages packages on disk. P4 downloads one app image for the single-image layout and stages a SHA-256 and layout sidecar; TX and RX download a single `.bin` and `RemoteDeviceFirmwareStager` synthesizes a sidecar `<sha256>.txrx-manifest.json` using current `AC710TX`/`AC710RX` metadata, packed `revision`, measured `size`/`image_size`, SHA-256, and CRC16-XMODEM. Once staged, the flow hands packages by value to `startStagedUpdate(files:)`, so the batch contains exactly the staged targets ([page model](../../../Sources/SlashVibeApp/Features/Settings/Device/ScreenFirmwareUpdateModel.swift), [remote flow](../../../Sources/SlashVibeApplication/FirmwareUpdate/DeviceFirmwareRemoteUpdateFlow.swift), [stager](../../../Sources/SlashVibeInfrastructure/FirmwareUpdate/RemoteDeviceFirmwareStager.swift)).

### Withdrawal Window

Before each package starts downloading, the downloader re-fetches the manifest and verifies the same URL and SHA-256 are still listed (re-fetch failure also blocks the download). `UpdatePackageDownloader` stores completed files by content digest (`Updates/<sha256>`, reused directly) and resumable partials (`<sha256>.part`), verifying streaming SHA-256 before moving files into place. Manifest withdrawal or checksum mismatch requires re-checking; network or server errors can retry the download ([downloader](../../../Sources/SlashVibeInfrastructure/Update/UpdatePackageDownloader.swift)).

The flow holds the `.deviceFirmware` lock until that installation returns its outcome. Workflow snapshots report progress to the UI. After the batch reaches `succeeded`, only targets in `completedTargets` are written back to local records, and the flow re-evaluates against the latest manifest so skipped targets remain pending.

## Firmware Page States and Buttons

The firmware dialog subscribes to both the remote plan and workflow snapshots; once the workflow leaves `idle`, it owns presentation. One progress bar spans staging download (first half, 0–50%) and workflow installation (second half, 50–100%, falling back to completed target counts when byte weights are unknown) ([presentation projection](../../../Sources/SlashVibeApplication/FirmwareUpdate/DeviceFirmwarePresentation.swift), [dialog view](../../../Sources/SlashVibeApp/Features/Settings/Device/FirmwarePageContent.swift)).

| Page state | User action |
| --- | --- |
| Update available | When the real Screen is connected (not loopback), the page is idle, and at least one pending target is online, "Update now" is enabled; clicking blocks duplicate submissions. |
| Not checked / up to date / device not connected / online check unavailable | Can close; when the Screen is connected and idle, can re-check. `requiresAppUpdate` switches to the software update dialog. |
| Staging failed | Retryable errors offer "Download again" (via `.install`); withdrawal, checksum failure, or a rejected Screen-only layout offers "Re-check". |
| Install in progress | Can cancel while waiting for TX enumeration; transfer and verification show progress. |
| Waiting for restart or self-verification (`pendingRestart`) | Can close or re-check once reconnected (re-checking refreshes the workflow first so pending journals converge from device facts). |
| Install failed | Can copy diagnostics; retryable failures offer "Retry", which runs `.refresh` (resets the failed batch and re-checks before another user-confirmed install). Without diagnostics, offers "Re-check". |
| Done | Can close. `ScreenFirmwareUpdateUIState.pendingSkippedTargets` computes targets that were pending at check time and skipped as unavailable. |

The version table labels columns "Screen / Controller / Receiver". Current versions show only live device reports, target versions show the remote plan, and local install records are used only for planning comparisons.

## Software Updates and Reminders

- `UpdateBadgeArbitration` arbitrates the sidebar update badge: software updates take priority when `available`, `downloading`, or `readyToInstall`; while software is `installing` or `installed` (awaiting restart), the badge stays hidden and firmware prompts stay suppressed; once software settles, firmware lights the badge when `update`, `staging`, `staged`, retryable `failed`, or workflow-working. When update services are inactive, no badge appears.
- Clicking the badge opens the matching update dialog. `UpdateNoticePolicy` emits a reminder bubble only on newly available updates (software `.available` or firmware `.update`), remembering dismissed notices per software version or firmware `setID`; the badge persists while pending targets remain. When firmware requires a newer app, the dialog can jump directly to software updates.
- After software replacement completes, the dialog offers "Restart now", or reveals the installer in Finder when manual installation is required ([badge arbitration](../../../Sources/SlashVibeApplication/Update/UpdateBadgeArbitration.swift), [update composition](../../../Sources/SlashVibeApp/Composition/SoftwareUpdateComposition.swift)).

## Related

- Related: [[modules/Device/device-firmware-update]]
- Related: [[modules/Auth/backend-auth]]
