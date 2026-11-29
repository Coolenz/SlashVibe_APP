---
doc_type: architecture
status: accepted
project: slashvibe
scope: system
module: DeviceSettings
tags:
  - device-settings
  - screen
  - sound-assets
  - firmware-update
---

# Device Settings (Mac ↔ Screen)

Product intent and interaction contract of the Mac-side Device page and the Screen device configuration. The cross-end protocol (opcode, payload,
capability) is defined by the firmware, and this document does not freeze protocol values on its own;
specific visual tokens follow `Sources/SlashVibeApp/DesignSystem/Theme.swift`.

## Product Goals

- Let users complete account, voice, integration, and Screen device configuration on the Mac.
- The Screen remains the executing and persisting authority for device configuration; the Mac only submits settings intents and shows the authoritative read-back.
- Agent, Voice, OTA, and Screen settings are independent of each other; when a device capability is missing, only the corresponding feature degrades.

Non-goals: do not keep on the Mac a source of truth of device configuration that can silently override the Screen; do not access the serial port directly from the settings UI;
do not create a second CDC opener, reader, or parallel protocol stack for new device features.

## Information Architecture

- Main workspace: Agent/task status and the voice entry.
- Settings: existing sections such as Voice, Integrations, and Device.
- Device: Screen status, display and interaction configuration, firmware update, device onboarding, and custom cue sounds.
- The Screen locally provides no production settings page; the Mac is the only human-operable entry for Screen settings.

### Capabilities Visible on the Device Page

- The page keeps only the three groups of capability that currently have a complete Model/coordinator/transport/authoritative read-back loop: Screen
  daily settings, Token widget settings, and Screen firmware update.
- Static device preview, Template, Lights combos, idle mode, auto focus, font size, and auto brightness currently have no
  device-authoritative state or save loop and are hidden by default. The underlying compatibility code and localization resources are not deleted for this; the entries return only after capability,
  failure feedback, and read-back tests are in place.
- Daily settings come first, the Token widget next, and firmware update stays as the last maintenance area; no new View-local truth
  is built for hidden items.

## Design Principles

- Authoritative read-back: a successful save only means the Screen has applied it, persisted it, and returned an authoritative revision.
- Progressive disclosure: ordinary users see only the available capabilities; error details and firmware maintenance do not crowd into daily settings.
- Bounded failure: disconnection, unsupported version, insufficient space, and uncertain results all keep the user's choice and do not automatically replay side effects.
- Single ownership: the UI produces an intent, the Application coordinator manages the transaction, `CDCTransport`
  exclusively owns the data plane, and the Screen validates and executes.

## Current Implementation

### Screen Session Handoff

- Before the Screen Detail requests opening a Host session, the Mac captures, through the platform focus service, the foreground app other than the jump target;
  the Application coordinator keeps a one-time pending-restore state only after the exact session jump succeeds.
- When the Screen returns from that Detail to List it sends a typed return intent with the same `taskID + snapshotSequence` as the open.
  The Mac consumes only an exactly matching state and restores once; duplicate, stale, or cross-binding events produce no
  focus side effects.
- Jump failure, link break, binding generation change, and coordinator stop all clear the pending-restore state. Production behavior
  does not depend on `SVDBG:UI STATUS` diagnostic text; the bundle identifier mapping belongs only to Infrastructure.

### Device First-Run Onboarding

- The Screen shows the setup guide automatically only when "never paired since factory reset and onboarding not yet completed"; an ordinary disconnect continues to show
  `Waiting for mac host` and cannot retrigger the first-launch page.
- The Mac Device page provides a `Show setup guide on Screen` command that explicitly replays the guide without modifying
  `everPaired`, the config revision, or the current task truth.
- This operation is a bounded device command; it does not restore the Screen Settings page and is not implemented by resetting the device.
- The command is available only when the Screen declares the corresponding capability and there is no OTA/maintenance transaction; after a failure the user may retry.

### Custom Cue Sounds

- In the first version the event slots are fixed as Startup, Attention, Ready/Complete, Error; navigation sounds continue to use built-in short sounds,
  to keep high-frequency custom assets from slowing interaction.
- Each slot can be restored to Built-in or uploaded as Custom; the existing global cue-sound/startup-sound switches handle Off. The Mac handles
  file selection, format decoding, duration validation, and conversion; the Screen does not decode containers such as MP3/AAC.
- The canonical asset the Mac sends is mono, 32 kHz, signed PCM 16-bit little-endian. Startup is at most 5 s,
  other events at most 3 s; the V1 fixed limits are 320000 B and 192000 B respectively.
- Duplicate submission is forbidden during transfer; a connection cancel or a new upload terminates only the uncommitted transaction.
- Asset transfer uses a reliable maintenance session under the existing single CDC owner; it is not stuffed into the existing 36-byte CONFIG, and no new
  serial access is added. The operation is opened only when the Screen declares `SOUND_ASSETS_V1`.
- The Screen writes to the inactive A/B bank, fully verifies length and SHA-256, and then switches the active metadata; on failure, power loss, or
  Voice preemption it continues to use the previous valid asset.

### Components and States

- Reuse the existing Settings field card, toggle, picker, file importer, progress, and error-hint components.
- Screen settings states: reconnecting, loading, ready, saving, unsupported, conflict, busy,
  failed, outcomeUnknown.
- File asset states: empty, selected, converting, readyToInstall, installing, installed, failed.
- All sound effects must have an Off/Built-in fallback; sound must not be the only feedback.

## Accessibility and Copy

- All settings support keyboard focus and VoiceOver labels; state cannot be expressed by color or sound alone.
- File errors give an actionable reason, such as duration too long, format cannot be converted, insufficient device space, or firmware unsupported.
- Command names describe the result and do not expose implementation terms such as HostLink, CONFIG, and NVS.

## Current Constraints

- A SwiftUI View does not hold transport, file handles, or transaction retries; the Model publishes UI state, and the Application
  coordinator performs import, conversion, installation, and reconcile.
- File access uses the URL obtained from user selection and outputs canonical PCM on the Mac side; local paths, metadata, or the original
  container are not sent to the Screen.
- Sound assets need a device capability; old firmware keeps Settings usable but hides the corresponding items.
- OTA, audio asset installation, and other control operations share the single CDC owner and serial writer; once an OTA reservation
  activates, uncommitted sound uploads are aborted through the existing writer fencing.
- Targeted tests cover conversion boundaries, transaction states, capability degradation, disconnect reconcile, and the single transport owner;
  a full combination matrix disproportionate to product risk is not built.

## Related

- Related: [[modules/EmbeddedSystemIntegration/overview#Hardware bridge]]
- Related: [[modules/EmbeddedSystemIntegration/links/SV-cdc-display-downlink]]
- Implemented by: `Sources/SlashVibeApp/Features/Settings/Device/`
- Implemented by: `Sources/SlashVibeApplication/Display/ScreenSettingsCoordinator.swift`
- Implemented by: `Sources/SlashVibeInfrastructure/Display/AVFoundationScreenSoundAssetPreparer.swift`
