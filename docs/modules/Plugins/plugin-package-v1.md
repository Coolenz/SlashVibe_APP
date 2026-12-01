# Plugin Package v1 (Asset Package Format and Install/Uninstall)

The asset package format and install/uninstall contract for third-party plugins: import is install, uninstall clears three places, and the engine is the one on the user's
machine (BYOR — bring your own runtime). For hosting and boundaries see [ADR 0007](../../adr/0007-third-party-integration-sdk.md);
for the runtime-surface wire contract see [plugin-link-v1](plugin-link-v1.md); this file covers only the disk and install/uninstall surface.
A host-internal contract, with authority in this repository (this file). The implementation lives in
`Sources/SlashVibeDomain/Device/Plugins/` (ports and error catalog) and
`Sources/SlashVibeInfrastructure/DevicePlugins/DevicePluginPackageInstaller.swift` (install/uninstall adapter);
runtime registration and deregistration belong to plugin management ([SDK architecture plan](third-party-sdk-architecture.md) "Module breakdown").

## Package Format

**Package = isomorphic to the install directory**. Unzipping must yield exactly one root directory containing a valid
`manifest.json`; no new container is invented — manually unpacking into `~/.slashvibe/plugins/` and a host import
produce the same on-disk form, so pasting the expanded directory is installing, and the host finds it at startup scan (the whole secret of "not blocking the user" is
isomorphism, not a compatibility layer).

Import can also directly select a plugin folder (containing `manifest.json`): the host copies it into the staging area as the sole root directory, after which it goes through the same validation, same-id replacement, and placement as a zip; the source folder is untouched.

- The unpack/pack tool is fixed as `/usr/bin/ditto`: it preserves executable bits and correctly handles the AppleDouble metadata of Finder
  archives.
- Incremental manifest fields: `version` (**required**, the same rule for scan and import; display metadata that
  appears on the plugin page, in the export file name, and in the install log), `author` / `description`
  (recognizability, optional), `engine`
  (optional `{ "type", "version" }`, declaring the script runtime engine, see the "Engine" section).
- The directory name carries no identity (ADR 0007 decision 5): identity follows the manifest `id`; the new install's directory name
  takes the package root directory name, with a sequence number added to avoid clashes when occupied by another plugin.

### Plugin Kind (`kind`)

```json
"kind": "speech-recognition"
```

| `kind` | Process | Device screen | In-App page |
|----|------|----|----|
| Absent or `"device"` | Long-running: launched with the host, talks over PluginLink | Can take it over; an enabled device plugin is a candidate of the KEY4 display-source cycle | May declare `page` |
| `"speech-recognition"` | One-shot: the entry is the adapter of the [adapter protocol v1](../VoiceInput/speech-adapter-protocol-v1.md), launched once per dictation by the recognition chain ([custom-speech](../VoiceInput/custom-speech.md)), not over PluginLink | No | Cannot declare `page` |

- What the host may do with a plugin is fixed by its kind along the three columns above, and the host reads that binding instead of comparing kinds: the KEY4 display-source cycle, the screen preview, the restart entry and the in-App page follow it. The manifest cannot override it, and a new kind is a new row.
- When `kind` is present it must be a recognized non-empty string; an unrecognized value is an error on import, and a manually dropped directory goes into the scan failure list and is **never launched as a device plugin**.
- The three switches of Screen context, OCR, and hot words are managed by the host for each speech recognition plugin and need not be declared in the manifest ([custom-speech](../VoiceInput/custom-speech.md)).
- The three reserved config items of a speech recognition plugin have fixed types: `apiKey` must be `secret` (injected via `SLASHVIBE_API_KEY`), `model` is `string` or `choice` (goes into `start.model`), and `endpoint` is `string` (goes into `start.endpoint`); a type mismatch is an error on import. Other config items are read by the plugin itself via `SLASHVIBE_PLUGIN_CONFIG`. `apiKey` is trimmed of leading and trailing whitespace before saving, and invisible or non-ASCII characters are rejected.

### Optional: In-App Page (`page`)

```json
"page": { "title": "To-do", "entry": "web/index.html", "icon": "assets/icon.svg" }
```

`title` 1…64 characters; `entry` and `icon` are paths relative to the plugin directory (same rules as `entry`). Once declared, the plugin has a page under the "Plugins" group of the app sidebar; for the channel see [plugin-link-v1](plugin-link-v1.md) "In-app page".

### Official Plugins

Official plugins are not bundled with the app and are installed separately like third-party plugins: any plugin directory (such as the examples in `Examples/speech-plugins/` or templates in `sdk/templates/`) can be packaged with `Scripts/build/package_plugin.sh` and installed through the app's "Plugins › Import Plugin" (a zip package or directly a plugin folder can be chosen); they can be uninstalled and upgraded individually (importing the same id replaces).

## Error Responsibility Line

Import validates only "whether the package itself is broken" — these are broken on any machine, and rejection gives the dropper grounds to swap the package:

- zip structure (exactly one root directory), manifest validity (including required `version` and `engine`
  field syntax), and the entry existing in the package without escaping the plugin directory via symbolic links.

Everything environment-dependent is **deferred to startup** — these may be perfectly fine on another machine, and rejecting would only
cause the frustration of "the package cannot even be installed": engine resolution, version satisfaction, and whether the actual spawn succeeds. A startup failure is not
a one-time toast: the plugin stays in the list, the engine diagnostics stay resident in the snapshot ("Engine" section), and after the environment is fixed
clicking "Restart plugin" again recovers it, with no need to re-import at any point.

## Placement Contract

- **Strip quarantine**: attributes of a network-downloaded zip land on disk with the files after unpacking, and without stripping, the first spawn
  is killed by Gatekeeper. Import is an explicit install action by the user, so it is stripped recursively at placement.
- **Entry executable bit normalization**: cross-platform zip tools (especially on Windows) often drop `+x`; at placement
  the entry only gets the execute bit added, without overriding read permission. This is part of the format definition, not a silent fallback.
- **Same-id replacement = upgrade path**: when the manifest `id` is already installed, replacement is done by directory swap — the old directory is first
  moved to a hidden side location, and if the new directory fails to land it is rolled back as it was; the original directory name is kept (an upgrade does not change the drop path);
  the managed config file is not touched by replacement, and stored values converge by merging per plugin-link-v1 "Config injection and effect" at
  manifest upgrade. Replacement proceeds silently by default with no confirmation overlay; the host does not compare versions,
  and importing a lower-version package also replaces silently. A plugin that was enabled before replacement
  is not interrupted by the upgrade: on commit success the new version continues running immediately (if the engine is not ready it lands "start failed" at that moment
  with a diagnosis, so environment problems surface with the upgrade); on commit failure the old directory is rolled back and the old version is pulled back up.
  A new install is enabled by default: it is launched on successful import, and a directory dropped by pasting is launched at the next host startup
  ([plugin-process-lifecycle](plugin-process-lifecycle.md) "Transition table").
- **Uninstall clears three places**: `plugins/<folder>/`, `plugin-configs/<id>.json`, and that plugin's record in the enablement state
  file (see "Enablement state"), which is the whole on-disk footprint of the plugin subsystem; private data the plugin writes
  elsewhere is not brought under management (ADR 0007 decision 4).
  Uninstall is an unrecoverable deletion, and the UI side goes through a confirmation overlay.
- **Export carries no config** (export surface): the package holds only the plugin's own assets; the privacy stance that secrets belong to the host, are 0600,
  and never enter logs is applied consistently. Migrating machines = reinstall + re-enter config, a deliberate cost.

## Engine (BYOR)

A plugin is a self-contained executable (a compiled artifact or a script with a shebang) or declares an interpreted engine:

- manifest `engine`: `type` is a closed set (current values `node` / `python`), and `version` is the minimum
  version as a dotted numeric string (`"22"`, `"22.4"`), unlimited by default. Comparison has dedicated semantics: segment-by-segment numbers,
  missing segments padded with zero, and a higher earlier segment is already satisfied (22.11 covers `22.4`).
- **Candidate order**: the harvested login shell PATH (captured with `$SHELL -l` sentinel clamping, harvested once per host run
  and cached) → common install directories (`/opt/homebrew/bin`, `/usr/local/bin`).
  Harvesting is the standard practice for aligning with the terminal environment (isomorphic with VS Code): the PATH inherited by a GUI app does not include the
  Homebrew location, and resolving `PATH` directly would miss the engines most users installed.
- **Version probing**: `<engine> --version` with a hard timeout (3 s) and terminate — hang scenarios such as a bad rc file or
  the Rosetta first-launch dialog are closed off by it; with no version declaration there is no probing (avoiding needless subprocess overhead).
- **PATH injection**: the plugin subprocess's env gets the harvested login PATH injected — the plugin's own script dependencies
  (`#!/usr/bin/env node` and the like) work out of the box as a result.
- **Engine health is a first-class state**: a structured diagnosis of resolution failure (notFound / versionUnmet,
  carrying the requirement and the measured version) enters the snapshot and stays on the plugin page, with a copyable fix command
  (such as `brew install node`); the phase lands "start failed" carrying the diagnosis, separated from launch failures
  due to a missing entry — environments can be fixed, and broken packages get replaced.

> [!NOTE]
> **Why the host does not touch engine distribution**: a shared runtime pool (mise / Volta-style declaration + shared cache)
> is the industry's end-state for this problem, but the host would take on the distribution responsibilities of download, verification, offline, and version directory,
> violating ADR 0008 decision 5 (do not host or deliver runtimes). The current audience is developers writing small features, so BYOR + precise diagnostics wraps it up decently; the `engine` field already keeps the evolution path intact — when
> real users in volume cannot get engines installed, evaluate a shared pool then as a protocol increment.

## Enablement State

Each plugin's enablement state persists across host restarts, and new installs are enabled by default; for the process semantics of enable and disable see
[plugin-process-lifecycle](plugin-process-lifecycle.md).

- The file is `~/.slashvibe/plugin-state.json`, whose content is a JSON object:
  `{"disabled": ["<plugin-id>", …]}`, listing only the ids of disabled plugins.
- If the file does not exist, or an id is not in the list, it is enabled. A new install (import or paste) does not write the file.
- It is rewritten atomically on enable and disable; on uninstall that id is removed from the list — reinstalling the same id is treated as a new install.
  Same-id replacement does not touch it.
- When the file cannot be read (a case other than missing), the original file is kept, no plugin is launched automatically in this host run,
  and the plugin page reports an error; it is rewritten at the user's next enable or disable. In that run where it could not be read, all installed
  plugins are presented as disabled (the rewritten list is based on that), and plugins newly installed afterwards are still enabled by default.

> [!NOTE]
> **Why only the disabled list is stored**: enabled by default means most plugins have no record to write, and neither new installs nor replacement
> need to touch disk; when the file is lost everything is treated as enabled, consistent with the initial state. Enablement state is a host fact,
> kept separate from the managed config injected into plugins, and does not enter files the plugin can read.

## Runtime Install/Uninstall

- The install directory is scanned only at host startup; runtime registration and deregistration come only from import and uninstall. Import registers,
  materializes config, and launches; uninstall stops the process, deregisters, and deletes the three places. For the timing of stopping the process and the issuance and revocation of tokens see
  [plugin-process-lifecycle](plugin-process-lifecycle.md) "Removal and upgrade".
- The server is always up (including runs with zero plugins): runtime import is the normal install path, so the access point must be able to
  host at any time; a removed plugin's token is invalidated and active connections are dropped in place.
- Replacement does not change the crash backoff count: when commit fails the old registration is kept as is, and a plugin that was enabled before replacement
  is pulled back to the old version.
- A directory dropped by pasting is scanned at the next host startup. A bad manifest and a duplicate id enter the snapshot's failure surface,
  and the plugin page presents them by directory name: the paste path has no import gate, and the snapshot is its only error surface.
- **Export** (per-plugin entry on the plugin page): the install directory is zipped with ditto `--keepParent`, matching the import side's
  "exactly one root directory" structure validation (an exported package can be re-imported directly).

## Verification

- manifest fields and version comparison: `Tests/SlashVibeLogicTests/DevicePlugins/DevicePluginManifestTests.swift`
  (optional metadata/engine parsing, bad-declaration error catalog, `isSatisfied` semantics).
- Install/uninstall adapter: `DevicePluginPackageInstallerTests` (real ditto builds and unpacks packages: structure/
  manifest/missing version rejection, quarantine stripping, `+x` normalization, entry symlink escape
  and missing rejection, same-id directory swap, directory name clash avoidance, uninstall clearing the install directory and managed config).
- Engine resolver: `DevicePluginEngineResolverTests` (PATH-ordered candidates, no probing without
  a version declaration, version satisfied/too low, successor after a hung probe times out).
- Enablement state store: `DevicePluginEnablementStoreTests` (a missing file means all enabled, list
  read/write and file form, bad file errors and keeps the original file); runtime truth: `DevicePluginAssetCoordinatorTests`
  (disable/enable lands on disk first, write failure leaves state unchanged, uninstall removes from the list, and when unreadable all are disabled for this run and
  rewritten at the user's next action).
- Coordinator install/uninstall: `DevicePluginCoordinatorTests` (import registration and token sync, same-id replacement
  keeps config and continues running, commit failure keeps the old registration and pulls back the old version, uninstall clears state, cuts the token, and removes from the enablement list,
  uninstall collects microphone subscriptions via the side-channel hook, engine not ready lands "start failed" with a diagnosis, retry after repair clears the diagnosis,
  self-contained entry direct launch and PATH injection, bad directories and duplicate ids enter the failure surface,
  export delegation and unknown id rejection).
- Export surface matching: `DevicePluginPackageInstallerTests` (the archive→inspect round trip keeps
  the package form of "exactly one root directory + valid manifest").

## Related

- Depends on: [[adr/0007-third-party-integration-sdk]]
- Related: [[modules/Plugins/plugin-link-v1]]
- Related: [[adr/0008-source-switching-and-audio-session]]
