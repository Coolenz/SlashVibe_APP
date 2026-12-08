# Pitfalls

This directory records failure modes that can still recur under the current architecture, along with diagnostic clues and avoidance rules. Criteria, required sections, and length budgets are in [Documentation rules](../governance.md#kinds-of-document).

## Reading order

1. Find your area below and read **Clues** first when diagnosing an issue.
2. Before changing signing, permissions, audio capture, suspend/resume gates, or build targets, read **Rules** in the matching entry.
3. Before writing async tests that spawn child processes, read [Process.waitUntilExit() can hang forever under Swift concurrency](swift-concurrency-wait-until-exit-hang.md).
4. Before writing a test that connects to a socket the product listens on, read [A socket's file exists before the socket listens](socket-file-before-listen.md).
5. Before writing a script or a test that finds processes on the machine, read [A process matched by command shape belongs to every run on the machine](process-matched-by-shape.md).
6. Before resolving the conflicts of a rebase onto a `main` that restructured the same files, read [A conflict resolved by taking one side's file drops the other side's lines](conflict-resolved-by-one-side-drops-lines.md).

## Build, signing, and permissions

| Pitfall | When to read |
|---|---|
| [Xcode 27 cold build fails on tool targets with undeclared import dependencies](xcode27-undeclared-import-dependency-cold-build.md) | Clean CLI build fails on a tool target with `-Swift.h not found` / `could not build module` while warm builds and tests pass |
| [Team signing, launch method, and macOS permissions](local-signing-and-permissions.md) | Granted TCC permissions do not apply, launching the bare executable hangs on audio device binding, or `--local-signing` crashes on dyld |
| [Hardened runtime missing audio-input entitlement silently denies microphone](hardened-runtime-mic-entitlement.md) | Microphone prompt never appears, `TCC.db` has no entry, and `tccutil reset` has no effect |

## Integrating branches

| Pitfall | When to read |
|---|---|
| [A conflict resolved by taking one side's file drops the other side's lines](conflict-resolved-by-one-side-drops-lines.md) | After a rebase onto a `main` that restructured the same files: every suite passes and the end-to-end run fails at a step that passed before |

## macOS runtime, audio, and concurrency

| Pitfall | When to read |
|---|---|
| [macOS audio capture and playback: device binding, configuration changes, and upload timing](mac-audio-capture.md) | Empty dictation on 48/44.1 kHz, main-actor upload lag, `AVAudioEngine` self-stop after device rebind, or capture switching to default input on plug/unplug |
| [Silent failure after suspend/resume gate recovery](suspend-resume-silent-death.md) | Monitoring or device links go silently dead after the gate suspends and resumes the runtime (`AsyncStream` cancel or terminal `shutdown()` masked by silent guard) |
| [An actor discovers one session twice when two streams deliver it during a suspension](actor-double-discovery-across-await.md) | Duplicate claims, anchors or tails for one session; an actor reads state, awaits, then writes; two list sources feed one ingress |
| [A process matched by command shape belongs to every run on the machine](process-matched-by-shape.md) | A script or a test that finds its process by command shape picks up another session's run: `Tests/ScriptTests` fails only while another test run is on the machine, a hang is not reported, or a phase's host marker names another run's host |
| [A socket's file exists before the socket listens, and a refused relay exits 0](socket-file-before-listen.md) | A test starts a client once the socket file exists; the first frame after a start or a resume is missing, and the relay exited 0 |
| [Process.waitUntilExit() can hang forever under Swift concurrency](swift-concurrency-wait-until-exit-hang.md) | Full test suite stalls at 0% CPU on a child-process test while single runs pass; `await` between `run()` and `waitUntilExit()` |
| [A task-group timeout hangs when a child awaits an unstructured task](task-group-timeout-hangs-on-unstructured-task.md) | A test helper that races an event against a timeout never returns when no event comes; a group child awaits `someTask.value` |
| [Foundation Data traps when emptied with removeFirst on shared storage then cleared in place](data-remove-first-empty-shared-storage-trap.md) | Process exits with `SIGTRAP` (133) inside `__DataStorage.ensureUniqueBufferReference` on macOS 26 even when macOS 27 tests pass |
| [proc_pid_rusage CPU time fields are mach absolute ticks, undocumented in headers](proc-pid-rusage-mach-tick-units.md) | Process CPU values under-report ~41.7× on Apple Silicon with no error; convert via `mach_timebase_info` |

## SwiftUI and localization

| Pitfall | When to read |
|---|---|
| [Runtime language switching with String Catalogs: String(localized:locale:) ignores locale for lookup](string-catalog-locale-lookup.md) | In-app language switch leaves strings in system language, or `CFBundleLocalizations` fails to constrain runtime lookup |
| [SwiftUI Canvas single-fill multi-subpath tile artifact on wide canvases](swiftui-canvas-fill-subpath-tile-artifact.md) | Waveform or multi-bar `Canvas` widens/blurs starting near `x ≈ 512 px`; offscreen `ImageRenderer` control and 64-subpath batching |
| [Content wider than a fixed SwiftUI frame overflows symmetrically and shifts alignment](swiftui-frame-overflow-shifts-layout.md) | Popover header shifts left only in longer UI languages (English) or narrow windows expand past edges |

## Device and simulator

| Pitfall | When to read |
|---|---|
| [Simulated device window: the built-in screen stays blank after switching back from a plugin](simulator-builtin-screen-blank-after-source-switch.md) | After key 4 returns the simulated device window from a plugin to the built-in source, the built-in screen stays black while the board is at rest; before adding a consumer of `nm_screen_frame` |

## Diagnostics and external apps

| Pitfall | When to read |
|---|---|
| [macOS unified logging: zsh log builtin shadowing, level persistence, and Logger.warning mapping](unified-log-cli-quirks.md) | `log` in zsh fails with `too many arguments`, `log show` misses debug/info logs, or `Logger.warning` logs as error (`E`) |
| [Claude Desktop userData directory forks by subscription form](claude-desktop-userdata-fork.md) | Official or custom-3p Claude Desktop GUI sessions vanish silently (`Claude` vs `Claude-3p` candidate roots) |
