# Process contract: how the app runs your plugin

A SlashVibe plugin is a long-running process that the app launches, watches and
stops. Half of the contract lives in your process. This page describes the
other half: what the app does, what it gives you, and what it expects back.

- **Authority.** The authoritative specification is
  `docs/modules/Plugins/plugin-process-lifecycle.md` (written
  for the host team). If the two disagree, that document wins and this
  page has a bug.
- **Related pages.** [protocol.md](protocol.md) covers the messages exchanged on
  the socket. [manifest.md](manifest.md) covers the package and its `manifest.json`.

The official libraries ([node.md](node.md), [swift.md](swift.md)) implement
everything on this page for you. Follow it by hand only if you are not using
them; [implementing.md](implementing.md) walks through that.

## 1. One process per plugin

- The app launches at most one process per plugin at a time. The next process
  starts only after the previous one has exited.
- An **enabled** plugin runs for as long as the app runs. A new install is
  enabled by default. The user disables or enables plugins on the
  **Manage plugins** page; the setting survives app restarts.
- The app starts every enabled plugin when it launches, and stops every plugin
  process when it quits.
- There is no way to stop an enabled plugin without disabling it.

## 2. Launch

### 2.1 Command

| `manifest.json` | Command run | Entry check |
|---|---|---|
| no `engine` | `<plugin directory>/<entry>` | The entry file must have the executable bit. |
| `engine.type` set | `<resolved engine> <entry>` | The entry file must exist. The executable bit is not required. |

The working directory is the plugin's install directory, so relative paths in
your code resolve from there.

### 2.2 Environment

The app starts your process with its own environment plus these variables.
Injected values win over inherited ones.

| Variable | Value |
|---|---|
| `SLASHVIBE_PLUGIN_WS_URL` | WebSocket URL of the app, for example `ws://127.0.0.1:51873/` |
| `SLASHVIBE_PLUGIN_TOKEN` | Token for this launch. Send it in `hello`. |
| `SLASHVIBE_PLUGIN_CONFIG` | Absolute path of your config file (section 3.1) |
| `SLASHVIBE_PLUGIN_LANGUAGE` | App interface language: `en` or `zh-Hans` |
| `SLASHVIBE_PLUGIN_DATA` | Absolute path of your data directory (section 3.2) |
| `PATH` | The login shell's `PATH`, so tools installed with Homebrew and version managers are found |

The token changes on every launch. Never cache it.

### 2.3 Standard streams

| Stream | Behavior |
|---|---|
| stdout, stderr | Captured line by line and shown on the plugin's **Output** tab. The app keeps the last 1000 lines per plugin for the current app run: they survive plugin restarts and are gone when the app quits. Nothing is written to disk. |
| stdin | Empty: reads return end of file immediately. Do not read it. |

A line longer than 8192 bytes without a newline is split. Avoid writing binary
data to stdout or stderr: it ends up in the log view as text.

The app drains your output continuously, so printing never blocks you.

## 3. Files

### 3.1 Config file

The path in `SLASHVIBE_PLUGIN_CONFIG` points to a JSON object. Keys are the
`config` keys you declared in `manifest.json`; values are the effective values,
with user settings already merged over defaults. Every declared key is present.

```json
{
  "todo.aiBaseURL": "https://api.example.com",
  "todo.aiApiKey": "",
  "todo.keepFinishedDays": "30"
}
```

- The file exists before your process starts, even if you declare no config
  (then it is `{}`).
- Permissions are `0600`. The directory is `0700`.
- Every change the user makes is written as an atomic replace: the file is
  always complete. Watch it if you want changes to apply without a restart.
- Secrets (`secret` fields) live in the same file. Never log its contents.
- Config values never appear in environment variables or command-line arguments.

When to read it is your decision: once at startup, or on every change. The
app never restarts you because config changed.

### 3.2 Data directory

`SLASHVIBE_PLUGIN_DATA` is a directory only your plugin uses. The app creates
it with mode `0700` and never reads what you put there. Store all persistent
state here.

**Never store state in the install directory.** Installing a newer version of
your plugin replaces that directory.

### 3.3 Install directory

| Where | What |
|---|---|
| `~/.slashvibe/plugins/<folder>/` | Your plugin as the user installed it. Read-only for your purposes. |
| `~/.slashvibe/plugin-configs/<id>.json` | Config files, one per plugin |
| `~/.slashvibe/plugin-data/<id>/` | Data directories, one per plugin |
| `~/.slashvibe/plugin-state.json` | Which plugins the user disabled |

All four live under `~/.slashvibe/` in the user's home directory.

## 4. Lifecycle

### 4.1 Start

1. The app launches your process.
2. You connect and send `hello`, then `ready` after initializing
   ([protocol.md](protocol.md#2-connection-lifecycle)).
3. From then on you answer `ping` with `pong` and handle messages.

If your process does not send `ready` within 15 seconds of launch, the app
stops it, marks it **Can’t start · not responding**, and waits for the user to
click **Restart Plugin**.

### 4.2 Stop

The app stops your process on disable, restart, uninstall, upgrade and app
quit, always the same way:

| Time since the stop began | Action |
|---|---|
| 0 s | Sends `shutdown` if the connection is up. If it is not, sends `SIGTERM` at once. |
| 2 s | Sends `SIGTERM` |
| 5 s | Sends `SIGKILL` |

After sending `shutdown`, the app ignores everything you send and stops the
heartbeat, so taking a moment to clean up is safe.

The stop is complete when your process exits. Exit with status 0 after cleanup.
Your `deactivate` work must:

- Terminate every child process you started. The app only kills the process it
  launched.
- Close files and network connections.
- Finish within 2 seconds, or `SIGTERM` arrives.

Treat `SIGTERM` and `SIGINT` like `shutdown`.

### 4.3 Exit and crash

The app does not read your exit code. What happens depends only on whether it
asked you to stop:

| Why your process exited | Enabled | Disabled |
|---|---|---|
| The app asked (stop in progress) | Restarted at once: user restart, upgrade finished | Stays stopped |
| On its own (crash, `exit()`, signal) | Restarted after backoff | Stays stopped |

Your exit code and your last output are still worth getting right: they are
what you will read in the **Output** tab.

### <a id="restart-behaviour"></a>4.4 Restart behaviour

When an enabled plugin dies on its own, the app restarts it after a delay that
grows with each consecutive failure: 0.5 s, 1 s, 2 s, 4 s, 8 s, then 10 s.
After 5 consecutive crashes without becoming ready, automatic restart stops and
the plugin lands in **Can’t start · quit 5 times in a row**. The counter resets
when the plugin becomes ready and when the user restarts it manually.

A heartbeat timeout counts as a crash: the app sends `SIGKILL` and restarts
with backoff (up to the 5-crash cap).

Persistent failures stop automatic retries for the current app run:

| Failure | Shown as | Where the reason appears |
|---|---|---|
| Entry missing or not executable, or the process could not be spawned (`spawnFailed`) | **Can’t start** | Manage plugins Overview banner, **Output** tab (`[SlashVibe]` note), and host log (section 6) |
| Engine not found, or older than `engine.version` (`engineNotReady`) | **Can’t start** | Manage plugins Overview banner, **Output** tab (`[SlashVibe]` note), floating notice with **Copy install command**, and host log |
| 5 consecutive crashes without becoming ready (`crashLoop`) | **Can’t start · quit 5 times in a row** | Manage plugins Overview banner, **Output** tab, and host log |
| No `ready` within 15 seconds of launch (`notReady`) | **Can’t start · not responding** | Manage plugins Overview banner, **Output** tab, and host log |
| Local connection server unavailable (`serviceUnavailable`) | **Can’t start** | Manage plugins Overview banner, **Output** tab, and host log |

In all cases the user can fix the issue and click **Restart Plugin**.

### 4.5 Install, upgrade, uninstall

- **Install** happens in one of two ways. The user imports a folder or a `.zip`
  on **Manage plugins › Import Plugin**, which copies it in and starts it at
  once. Or the folder is placed in `~/.slashvibe/plugins/` by hand, in which
  case the app notices it the next time it starts.
- **Scan happens at app start only.** A folder dropped into
  `~/.slashvibe/plugins/` while the app is running does not appear until the
  app restarts. Symbolic links are not scanned; only real directories are.
- **Upgrade** is importing a package with an already-installed `id`. The app
  stops the running process, swaps the directory, and starts the new version.
  Config, enabled state and data are kept.
- **Uninstall** stops the process, then removes the install directory, the
  config file and the enabled-state record. The data directory is kept.

## 5. What the user sees

Status labels on the **Manage plugins** page:

| Label | Meaning |
|---|---|
| **Disabled** | The user turned the plugin off. No process. |
| **Starting…** | Process being launched, or stopping before a restart. |
| **Running · connecting…** | Process is alive but not ready: it has not completed the handshake, has not sent `ready`, or lost its connection and is reconnecting. |
| **Running** | Connected and ready. |
| **Restarting in N s** | Process died on its own; the next start is scheduled. |
| **Can’t start** | Launch failed or the engine is missing. See section 4.4. |

## 6. Host log

Events about your process (launched, exited, launch failures, protocol
violations, dropped frames) go to the macOS unified log, subsystem
`com.slashvibe.desktop`, category `devicePlugin`. Read it in a terminal:

```sh
/usr/bin/log stream --level debug \
  --predicate 'subsystem == "com.slashvibe.desktop" AND category == "devicePlugin"'
```

Use `log show --last 10m` with the same predicate to look at the past instead of
streaming. Inside the SlashVibe repository, `./Scripts/dev/dev_log.sh devicePlugin`
does the same.

Useful lines:

| Log line | Meaning |
|---|---|
| `plugin.launched id=… pid=…` | Your process started |
| `plugin.engine unresolved id=… issue=…` | Engine missing or too old |
| `plugin.launch failed id=… error=…` | Entry missing, not executable, or spawn failed |
| `pluginLink.session connected plugin=…` / `… ready plugin=…` | Handshake and readiness |
| `pluginLink.session rejected code=… detail=…` | Protocol violation; `detail` names the rule |
| `pluginLink.session heartbeat timed out plugin=…` | A `pong` was late |
| `plugin.exited id=… status=… restartAttempt=…` | Your process exited |
| `plugin.display frame rejected id=… code=…` | A JPEG pixel frame was rejected |
| `pluginLink.view rejected plugin=… detail=…` | A component tree (`displayView`) was rejected |

Config values and frame contents never appear in this log.
