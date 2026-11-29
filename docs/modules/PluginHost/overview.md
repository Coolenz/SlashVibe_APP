---
doc_type: architecture
status: accepted
project: slashvibe
scope: module
module: PluginHost
tags:
  - plugins
---

# Plugins (device plugin system)

The App has a single plugin system (ADR 0007): install/uninstall, enabling and managed configuration share one mechanism. Plugins fall into two kinds by manifest `kind` — device plugins (the default, long-running process, PluginLink v1) and speech recognition plugins (`speech-recognition`, no long-running process, launched once per dictation; see [plugin-package-v1](../EmbeddedSystemIntegration/plugin-package-v1.md)).

## What a plugin is

A folder under `~/.slashvibe/plugins/<id>/`: `manifest.json` + an entry program (Node / Python; the engine is provided by the user's machine). The App launches the plugin process and talks to it over a local WebSocket (PluginLink). A plugin can:

- Occupy the device screen: send its own JPEG frames, or send a component tree for the App to draw; receive keys, joystick and microphone. The read-only preview on the "Plugin Management" page is handed the same frame as the device link; while the user views a plugin on that page, the App can give the plugin an inspection surface (a logical display surface) — same parameters as the real device, but the picture goes only to the preview and has no input. The inspection surface does not compete with the device screen: the real device can show one plugin while another is inspected, and when the device slot becomes free and the device endpoint is ready, the inspection holder yields to the device (ADR 0008 decision 10).
- Have a page in the App sidebar (manifest `page`): a web page in the plugin directory, embedded in the main window, exchanging messages with the plugin process through the App; sidebar badge.
- Declare configuration items, rendered as a form by the "Plugin Management" page; a field change is written to the managed config file immediately, and when it takes effect is up to the plugin (read once at startup, or watch the file and follow changes).

The above describes device plugins. A speech recognition plugin has only configuration items (shared by "Plugin Management" and "Settings › Voice"), carries a "Speech recognition" tag in the list, and has no page, device screen or restart; once enabled it appears in the "Settings › Voice › Recognition service" dropdown.

## Plugin management page

For the CPU and memory in the process table, while this page is visible the host samples the running plugin processes every 2 seconds (macOS `proc_pid_rusage`, no authorization needed for same-user processes): CPU% is the difference of the cumulative values of two adjacent samples scaled by the actual elapsed time, and memory is the instantaneous resident set size. The first sample (baseline not yet built), unreadable processes, and speech recognition plugins with no long-running process show "—" and never fake 0; sampling stops when the page is left, and there is no background polling. The source of truth for pids is fetched per sample through `DevicePluginCoordinator.currentPids()` and does not enter the Domain snapshot or `RuntimeInfo`.

Newly installed plugins are enabled by default; the App launches all enabled plugins at startup, and users enable or disable them on the "Plugin Management" page; disabling stops the plugin and it is not launched next time (the enabled state is stored in `~/.slashvibe/plugin-state.json`, recording only disabled plugins). Install = "Import plugin" with a zip package (same structure as the install directory) or a plugin folder; putting a folder directly into the plugin directory also works and appears in the list at the next startup; uninstalling deletes the install directory and managed config and keeps `~/.slashvibe/plugin-data/<id>/`.

## Official plugins

Official plugins are not bundled with the App; like third-party plugins they are installed, uninstalled and upgraded separately. The source is in the repo at `plugins/<name>/`, packaged with `Scripts/build/package_plugin.sh`.

## Writing plugins: the author-facing SDK

The repo's `sdk/` is for plugin authors and is entirely in English: the Node and Swift client libraries, the protocol reference, JSON Schemas and two templates. The entry is [`sdk/README.md`](../../../sdk/README.md), and guidance for agents is in [`sdk/AGENTS.md`](../../../sdk/AGENTS.md). The authoritative documents below are the host-perspective contracts; `sdk/docs/` is the author-facing English reference of the same contract, kept consistent by tests and host code.

## Authoritative documents

- Protocol: [plugin-link-v1](../EmbeddedSystemIntegration/plugin-link-v1.md) (handshake, display session, pixel frames, component-tree device UI, in-App pages, audio, speaker, message catalog)
- Package format: [plugin-package-v1](../EmbeddedSystemIntegration/plugin-package-v1.md) (manifest, plugin kinds, configuration items, page, import/export)
- Speech recognition plugin: package format in [plugin-package-v1](../EmbeddedSystemIntegration/plugin-package-v1.md), adapter protocol in [speech-adapter-protocol-v1](../VoiceInput/speech-adapter-protocol-v1.md)
- Decision: [ADR 0007](../../adr/0007-third-party-integration-sdk.md)
