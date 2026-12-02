# Persistent State Overview and New-User First-Launch Reset

Inventory of all persistent state the app writes to the system. It is used to decide what to clear when "simulating a new user's first launch",
and which state remains after uninstalling. The app **does not enable App Sandbox**,
so there is no `~/Library/Containers/` path; it **registers no LaunchAgent or privileged helper** (Release builds register a standard Login Item via `SMAppService.mainApp` once on first launch, gated by `app.launchAtLogin.defaultApplied`). Keychain only stores legacy API keys of removed recognition protocols, one entry per protocol (see the end of section 1).

For the governance rules of preference keys and the full key registry, see [Preference key governance](preferences.md); for TCC permission semantics, see
[System permissions inventory](permissions.md). This document answers one question only: **what to reset before testing a new user's first launch.**

## 1. First-launch-related keys (UserDefaults, domain `com.slashvibe.desktop`)

> The defaults domain is `com.slashvibe.desktop`. A machine that ran an earlier self-signed build may still hold a
> `com.slashvibe.desktop.local` domain; it is only a leftover, and `reset_first_launch.sh` cleans it up.

| Key | Purpose | Owner |
|----|------|------|
| `onboarding.completed` / `onboarding.pendingStep` | Onboarding completion flag / resume-from-step marker; **first-launch gate** | `OnboardingStateStore` |
| `onboarding.accessibilityPrompted` / `onboarding.tutorial` / `onboarding.outcome` | One-time accessibility-permission prompt flag during onboarding / device tutorial checkpoint snapshot (JSON) / first-launch determination and outcome (`completed` / `skipped`) | `OnboardingStateStore` |
| `permissions.accessibility.promptRequested` | One-time accessibility-permission prompt flag; if not cleared, the prompt is not shown again | `AccessibilityPermissionManager` (Infrastructure) |
| `credentials.com.slashvibe.desktop.slashvibe-access-token` / `-refresh-token` | Login state (JWT) | `LocalCredentialStore` (Infrastructure) |
| `slashvibe.auth.username` / `slashvibe.auth.displayName` | Logged-in user profile | `SlashVibeAuthSession` (Infrastructure) |
| `agentIntegration.enabledProviders` | Set of providers that agreed to install hooks (string array) | `HookIntegrationStore` |
| `device.firmware.versionRecord.v1` | Cache of firmware versions actually read from the three endpoints; input for background update-reminder decisions (single-key JSON; a corrupt record is cleared and treated as a miss) | `UserDefaultsDeviceFirmwareVersionCache` (Composition) |
| Other UI / settings keys (language, audio device, voice config, etc.) | See the key list in [Preference key governance](preferences.md) | Each store |

Keychain (login keychain, generic password items):

| service / account | Purpose | Owner |
|----|------|------|
| `com.slashvibe.desktop` / `speech.custom.<protocol>.apiKey` | API keys written by speech-recognition adapters and removed platform protocols (`local-command`, `openai-compatible`, `elevenlabs-scribe`, `deepgram`). The app does not read them and does not delete them proactively (the recognition plugin's key lives in the plugin-managed config); `reset_first_launch.sh` clears them | None (unused entries) |

All keys go through `UserDefaults.standard` (injected by Composition) with **no custom suite**,
so deleting the whole standard domain clears everything. Checking for leftover dead keys works the same as in preferences.md.

## 2. On-disk state (Application Support / WebKit / `~/.slashvibe`)

| Path | Content | Code entry point |
|------|------|----------|
| `~/Library/Application Support/SlashVibe/slashvibe.sqlite` (+`-wal`/`-shm`) | The only business database: dictation records, task/voice/token statistics, scene debugging, dictionary entries | `AppSQLiteDatabase` |
| `…/SlashVibe/DictationRecords/` | Dictation WAV audio | `DictationRecordPaths` |
| `…/SlashVibe/hook-relay` + `hook-manifest.json` | Deployed `agent-hook-bridge` binary + hook installation self-record | `RelayBinaryDeployer`, `AgentMonitorPaths` |
| `…/SlashVibe/AgentMonitor/state/` | Per-provider Unix sockets (`claude-code.sock`, `codex-cli.sock`, `opencode.sock`, `claude-quota.sock`), `claude-quota-cache.json`, `opencode-viewers/` | `AgentMonitorPaths` |
| `…/SlashVibe/Runtime/` | Single-instance lock `app-runtime.lock`, `screen-ota.sock`/`.lock`, `screen-debug.sock`/`.lock` | `AppSingletonGate`, `ScreenFirmwareUpdateComposition`, `SlashVibeDeviceRuntime` |
| `…/SlashVibe/FirmwareUpdate/` | OTA activation journals (`screen-activation.json`, `mic-activation.json`) and `Archived/` | `ScreenFirmwareUpdateComposition`, `FirmwareActivationArchive` |
| `…/SlashVibe/keymap.json` | User keymap bindings | `FileKeymapStore` |
| `…/SlashVibe/software-update-state.json` | Software update check state | `FileSoftwareUpdateStateStore` |
| `~/.slashvibe/plugins/<folder>/` | Third-party plugin install directory: dropped in manually by the user, scanned read-only by the app (a missing directory is just an empty state; the app creates no directory and writes no file); preserved on reset, since user content is not app state | `DevicePluginPaths` / `DevicePluginManifestReader` (Infrastructure/DevicePlugins) |
| `~/.slashvibe/plugin-configs/<plugin-id>.json` | Third-party plugin managed config (effective values: user values merged with manifest defaults; secrets in the same file) | `DevicePluginPaths` / `DevicePluginConfigStore` (Infrastructure/DevicePlugins); directory 0700, file 0600 |
| `~/.slashvibe/plugin-state.json` | Third-party plugin enablement state: records only disabled plugin ids (`{"disabled": […]}`); a missing file means everything is enabled, and install and replace do not write it. After a reset, all installed plugins are launched automatically on next start | `DevicePluginPaths` / `DevicePluginEnablementStore` (Infrastructure/DevicePlugins) |
| `~/.slashvibe/plugin-data/<plugin-id>/` | Plugin private data directory (created by the host, 0700; not deleted on uninstall, contents are managed by the plugin) | `DevicePluginPaths.dataDirectoryURL` (`DevicePluginComposition`) |
| `…/SlashVibe/Updates/` | App update package staging: file name = sha256 declared in the manifest, `<sha256>.part` is a resumable-download fragment; the whole directory is cleaned after version verification passes | `UpdateStagingPaths` (Infrastructure/Update) |
| `~/Library/Caches/com.slashvibe.desktop/WebsiteFavicons/` | On-disk favicon cache for dictation source websites, named by host hash, expires after 7 days | `WebsiteFaviconLoader` (Infrastructure) |
| `~/Library/WebKit/com.slashvibe.desktop` and the same-named directory under `~/Library/Caches/` | WKWebView default persistent storage (plugin pages; small, but the directory gets created) | `PluginPageHost` (default `WKWebsiteDataStore`) |

Note: the current implementation does not write `~/Library/Application Support/StartUpSpeechBar/`; a directory with that name left on disk is cleaned up by
`reset_first_launch.sh`.

## 3. Configuration written into third-party tools (does not disappear when the app is uninstalled)

Hook installation writes a SlashVibe section into other tools' config files. **This is the only state that survives after the app is deleted
and makes external tools keep calling `hook-relay`:**

| File | Content written | Marker / restore |
|------|----------|-------------|
| `~/.claude/settings.json` | slashvibe-managed hook group | Comment marker `slashvibe-claude-managed` |
| `~/.codex/hooks.json` | codex hooks group | Backup `hooks.json.slashvibe-backup` |
| `~/.codex/config.toml` | `hooks = true` feature flag + hook trust sub-table `[hooks.state."<key>"]` (`trusted_hash = "sha256:<hex>"`; there is no official installer API, so it is written in Codex's own format) | Idempotent write, can be deleted by hand |
| `~/.config/opencode/plugins/slashvibe/` | `server.js` and `tui.js` OpenCode plugin files | Marker-checked files; uninstalled via the in-app OpenCode switch or deleted by hand |

The self-record is `hook-manifest.json`.

## 4. Not needed / must not touch

| Item | Conclusion |
|----|------|
| `com.apple.TCC` permission database | Managed by the system; the app cannot modify it directly. On the app side, only delete `permissions.accessibility.promptRequested` so the prompt is sent again. Reset the system permissions themselves with `tccutil reset` |
| LaunchAgents / privileged helpers | Not used (Release builds register a standard Login Item via `SMAppService.mainApp` once on first launch; manage in Settings or System Settings › Login Items) |
| Unified logging (subsystem `com.slashvibe.desktop`) | No effect on first-launch behavior, can be ignored |
| Read-only consumed directories such as `~/.claude/projects`, `~/.codex/sessions` | Read-only; must not be touched during a reset |

## 5. First-launch reset sequence (reference)

1. **Quit the app** (a running app writes defaults back on exit and holds the Runtime lock).
2. `defaults delete com.slashvibe.desktop` (the script also cleans the legacy domain `com.slashvibe.desktop.local`) — goes through cfprefsd, **do not rm the plist directly**
   (the cfprefsd cache may write the old values back).
3. `rm -rf ~/Library/Application Support/SlashVibe ~/Library/Application Support/StartUpSpeechBar`;
   also clear `rm -rf ~/.slashvibe/plugin-configs ~/.slashvibe/plugin-state.json` (the plugin managed config and
   enablement state are app state). The user-dropped `~/.slashvibe/plugins/` is user content and is preserved on reset
   — to empty the plugin list, delete it manually; after a reset, installed plugins are all launched automatically when the app starts.
4. `rm -rf ~/Library/WebKit/com.slashvibe.desktop ~/Library/Caches/com.slashvibe.desktop ~/Library/Caches/SlashVibe ~/Library/Saved Application State/com.slashvibe.desktop.savedState ~/Library/HTTPStorages/com.slashvibe.desktop*` (the script handles the legacy `.local` same-named directories too).
5. Restore the hook configs from §3 (remove the marker group / `hooks = true`, and confirm `hook-relay` was deleted along with the directory);
   restore Claude's managed `statusLine` from the original config in the command comment, to avoid leaving a command that points to the deleted relay.
6. Reset system permissions (simulate never having granted):
   `tccutil reset Accessibility com.slashvibe.desktop`,
   `tccutil reset Microphone com.slashvibe.desktop`,
   `tccutil reset ScreenCapture com.slashvibe.desktop`,
   `tccutil reset ListenEvent com.slashvibe.desktop`.
   A scoped reset only affects records of the same bundle id; a `tccutil reset <service>` **without a bundle id**
   is the global reset (revokes authorization for all apps), and the script always passes the bundle id, so there is no such risk.
   After running, re-check in System Settings → Privacy & Security. A local rebuild itself changes the CDHash and also triggers re-authorization
   (see [System permissions inventory](permissions.md)).
   Also note: builds run as a **bare binary** leave a separate stale entry in TCC
   shown under the executable name (displayed as "SlashVibeApp" in Settings); a scoped reset
   cannot match it — a harmless leftover that can only be turned off by hand or ignored. Formal testing uses builds with the .app bundle.
7. Restart the app and verify: onboarding runs from the start, TCC prompts reappear, login state is empty, and `defaults read` reports the domain does not exist.

Suggested test matrix: **first launch** (onboarding / permissions / login) → **second launch** (onboarding stays closed, state is kept) →
**existing-user upgrade** (launch the new version with old defaults preserved). For distribution scenarios, test with the `Scripts/build/build_dmg.sh` artifact
(with quarantine) rather than running directly from Xcode.

The sequence above is codified in `Scripts/dev/reset_first_launch.sh`: `--snapshot <path>` first exports defaults
(restore with `defaults import` after upgrade-path testing), `--tcc` additionally resets permissions via `tccutil`,
`--dry-run` previews; it refuses to run while the app is running. `~/.slashvibe/plugin-configs` and
`~/.slashvibe/plugin-state.json` are cleared with the on-disk state, and the user-dropped `~/.slashvibe/plugins/`
is preserved (user content). Hook config cleanup sanitizes by marker namespace,
consistent with the semantics of `HookConfigInstaller.uninstallConfig`; `~/.codex/config.toml` is left alone
(with no hook entries, the trust entries and `hooks = true` are inert leftovers, and the in-app per-provider switch remains the authoritative uninstall entry).

Note: the `onboarding.*` key literals live in `OnboardingStateStore`, and `device.firmware.versionRecord.v1`
lives in `SoftwareUpdateComposition`; neither is in the `AppPreferenceKeys` registry (the key values are in the
[preferences.md](preferences.md) key list).

## Related

- Related: [[modules/App/preferences]]
- Related: [[modules/App/permissions]]
- Implemented by: `Sources/SlashVibeInfrastructure/AgentMonitoring/AgentMonitorPaths.swift`
- Implemented by: `Sources/SlashVibeInfrastructure/DevicePlugins/DevicePluginPaths.swift`
- Implemented by: `Sources/SlashVibeInfrastructure/Storage/AppSQLiteDatabase.swift`
- Implemented by: `Sources/SlashVibeApp/Features/Onboarding/OnboardingStateStore.swift`
