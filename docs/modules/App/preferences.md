# Preference key governance and inventory

The App's UserDefaults (on macOS stored per bundle id at `~/Library/Preferences/<bundle id>.plist`,
read and written through the cfprefsd daemon) hold only small user preferences. Scattered key strings and test writes into the real App domain
cause problems such as shortcut display differing across machines, so the governance has three rules:

1. **Key registry**: the single source of App-layer key literals is
   `Sources/SlashVibeApp/Stores/AppPreferenceKeys.swift`, and business code only references the constants.
   Infrastructure's own keys (credentials, accessibility permission marker) stay in their original module because of layering constraints; see the table below.
2. **Mandatory injection**: production code must not reference the standard UserDefaults singleton directly;
   each store constructor requires an explicit defaults argument, injected uniformly by `SlashVibeApp/Composition/*`.
   Exceptions (script allowlist): the AppLocale startup bootstrap read and the AccessibilityPermissionManager one-time prompt marker.
3. **Script guard**: the preference hygiene check in `Scripts/checks/check-layer-boundaries.sh` enforces the two rules above --
   `.standard` is limited to injection points and the allowlist; building a suite with suiteName is a test-only technique (`Tests/SlashVibeTests/Support/EphemeralDefaults.swift`) and must not appear in Sources/.
   The TEST_HOST of the test process is the App itself, so `.standard` is the real preference domain, and tests must inject a temporary suite.

Process for adding a preference key: declare in the registry → inject into the store → add a row to the table below (key / default / self-healing path).

## Current implementation: key inventory

| Key | Owner | Default | Self-healing path |
|----|------|--------|----------|
| `app.locale` | AppLocale + @AppStorage | Follows system language | en / zh-Hans (the bare `zh` value is also accepted); switches live |
| `debug.uiHotReload.environment` | DebugUIHotReload (Debug only, injected by Composition) | None, not enabled by default | After `dev.sh --hot` explicitly enables it, the watch path is saved; setting the environment variable to 0 disables it |
| `app.appearance` | AppAppearance + @AppStorage | dark | dark / light (unknown values fall back to dark); switches live via `AccountMenuPopover` and applies to the main window, status bar popover, and Agent Island |
| `dashboard.reviewDays` | DashboardPageView (@AppStorage) | 7 | Values other than 7 / 14 / 30 are treated as 7 |
| `records.retentionDays` | SettingsContinuousView (@AppStorage) + `AppDependencies` | 0 (keep forever) | Settings › General / Records retention period in days; `0` disables automatic pruning |
| `app.launchAtLogin.defaultApplied` | `LaunchAtLoginDefault` (`AppDependencies`) | false | One-time Release-only marker so the default `SMAppService.mainApp` Login Item registration runs only on first launch |
| `update.notice.snoozedIdentity` | `UpdateNoticeOverlay` (@AppStorage) | `""` | Remembers the dismissed software-update notice identity so the same update prompt is not repeated |
| `dictionary.autoLearn.enabled` | `SpeechComposition` + `DictionaryPageView` / `VoicePageView` (@AppStorage) | true | Settings › Voice / Dictionary "Auto-add corrected words" toggle |
| `agentSessions.ordering` | `AgentComposition` + `SettingsContinuousView` (@AppStorage) | `AgentSessionOrdering.default.rawValue` | Settings › Device session list ordering strategy; unknown values fall back to default |
| `audio.input.selectedDeviceUID` | AudioInputSettingsStore | `__system_default__` | Changeable in settings; the built-in selection values are `__system_default__`, `__slashvibe_automatic__`, `__slashvibe_uac__`, and any other value is a device UID. When the device is unplugged, or the value is neither a built-in selection value nor matches a current device, it falls back to the system default |
| `speech.settings.configuration` | SpeechSettingsStore | `SpeechSettingsSnapshot.default` | Changeable in settings; when corrupted it starts from defaults without writing back. Contains the recognition pipeline `speechEngineID` (`slashvibe-cloud` / `plugin:<manifest id>`; a missing key, empty string or unrecognized value goes to the cloud); the `customSpeechConfigs` and `customSpeechSegmentedUpload` keys are ignored on decode; the speech recognition plugin's API Key and configuration live in the plugin's hosted configuration |
| `agentIsland.enabled` | AgentIslandOverlayController (Settings page @AppStorage row) | false | Settings › Developer "Agent Island (debug)"; while monitoring is active the switch immediately shows / hides the panel, and it hides while onboarding is not finished |
| `agentIsland.peekSize.width` / `.height` | AgentIslandModel | None (default size) | Reset by the drag handle |
| `agentIsland.showTasks` | AgentIslandModel | true | Panel switch |
| `device.speaker.volume` | SpeakerVolumeSection (Settings page @AppStorage row) + SpeakerVolume.gain (read directly by the sink for conversion) | 0.25 (slider position, gain converted by a square law) | Settings › Device › Speaker volume; stored values that are missing or out of range (outside 0…1) converge on the read side and are not written back |
| `device.screen.brightness` | ScreenBrightnessSection (Settings page @AppStorage row) + ScreenSettingsCoordinator (reads the expected value at startup) | 20 (integer percentage 20…100) | Settings › Device › Screen brightness; the host configuration is the expected value, reconciled and sent down after startup and after the device connects and its snapshot is read; out-of-range stored values converge on the read side and are not written back |
| `deviceWindow.enabled` | DeviceWindowPanel (injected by Composition) | false | Settings › Developer "Simulated device (no device connection needed)" switch; the window is always a simulated screen and does not mirror the real device |
| `deviceWindow.hiddenByUser` | DeviceWindowPanel (injected by Composition) | false | Only meaningful while the switch is on: "hiding" the window writes true; the menu "Window › Show simulated device" or turning the switch on again writes false back |
| `deviceWindow.microphoneUID` | DeviceWindowState (microphone menu of the simulated device window) + SimulatedDeviceAudio (capture source reads directly) | None | The selected input device UID, used as the simulated device's microphone; when never selected or "None selected" is chosen there is no value, the device's microphone is unavailable, and it does not fall back to the Mac default input |
| `deviceWindow.speakerUID` | DeviceWindowState (speaker menu of the simulated device window) + SimulatedDeviceAudio (speaker output reads directly) | None | The selected output device UID, used as the simulated device's speaker; when never selected or "None selected" is chosen there is no value, and plugin PCM and prompt sounds are silent |
| `onboarding.completed` / `onboarding.pendingStep` | OnboardingStateStore | false / None | First-launch gate; the Settings page can rerun onboarding |
| `onboarding.accessibilityPrompted` / `onboarding.tutorial` / `onboarding.outcome` | OnboardingStateStore | false / None / None | One-time prompt marker / tutorial breakpoint (corrupted is treated as no breakpoint) / first-launch decision (a missing key means first launch) |
| `agentIntegration.enabledProviders` | HookIntegrationStore | None (empty set) | String array of enabled provider IDs; added and removed by the in-app per-provider switch; removed automatically after consecutive failed self-heals by the hook inspection |
| `agentIntegration.grokBotEnabled` | HookIntegrationStore | true | Settings › Agent connection › Grok Bot (read-only source, no hook); corrupted or wrong type is treated as true |
| `developer.mode` | SettingsContinuousView etc. (@AppStorage) | false | Settings › Developer; controls visibility of the engineering-level sections on the Settings page (device engineering settings, per-App key rules) |
| `device.firmware.versionRecord.v1` | UserDefaultsDeviceFirmwareVersionCache (Composition) | None | A bad record is cleared as a cache miss; rewritten after the three ends' versions are read live |
| `credentials.<service>.<account>` | LocalCredentialStore (Infrastructure) | None | Written on sign-in / deleted on sign-out |
| `slashvibe.auth.username` / `slashvibe.auth.displayName` | SlashVibeAuthSession (Infrastructure) | Empty | Refreshed with sign-in / profile sync |
| `permissions.accessibility.promptRequested` | AccessibilityPermissionManager (Infrastructure) | false | One-time prompt marker, read only by the accessibility permission chain |

Note: the global voice-trigger shortcut is a fixed in-App constant ⌃⌥⌘R (`RecordingShortcut`) and is **not persisted**.

## Known dead keys (no code references, only residue on machines that ran earlier builds)

`recording.shortcut.keyCode` / `recording.shortcut.modifiers`,
`asr.lab.settings.configuration`, `app.previewLocale`,
`agentInbox.userEnabled`, `agentIsland.autoPresents`,
`next.mock.plan` / `next.mock.billing` / `next.mock.creditsOut` (subscription mock state),
`settings.selectedCategory` (settings-panel memory key; the continuous settings page does not use it),
`next.dev.mode` (unused developer-mode key; the active key is `developer.mode`). To investigate residue use
`defaults read com.slashvibe.desktop`; a reset clears the whole domain (see [persistent-state](persistent-state.md)).

## Related

- Authority: `Sources/SlashVibeApp/Stores/AppPreferenceKeys.swift`
- Related: [[modules/App/persistent-state]] (state overview from the first-launch reset perspective)
