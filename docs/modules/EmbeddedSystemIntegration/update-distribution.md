---
doc_type: architecture
status: accepted
project: slashvibe
scope: system
module: EmbeddedSystemIntegration
tags:
  - update
  - ota
  - distribution
  - firmware
---

# Update Distribution (Software + Device Firmware OTA)

The Settings page decides which updates to offer the user based on the remote manifest, downloads and verifies the required files, and then hands the local artifacts to the install workflow. For the device write order, read-back evidence, and interruption recovery see [Firmware Upgrade](device-firmware-update.md#installation-order-and-connection-conditions).

## Manifest and Version Judgment

`UpdateManifestClient` requests `POST /v1/update/check` by build channel and app version. The manifest query requires authentication, and packages are distributed through `download.slashvibe.ai` → CloudFront → S3. The server-side publish and rollback runbook is at `slashvibe_server/docs/update-distribution.md`.

| Manifest entry | Client judgment |
| --- | --- |
| Mac software | `SoftwareUpdateCoordinator` compares the app version and checks the software entry's `minMacOS`. |
| Firmware set | `DeviceUpdatePlanner` takes only the first set of `deviceSets` and compares only the targets declared in it. A missing set is treated as empty. If the Pro edition skips TX, operations omits the TX entry. |
| Target version | P4 uses a three-segment numeric version (each segment UInt16); TX/RX use a four-segment version (each segment UInt8, with the highest byte as major and the lowest as build, e.g. `1.1.0.108` corresponds to `16842860`). Each end is compared independently, and `requiresTxVersion` does not take part in the current gate judgment. |
| Whether an update is needed | The effective version prefers the device's actual report, and when absent takes that end's local install record. If both are absent, or the effective version is lower than the manifest version, it is listed as pending update. The same or a higher version is skipped. |
| App prerequisite version | When there are pending targets and the current app has not reached the set's `minAppVersion`, it enters `requiresAppUpdate`; with no pending targets it is `upToDate`. |

The plan yields an unordered set of targets. Offline targets can still have update reminders. `DeviceFirmwareVersionRecord` stores versions per end in UserDefaults and is written back only by install success (`recordInstalled`); page probing does not write records; when P4 reports no version or the TX/RX revision is 0, "unknown" is kept. [Planner](../../../Sources/SlashVibeDomain/FirmwareUpdate/DeviceUpdatePlanner.swift) · [Version readout and record](../../../Sources/SlashVibeApplication/FirmwareUpdate/DeviceFirmwareVersionReadout.swift)

## Check Gates

- **Background check** starts with `UpdateRuntime` and is scheduled on a 24-hour cadence. Firmware `refresh()` reads the manifest and the local record and does not occupy the device maintenance channel. The service activates only when onboarding is complete and the user is signed in (the update manifest requires sign-in); sign-out deactivates the scheduled check, and in-progress device writes finish winding down. The open-source build (`--oss`) does not assemble the update check.
- **Settings page check** is initiated by `ScreenFirmwareUpdateModel`. When opening an unchecked page or manually re-checking, it first refreshes the workflow snapshot and then calls `remoteFlow.refreshLive()`. After obtaining the manifest, the flow passes through the update mutual exclusion and actually reads the device with lightweight maintenance queries (P4 version goes through an address 2 single frame, TXUSB presence through address 4 text, TX/RX status through address 5, none building a CDC maintenance session or tearing down the address 1 display session); when recording holds the device it yields. When the manifest fetch fails it shows "Online check unavailable", and the remote distribution flow returns before probing and does not automatically switch to the in-project bundled package.
- **Connection and version are shown separately.** When P4 is offline, TX/RX probing stops and the whole page shows "Device not connected". When P4 is online, the version column distinguishes not connected, connected but version unknown, and connected with version known; the target column takes the remote plan. TX's connection evidence comes from P4 USB Host enumeration, and RX's from a UART query. Installable targets are the intersection of pending targets and the online targets detected this time. Presence checks and firmware operations inside the install workflow still go through a full maintenance session.

## Settings Page Entry and Download

The actual call chain of the Settings page "Update now":

```text
FirmwarePageContent → perform(.install)
  → ScreenFirmwareUpdateModel.execute(.install)
  → DeviceFirmwareRemoteUpdateFlow.stageAndStart()
  → RemoteDeviceFirmwareStager.stage(...) → applyRemoteFiles(files)
  → DeviceFirmwareWorkflowCoordinator.startBundledUpdate(downloadedBytes:)
```

`stageAndStart()` takes the intersection of the latest connection snapshot and the pending plan, acquires the `.deviceFirmware` mutual exclusion, and enters staging. P4 downloads the application image and the optional UI resources declared by the manifest. TX/RX download a single binary, and the stager generates the manifest needed for installation from the manifest version and the artifact on disk. When everything is ready, the files are placed into the remote slot of `MergedDeviceFirmwareCatalog`, and this batch lists only the staged targets. `startBundledUpdate(downloadedBytes:)` reads the staged artifacts from this catalog; the parameter passes the bytes on disk for each end. [Page action](../../../Sources/SlashVibeApp/Features/Settings/Device/ScreenFirmwareUpdateModel.swift) · [Remote flow](../../../Sources/SlashVibeApplication/FirmwareUpdate/DeviceFirmwareRemoteUpdateFlow.swift) · [Stager](../../../Sources/SlashVibeInfrastructure/FirmwareUpdate/RemoteDeviceFirmwareStager.swift)

### Withdrawal Window

Before each package starts downloading, the manifest is fetched again to verify that the same URL and SHA256 are still listed. The downloader manages staged files and resume fragments by content digest, and hands off downstream only after verifying the download result. A manifest withdrawal or digest mismatch requires a re-check, while network or service errors can be retried. [Downloader](../../../Sources/SlashVibeInfrastructure/Update/UpdatePackageDownloader.swift)

The flow holds the mutual exclusion until the workflow wraps up, and clears the remote slot. After the whole batch `succeeded`, only the targets actually installed in `completedTargets` are written back, and then the latest manifest and local records are used to judge again. Skipped targets can be judged again at the next actual read or after installation.

## Firmware Page States and Buttons

The Settings page subscribes to two snapshots, the remote plan and the install workflow. After the workflow leaves idle it takes over presentation. The first half of the progress bar takes the share of staged bytes, and the second half is computed by the workflow's unified progress; when weights are unknown it falls back to the number of completed targets. [State projection](../../../Sources/SlashVibeApplication/FirmwareUpdate/DeviceFirmwarePresentation.swift) · [Button implementation](../../../Sources/SlashVibeApp/Features/Settings/Device/FirmwarePageContent.swift)

| Page state | User action |
| --- | --- |
| Update available | When the Screen live connection is ready, the model is loaded and idle, and at least one pending target is online, "Update now" can be clicked. The page blocks duplicate submissions after the first click. |
| Not checked, up to date, device not connected, or online check unavailable | Can be closed; when the Screen is connected and the page is idle it can be re-checked. When a newer app is required, it switches to the software update page. |
| Staging failed | When retryable, "Download again" goes through the same `.install` entry; on withdrawal or verification failure, "Re-check" is offered. |
| Install in progress | Can be canceled while waiting for the controller to enumerate; progress is shown during transfer and verification. |
| Waiting for device restart or self-attestation | Shows `pendingRestart`, which can be closed or re-checked after the connection recovers. A refresh reads the workflow state first, so pending records converge on device facts. |
| Install failed | Existing diagnostics can be copied. A failure that allows retry shows "Retry", which actually executes `.refresh`: first reset the failed batch, then check, and install again only after the user confirms. Without diagnostics it can refresh. |
| Done | Can be closed. The skip notice lists only targets that were pending at check time and unavailable in this run. |

The version table uses the names "Screen / Controller / Receiver". The current version shows only what the device actually reports, targets in the plan show the candidate version, and the local install record is used only for comparison.

## Software Updates and Reminders

- The badge on the sidebar account row is arbitrated by `UpdateBadgeArbitration`. When software has an update, is downloading, or is pending install, the software badge is shown first; when software is installing or has been replaced and awaits restart, the badge is hidden and firmware prompts are suppressed. After the software flow ends, the firmware badge is shown when firmware has an update, is staging, is staged, has a retryable failure, or a workflow is running.
- Clicking the badge opens the corresponding update dialog. The update bubble remembers handled reminders by software version or firmware setID; while pending targets remain the badge continues to show. When the firmware page requires upgrading the app, it can switch to the software update dialog.
- After the software replacement completes, "Restart now" is offered; when manual installation is needed, the installer can be shown in Finder. [Badge arbitration](../../../Sources/SlashVibeApplication/Update/UpdateBadgeArbitration.swift) · [Update service assembly](../../../Sources/SlashVibeApp/Composition/SoftwareUpdateComposition.swift)

## Related

- Related: [[modules/EmbeddedSystemIntegration/device-firmware-update]]
- Related: [[modules/Auth/backend-auth]]
