# 0007 Third-Party Plugin SDK, Packaging, and Process Lifecycle

Third-party plugins (`DevicePlugin`) are host-managed local processes that talk to the host over a loopback WebSocket, declare static configuration schemas in `manifest.json`, bring their own runtime (BYOR), and implement mandatory `activate`/`deactivate` lifecycle hooks.

## Context

The SlashVibe device (480×800 screen, KEY1–KEY4, joystick, no touch) connects over a single USB link held exclusively by the host app. To let developers extend the device without exposing USB transport or requiring per-platform integration code, the SDK needs one cross-platform integration surface (macOS today, portable to Windows/Linux), a native configuration UI in the host, and predictable process management for resident plugins.

Display arbitration and microphone subscription are decided in [0008](0008-source-switching-and-audio-session.md). Detailed wire, disk, and state-machine contracts live in [plugin-link-v1](../modules/EmbeddedSystemIntegration/plugin-link-v1.md), [plugin-package-v1](../modules/EmbeddedSystemIntegration/plugin-package-v1.md), and [plugin-process-lifecycle](../modules/EmbeddedSystemIntegration/plugin-process-lifecycle.md).

## Decision

1. **Loopback WebSocket with per-plugin token**: The host runs a WebSocket server on `127.0.0.1` and injects the URL, per-plugin token, and config file path into each plugin process via environment variables at launch. WebSocket provides framing and standard clients across macOS, Windows, and Linux; token auth avoids OS-specific process-identity checks. Unmanaged (user-launched) plugins are out of scope.
2. **Pixel frames and component trees for external plugins; raw input events**: Built-in sources keep the firmware semantic snapshot path. External plugins render pixel frames (or send a host-rendered `displayView` component tree over the same pixel channel) and receive KEY1–KEY3 and joystick events as data; the host does not translate device input into system keyboard/mouse events. KEY4 is reserved by the host.
3. **Static declarative config owned by the host**: Plugins declare config fields (including secrets) statically in `manifest.json`; the host renders a native form on the Plugins page, stores values in protected files (`0700`/`0600`) without using the system Keychain, and atomically rewrites `~/.slashvibe/plugin-configs/<plugin-id>.json` on every edit. Plugins may also declare an optional `page` loaded in an embedded sidebar web container, relayed through the host.
4. **Single on-disk root and isomorphic asset packages**: All plugin state lives under `~/.slashvibe/` (`plugins/<folder>/`, `plugin-configs/<plugin-id>.json`, and `plugin-state.json` storing only disabled IDs). Packages are zips isomorphic to the install directory; import installs and enables by default, same-ID import replaces while keeping config and enablement, and uninstall removes all three locations. Official plugins use the same install surface and are not bundled with the app.
5. **Bring your own runtime (BYOR)**: Manifests declare an optional `engine` (`node` / `python` + minimum version). The host resolves the engine on the user's machine and surfaces startup diagnostics rather than shipping runtimes.
6. **Host-bound resident lifecycle with mandatory `activate`/`deactivate`**: Enabled state persists across host restarts, and the host launches all enabled plugins on startup. Plugins must implement `activate`, `deactivate`, and heartbeats (handled by the SDK libraries). Stopping escalates `shutdown` → `SIGTERM` → `SIGKILL` and completes only when the process exits; enabled plugins restart with backoff on crash. Plugin stdout/stderr goes to a per-plugin in-memory ring buffer, never to the unified log.
7. **Read-only logical preview when no device is available**: Viewing a plugin's details on the Plugins page can open a host-side logical display surface (`displayAvailable`) for read-only preview with no input events. When a real device connects, the logical session ends and the plugin re-acquires the real device.

## Consequences

- **Positive**: Low integration barrier with one cross-platform protocol and no port/discovery setup for plugin authors.
- **Positive**: Config, secrets, enablement, and install/uninstall cleanup converge under one host-managed root (`~/.slashvibe/`).
- **Positive**: Confirmed-exit stopping prevents duplicate processes and gives compliant plugins a chance to clean up child processes via `deactivate`.
- **Negative**: The host must maintain a dedicated loopback WebSocket server, token auth, and process supervision (memory, crash backoff, and up to a 5-second stop wait on host exit).
- **Negative**: Form expressiveness is bounded by the manifest schema, and startup cost grows with the number of enabled plugins.
- **Negative**: Newly imported plugins are enabled by default and run immediately; microphone authorization and one-click stop-all are deferred (see [0008](0008-source-switching-and-audio-session.md)).
- **Negative**: The install directory is scanned only at host startup; manual disk edits take effect on the next launch.

## Alternatives Considered

- **Webview configuration page** (Stream Deck / VS Code style): Rejected for config forms. Forces every plugin to ship front-end UI and widens host web-container maintenance; the optional `page` is for plugin UI, not config.
- **Dynamic discovery (unmanaged processes)**: Rejected for now. Forces plugin authors to solve ports/discovery and prevents auto-start and pre-run configuration.
- **Unix domain sockets**: Rejected for the external SDK. Process-identity checks differ on Windows; internal OTA/debug channels stay on Unix sockets.
- **Direct device connections**: Rejected. Breaks single-host USB ownership and unified scheduling.
- **Signal-only stop or optional `deactivate`**: Rejected. Signal-only stop races with restarts and leaks child processes because plugins own their own runtimes.
- **Manual per-plugin start/stop, activation events, or directory watching**: Rejected for now. Resident plugins should start with the host; deferred activation and filesystem watching can be added later if needed.

## Related

- Depends on: [[adr/0001-macos-app-as-business-source]]
- Related: [[adr/0008-source-switching-and-audio-session]]
- Related: [[modules/EmbeddedSystemIntegration/overview]]
- Related: [[modules/EmbeddedSystemIntegration/third-party-sdk-architecture]]
- Related: [[modules/EmbeddedSystemIntegration/plugin-link-v1]]
- Related: [[modules/EmbeddedSystemIntegration/plugin-package-v1]]
- Related: [[modules/EmbeddedSystemIntegration/plugin-process-lifecycle]]
