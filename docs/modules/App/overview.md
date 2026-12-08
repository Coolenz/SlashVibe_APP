# SlashVibeApp

## Responsibilities

`SlashVibeApp` is the executable app target. It owns the macOS process lifecycle, dependency composition, the menu bar and main window, and the display of user-visible state. Business truth lives elsewhere: domain protocols and events, voice and Agent Monitor state, and provider infrastructure belong to `SlashVibeDomain`, `SlashVibeApplication`, and `SlashVibeInfrastructure`.

- **Process and Scenes**: `SlashVibeApp` / `AppDelegate` is the process entry (single instance via `AppSingletonGate`), declares the `MenuBarExtra` and `Window(id: "home")` Scenes, and handles URL open, reopen, and terminate. Lifecycle and activation policy are in [application-shell](application-shell.md).
- **Composition**: `AppCompositionRoot` holds `AppDependencies`, the only composition root (builder split in [Composition](#composition)).
- **Menu bar**: `MenuBarExtra` + `StatusBarRootView`: device connection and TX battery, navigation to Dashboard / Records / Dictionary / Settings / Help, and quit.
- **Main window**: `Window(id: "home")` + `AppRootView`: the main window's SwiftUI navigation sections.
- **Stores**: stores such as `AudioInputSettingsStore`, `SpeechSettingsStore`, and `HookIntegrationStore` hold user settings.
- **Overlays**: `AgentIslandOverlayController` + `AgentIslandModel` (Agent Island) and `RecordingOverlayController` (recording pill, window-switch overlay).
- **New UI**: main-window content goes in `Features/`, menu bar in `StatusBar/`, `NSPanel` overlays in `Overlays/<name>/`; appearance and panel rules are in [Design system rules](design-system.md).

## Core Contract

Only a coordinator writes business state; the app subscribes, projects and forwards.

- The UI reads only the state coordinators and stores publish; feature screens project snapshots into view state and keep observation scoped ([View State and Observation](#view-state-and-observation)).
- App settings are written to UserDefaults through stores and read by runtime dependencies; every store and every `@AppStorage` is handed `AppPreferenceStore.current`, the one place that names the standard domain. A UI store may cache display data but never becomes a cross-module business source of truth.
- Behavior that needs user permissions is verified through the app bundle launch path; a `.build` Mach-O does not substitute for it.

### Composition

Composition is split by business capability into primary builders (plus domain-specific builders under `Composition/`), all compiled into the `SlashVibeApp` target; no separate composition target is added ([ADR-0003](../../adr/0003-retain-four-target-layout.md)).

| Builder | Responsibility |
|---------|---------|
| `PhysicalControlComposition` | Host-side physical-control sources and their merging, the switchable audio input, the plugin microphone capture source, and the simulated device's level |
| `SpeechComposition` | Auth session, speech engine router (cloud / plugin), `VoiceSessionCoordinator`, the transcript publish chain |
| `AgentMonitorComposition` | `AgentMonitorCoordinator` and one `ProviderDataPlane` per agent, each built in that agent's branch of `AgentRegistration.make`; the hook lane and the installer, which take the machine's sockets and paths as inputs (`Inputs`); quota and token usage. One recipe for the product and for the monitoring integration tests |
| `DisplayComposition` | The display side: `DisplayCoordinator` over the current device endpoint (`ActiveDeviceEndpoint`, real device and simulated device relayed); one recipe for the product and for the display side's integration tests |
| `AgentComposition` | The device-side coordinators, and the display side over the monitor's coordinator, jump executor and scroll |
| `AppPreferenceStore` | The app's preference store: the standard domain; a Debug build opens the domain `SLASHVIBE_DEBUG_PREFERENCES_DOMAIN` names instead, for the end-to-end run |
| `DebugDeviceInputComposition` | Debug builds only: with `SLASHVIBE_DEBUG_DEVICE_INPUT=stdin`, the device's debug keys from standard input, sent to the current device endpoint — the end-to-end run's way to press the simulated device's keys without taking the keyboard focus; under that launch the app opens no home window and does not activate itself, and the simulated device's screen keeps running while its window is covered |
| `AppDependencies` | Chains the builders above, Combine subscriptions, starts coordinators, creates UI controllers |

### View State and Observation

App-layer models project coordinator snapshots into view state without blocking SwiftUI layout or triggering unrelated relayouts.

- **Screen models**: complex screens and overlays (`RecordsPageModel`, `DictionaryImportModel`, `SoftwareUpdateModel`, `ScreenFirmwareUpdateModel`, `AgentIslandModel`) subscribe to coordinator snapshots (`@Published` or `makeSnapshotStream()`), run async effects inside a `Task`, and commit a single consolidated `uiState` per update.
- **Effects off the layout path**: defer observable mutations triggered from callbacks or layout transitions with `Task { @MainActor in ... }` so disk, network, or diagnostic work does not cascade synchronous relayouts through `NSHostingView`.
- **Scoped `AppServices` forwarding**: `AppServices` forwards `objectWillChange` only for cross-surface, low-churn stores (`recording`, `credentials`, `speechSettings`, `updateBadgeStore`); high-churn or screen-scoped stores and coordinators (`devicePlugins`, `deviceMicAccess`, `recordsPageModel`, `dictationHistory`, `userDictionary`, `usageStatsStore`, `notices`) are observed directly by the views that use them.

## Related

- Related: [[modules/App/application-shell]]
- Related: [[modules/App/design-system]]
- Related: [[adr/0003-retain-four-target-layout]]
- Related: [[modules/VoiceInput/overview]]
- Related: [[modules/Device/overview#Device bridge]]
- Implemented by: `Sources/SlashVibeApp/AppShell/AppCompositionRoot.swift`
- Implemented by: `Sources/SlashVibeApp/AppShell/ApplicationShell.swift`
- Implemented by: `Sources/SlashVibeApp/AppShell/SlashVibeApp.swift`
- Implemented by: `Sources/SlashVibeApp/Composition/AppDependencies.swift`
- Implemented by: `Sources/SlashVibeApp/Composition/PhysicalControlComposition.swift`
- Implemented by: `Sources/SlashVibeApp/Composition/SpeechComposition.swift`
- Implemented by: `Sources/SlashVibeApp/Composition/AgentMonitorComposition.swift`
- Implemented by: `Sources/SlashVibeApp/Composition/AgentComposition.swift`
- Implemented by: `Sources/SlashVibeApp/Composition/DisplayComposition.swift`
- Implemented by: `Sources/SlashVibeApp/Composition/DebugDeviceInputComposition.swift`
- Implemented by: `Sources/SlashVibeApp/Composition/AppPreferenceStore.swift`
- Implemented by: `Sources/SlashVibeApp/StatusBar/StatusBarExtraContent.swift`
- Implemented by: `Sources/SlashVibeApp/AppShell/AppRootView.swift`
