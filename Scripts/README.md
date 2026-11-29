# Scripts

Official repo automation. Keep this directory small and documented.

## Layout

| Folder | Scope |
|--------|-------|
| `build/` | Build, signing, DMG, notarized release chain |
| `checks/` | Pre-test quality gates for `run_tests.sh` |
| `testing/` | Test runners and result summaries |
| `hardware/` | Hardware tools (ESP32 OTA, V4 HIL qualification) |
| `dev/` | Everyday development (log stream, first-install reset, git hooks) |
| `ci/` | GitHub Actions only (runs on the CI runner) |
| `lib/` | Shared libraries sourced by other scripts, not run standalone |

## Index

### Root-level stable entries and tools (flat)

| Script | Action | Purpose |
|--------|------|---------|
| `dev.sh` | Main local development entry | Debug incremental build → signature check → install the full App to `/Applications/SlashVibe.app` and register it with LaunchServices → launch and wait for exit; only this one installed App is kept, and old installs are moved to the Trash. TCC permissions and user data are kept by default; `SLASHVIBE_RESET_TCC=1` resets permissions, `SLASHVIBE_RERUN_ONBOARDING=1` reruns onboarding. `--hot` is the InjectionIII hot-reload entry (see docs/modules/SlashVibeApp/debug-ui-hot-reload.md). |
| `capture_hot_ui_commands.py` | Hot-reload helper | Used internally by `dev.sh --hot`: captures the real Swift frontend commands from a successful Debug build output for InjectionIII's compile cache. |
| `check_device_firmware.py` | Firmware package check | Validates the firmware manifest (any subset of P4/TX/RX; the default is an empty manifest = this version ships no firmware, which passes and prints a note), SHA256, Git tracking, and content consistency of the built App / DMG / ZIP (declared files byte-identical, no files outside the manifest); `build/build_app.sh`, `build/build_dmg.sh` and `build/publish.py` call it at the corresponding stages and fail immediately on a mismatch. |
| `test_app_signing.zsh` | Signing regression check | Reject local certificates as distribution Release, verify timestamp policy and keep production library validation unchanged. `zsh Scripts/test_app_signing.zsh`. |
| `render_onboarding_blender.py` / `import_onboarding_motion.py` / `prepare_agent_transfer.py` | Onboarding asset pipeline | Blender re-render / forward-frame import / agent-transfer asset preparation (detailed usage in the dedicated sections below). |

### build/

| Script | Action | Purpose |
|--------|------|---------|
| `build/build_app.sh` | Build app | Build and sign `dist/SlashVibe.app` by build tier (`dev` / `qas`; identity defaults `Apple Development` for dev's Debug config, `Developer ID Application` for qas's Release config, override via `SIGNING_IDENTITY`; no entry for prod until it lands). The tier picks the env file, which injects backend origins **and** the in-app update channel into Info.plist as one unit; `--env dev\|qas\|local` swaps the whole env file (Xcode GUI defaults remain Debug=`dev`, Release=`qas`); `--config debug\|release` overrides the Xcode configuration (use `--config release` for a local Release build); `--local-signing` explicitly enables local-only signing and a host-app library-validation exception, never a notarized release; `SLASHVIBE_VERSION` overrides `MARKETING_VERSION`; `--firmware-screen` additionally builds and embeds `libSlashVibeFirmwareScreen.dylib` (device preview in the "simulated device" window and the Settings page; downloads the firmware source from the SlashVibe_Screen repository; if omitted, Settings shows no preview and only the "simulated device" window shows "Preview unavailable"); `--oss` builds the open-source edition (`SLASHVIBE_SOFTWARE_UPDATE=NO`: no update check; SlashVibe cloud speech stays available behind sign-in, same backend origins); post-build signature and firmware gates, incl. `codesign --verify --deep --strict`). |
| `build/build_dmg.sh` | Build DMG installer | Release build + DMG installer under `release/`: drag-to-Applications layout, rendered brand background, `Applications` symlink, custom volume icon. `--skip-build` reuses `dist/SlashVibe.app`; `SLASHVIBE_DMG_OUTPUT` selects an exact output path for resume checkpoints. `--layout template` (for CI) uses `build/dmg/template/DS_Store` for a layout with no Finder dependency; `--export-template` extracts the Finder layout output into a template to commit, on a GUI machine. The first Finder-layout run needs a one-time Finder automation authorization. |
| `build/package_plugin.sh` | Package plugin | Packs a plugin source directory (such as `path/to/my-plugin`) into a plugin package `dist/plugins/<id>-<version>.zip` (package = same layout as the install directory, `ditto` strips extended attributes), to be installed with the App's "Plugin management › Import plugin" (a plugin source folder can also be chosen directly). Official plugins are not bundled with the App and are distributed separately with this script. |
| `build/publish.sh` / `build/publish.py` | Release (notarization) | Two-phase release (fixed QAS notarized Release DMG): `build` builds the signed DMG, `submit` submits for notarization once; it waits up to 5 minutes by default, and on success staples and verifies; after a timeout `finish` resumes, and `--wait-minutes` is configurable. `restore` lets CI download the original build materials. See the release runbook. |
| `build/dmg/dmg_background.swift` | DMG background rendering | Render the DMG installer background (CoreGraphics; 720×476 content @2x, theme tokens from `Theme.swift`). Window bounds in `build_dmg.sh` add the Finder title bar. |

### checks/

| Script | Action | Purpose |
|--------|------|---------|
| `checks/check-layer-boundaries.sh` | Check layer boundaries | Enforce module import boundaries across `Sources/` (directory name = target name, including the device-side `SlashVibeDevice*` family), plus Xcode target dependency/link guard for `SlashVibeApplication`. Missing configured source directories fail the gate. Also enforces UserDefaults preference hygiene: `.standard` only at Composition injection points (allowlist in script, rules in `docs/modules/SlashVibeApp/preferences.md`); suite-based defaults are test-only and banned from `Sources/`. Also guards the shared Codex IPC broadcast bus: the concrete client type may only appear in its definition file and the composition root (construction + lifecycle owner); consumers must depend on the `CodexIPCBroadcastSubscribing` capability face (allowlist in script, rules in `docs/modules/AgentMonitoring/design/read-layer.md`"Unified admission and lifecycle"). |
| `checks/check_localization.sh` / `checks/check_localization.py` | Check localization coverage | Localization key coverage guard: forward-checks every key literal at localization call sites against the catalog table it routes to, reverse-checks every `.xcstrings` key for staleness, and validates en values + cross-language placeholder parity; L10n scheme: header comment of `Sources/SlashVibeApp/Localization/L10n.swift`. Runs inside `testing/run_tests.sh`. |
| `checks/check_design_tokens.sh` | Check design tokens | Fails when `Sources/SlashVibeApp/Features` hard-codes font sizes (`Typography.geist/spaceGrotesk(size:)`, `.system(size:)`) instead of the `Typography` roles; Onboarding and `PluginDeviceScreen` are exempt. Runs inside `testing/run_tests.sh`. |
| `checks/check_file_length.sh` / `checks/check_file_length.py` | Check single-file length | Effective-line budget (non-blank, non-comment ≤400, same metric as oxlint `max-lines`) over `Sources/`; `SlashVibeApp/Localization` word tables exempt. Over-limit files split or carry a header `// file-length-exempt: <cohesion reason>`; pre-rule files sit in the shrink-only `LEGACY_INVENTORY`. Split-vs-exempt criteria live in the script docstring / failure output. Runs inside `testing/run_tests.sh`. |
| `checks/check_test_budget.sh` / `checks/check_test_budget.py` | Test budget check | Per-domain `@Test` declaration ceilings from `docs/architecture/testing.md` "Test boundaries and budgets"; over-budget prints the per-domain margin and fails. `--report` prints the table without failing. Domain → path mapping lives in the script. Runs inside `testing/run_tests.sh`. |

### testing/

| Script | Action | Purpose |
|--------|------|---------|
| `testing/run_tests.sh` | Run full tests | Run the pre-checks (layer boundaries, localization, file length, design tokens), then scoped suites (`software` / `device` / `all`) with compact xcresult summaries. The default `software` scope **skips every Device suite** (`Tests/SlashVibeLogicTests/Device/` and `Tests/SlashVibeTests/Device/`); run `device` (Device suites only) or `all` before landing changes under the `SlashVibeDevice*` modules or those test folders. The logic phase runs as concurrent shards by default — build once, then N `test-without-building` children; `--shards N` or `SLASHVIBE_TEST_SHARDS` tunes it, `1` = serial; `device` stays serial. xcodebuild's own parallel testing stays OFF (`-parallel-testing-enabled NO`): on this toolchain it hangs at runner startup or re-executes tests. Builds against the shared default DerivedData (same cache as the Xcode IDE) so agent-driven runs stay warm; `--isolated` switches to the repo-local cache (`.build/xcode-derived-data`) for reproducible / CI-style runs. Per-phase watchdog defaults to 600s (`SLASHVIBE_TEST_PHASE_TIMEOUT_SECONDS` to override; the logic phase of `all` exceeds 600s on a laptop, so raise it — e.g. 1200 — for `device` / `all` runs); per-test hang detection matches test processes by command shape (the hosted app is launched out-of-band with ppid=1, so ancestry scans are blind to it), and on a frozen test phase writes `stall-report.txt` naming the suspect test plus a stderr banner and a macOS notification (suspected deadlock), samples xcodebuild and the hung test process, then fast-fails after a 15s grace — see `SLASHVIBE_TEST_STALL_SECONDS` (default 60) / `SLASHVIBE_TEST_STALL_KILL_GRACE`. Slow tests (>= 30s by default) are listed as a stderr warning after each phase — `SLASHVIBE_TEST_SLOW_TEST_SECONDS` (0=off). `--filter STR` is the dev-loop entry: run only suites whose test file path contains STR (comma-separated = any-of, overrides scope selection, always serial; phases with no match are skipped) — `--list` prints the addressable areas. |
| `testing/run_single_test.sh` | Run a single test | Run one test identifier with serial execution and a compact xcresult summary. Shares the Xcode IDE DerivedData by default; `--isolated` switches to the repo-local cache. Same per-test hang detection and slow-test warning as `run_tests.sh`. |
| `testing/test_summary.py` | Summarize test results | Compact per-suite pass/fail summary over an xcresult bundle; called by both test runners. Emits the slow-test warning (>= 30s default) on stderr. |

### hardware/

| Script | Action | Purpose |
|--------|------|---------|
| `hardware/qualify_screen_config_v4.sh` | V4 screen config qualification | Uses the product `CDCTransport` and settings coordinator to automatically verify CONFIG read, save, reconnect convergence and original-value restore on a V4 with the given three-part version; the script reads back to confirm the HIL parameters were injected, and the test strictly checks the device identity, version, partition and health before any settings write. Other CDC owners must be quit before running. |

### dev/

| Script | Action | Purpose |
|--------|------|---------|
| `dev/dev_log.sh` | View app logs | Stream the app's unified logging (`log stream`, subsystem `com.slashvibe.desktop`); optional category filters. |
| `dev/plugin_sdk.sh` | Plugin SDK tool | Put the official plugin SDK into a plugin directory, or install a plugin for the app. `vendor <plugin-dir>` copies the Node client library into `<plugin-dir>/node_modules/slashvibe`; `vendor-swift <plugin-dir>` copies `PluginLinkClient.swift` into the plugin directory; `sync <plugin-dir>` mirrors the directory to `~/.slashvibe/plugins/<directory name>/` — a copy, not a symlink, because the app scans real directories only, and only when it starts. Refuses to overwrite a different package, another plugin's folder, or a folder that is not a plugin. See [sdk/README.md](../sdk/README.md). | When developing or debugging plugins |
| `dev/debug-info-collector.sh` | Collect diagnostics bundle | Collect a sanitized diagnostics bundle to the Desktop (`slashvibe-diag-*.tar.gz`): app/CLI/Claude versions & processes, `~/.claude` metadata counts, Claude GUI store structure counts, SlashVibe state, and 48h of unified logs. Masks `$HOME` and UUIDs; counts and metadata only, never file contents. |
| `dev/reset_first_launch.sh` | Reset first-install state | Reset the app to a fresh-install state for first-launch testing: deletes the defaults domain (optional `--snapshot` export first, restore via `defaults import` for upgrade-path testing), Application Support dirs (incl. legacy `StartUpSpeechBar/`), `~/.slashvibe/plugin-configs/` and `~/.slashvibe/plugin-state.json` (host-managed plugin configs and enablement; the user-dropped `~/.slashvibe/plugins/` is preserved, and every installed plugin starts with the app after a reset), WebKit/caches/HTTPStorages, and marker-sanitizes SlashVibe hooks out of third-party configs; `--tcc` additionally resets permissions via `tccutil`. Refuses to run while the app is alive; `--dry-run` previews. Inventory: `docs/modules/SlashVibeApp/persistent-state.md`. |
| `dev/mock_auth_backend.py` | Mock sign-in backend | Local mock of the browser sign-in backend for an app built with `build_app.sh --env local`: auth origin `localhost:8890` (`/v1/auth/authorize`, `/v1/auth/token`, `/v1/auth/refresh`) and user origin `localhost:8888` (`/v1/user/me`), shapes per [browser-sign-in.md](../docs/modules/Auth/browser-sign-in.md). Python 3 standard library only; issues unsigned fake tokens. Authorize shows a mock sign-in page (Sign in / Decline, current mode and what happens next; `--auto-approve` skips it). `--mode state-tamper\|token-error\|no-redirect` exercises the app's failure surfaces; `--self-test` runs the contract checks on ephemeral ports (also an acceptance sample for the real backend). | When integration testing or accepting browser sign-in |
| `dev/install-git-hooks.sh` | Install git hooks | Point `core.hooksPath` at `dev/git-hooks`. |
| `dev/git-hooks/commit-msg` | Validate commit messages | Enforce conventional commit subjects. |
| `dev/p0_busy_benchmark.sh` | Device link busy benchmark | ADR 0009 busy-load benchmark: write pressure (CLI every 250 ms) + process saturation injection (lldb `concurrentPerform` burning cores), with phase markers for percentile slicing; the input percentile needs manual joystick work. For prerequisites and data format see [performance acceptance](../docs/modules/EmbeddedSystemIntegration/runtime/device-runtime-isolation-plan.md#performance-acceptance). |
| `demo/build_firmware_screen.sh` | Build the device screen firmware rendering library | Builds `libSlashVibeFirmwareScreen.dylib` (the device screen's LVGL firmware UI) from the [`SlashVibeTeam/SlashVibe_Screen`](https://github.com/SlashVibeTeam/SlashVibe_Screen) repo at a pinned revision; `build_app.sh --firmware-screen` embeds it for the simulated device window and the Settings › Device preview. First run needs network (LVGL/SDL, cmake/ninja via pip) and the firmware source (downloaded from the repository, cache under `.build/firmware-deps/`). To use a local clone instead of the download, fill `.build/firmware-deps/screen-<revision>/` from a local clone with `git archive <revision> \| tar -x -C <that directory>`; the extracted tree equals the tarball's. |
| `demo/firmware-screen/run_mirror_pipeline_test.sh` | Run the mirror pipeline regression | Builds the dylib (through `build_firmware_screen.sh` when the build tree is missing) plus `mirror_pipeline_test`, then runs it. The test encodes V6 snapshot transactions the way `USBSnapshotCodec` does (a full baseline, deltas, a corrupted payload), feeds them to the firmware receiver compiled into the dylib, and compares the mirror's workspace order, focus and detail page with a reference projection of the firmware task pool; joystick taps, holds and scrolling go through the same entry points. Run it after changing the pinned revision or anything under `demo/firmware-screen/` that builds into the dylib. |
| `demo/firmware-screen/run_voice_level_test.sh` | Run the voice level regression | Compiles `voice_level.c` standalone against a transcription of the firmware's mic level (`slashvibe_mic_control_audio_level()`) and checks the mirror's level equals it frame by frame, including the 100 ms staleness and the tick gating by voice phase. When `.build/firmware-screen/libSlashVibeFirmwareScreen.dylib` exists, it also checks that `nm_screen_voice_pcm`, `nm_screen_voice_level_tick` and `nm_screen_voice_pcm_reset` are exported. |

### ci/

| Script | Action | Purpose |
|--------|------|---------|
| `ci/setup_signing_keychain.sh` | CI import signing certificate | Create the ephemeral CI keychain and import the Developer ID signing assets (release workflow). |
| `ci/cleanup_signing_keychain.sh` | CI clean up keychain | Delete the ephemeral CI keychain after the release workflow finishes. |

### lib/

| Script | Action | Purpose |
|--------|------|---------|
| `lib/test-run-common.zsh` | Shared test-run library | Shared watchdog / host-watcher / diagnostics infrastructure sourced by both test runners. |
| `lib/signing.zsh` | CLI signing helper | Resolves the full keychain certificate name and generates xcodebuild's Manual override arguments (`CODESIGN_OVERRIDE_ARGS`), sourced by `build/build_app.sh` and `testing/run_tests.sh`. |

## Placement rules

- Put new automation **only** under `Scripts/`, in the matching category folder above.
- Do **not** create a root-level `script/` directory or drop ad-hoc `verify_*` probes into the repo.
- Temporary local probes stay untracked; if a script must ship, add it here **and** list it in this README and [README §Build from source](../README.md#build-from-source).

## Test-run output and artifacts

`testing/run_tests.sh` and `testing/run_single_test.sh` redirect raw `xcodebuild` output so routine
runs only print an xcresult summary, elapsed time, and when a hosted test process
was first observed during its phase (which includes any preceding build work).
This keeps terminal and harness context bounded without hiding failure evidence.

- Both scripts print one line at startup naming the live build log, then stay
  quiet until the phase ends. For agent harnesses: run them in the background
  and treat the exit notification as the completion signal — do not block on a
  foreground pipe to `tail`, the quiet build phase makes it look frozen. Read
  the printed live-log path for mid-run progress.
- Never run them concurrently: both use
  `.build/xcode-derived-data`, and a second `xcodebuild` fails with "build
  database is locked" (exit 65, zero tests run).
- Use `--verbose` to print the full raw build log.
- Use `--keep-artifacts` to retain the temporary result directory after a passing run.
- Failures, interruption, or the default 180-second per-phase timeout retain raw build logs,
  xcresult bundles when available, process snapshots, and an `xcodebuild` sample under
  `.build/test-runs/`.
- Set `SLASHVIBE_TEST_PHASE_TIMEOUT_SECONDS=0` to disable the timeout, or provide a
  different number of seconds for unusually slow local runs.
- Use `--build-only` followed by `--without-building` for repeated test iterations against
  unchanged products.
- `run_single_test.sh` routes identifiers prefixed with `SlashVibeLogicTests/` to the
  hostless scheme automatically; use `--logic` with `--build-only` to prebuild that scheme.
- Judge a run by the raw logs under `.build/test-runs/`: a pass has no ✘ in the raw
  output. The compact summary has missed failures before.

DEBUG preview of `dev.sh`: optionally set `SLASHVIBE_UI_PREVIEW=dashboard|dashboard-authorized|records|dictionary|settings|voice-capsule` or `SLASHVIBE_ONBOARDING_PREVIEW=0...12`. The preview is passed through LaunchServices environment variables and does not override account or tutorial defaults. `dashboard-authorized` only hides the home-page permission prompt to accept the authorization-complete state; it grants no system permission and does not change permission monitoring or the voice flow.

For Hook / device integration testing, use `./Scripts/dev.sh` without UI preview variables, and complete a real sign-in and onboarding. A UI preview only replaces the UI routing and does not activate runtimes gated shut by sign-in / onboarding; seeing the main UI does not mean the Hook or device link has started.


`render_onboarding_blender.py`: re-renders onboarding assets in the background in Blender 5.1+ from the corrected-material Onboarding_Master.blend. `Blender -b MASTER.blend --python Scripts/render_onboarding_blender.py -- --output DIR --stage all`; stage can be intro/actions/sample/lighting-check/action-sample, default 128 samples, Cycles Metal, AgX, 2560×1600, 25fps; the default `--look reference-soft-touch` benchmarks against the user's front operating-area video: it assigns a deep-black soft-touch shell, matte joystick cap, smoother inner groove, and plated keycaps / screen housing / grille per mesh and per slot wall; object-coordinate micro-texture stays stable during motion; independent low fill light illuminates only the black base, and the keycaps' independent reflection strips exclude the original wide-area front softbox; icons and continuous shots are kept; `--look original-softlight` keeps the first-version body material and only adjusts light intensity / area and adds base fill light; `lighting-check` renders 5 key angles. `--screen black-center` is the default screen treatment: the center is pure black with no lighting, with a narrow edge transitioning smoothly to glass; body lights exclude the screen, and the screen's independent soft light aims at the center. The screen base grille uses an independent forward grazing soft light to avoid the body softbox forming patches of specular highlights on the ribs; original-softlight keeps the original metal material, and reference-soft-touch configures plated reflection separately. `--screen original` keeps the original screen material; `--look studio --screen original` reproduces the first version; rejected material experiments are kept only as historical output projects and no longer have a script entry, corresponding to the 1280×800pt window. Outputs a PNG sequence, 12 sets of MP4/stills, camera/bounds layout.json (collectionFrames includes the projected center of frames 1-33 and the continuous compensation that returns to zero on the final frame) and a derived project; the input project is not overwritten. It must start from the original Onboarding_Master.blend; an already configured derived project is explicitly rejected to prevent material/lighting stacking. Re-runs skip existing PNGs, so a new output directory must be used when changing visual parameters. The seven actions share the camera/lighting of the split final frame; device key 1 corresponds to the right waveform, 2 to the middle Enter, 3 to the left cancel, and motion-mapping.json records the keycap and icon bindings; the keycap and icon of one group run a 0.8mm travel and 1.8% scale; the still first and last frames reuse the same neutral frame. Camera position, rotation, focal length and centering correction share easing and are baked frame by frame; camera-continuity.json is written before rendering to check per-frame center displacement, acceleration and width change, preventing hard camera cuts. Candidate assets must pass full rendering, decoding, seam and action-semantics checks before backing up and replacing resources, then be compiled and accepted with native in-App playback; a matching resource SHA alone cannot be treated as visual acceptance complete.

Both single-test and full-test runs support `SLASHVIBE_TEST_CODESIGN_IDENTITY=-`, which only overrides the signing for this development test run and does not change the project's production signing settings. A build failure keeps the original exit code and is not misreported as an unmatched test identity.


`render_onboarding_blender.py --look fine-plated-reflection --stage sample`: a material sample mode pending user confirmation. Metal surfaces vary only slightly in roughness, keys 0.38-0.42 and other plating 0.21-0.24, with no bump/displacement or real grain; the key 80×60cm light surface is centered and covered, with an independent oblique reflection source; black soft-touch plastic follows the current reference. Until the user explicitly confirms the sample, no all/intro/actions or installation is run for this look. The four-direction animation now uses 1mm translation (indicative travel), keeping zero rotation and zero Z offset.

`dev.sh --hot`: a Debug-only SwiftUI hot-reload entry; after the first build, UI body code can be saved and the running page checked directly, and permissions are not reset by default. For scope and limits see [hot-reload notes](../docs/modules/SlashVibeApp/debug-ui-hot-reload.md).


`import_onboarding_motion.py`: imports the forward whole-device / split JPEG frames and 7 control-area actions provided by the user (NumPy, Pillow, ffmpeg). Pass explicitly `--controls DIR --front DIR --analysis measured.json --output NEW_DIR`; analysis is the per-frame image-measured bounds/capShift, not device input. Output is staged in app/, and the original files are read-only; it keeps 2560×1600 and 25fps, trims source frames 76/77 of number 1, maps 1 right, 2 left, 3 down, 4 up, 5 record, 6 confirm, 7 cancel, and generates the corresponding highlights and micro-motion key masks. Check the staged assets, shared endpoints and per-frame data before replacing Resources/OnboardingMotion; it does not install or reopen the App.

`prepare_agent_transfer.py`: prepares the confirmed "three terminals go into the device screen" HTML Demo as a deterministic video-recording page. Use `python3 Scripts/prepare_agent_transfer.py --source DEMO_DIR --cards CURRENT_BOARD_JSON --localizations Sources/SlashVibeApp/Resources/Localization/AppOnboarding.xcstrings --poster DEMO_DIR/assets/device.jpg --output NEW_DIR`; it keeps the original AE motion sampling, the relative proportions of device and terminals, the perspective screen position and the enter/collapse rhythm; the poster uses the Demo's original device still, with the foreground occluding along that still's outline to avoid a rectangular black background. Terminals keep the original title bar and #252323 base color, without overlaying a surface bitmap that contains old text. Practice-session copy is synced from the existing localization table (session A is READY, session B is WORKING), and recording ends as soon as the last line finishes entering, dropping the trailing idle wait. Outputs externally linked local assets, HTML and provenance (including frameCount/duration); it does not overwrite input/old output and does not install the App automatically. After recording, only the standalone MP4/JPEG is added to the App resources; Base64 assets or the web runtime must not be compiled into the App. Requires Pillow.
