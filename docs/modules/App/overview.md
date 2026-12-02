# SlashVibeApp

## Responsibilities

`SlashVibeApp` is the executable app target. It owns the macOS app lifecycle, dependency composition, the menu bar UI, the workbench window, and the display of user-visible state.

Current main responsibilities:

- `SlashVibeApp` / `AppDelegate`: process entry; the `MenuBarExtra` + `Window` Scene; reopen / terminate are delegated to `ApplicationShell`.
- `ApplicationShell` + `ActivationPolicyController`: activation policy driven by process exit and window lifecycle (see [application-shell](application-shell.md)).
- `AppDependencies` / `AppCompositionRoot`: the composition root, which chains the three Composition builders (hardware / speech / agent) and creates coordinators, adapters, stores, and UI controllers.
- `MenuBarExtra` / `StatusBarRootView`: the menu bar popover (device status and TX battery, navigation to Dashboard / Records / Dictionary / Settings / Help, quit).
- `Window(id: "home")` / `AppRootView`: the workbench's SwiftUI navigation sections.
- Stores such as `AudioInputSettingsStore`, `SpeechSettingsStore`, and `HookIntegrationStore`: map user settings to runtime providers, polish options, agent integrations, and input sources.
- `AgentIslandOverlayController` + `AgentIslandModel` / `RecordingOverlayController`: the Agent Island floating `NSPanel` overlay (48pt collapsed orb morphing into an expanded Peek panel, see [Agent Island](agent-island.md); reads `AgentMonitorCoordinator.makeSnapshotStream()`; for debugging, toggled on and off by a switch in Settings › Developer, off by default) and the recording overlay (`NSPanel`, not a main-window tab).

> **Note:** Transcription polish is done by `polishDone` inside the cloud ASR session. For dictation history see [Dictation Records](../VoiceInput/dictation-records.md); for usage statistics see [Usage Stats](usage-stats-system.md).

## Non-responsibilities

This module is not responsible for:

- Defining domain protocols and business events.
- Holding the business source of truth for voice or Agent Monitor.
- Implementing infrastructure details of providers such as HTTP/WebSocket, audio capture, and output.

These responsibilities belong to `SlashVibeDomain`, `SlashVibeApplication`, and `SlashVibeInfrastructure` respectively.

## Core Contract

The core contract of `SlashVibeApp` is "compose and display, without redefining the business source of truth":

- At startup, [`AppDependencies`](../../../Sources/SlashVibeApp/Composition/AppDependencies.swift) completes the wiring: `HardwareComposition` assembles the host-side input sources, the switchable audio input, and the plugin microphone capture source; `AgentComposition` assembles `AgentMonitorCoordinator` and `DisplayCoordinator`.
- The UI reads the published state of coordinators and stores, and does not bypass a coordinator to modify business state.
- Feature screens project coordinator snapshots into view state and keep observation scoped ([View State and Observation](#view-state-and-observation)).
- App settings are written to UserDefaults through stores, then read by the runtime dependencies.
- Behavior that needs user permissions must be verified through the app bundle launch path, and cannot be substituted by the behavior of a `.build` Mach-O.
- The macOS activation policy and the exit path are managed uniformly by `ApplicationShell`; no other type may call `setActivationPolicy` directly or demote on exit (see [application-shell](application-shell.md)).

## UI Interaction Contract

- Tokens, controls, surfaces and the appearance lock follow [Design system rules](design-system.md). A feature view builds no parallel token stack and no private chrome or sheet header.
- Dialogs and confirmations go through `SVDialog` / `SVConfirmDialog`; icon actions use `SVIconButton`.

## View State and Observation

App-layer models project coordinator snapshots into view state without blocking SwiftUI layout or triggering unrelated relayouts.

- **Screen models**: complex screens and overlays (`RecordsPageModel`, `DictionaryImportModel`, `SoftwareUpdateModel`, `ScreenFirmwareUpdateModel`, `AgentIslandModel`) subscribe to coordinator snapshots (`@Published` or `makeSnapshotStream()`), run async effects inside a `Task`, and commit a single consolidated `uiState` per update.
- **Effects off the layout path**: defer observable mutations triggered from callbacks or layout transitions with `Task { @MainActor in ... }` so disk, network, or diagnostic work does not cascade synchronous relayouts through `NSHostingView`.
- **Scoped `AppServices` forwarding**: `AppServices` forwards `objectWillChange` only for cross-surface, low-churn stores (`recording`, `credentials`, `speechSettings`, `updateBadgeStore`). High-churn or screen-scoped stores and coordinators (`devicePlugins`, `deviceMicAccess`, `recordsPageModel`, `dictationHistory`, `userDictionary`, `usageStatsStore`, `notices`) are observed directly by the views that use them.

## Composition

The composition logic is split by business capability into primary builders (plus domain-specific composition builders under `Composition/`), all compiled within the `SlashVibeApp` target; no separate composition target is added (see [ADR-0003](../../adr/0003-retain-four-target-layout.md)):

| Builder | Responsibility |
|---------|------|
| `HardwareComposition` | Host-side input sources and their merging, the switchable audio input, the plugin microphone capture source, and the level of the simulated device |
| `SpeechComposition` | Provider / credentials / transcription client, `VoiceSessionCoordinator`, the publish and polish chain |
| `AgentComposition` | `AgentMonitorCoordinator`, `DisplayCoordinator` (wired over `DeviceRuntimeIPCProjectionPublisher` / `ActiveDeviceEndpoint`) |
| `AppDependencies` | Chains the builders above, Combine subscriptions, starts coordinators, creates UI controllers |

`SlashVibeApp.swift` acquires single-instance ownership via `AppSingletonGate` and constructs `AppCompositionRoot` (which delegates to `AppDependencies`); concrete composition details live in `Composition/`.

## Key State

What this module holds is UI and composition state:

- `phase` and `presentationMode` of `ApplicationShell`.
- Menu bar state, popover, and workbench window visibility.
- Settings for provider, model, local audio input, recording hotkey, and theme.
- Agent Island (a debug surface, off by default): a 48pt collapsed orb that morphs into an expanded Peek panel (see [Agent Island](agent-island.md)); toggled on and off by a switch in Settings › Developer, with overlay placement (draggable). The `autoPresents` setting was archived along with the old Island and is currently not wired.

Business state still comes from `VoiceSessionCoordinator`, `AgentMonitorCoordinator`, and (at the protocol layer) `DisplayCoordinator`.

## Dependency Direction

The target dependency matrix is in [layer guidance, section 1](../../architecture/layer-guidance.md#1-target-dependency-matrix).

## Directory Structure

Within the target, subdirectories are split by **presentation surface**; Xcode compiles the whole `Sources/SlashVibeApp/` as one app target:

```text
Sources/SlashVibeApp/
  AppShell/          # Lifecycle, Scene entry, single instance, AppRootView and AppShellView
  Composition/       # AppDependencies + hardware/speech/agent builder
  AppServices/       # Cross-surface facades (BrowserSignInStore etc.)
  Features/
    Home/            # Home workspace cards + generic placeholders
    Records/         # Dictation records page (list / detail / playback)
    Dictionary/      # Dictionary page and entry import
    Onboarding/      # First-run onboarding flow
    Settings/        # SettingsContinuousView + Account / Voice / Device / Keymap / Update sections
    Auth/            # Browser sign-in process (in the avatar menu and settings rows)
    Shell/           # App-level popups (About / Account / Feedback)
    DeviceWindow/    # The simulated device window (renderer, panel, state)
    Plugins/         # Plugin management page (list, detail, config form, log)
  StatusBar/         # MenuBarExtra popover
  Overlays/
    Recording/       # Recording pill, window-switch overlay
    AgentIsland/     # Agent Island overlay (orb, Peek panel, motion controller)
    LearnedWord/     # Learned-word toast
  Stores/            # UserDefaults stores (SpeechSettingsStore etc.) and preference key definitions (AppPreferenceKeys)
  Notices/           # Notice center, floating notice stack, plugin notice feed
  DesignSystem/
    Theme.swift / Typography.swift   # tokens (runtime source of truth)
    Components/                      # Subdirectories by category (shell / lists / controls / cards / …)
  Localization/      # L10n extensions and the string catalogs
  Resources/         # App icon, assets, brand, fonts, onboarding motion, scene-rules.json (paths are fixed; do not move casually)
```

When adding UI: main window content → `Features/`; MenuBar → `StatusBar/`; `NSPanel` overlay → `Overlays/<name>/` and it must go through `SwiftUIFloatingPanelHost` (appearance is managed by the Host: `.lockedDark` by default, or `.followsApp`); do not open a folder at the App top level named after a domain with the same name as one in Application.

## Notes for Changes

- When adding a default provider, transport, or store, also update [Speech Runtime](../VoiceInput/speech-runtime.md) or the [hardware bridge](../Device/overview.md#hardware-bridge).
- When changing app launch, the bundle id, signing, or the permission path, also update [Local signing and permissions](../../pitfalls/local-signing-and-permissions.md) and [System Permissions List](permissions.md).
- When changing main window presentation, ⌘+Tab, or exit behavior, also update [application-shell](application-shell.md).
- A UI store may cache display data, but it must not become a cross-module business source of truth.
- Long-lived documents should not list `SlashVibeApp`'s view files one by one; record only the composition boundary and stable contracts.

## Related

- Related: [[modules/App/application-shell]]
- Related: [[modules/App/design-system]]
- Related: [[modules/App/agent-island]]
- Related: [[adr/0003-retain-four-target-layout]]
- Related: [[modules/VoiceInput/speech-runtime]]
- Related: [[modules/Device/overview#Hardware bridge]]
- Implemented by: `Sources/SlashVibeApp/AppShell/ApplicationShell.swift`
- Implemented by: `Sources/SlashVibeApp/AppShell/SlashVibeApp.swift`
- Implemented by: `Sources/SlashVibeApp/Composition/AppDependencies.swift`
- Implemented by: `Sources/SlashVibeApp/Composition/HardwareComposition.swift`
- Implemented by: `Sources/SlashVibeApp/Composition/SpeechComposition.swift`
- Implemented by: `Sources/SlashVibeApp/Composition/AgentComposition.swift`
- Implemented by: `Sources/SlashVibeApp/StatusBar/StatusBarExtraContent.swift`
- Implemented by: `Sources/SlashVibeApp/AppShell/AppRootView.swift`
