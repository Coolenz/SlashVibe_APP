# Plugin Process Lifecycle

How the host manages the processes of third-party plugins: when to launch, when to stop, and what to do after a crash. It is one of the three contracts of the plugin subsystem; the other two are [plugin-link-v1](plugin-link-v1.md) (messages between the host and the plugin) and [plugin-package-v1](plugin-package-v1.md) (disk layout, install and uninstall). For implementation status see "Implementation Status" in the [SDK architecture plan](third-party-sdk-architecture.md).

The model in one sentence: each plugin has one **enabled state** and one **process fact**. An enabled plugin runs resident, and when its process dies it restarts with backoff (stopping in `launchFailed` once the consecutive crash limit is reached); a disabled plugin has no process; stopping completes when the process exits. It takes the state core of systemd (`active` / `inactive`, `auto-restart`, `stop-sigterm` to `stop-sigkill`) and the enablement model of VS Code extensions; policy configuration, job queues, and control groups are left out.

## Source of Truth and Boundaries

Each plugin has one record, with two kinds of content:

| What is recorded | Values | Who rewrites it |
|---|---|---|
| Process fact | No process, launching, alive, stop requested | Events reported by process hosting and the plugin connection |
| Retry bookkeeping | Retry count, backoff timer | The transition function |

- The enabled state is not in this record: there is only one copy in memory, owned by the host-side assets and configuration, rewritten by user commands, and enabled by default for a new install. It is retained across host restarts; for storage see "Enabled State" in [plugin-package-v1](plugin-package-v1.md). It is the desired state: enabled means the plugin should be running while the host runs, and disabled means the process is stopped and is not launched at the next host start either.
- Process management is a leaf module that depends only on two ports, process hosting and engine resolution; the enabled state, stop requests, and connection events are passed in by orchestration (see "Cross-module Fields"). Process management reads the enabled state at every transition and every publish, and keeps no copy.
- There are no calls between process management and the device services (screen output, microphone). When a process exits and its connection drops, each device service releases on its own.

### Plugin-side Interface

Half of process management lives in the plugin: the host launches and ends the process, and the plugin reports readiness, responds to stop, and answers heartbeats. The messages are defined in "Lifecycle Messages" of [plugin-link-v1](plugin-link-v1.md). The client library handles these messages, and the plugin author implements two functions:

| Function | When called | What to do |
|---|---|---|
| `activate()` | After the handshake completes | Initialize; returning means ready |
| `deactivate()` | After `shutdown` is received | Reclaim child processes, files, and network resources it launched itself; after it returns the client library exits the process |

The interface is mandatory: readiness is a precondition for business messages, a heartbeat timeout is handled as unresponsive, and a process that has not exited after `shutdown` within the timeout is ended by the host. The host only guarantees that the directly launched process goes away; child processes the plugin launched itself are reclaimed by `deactivate`.

> [!NOTE]
> **Why `deactivate` is not optional as in VS Code**: a VS Code extension and the extension host live in the same process, so when `deactivate` is omitted the host's exit releases the resources. A SlashVibe plugin brings its own runtime and is a separate process, with child processes and files held by the plugin itself; a plugin that does not clean up is still ended, at the cost of leaving orphan processes or incomplete files.

### Phases

The phase the UI sees is derived from the enabled state, the process fact, and the connection state:

| Enabled state | Process fact | Connection | Phase |
|---|---|---|---|
| Disabled | Any | — | Disabled `disabled` |
| Enabled | Launching, stop requested | — | Launching `launching` |
| Enabled | Alive | Not connected | Waiting for connection `waitingForConnection` |
| Enabled | Alive | Connected, not ready | Initializing `initializing` |
| Enabled | Alive | Ready | Running `running` |
| Enabled | No process, backoff timer running | — | Restarting `restarting(nextDelaySeconds:)` |

A launch failure or an engine that is not ready lands in "Launch failed" `launchFailed`, and when the engine is not ready it carries `engineIssue` as well. Neither failure changes the enabled state: it is retried at the next host start or when the user clicks "Restart Plugin".

> [!NOTE]
> **Why there is no "Stopping" phase**: stopping usually completes within a few tens of milliseconds, so a separate phase would only flash by. When a plugin drags on for a few seconds before exiting, the UI shows the result before the exit: "Disabled" after disabling, "Launching" after restarting; this is an accepted cost.

### Invariants

- **Single flight**: each plugin has at most one process at a time, and the next process is launched only after the previous one is confirmed exited.
- **Enabled consistency**: an enabled plugin always has a process alive, a launch in progress, or one launch queued; a disabled plugin has no live plugin process. The exception is the span while a removal is in progress: the process is already stopped, and it is released once orchestration has settled.
- **No lost exits**: each launched process reports exactly one exit event, and the event carries `pid`.
- **Stop on persistent failure**: for failures where retrying is pointless, such as a missing entry point or an engine that is not ready, retries stop for the rest of this host run after the failure is reported to the user.

## Transition Table

All state changes go through a single transition function: an event comes in, it changes the enabled state or the process fact, works out what to do, and publishes one snapshot.

| Event | Handling |
|---|---|
| Host start | After the scan and the connection server are ready, launch every enabled plugin |
| User enables | Set the enabled state to enabled and persist it, and reset the retry count to zero. If there is no process and no launch queued, launch immediately; if the process is alive, do nothing |
| User disables | Set the enabled state to disabled and persist it, and invalidate any queued launch. If the process is alive, request stop and start the timer; if launching, wait for it to be born and then request stop immediately; if stop was already requested or there is no process, do nothing |
| User restarts | Reset the retry count to zero, invalidate any queued launch, and leave the enabled state unchanged. If the process is alive or stop was requested, stop first and launch immediately after it exits; otherwise launch immediately |
| Process born | If enabled, record it as alive; if disabled, send SIGTERM immediately and start the timer |
| Plugin ready | Record it as ready and reset the retry count to zero |
| Heartbeat timeout | Send SIGKILL to end the process, and handle it as a self-inflicted death once the exit event arrives |
| Launch failure, engine not ready | Record the failure reason and land in "Launch failed" |
| Process exit | If stop was requested: launch immediately if enabled, switch to no process if disabled. If it was not requested (the process died by itself): add one to the retry count and launch after backoff |
| Stop timeout | Escalate per "Stop Semantics" |
| Backoff due | If still enabled and there is no process, launch |
| Removal (uninstall, replace) | The same stop path as user-disable, but the enabled state is not changed and no automatic launch follows the exit; the directory is deleted or swapped and the token revoked only after the exit. A plugin that is still enabled after a successful replacement or a rollback is released by orchestration and launched immediately |

- Enable and disable only change the enabled state; whether a dead process restarts or winds down is decided by the enabled state at that time, so the exit event needs no mark.
- After enable and disable are persisted, orchestration calls the same convergence entry: process management reads the current enabled state, handling enabled per the "User enables" row and disabled per the "User disables" row.
- A process that dies by itself is always enabled: stopping always first leaves the fact "stop requested", and only then can a process exit carrying it.
- The crash backoff ladder is `[0.5, 1, 2, 4, 8, 10]` seconds (`restartBackoffSeconds`), capped at `crashLimit` consecutive crashes without reaching ready (default `5` in production, landing in `launchFailed` with `.crashLoop(crashes:)`). The retry count is reset to zero after the plugin is ready — a successful connection does not count, so a plugin that repeatedly exits while stuck in initialization does not restart indefinitely.
- Readiness is bounded by `readyTimeoutSeconds` (default `15` seconds in production): if a born process does not send `ready` within the window, the host stops the process and lands it in `launchFailed` with `.notReady(timeoutSeconds:)`.
- If the process exits before `launch` returns, the exit event is buffered first, reconciled by `pid`, and then handled as "Process exit" right after.

## Stop Semantics

- Stopping is a request, and completion is determined by the process exit event. Disable, restart, uninstall, same-id replacement, and host exit all take the same stop path.
- Stopping tries three means in order. When the connection is alive, `shutdown` is sent first, giving the plugin a chance to clean up and exit on its own; if it has not exited within `shutdownGraceSeconds` (default 2 seconds), or the connection was already gone when stopping began, SIGTERM is sent; if it has not exited within `stopTimeoutSeconds` (default 5 seconds) from the start of the stop, SIGKILL is sent. The two durations sit alongside `restartBackoffSeconds`, all in `Configuration`.
- After `shutdown` is sent, the host discards that plugin's business messages.
- Timing belongs to process management, sending signals belongs to process hosting, and sending `shutdown` belongs to orchestration (see "Cross-module Fields").
- A process stays in process hosting's table until it exits, so it can be found when the host exits and stops everything.
- Host exit takes the same path for all plugins, and the upper bound on waiting is the durations above. The plugin subsystem shuts down before the device runtime, so the release of screen output can reach the device.

> [!NOTE]
> **Why `shutdown` still escalates to signals**: `shutdown` gives compliant plugins a chance to clean up, and compliance is guaranteed by the outcome — a process that does not handle `shutdown`, is stuck in `deactivate`, or has a hung event loop can only be ended by signals. Reconnecting after a disconnect is a normal path within the protocol, and a plugin does not exit on its own because its connection dropped.

> [!NOTE]
> **The exit callback must be installed before `run()`**: a process may exit before the next statement after `run()` returns, and a callback installed afterwards is not called retroactively, so the exit evidence is lost. `spawnHelper` of `DeviceRuntimeHelperSupervisor` is already implemented this way.

## Removal and Upgrade

- Uninstall and same-id replacement both stop first and wait for the exit before touching the disk.
- A plugin that was enabled before replacement launches the new version immediately after a successful replacement; if the replacement fails and the old directory is rolled back, the old version is launched immediately. In both cases the retry count is reset to zero.
- Uninstalling also removes the plugin's enabled-state record: reinstalling the same id is treated as a new install, enabled by default.
- After removal the token is revoked and the plugin's connection drops with it; the screen-output and microphone subscriptions are released by their respective device services.

## Exceptions and Fallbacks

- A launch failure (missing entry point, permission problem) is a persistent fault: the phase lands in "Launch failed", no automatic retry happens within this host run, and the user can click "Restart Plugin"; the failure reason goes only to the host diagnostic log. To read it: `./Scripts/dev/dev_log.sh devicePlugin`, line `plugin.launch failed id=… error=…`. A launch failure happens outside the process, so the plugin's Output does not contain this record.
- Engine not ready: the phase lands in "Launch failed" and carries `engineIssue`; once the environment is fixed, clicking "Restart Plugin" again recovers it.
- Stop timeout: escalate per "Stop Semantics".
- Heartbeat timeout: end the process, add one to the retry count, and restart after backoff.
- Enabled state cannot be read: no plugin is launched automatically during this host run, and the plugins page reports an error ("Enabled State" in [plugin-package-v1](plugin-package-v1.md)).
- A late exit event: discard it if `pid` is not the current process.
- Connection server fails to start: for this host run all plugins show "Launch failed", and enable and restart requests are rejected with an error logged.

## Cross-module Fields

What launching and stopping need is passed from orchestration into process management:

| Field | Type | Source |
|---|---|---|
| Plugin | `DiscoveredDevicePlugin`: manifest and install directory | Assets and configuration |
| Access point | `PluginLinkAccessPoint`: `webSocketURL`, `token`, `configFileURL`, `language`, `dataDirectory` | Address and token are issued by the plugin connection; the config path, language, and data directory are provided by assets and configuration / host shell |
| Enabled state | Synchronous read entry: takes the plugin id and returns whether it is enabled | Assets and configuration hold the only copy; process management fetches it on the spot during transitions, phase derivation, and launch |
| Stop request | `(String) async -> Bool`: sends `shutdown` through the plugin connection and returns whether it was delivered | Assembled by orchestration from the plugin connection port |
| Connection event | Connected, ready, disconnected, heartbeat timeout, each carrying the plugin id | Orchestration forwards the events of the plugin connection |

Process management publishes to orchestration each plugin's phase, the consecutive restart count (`restartAttempt`, reset to zero after readiness or a manual restart), `engineIssue`, and `launchFailure` (`DevicePluginLaunchFailure`: `.spawnFailed`, `.engineNotReady`, `.serviceUnavailable`, `.crashLoop`, `.notReady`). The phase is the only basis for the status shown on the plugins page, and the connection state is a derivation input that is not sent down separately.

Contract of the process hosting port (`DevicePluginProcessHostPort`):

| Action | Semantics |
|---|---|
| `launch` | Spawn per the start command, with injected environment variables merged on top of the parent environment, and return `pid` |
| `terminate` | Send SIGTERM; the table entry is kept until the exit event arrives |
| `forceTerminate` | Send SIGKILL; the table entry is likewise kept until the exit event arrives |
| `exitEvents` | Exactly one per process, carrying `pid` and the exit code |
| `outputEvents` | stdout and stderr are reported by whole line; the pipes must be drained continuously, because a full pipe blocks the plugin process |

## Current Constraints

- The host only ends the directly launched process; child processes the plugin launched itself are reclaimed by `deactivate`.
- The install directory is scanned only at host start, and only real directories are accepted, with symlinks not followed. A directory added or removed directly on disk while the host is running shows up in the list only at the next start.
- Readiness times out after `readyTimeoutSeconds` (15 s in production): a plugin that does not send `ready` in time is stopped and lands in `launchFailed` (`.notReady`), and the user can click "Restart Plugin" once fixed.
- An enabled plugin has no separate "Stop": the only way to make a plugin stop is to disable it.

## Future Evolution

None of the following is done; when a real need appears, add it additively:

- Delayed launch by event (VS Code's activation events): today all enabled plugins start with the host; when the startup cost needs saving, add a declaration field to the manifest.
- Ending by process group: orphan processes left when a plugin does not reclaim its child processes in `deactivate` are not handled by the host.
- Stopping on Windows: there is no SIGTERM, so the signal tier is dropped from the three means.

## Verification

Each row of the transition table corresponds to a set of tests: they enter from host start (`adopt`), convergence after enable and disable (`reconcile`), `restart`, removal (`halt`), and `stopAll`, and exit with the phase, the number of launches, and the number of `shutdown` and terminate calls; they live in `Tests/SlashVibeLogicTests/DevicePlugins/DevicePluginProcessCoordinatorTests.swift`. The orchestration-side handoff (persisting the enabled state, connection events, heartbeat timeout) is in `DevicePluginCoordinatorTests`. Four of them regress easily:

- Disable then immediately enable, with the old process exiting late: launched twice, and the phase returns to `running`.
- Same-id replacement while running before replacement, with the old process exiting late: launched twice.
- Disabled mid-launch with the launch failing, then enabled and the process crashes: the phase enters `restarting` and it is launched again.
- At host start, disabled plugins are not launched and all enabled ones are launched.

Acceptance with real processes is in `DevicePluginProcessHostTests` (exit events, terminating a specific process, SIGKILL escalation).

## Related

- Depends on: [[adr/0007-third-party-integration-sdk]]
- Related: [[modules/Plugins/third-party-sdk-architecture]]
- Related: [[modules/Plugins/plugin-link-v1]]
- Related: [[modules/Plugins/plugin-package-v1]]
