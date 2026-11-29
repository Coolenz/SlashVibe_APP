---
doc_type: architecture
status: accepted
project: slashvibe
scope: module
module: EmbeddedSystemIntegration
tags:
  - device-sdk
  - third-party-integration
  - source-switching
---

# Third-Party Plugin SDK Architecture

The third-party plugin feature has three parts: **plugin management**, **plugin link**, and **device services**. This document is the entry point: how the feature is divided, where each part's source of truth lives, and where the contracts are. The decisions are in [ADR 0007](../../adr/0007-third-party-integration-sdk.md) (integration, configuration and process) and [ADR 0008](../../adr/0008-source-switching-and-audio-session.md) (display and microphone).

The plugin subsystem has three contracts:

| Contract | Document | Scope |
|---|---|---|
| Process | [plugin-process-lifecycle](plugin-process-lifecycle.md) | Enablement state; when to launch, stop, and restart after a crash; stop is complete when the process exits |
| Link | [plugin-link-v1](plugin-link-v1.md) | Messages between the host and the plugin process (PluginLink): handshake, lifecycle, display, input, microphone |
| Disk | [plugin-package-v1](plugin-package-v1.md) | Asset package format, install and uninstall, configuration storage, enablement state, engine declaration |

## Module Division

The division follows the host responsibility list in ADR 0008 decision 5: process, configuration, and discovery form one group; device-side authorization is the other. With the parts split by business role, each business statement lands in exactly one part:

| Business statement | Lands in |
|---|---|
| Install a plugin, fill in its configuration, enable or disable it | Plugin management |
| A crashed plugin restarts automatically; after disabling, the process is gone | Plugin management |
| After a plugin requests display, the device switches to the plugin picture and the joystick can operate it | Device services · Screen output |
| A plugin listens to the microphone in the background; the plugins page lists who is listening | Device services · Microphone |
| When the device is unplugged, both the picture and the microphone are reclaimed | Device services; both parts follow device availability |
| A plugin author integrates against one protocol | Plugin link |

```mermaid
flowchart TB
    subgraph MGMT["Plugin management"]
        ORCH["Orchestration<br/>call order · management page snapshot"]
        ASSET["Assets and configuration<br/>scan · import · export · upgrade · uninstall<br/>config declaration · storage · injection · enablement state"]
        PROC["Process<br/>launch · stop · crash restart · logs"]
        ORCH --> ASSET
        ORCH --> PROC
    end
    LINK["Plugin link<br/>handshake · authentication · ready · heartbeat · one connection per plugin · message exchange<br/>pure pipe, no session"]
    subgraph DEV["Device services"]
        SCREEN["Screen output<br/>display · input: exclusive"]
        MIC["Microphone<br/>shared subscription"]
    end
    AVAIL["Device availability"]
    ORCH -->|"start server · issue and revoke access points"| LINK
    LINK -->|"plugin → host messages"| SCREEN
    LINK -->|"plugin → host messages"| MIC
    SCREEN -->|"host → plugin messages"| LINK
    MIC -->|"host → plugin messages"| LINK
    AVAIL --> SCREEN
    AVAIL --> MIC
```

| Module | Scope | Source of truth |
|---|---|---|
| Assets and configuration | Files: install directory, asset packages, configuration files, enablement state file | Installed list, scan failures, effective configuration values, enablement state |
| Process | Processes | Process facts, retry count; enablement state comes from assets and configuration |
| Orchestration | Call order and the management page snapshot | No business truth of its own |
| Plugin link | Connections | Token table, one active connection per plugin, ready and heartbeat state |
| Screen output | The device's screen, and who receives input | The holder of the display session (unique) |
| Microphone | Who listens to the device's microphone | The list of subscribed plugins |

Three relationship rules:

- **Assets and configuration, process, and plugin link do not call each other; only orchestration calls them.** Orchestration uses them in order. For example, launch = assets and configuration supply the plugin, plugin link issues the access point, the process launches; stop = plugin link sends `shutdown`, the process ends. Process management reads the enablement state through a synchronous read entry injected by orchestration and does not hold assets and configuration directly.
- **There is no call relationship between plugin management and device services**; they interact only through plugin link's message flow and device availability. After a plugin stops, the picture and the microphone are reclaimed automatically without any part being responsible for it: the process exits, the connection drops, and each of the two services releases on its own.
- **Device services recognize connections, not processes.** As long as a plugin is connected it can use the device; when the connection drops the capability is reclaimed.

Each device service has a "plugin ingress" that translates messages on the connection into service calls: for screen output, that is `displayStart` arbitration, frame validation and forwarding, and input event downlink; for the microphone, subscription replies, audio copy fan-out, and termination notices.

> [!NOTE]
> **"Session" appears only in device services**: there is only one screen, so screen output has exactly one display session holder; the microphone can be shared, so it is a subscription list. Plugin link records only "which plugin has a connection right now" and that connection's ready and heartbeat state. The link layer holds no session because when a new connection from the same plugin takes over an old one the session must be preserved as is (the supersede session retention in plugin-link-v1 "Common principles"); if the session were recorded on the connection, that rule would need a special case in the link layer. The device-side display mode switch and full-screen image transfer belong to the device runtime and sit behind the display sink port (`DevicePluginDisplaySinkPort`).

Built-in content (Agent Monitor, voice input method) goes through the existing semantic snapshot path (`DisplayCoordinator`) and does not pass through the screen output service; system screens are the firmware's responsibility. Official dictation and plugin subscriptions share the same device audio capture (a reference-counted gate) and do not enter the subscription list.

## Implementation Status

| Module | Status |
|---|---|
| Plugin link: server, handshake authentication, ready gating, heartbeat, message exchange | Implemented, `DevicePluginLinkServer` (Infrastructure); tokens are issued at launch and revoked at removal |
| Microphone: admission, copy fan-out, capture start/stop | Implemented, `DeviceMicAccessCoordinator`, `DeviceMicStreamFanout` (the capture source is injected at the composition root; the current value is `UACAudioInputSource`) |
| Process: enablement state, crash backoff, `shutdown` → SIGTERM → SIGKILL, restart on heartbeat timeout, stop completes on exit | Implemented, `DevicePluginProcessCoordinator` (Application); process hosting `DevicePluginProcessHost` (Infrastructure); contract in [plugin-process-lifecycle](plugin-process-lifecycle.md) |
| Assets and configuration: scan, install and uninstall, configuration materialization and saving, enablement state | Implemented, `DevicePluginAssetCoordinator` (Application) |
| Orchestration: call order and management page snapshot | Implemented, `DevicePluginCoordinator` (Application) |
| Screen output: holder, frame admission, input routing, channel facts | Implemented, `DevicePluginDisplayCoordinator` (Application); includes the logical display surface (provided on demand by the "Plugin management" page, plugin-link-v1 "Pixel frame channel"), the device endpoint's display surface (real device or simulated device, chosen by `DeviceServiceAvailabilityObserver` by readiness and priority), and the preview stream of forwarded frames (`DevicePluginPreviewFrame` / `LogicalPluginDisplaySink`); display source switching (KEY4 cycling, selected-source gate, name screen, reclaim when the Mac display sleeps) is in plugin-link-v1 "Display source switching" |
| Speaker: holder arbitration and host output | Implemented, `DevicePluginDisplayCoordinator` (Application, arbitration), `UACSpeakerOutput` (Infrastructure, CoreAudio output to the device's speaker) |
| Microphone plugin ingress, edge detection of device disconnect | Implemented, `DeviceMicPluginIngress` (`DeviceAudio/`), `DeviceServiceAvailabilityObserver` (Application) |
| Integration library: handles `ready` / `shutdown` / heartbeat / `displayAvailable` on behalf of the author and exposes only `activate` / `deactivate` | Delivered, in the repository under `sdk/`: Node (`sdk/node`) and Swift (`sdk/swift`), both implementations driven by the same behavior tests; entry point [`sdk/README.md`](../../../sdk/README.md) |

## Host Layering Placement

Arrow direction is the allowed dependency direction; the full dependency matrix is in "Module Boundaries" of the repository root `AGENTS.md`. `+` marks the responsibilities the plugin feature adds in each layer.

```mermaid
flowchart TB
    subgraph HOST["Layers inside the host app"]
        APPUI["SlashVibeApp<br/>+ main window Plugins page: management · configuration form · logs"]
        APP["SlashVibeApplication<br/>+ plugin management: assets and configuration · process · orchestration<br/>+ device services: screen output · microphone"]
        CLIENT["SlashVibeDeviceClient<br/>+ display sink: latest-wins admission, via IPC to the device runtime"]
        INFRA["SlashVibeInfrastructure<br/>+ PluginLink server and token authentication<br/>+ plugin process hosting · engine resolution<br/>+ asset package install/uninstall · protected configuration storage"]
        PROTO["SlashVibeDeviceProtocols<br/>+ PluginLink message codec"]
        DOMAIN["SlashVibeDomain<br/>+ plugin domain models and ports · display source · microphone subscription"]
    end

    APPUI --> APP
    APPUI --> CLIENT
    APPUI --> INFRA
    APPUI --> PROTO
    APPUI --> DOMAIN
    APP --> DOMAIN
    APP --> PROTO
    CLIENT --> PROTO
    CLIENT --> DOMAIN
    INFRA --> PROTO
    INFRA --> DOMAIN
    PROTO --> DOMAIN
```

New items are placed by layer into the corresponding business-domain directory of `SlashVibe{Domain,Application,Infrastructure}`; device cooperation goes in `SlashVibeDeviceClient`; UI and the composition root are in `SlashVibeApp`. Official plugin source lives in the repository under `plugins/<name>/`; the official integration libraries (Node, Swift), author docs, and templates are in `sdk/`, not in any business-layer module.

## Runtime Topology

```mermaid
flowchart LR
    TOOL["Plugin process (external source)<br/>own runtime · renders its own pixels · implements activate / deactivate"]
    BUILTIN["Built-in content<br/>Agent Monitor · voice input method"]
    PROC["Process<br/>launch · crash restart · all stop on exit"]
    LINK["Plugin link<br/>127.0.0.1 · per-plugin token authentication"]
    SCREEN["Screen output<br/>unique holder · frame admission · input routing"]
    AUDIO["Microphone subscription service<br/>multiple subscribers · host copy fan-out"]
    TRANSPORT["CDCTransport<br/>USB CDC and Vendor Bulk"]
    FW["Device firmware<br/>semantic rendering · pixel decoding · input capture<br/>local menu / OTA (system level)"]

    PROC -->|"inject access point"| TOOL
    TOOL -->|"long-lived connection: pixel frames ↑ input events ↓ audio stream ↕ configuration reads"| LINK
    BUILTIN -->|"semantic snapshot (existing path)"| TRANSPORT
    LINK --> SCREEN
    LINK --> AUDIO
    SCREEN --> TRANSPORT
    TRANSPORT -->|"USB: semantic snapshot / pixel frames ↓ · keys and joystick ↑"| FW
```

## Occupancy Surface and Subscription Service

```mermaid
flowchart TB
    SYS["System-level events: device local menu · OTA · maintenance · disconnect<br/>take priority over the display occupancy surface and microphone subscriptions"]

    subgraph P1["Occupancy surface: display and input source (unique)"]
        AM["Built-in content<br/>Agent Monitor + voice input method<br/>(Monitor channel)"]
        TA["Plugin display session<br/>(plugin channel, unique holder)"]
        AM <-->|"display session open and close"| TA
    end

    subgraph P2["Microphone subscription service (parallel · no preemption)"]
        MEET["meeting plugin"]
        NOTE["other plugins"]
    end
    VOICE["Official dictation<br/>not in the subscription list"]

    SYS --> P1
    SYS --> P2
    SYS --> VOICE
    P1 -.->|"subscriptions are independent of the display channel"| P2
    VOICE -.->|"each opens the device microphone itself"| P2
```

- When a display session opens, the device switches from built-in content to the plugin display session, and switches back when it ends. Only one plugin display session exists at a time; a second plugin requesting display gets busy (ADR 0008 decision 2).
- Microphone subscriptions are independent of the display channel: multiple subscribers run in parallel, with two sources, the device microphone and the Mac's current default input, chosen by the plugin at subscription time; the host captures each source once and copies it to subscribers. Official dictation and plugin listening coexist, each opening the device microphone itself. The plugins page lists the plugins currently subscribed and their sources (ADR 0008 decision 4).
- Official control takes priority over plugin frames; official audio and plugin listening run in parallel with no priority.

## Module Placement List

| Module | Location in repo | Notes |
|---|---|---|
| Plugin domain model (manifest, phase, snapshot, ports) | `Sources/SlashVibeDomain/DevicePlugins/` | the display channel model is in `DisplaySources`, the microphone subscription model is in `DeviceAudio` |
| DevicePlugins message codec | `Sources/SlashVibeDeviceProtocols/DevicePlugins/` | contract in [plugin-link-v1](plugin-link-v1.md) |
| Plugin link: server and token authentication | `Sources/SlashVibeInfrastructure/DevicePlugins/DevicePluginLinkServer.swift` | does not reuse the existing Unix socket server |
| Process: process hosting adapter | `Sources/SlashVibeInfrastructure/DevicePlugins/DevicePluginProcessHost.swift` | restart and stop policy is in Application, see [plugin-process-lifecycle](plugin-process-lifecycle.md) |
| Process: engine resolution (BYOR) | Port `DevicePluginEngineResolverPort` (Domain), adapter `Sources/SlashVibeInfrastructure/DevicePlugins/DevicePluginEngineResolver.swift` | — |
| Process, assets and configuration, orchestration | `Sources/SlashVibeApplication/DevicePlugins/` (`DevicePluginProcessCoordinator`, `DevicePluginAssetCoordinator`, `DevicePluginCoordinator`) | — |
| Enablement state storage | Port `DevicePluginEnablementStorePort` (Domain); adapter `Sources/SlashVibeInfrastructure/DevicePlugins/DevicePluginEnablementStore.swift`, file path provided by `DevicePluginPaths` | contract in [plugin-package-v1](plugin-package-v1.md) "Enablement state" |
| Screen output | `Sources/SlashVibeApplication/DevicePlugins/DevicePluginDisplayCoordinator.swift` | — |
| Assets and configuration: scan, install and uninstall, configuration storage | `DevicePluginManifestReader`, `DevicePluginPackageInstaller`, `DevicePluginConfigStore`, `DevicePluginPaths` (`Sources/SlashVibeInfrastructure/DevicePlugins/`); ports and the error catalog are in Domain | contract in [plugin-package-v1](plugin-package-v1.md) |
| Screen output: display sink (latest-wins admission, via IPC) | `Sources/SlashVibeDeviceClient/DevicePlugins/DeviceRuntimeIPCPluginDisplaySink.swift`; the frame validator is in Domain | — |
| Screen output: device-side session driver | `PluginDisplaySessionRunner` (`Sources/SlashVibeDeviceRuntimeCore/Transport/`); display mode read/write and Vendor frame encoding are in `Sources/SlashVibeDeviceProtocols/USBHDLC/` (`USBDisplayModeControl`, `USBDisplayStreamFrame`) | the device's display mode is switched via address 2, and full-screen images are written on Vendor Bulk OUT |
| Speaker: PCM ingress and host output | binary `0x03` enters `speakerPCMEvents` in `DevicePluginLinkServer`; holder arbitration is in `DevicePluginDisplayCoordinator`; output is in `UACSpeakerOutput` (`Sources/SlashVibeInfrastructure/Voice/Audio/`) | only PCM from the device slot holder is played; output starts on the first PCM block and is released after 1 second idle once drained; scheduled but unplayed audio is capped at 10 seconds, and new blocks are dropped beyond that |
| Input events (device → plugin) | Derivation of input events from device input state and their dispatch are in `CDCInboundChannel` (DeviceRuntimeCore); IPC stream `pluginInputEvents`; holder routing and fact mapping are in `DevicePluginDisplayCoordinator.deliverDeviceInput` (mapping in `DevicePluginKeyEventMapping`, `DevicePluginJoystickEventMapping`) | — |
| Microphone: subscription model and admission coordinator | Domain `Sources/SlashVibeDomain/DeviceAudio/`; Application `Sources/SlashVibeApplication/DeviceAudio/DeviceMicAccessCoordinator.swift` | snapshots and termination events |
| Microphone: copy fan-out and capture start/stop | Application `Sources/SlashVibeApplication/DeviceAudio/` (`DeviceMicStreamFanout`); capture source `UACAudioInputSource` (`Sources/SlashVibeInfrastructure/Voice/Audio/`, captures V6's UAC2 microphone via CoreAudio, outputs 16 kHz) | capture starts when the subscription list is non-empty and stops when it is empty; the pump entry keeps only the latest block, accumulates 20 ms frames, and submits them to the connection service per subscriber |
| Microphone: per-connection downlink admission (1 in-flight frame + 1 latest candidate) | `PluginLinkMicAdmission` (`Sources/SlashVibeInfrastructure/DevicePlugins/`, held per connection by `DevicePluginLinkServer`) | a slow-reading connection drops only its own stale frames, with no backlog within the connection |
| Microphone plugin ingress, edge detection of device disconnect | `Sources/SlashVibeApplication/DeviceAudio/DeviceMicPluginIngress.swift`, `Sources/SlashVibeApplication/DeviceEndpoint/DeviceServiceAvailabilityObserver.swift` | — |
| Management page | `Sources/SlashVibeApp/Features/Plugins/` | enable/disable, configuration form (field edits are written to the managed file immediately, no save button), manual restart, log popover (in-memory ring buffer, not persisted), device screen preview (the same JPEG the host hands to the device path, read-only; with no device it lights up the logical display surface on demand); phase row (Disabled / Starting / Waiting for connection / Initializing / Running / Reconnecting / Start failed); the top "Display source" (current channel and display session holder) and "Microphone listening" (plugins currently subscribed) rows |
| Display source awareness and switching | The device runtime derives the channel from the display mode confirmed by the device (`CDCTransport`) → IPC `displayChannelStates`; the KEY4 press edge, as one kind of `inboundEvents`, reaches the screen output service to switch the display source; display source state is published only by the screen output service | the channel changes as display sessions open and end, and is reported once after the handshake; it is unknown when no display mode has been read; the plugins page and the management page read the same display source state; when the device slot has a display and an unexpected `monitor` channel arrives, the session is reclaimed as a dependency failure |
| Integration libraries and official examples | `sdk/`: Node library (`sdk/node`), Swift library (`sdk/swift`), protocol reference, JSON Schemas, two templates; conformance tests `Tests/SlashVibeLogicTests/DevicePlugins/PluginSDKConformanceTests` | Delivered: both libraries handle `ready` / `shutdown` / `ping` / `pong` / `displayAvailable` and component tree keepalive on behalf of the author, and expose `activate` / `deactivate` to the author; other languages integrate on their own using `sdk/docs/protocol.md` |
| Pixel frame reception | Firmware repository `components/sv_streaming/` | the whole chain works on a V6 bench unit (board received, decoded, and committed 2858 frames each, with no drops or decode errors) |

## Design Gaps

- Pause and interrupt style plugin notifications are not in the PluginLink v1 catalog: a plugin that is switched away receives `displayStopped{switched}` and then simply waits for `displayAvailable` (see [plugin-link-v1](plugin-link-v1.md) "Display source switching").
- Web playback inside plugin pages (in-app WebView) still goes through the Mac's default output: WebKit has no public API to choose the output device per page, and the speaker channel carries only PCM sent by the plugin process over PluginLink (ADR 0008 decision 1).
- When the Mac display sleeps the plugin picture goes dark with it: the host ends the device slot's session and, after wake, sends `displayAvailable` to the selected source. A new plugin picture cannot be opened during sleep (`display.mode.set(streaming)` returns `unavailable`), so clock-type plugins wait for the Mac to wake; if the system suspends USB after the lid closes before the reclaim request is delivered, the device may stay on the last frame — this path has not been verified on real hardware.
- Whether the device-side voice path still responds to KEY1 during a plugin picture has not been confirmed on real hardware: on the host side keys go only to the plugin, and KEY4 belongs to the host for switching display source ([plugin-link-v1](plugin-link-v1.md) "Input event channel").
- The physical concurrency of device-side audio uplink and pixel downlink has not been verified on real hardware.
- When the host exits there is no prompt that plugins are running: plugin processes are stopped outright, and the wait limit is the stop timeout.
- When the host starts it launches all enabled plugins concurrently; the effect on dictation ready time has not been measured.
- The microphone privacy surface (system-level recording indicator, listener authorization, one-click stop-all) is not built; for the trade-off see ADR 0008 "Alternatives Considered". An enabled plugin can subscribe to the microphone as soon as the host starts.

## Related

- Depends on: [[adr/0007-third-party-integration-sdk]]
- Depends on: [[adr/0008-source-switching-and-audio-session]]
- Implemented by: [[modules/EmbeddedSystemIntegration/plugin-link-v1]]
- Related: [[modules/EmbeddedSystemIntegration/overview]]
