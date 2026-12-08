# Scripts

Official repo automation. Keep this directory small and documented. Pass `--help` or read a script's header comments for full flags and environment variables.

## Layout

| Folder | Scope |
|--------|-------|
| `build/` | Build, signing, DMG, plugin packaging, and notarized release chain |
| `checks/` | Pre-test quality gates and reports invoked by `testing/run_tests.sh` |
| `testing/` | Test runners, suite selection, hang watchdog, and xcresult summaries |
| `firmware-screen/` | Device screen LVGL rendering library build and mirror/voice regressions |
| `hardware/` | Hardware-in-the-loop qualification tools |
| `dev/` | Everyday development helpers (logs, SDK vendoring, fresh-install reset, git hooks) |
| `ci/` | GitHub Actions signing keychain helpers (CI runner only) |
| `lib/` | Shared shell libraries sourced by other scripts, not run standalone |

## Index

### Root-level tools

| Script | Purpose |
|--------|---------|
| `dev.sh` | Debug build → signature check → install to `/Applications/SlashVibe.app` (moving old installs to Trash) → launch; keeps TCC/data by default (`SLASHVIBE_RESET_TCC=1`, `SLASHVIBE_RERUN_ONBOARDING=1`). `--hot` enables InjectionIII ([debug-ui-hot-reload.md](../docs/modules/App/debug-ui-hot-reload.md)). |
| `capture_hot_ui_commands.py` | Internal helper for `dev.sh --hot`: captures Swift frontend compile commands from a Debug build for InjectionIII. |
| `test_app_signing.zsh` | Signing regression check: rejects local certs for distribution Release, verifies timestamp policy and library validation. |
| `render_onboarding_blender.py` | Headless Blender 5.1+ renderer for `Onboarding_Master.blend`. Rejects already-derived `.blend` files and skips existing PNGs (use a new `--output` dir when changing visual parameters). |
| `import_onboarding_motion.py` | Imports source JPEG sequences into staged 2560×1600@25fps onboarding assets (requires Pillow, NumPy, ffmpeg; originals stay read-only). |
| `prepare_agent_transfer.py` | Prepares the three-terminal HTML demo for deterministic video capture (requires Pillow). Ship only the recorded MP4/JPEG, never Base64 assets or the web runtime. |

### `build/`

| Script | Purpose |
|--------|---------|
| `build/build_app.sh` | Builds and signs `dist/SlashVibe.app` (`dev`/`qas`, `--env`, `--config`, `--local-signing`, `--firmware-screen`, `--oss`, `SIGNING_IDENTITY`, `SLASHVIBE_VERSION`). `--local-signing` adds a library-validation exception and is never for notarized releases; omitting `--firmware-screen` omits `libSlashVibeFirmwareScreen.dylib` (Settings hides preview, simulated device shows "Preview unavailable"). |
| `build/build_dmg.sh` | Release build + DMG installer under `release/` (`--skip-build`, `--layout template` for headless CI, `--export-template`). First Finder-layout run needs one-time Finder automation permission. |
| `build/package_plugin.sh` | Packages a plugin directory into `dist/plugins/<id>-<version>.zip` (strips xattrs via `ditto`) for **Plugins › Import Plugin**. |
| `build/publish.sh` / `build/publish.py` | Two-phase QAS notarized release (`build`, `submit`, `finish` to resume after timeout, `restore` for CI). |
| `build/dmg/dmg_background.swift` | CoreGraphics renderer for the 720×476@2x DMG installer background. |

### `checks/`

| Script | Purpose |
|--------|---------|
| `checks/check-layer-boundaries.sh` | Enforces module import boundaries, `SlashVibeApplication` link guard, test-side `SlashVibeDeviceRuntimeCore` isolation, and `UserDefaults` hygiene ([AppPreferenceKeys.swift](../Sources/SlashVibeApp/Stores/AppPreferenceKeys.swift)). Runs in `run_tests.sh`. |
| `checks/check_localization.sh` / `check_localization.py` / `check_hardcoded_strings.py` | Checks `.xcstrings` key coverage, staleness, placeholder parity, and hardcoded UI strings under `Sources/SlashVibeApp`. Runs in `run_tests.sh`. |
| `checks/check_design_tokens.sh` | Blocks hardcoded font sizes in `Sources/SlashVibeApp/Features` (Onboarding and `PluginDeviceScreen` exempt). Runs in `run_tests.sh`. |
| `checks/check_file_length.sh` / `check_file_length.py` | Enforces ≤400 effective lines per file under `Sources/` (`// file-length-exempt:` or shrink-only legacy inventory). Runs in `run_tests.sh`. |
| `checks/check_agent_onboarding.sh` | Enforces the agent onboarding criterion: no `product ==` / `provider ==` comparison under `Sources/SlashVibeApplication/AgentMonitoring` outside `Writeback/` ([data-plane.md](../docs/modules/AgentMonitoring/design/data-plane.md#onboarding-criterion)). Enforces the channel verdict rule: `.silent` under `Sources/SlashVibeInfrastructure/AgentMonitoring` comes only from `AgentRead.channelResult` ([mechanisms.md](../docs/modules/AgentMonitoring/design/mechanisms.md#liveness-evidence-source-protocol)). Runs in `run_tests.sh`. |
| `checks/check_test_budget.sh` / `check_test_budget.py` | Prints `@Test` counts per domain, split by layer, next to reference ceilings on the totals (report-only in `run_tests.sh`; no layer has a hard quota). |
| `checks/check_test_placement.sh` / `check_test_placement.py` | Lists flat (unit-layer) test files that use what only the integration layer may use: a socket, a child process, OS event delivery, an assertion right after a fixed sleep ([Layered testing](../docs/architecture/testing.md#placing-a-test)). `--list` names each file. `run_tests.sh` runs it before the suites: a finding in a folder held to the rule fails the run — Agent Monitor's two folders and the Device folders are (`ENFORCED` in the script), every other folder is listed only, and another folder is added once its report is clean. `--report` lists everything and fails nothing of that. It also lists test files that poll on their own — a `while`, `repeat` or count-bounded `for` loop with a sleep in its body — instead of waiting through `eventuallyHolds`; a loop that is not a wait on a condition carries `// wait-exempt: <what it is>` right above it ([Writing a test](../docs/architecture/testing.md#writing-a-test)). The wait rule holds for Agent Monitor's two folders, the Device folders and `Tests/SlashVibeTests/Support/` (`WAIT_ENFORCED`), and every other folder is listed only. One rule always fails: a file under `Tests/SlashVibeTests/Support/` that imports `SlashVibeApp`, which the hostless target does not link. |
| `checks/check_docs.sh` / `check_docs.py` | Checks `docs/` against [docs/governance.md](../docs/governance.md) (budgets, skeleton headings, flat structure, links/anchors). Report-only in `run_tests.sh` until clean. |

### `testing/`

| Script | Purpose |
|--------|---------|
| `testing/run_tests.sh` | Runs all pre-checks then scoped suites (`software` / `device` / `all`), or `--filter STR` for dev loops (`--layer unit|integration`, `--list`, `--shards N`, `--isolated`, `--build-only`, `--without-building`). Hands the firmware rendering library to the hosted tests when it is built; `--layer integration` stops before running without it. |
| `testing/run_single_test.sh` | Runs a single test identifier serially (auto-routes `SlashVibeLogicTests/` to the hostless scheme; `--build-only --logic` prebuilds it). Hands the firmware rendering library to the hosted test when it is built. |
| `testing/suite_selection.py` | Internal helper for `run_tests.sh`: enumerates `@Suite` declarations by type name — `xcodebuild` matches a suite by its type name — and rejects a suite name inside another one, which would make xcodebuild run both; plans scopes, layers, filters and shards; a shard's share is taken over whole files, the largest first. A file under an `Integration/` folder is the integration layer; every other test file is the unit layer. |
| `testing/phase_monitor.py` | Internal helper for `lib/test-run-common.zsh`: detects startup and per-test hangs, captures samples, and writes `stall-report.txt`. It judges a run by what its xcodebuild started and by the path of its build products, so other test runs on the machine count for nothing. |
| `testing/e2e/run_e2e.py` | End-to-end run of Agent Monitor's tracer bullet: the packaged Debug app and the real `claude` CLI in a sandbox home, the model replaced by the mock service, keys sent through the app's debug input channel, assertions on the mock's request record, the app's log and the agent's transcript ([Agent Monitor end-to-end testing](../docs/modules/AgentMonitoring/end-to-end-testing.md)). On demand and by harness: `--harnesses claude-cli,...` names them (default: every harness with a scenario); the plan — what runs, what does not and why — is printed before anything starts, and `--list` prints it alone. The run closes with its verdict: `PASS`, `FAIL`, or `INCOMPLETE` when an asked-for harness could not run. |
| `testing/e2e/mock_anthropic.py` | Mock of the Anthropic Messages API on 127.0.0.1 for that run: one scripted scenario (a choice question through `AskUserQuestion`, then the turn ends), and a record of every request the agent sent. Runs standalone for a manual look. |
| `testing/test_summary.py` | Internal helper for both test runners: emits compact per-suite summaries and slow-test warnings (`>= 30s`); counts, failed and skipped tests come from the raw log — a skipped test is listed with its reason and is not counted as passed — and the xcresult bundle adds the wall clock and warning count. |

### `firmware-screen/`

| Script | Purpose |
|--------|---------|
| `firmware-screen/build_firmware_screen.sh` | Builds `libSlashVibeFirmwareScreen.dylib` from the pinned [`SlashVibe_Screen`](https://github.com/SlashVibeTeam/SlashVibe_Screen) revision. First run needs network (LVGL/SDL + cmake/ninja venv); to use a local clone, extract it into `.build/firmware-deps/screen-<revision>/`. |
| `firmware-screen/run_mirror_pipeline_test.sh` | Builds the dylib if needed and runs V6 snapshot/mirror regression tests; run after bumping the pinned revision or changing `firmware-screen/`. |
| `firmware-screen/run_voice_level_test.sh` | Runs standalone mic-level parity regression and verifies exported dylib voice symbols when built. |

### `hardware/`

| Script | Purpose |
|--------|---------|
| `hardware/qualify_screen_config_v4.sh` | HIL qualification for V4 screen CONFIG read, save, reconnect convergence, and restore. Quit all other CDC owners before running. |

### `dev/`

| Script | Purpose |
|--------|---------|
| `dev/dev_log.sh` | Streams app unified logs (`com.slashvibe.desktop`) with optional category filters. |
| `dev/plugin_sdk.sh` | Vendors Node/Swift SDK into a plugin directory or syncs a plugin to `~/.slashvibe/plugins/` (real directory copy, never a symlink — the app scans real directories only at startup; see [sdk/README.md](../sdk/README.md)). |
| `dev/debug-info-collector.sh` | Collects a sanitized diagnostics bundle (`$HOME` and UUIDs masked, metadata only) to Desktop. |
| `dev/reset_first_launch.sh` | Resets app state for fresh-install testing (`--snapshot`, `--tcc`, `--dry-run`; preserves `~/.slashvibe/plugins/`, refuses to run while the app is alive; inventory in [persistent-state.md](../docs/modules/App/persistent-state.md)). |
| `dev/mock_auth_backend.py` | Local mock auth/user backend for `--env local` (`--auto-approve`, `--mode`, `--self-test`; see [browser-sign-in.md](../docs/modules/Auth/browser-sign-in.md)). |
| `dev/install-git-hooks.sh` / `dev/git-hooks/commit-msg` | Points `core.hooksPath` at `dev/git-hooks` to enforce Conventional Commits. |
| `dev/p0_busy_benchmark.sh` | ADR 0009 device-link busy benchmark; input percentile requires manual joystick input ([performance acceptance](../docs/modules/Device/runtime/device-runtime-performance.md#performance-acceptance)). |

### `ci/` & `lib/`

| Script | Purpose |
|--------|---------|
| `ci/setup_signing_keychain.sh` / `ci/cleanup_signing_keychain.sh` | Creates and tears down the ephemeral Developer ID keychain in the release workflow. |
| `lib/test-run-common.zsh` | Shared watchdog, stall monitor, and artifact diagnostics sourced by both test runners. |
| `lib/signing.zsh` | Resolves keychain signing identities and builds manual `xcodebuild` signing overrides (`build_app.sh`, `run_tests.sh`). |

## Placement rules

- Put repo automation **only** under `Scripts/`, in the matching category folder above.
- Do not create a top-level `script/` directory or commit ad-hoc `verify_*` probes.
- Register every shipped script in this README.

## Gotchas

- **Default test scope skips Device suites**: `run_tests.sh` defaults to `software`, which skips `Tests/SlashVibeLogicTests/Device/` and `Tests/SlashVibeTests/Device/`. Run `device` or `all` before landing `SlashVibeDevice*` changes.
- **The integration layer runs serially**: its suites bind sockets, own temporary directories and, in the hosted target, one in-process firmware renderer. `--layer integration` runs the test files under `Integration/` folders in one unsharded pass, like `--filter`, and a sharded run keeps them out of the shards: the hostless ones are one serial phase before the unit shards, the hosted ones run in the hosted phase, which is serial anyway.
- **The firmware rendering library reaches the tests by path**: the test host does not carry `libSlashVibeFirmwareScreen.dylib`. When `.build/firmware-screen/` has it, both runners hand its path to the hosted tests as `SLASHVIBE_FIRMWARE_SCREEN_LIBRARY` and the scenarios that drive the simulated device's screen run; without it those scenarios are skipped with a reason, and `--layer integration` stops before running and names the build script.
- **Never run test scripts concurrently**: `run_tests.sh` and `run_single_test.sh` share DerivedData (Xcode default, or `.build/xcode-derived-data` with `--isolated`); a concurrent `xcodebuild` fails with a locked build database (exit 65, zero tests run).
- **Quiet build output & timeouts**: both test runners print the live log path once and stay quiet until each phase finishes — do not pipe them to `tail` in the foreground (run in background and read the printed live log for progress). Per-phase timeout defaults to 600s (`SLASHVIBE_TEST_PHASE_TIMEOUT_SECONDS=0` disables; raise to e.g. 1200 for `all` on a laptop). Failures and stalls retain raw logs, xcresult, and process samples under `.build/test-runs/` (`--keep-artifacts` retains them on pass).
- **Results come from the raw log**: the xcresult bundle has dropped Swift Testing failure events on some machines (xcodebuild then exits 0), so `test_summary.py` reads counts and failed identifiers from the raw log and uses the bundle only for the wall clock and warning count. The raw logs under `.build/test-runs/` remain the record to quote from; `--verbose` prints them.
- **Test signing is automatic**: both test runners sign the test run themselves — a project that names no development team (a clean checkout) is signed ad-hoc so the app-hosted tests build, and a project that names a team keeps its own settings. The choice is printed at startup as `test signing: …`; only the command line is overridden, and project signing settings are untouched.
- **The end-to-end run is one at a time**: `run_e2e.py` launches the real app, shows the simulated device window — other windows may cover it — and keeps the app's preferences on a domain of a fixed name — two runs at once would share it. It takes no keyboard focus and opens no home window — the simulated device window is all it shows — and it leaves the user's preferences, agent configuration and sessions untouched.
- **UI preview env vars are UI-only**: `dev.sh` accepts `SLASHVIBE_UI_PREVIEW` (`dashboard|dashboard-authorized|records|dictionary|settings|voice-capsule`) and `SLASHVIBE_ONBOARDING_PREVIEW` (`0...12`), which only swap UI routing and do **not** start Hook or device runtimes. For Hook or device integration testing, run `./Scripts/dev.sh` without preview variables and complete sign-in and onboarding.
