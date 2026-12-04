# Naming Principles

> This document states only the principles for judging whether a name is good; it does not prescribe suffixes one by one. A new name is fine as long as it follows the three principles and the word-order rule below. A difference that is only a matter of style, and does not make anyone look in the wrong place or understand wrongly, counts as compliant.

## Three Principles

### 1. One name refers to one thing, and one thing has one name

When one thing has two names, a search only finds half of it; when one word refers to two things, the reader has to guess which one first.

- An abbreviation is spelled one way only, in all caps inside type names: `IPC`, `UI`, `CDC`, `TX`.
- Before naming a new type, check whether an existing name already means the same thing, and reuse it if so.

> [!NOTE]
> **Precedent**: the USB link of Screen answers to the single word `CDC` — there are no `CDCSerial` / `CDScreen` compounds — so a search for `CDC` finds the whole family.

### 2. The name matches what it does

The layer a type is declared in and the mechanism it goes through are the words its name carries. A name that names the wrong layer leads the next person to put the code in the wrong place.

> [!NOTE]
> **Precedent**: `HookInstaller` lives in Infrastructure and does only the one thing, installing, which is why its name carries no role word beyond what it does.

### 3. Changing one thing means changing one place

A rule, a constant or a piece of logic is written once in the code, so changing it means changing one place. Written in several places, every place has to be changed in step; miss one and the difference shows up on only some paths, which is the hardest to track down.

> [!NOTE]
> **When two copies must stay, add a guardrail**: the layering rules sometimes force the same code to stay in two places, for example `POSIXExclusiveFileLease`. In that case the two file headers point at each other, and a test asserts that the contents are identical; see [Code That Must Stay in Two Places](#code-that-must-stay-in-two-places).

## Word Order: The Same Words in Only One Order

When two names are made of the same words in a different order, keep only one. With `SpeechPluginSessionClient` and `PluginSpeechSessionClient` coexisting, both look right, and the reader has to stop and check every time.

How to decide the order:

- **Left to right, say whose it is first and the role last.** `DevicePluginView` is the view of a device plugin; `ScreenFirmwareUpdateCoordinator` is the coordinator of Screen firmware updates. The role word comes last, which is why `ViewDevicePlugin` is wrong.
- **When unsure, follow the prefix of the sibling types.** Look at what the sibling types in the target directory start with, and reuse that start.

A file takes the name of its primary type, for example `DisplayCoordinator.swift`.

> [!NOTE]
> **Precedent**: `DevicePluginView`, `DevicePluginViewEvent` and `DevicePluginCoordinator` are one family and all start with `DevicePlugin`.

## Cross-layer Contract Words

The words in the table below have fixed meanings in this repository; use a new name with the meaning in the table.

| Word | Fixed meaning | Example |
|---|---|---|
| `Source` | A protocol that gives data: calls only fetch data, with no external side effects | `SessionManifestSource` |
| `Port` | A protocol that acts on the caller's behalf: calls carry external side effects or delivery | `UserInputWritebackPort` |
| `Store` | A persistence protocol that both reads and writes | `UsageStatsStore` |
| `Owner` | A component that holds resources and does IO directly | `SessionManifestSourceOwner` |
| `Starter` | A session factory whose product is a `Session` or `Client` | `SpeechSessionStarter` → `SpeechSessionClient` |
| `Coordinator` | An object in the Application layer that holds business truth and drives flows; it appears only in the Application layer | `VoiceSessionCoordinator` |
| `Provider` | An AI vendor | `AgentProvider` |
| `Snapshot` | The consolidated state of one publish to the outside | `AgentMonitorSnapshot` |
| `Error` / `Failure` | `Error` is a thrown error; `Failure` is a failure reason placed in a snapshot for the UI to read | `BrowserSignInError` / `BrowserSignInFailure` |
| `Device` | The device side: the embedded product and the link to it; the Mac side is `Host` | `DeviceFirmwareWorkflowPort` |
| `Host` | The Mac side: host business and vocabulary that remains meaningful without a device | `PhysicalControlEvent` |
| `PhysicalControl` | One press or turn on a physical control: a device key, joystick or rotary, a Mac shortcut, or its on-screen stand-in | `PhysicalControlEvent` |
| `Screen` | The P4 unit as a whole: firmware, settings, LED, input events, and the CDC link to it | `ScreenFirmwareUpdateCoordinator` |
| `Display` | The display function of Screen: snapshots, projection, display state | `DisplaySnapshot` |
| `CDC` | The USB link between the Mac and Screen | `CDCTransport` |
| `SpeechPlugin` | A speech recognition plugin | `SpeechPluginSessionClient` |

`Device` contains `Screen`; the two are parent and child.

> [!NOTE]
> **`Owner` stops being the right word when the resource gains a second consumer**: access then sinks into a shared mechanism word (`FileTailPool`, `DirectoryEventWatcher`), and the original owner slims down to "subscribe and publish" under the `Source` suffix. The read-layer owner vocabulary is in [read-layer.md, Owner Vocabulary](../modules/AgentMonitoring/design/read-layer.md#owner-vocabulary-naming).

> [!NOTE]
> **`Store` has another established use**: the UI state objects in the App layer are also called `…Store` (`RecordingStore`). They are SwiftUI state objects, a different kind of thing from the persistence protocol `UsageStatsStore`.

**A protocol takes the bare role name, and the implementation carries a qualifier.** The qualifier states the mechanism, the vendor or the target:

| Protocol | Implementation | The qualifier states |
|---|---|---|
| `FirmwareMaintenanceSession` | `CDCFirmwareMaintenanceSession`: in the device subprocess, over the USB CDC link<br>`DeviceRuntimeIPCFirmwareMaintenanceSession`: in the App process, through the device runtime IPC | Mechanism |
| `UsageStatsStore` | `SQLiteUsageStatsStore` | Mechanism |
| `DisplayProjector` | `DefaultDisplayProjector` | Target |

## Domain Directory Words

`Sources/SlashVibeDomain/` is split by facing side before business capability:

| Directory | Meaning | Example |
|---|---|---|
| `Host/` | The Mac side; the capability remains meaningful without a device | `Host/PhysicalControls/`, `Host/Voice/` |
| `Device/` | The device side and the link to it; the capability has no meaning without the device | `Device/FirmwareUpdate/`, `Device/Display/` |
| `Shared/` | Foundational vocabulary both sides use | `Shared/Logging/` |

`Host` and `Device` describe which side a type faces, not which machine its code runs on. A host-owned type embedded in a device payload keeps its `Host/` home (for example `AgentProvider` in the display snapshot); a device-facing contract lives under `Device/` even when its process runs on the Mac (for example `Device/Plugins/`). Never add a side-less capability folder at the top level.

## What a Rename Does Not Touch

Contracts the compiler cannot see stay as they are; a rename changes only Swift identifiers: Codable property names (with synthesized `CodingKeys` the property name is the JSON key), UserDefaults keys, socket paths, wire op names. For example the LED type is `CDCLEDPort`, while the wire op name is `debug.requestBoardLED`, because both ends of the link dispatch on that string.

Log category strings follow the Swift name: they are only labels people use to filter logs, and the usage in `Scripts/dev/dev_log.sh` changes in step.

## Code That Must Stay in Two Places

The layering rules sometimes force the same code to stay in two places. `POSIXExclusiveFileLease` exists in both `Sources/SlashVibeDeviceRuntimeCore/FirmwareUpdate/` and `Sources/SlashVibeInfrastructure/HostEnvironment/`, byte for byte identical: DeviceRuntimeCore cannot import Infrastructure, and the App process cannot import DeviceRuntimeCore.

When two copies stay, three things go together:

1. The two file headers point at each other and state why two copies are necessary.
2. A change to one copy must be made to the other in step.
3. A test asserts that the two copies are identical (`POSIXExclusiveFileLeaseTests`).

## Related

- Related: [[architecture/layer-guidance]] (the section "Port ownership and naming": cross-layer ports are declared in Domain)
- Related: [[modules/Device/overview]] (the section "Device bridge": the responsibilities of the Screen device and the CDC link)
- Related: [[modules/AgentMonitoring/design/read-layer]] (the section "Owner vocabulary (naming)": the division of labor between Owner and Source in star-shaped reading)
