---
doc_type: index
status: accepted
project: slashvibe
tags:
  - modules
---

# Module-level Design

This directory records the current contracts and responsibility boundaries of specific modules. By default it is organized by Xcode target or stable code area.

Newcomers should first read the root [README](../../README.md), then return to this page and enter each module through the "Current Documents" index. The arrow direction in the graph below is the allowed dependency direction (the enforced rules live in `Scripts/checks/check-layer-boundaries.sh`, restated in [layer guidance](../architecture/layer-guidance.md)):

```mermaid
flowchart TB
    SlashVibeApp --> SlashVibeApplication
    SlashVibeApp --> SlashVibeInfrastructure
    SlashVibeApp --> SlashVibeDeviceProtocols
    SlashVibeApp --> SlashVibeDomain
    SlashVibeApplication --> SlashVibeDomain
    SlashVibeInfrastructure --> SlashVibeDeviceProtocols
    SlashVibeInfrastructure --> SlashVibeDomain
    SlashVibeDeviceProtocols --> SlashVibeDomain
```

## Business Entry Points (Coordinator)

To understand how a piece of business gets done, start from the Coordinator rather than the file directory:

| User action | Coordinator | Result |
|----------|-------------|------|
| Hotkey / device voice-key recording | `VoiceSessionCoordinator` | Transcription → polish → paste into the focused input field |
| Local Agent running | `AgentMonitorCoordinator` | Dashboard state, permission requests, state transitions |
| Embedded screen downlink and Screen input | `DisplayCoordinator` | Screen snapshot encoding and input dispatch; production assembles `CDCTransport` and calls `start()` at app launch |
| Menu bar / workbench | `MenuBarExtra`, `Window(id: "home")` / `AppRootView` | Settings, visualization, model management |

For system-level flows see [Speech Runtime](VoiceInput/speech-runtime.md) and [Agent Monitoring](AgentMonitoring/design.md).

There is also the Xcode CLI helper target `SlashVibeAgentBridge` (product `agent-hook-bridge`, the hook stdin↔Unix socket helper shared by Claude / Codex).

## Current Documents

These module-level contracts are the current maintenance priority:

1. [SlashVibeApplication](SlashVibeApplication/overview.md): coordinators, state machines, and the dependency boundary of the application layer.
2. [Embedded System Overview](EmbeddedSystemIntegration/overview.md): entry point to the documents on the device link, runtime, settings, firmware upgrade, and the third-party plugin SDK.
3. [Plugin System Overview](PluginHost/overview.md): what a device plugin is, enable/disable and install/uninstall, official plugins; for the protocol and package format contracts see [plugin-link-v1](EmbeddedSystemIntegration/plugin-link-v1.md) / [plugin-package-v1](EmbeddedSystemIntegration/plugin-package-v1.md); for the author-facing English documents, client libraries, and templates see [sdk/README.md](../../sdk/README.md).
4. [AgentMonitoring Module Contract](AgentMonitoring/overview.md): the reader entry point; the sole authority for the domain design is [`AgentMonitoring/design.md`](AgentMonitoring/design.md) (entry: chapter map + glossary, with the body split by chapter under [`AgentMonitoring/design/`](AgentMonitoring/design/): visible sessions and presence derivation / reduction invariants / implementation mechanisms / unified read layer / provider contracts / Codex / Claude / system collaboration); for integration profiles see [providers](AgentMonitoring/providers.md); for Codex signals and response paths see [Monitoring Points and Response Chains](AgentMonitoring/design/codex-contracts.md).
5. [SlashVibeInfrastructure](SlashVibeInfrastructure/overview.md): boundaries of the macOS, provider, hardware, and file-system adapters.
   - [Usage Stats Store](SlashVibeInfrastructure/usage-stats-system.md): monthly-bucket counter SQLite (`usage-stats.sqlite`).
   - [Backend Auth Layer](Auth/backend-auth.md): JWT access/refresh token source, refresh single-flight, and the 401 retry boundary.
   - [Browser Sign-in](Auth/browser-sign-in.md): authorization code + PKCE, 127.0.0.1 loopback callback, token host allowlist; draft backend API conventions ([backend auth layer](Auth/backend-auth.md) covers tokens and refresh).
6. [SlashVibeApp](SlashVibeApp/overview.md): app lifecycle, dependency composition, menu bar UI, and workbench state boundary.
   - [ApplicationShell](SlashVibeApp/application-shell.md): macOS presentation form, main window, and the process exit contract.
   - [Settings Screen State](SlashVibeApp/settings-screen-state.md): Intent → Effect → Commit of the Settings sheet and the snapshot publish convention.
   - [Preference Key Governance](SlashVibeApp/preferences.md): the UserDefaults key list and the `.standard`-only injection point rule.
   - [System Permission List](SlashVibeApp/permissions.md): the master TCC permission table (Accessibility / Microphone / Input Monitoring / Screen Recording) and its coupling with the signing identity.
   - [Persistent State Overview](SlashVibeApp/persistent-state.md): the master table of the app's persistent state in the system and the reset sequence for a new user's first launch.
7. [VoiceInput](VoiceInput/overview.md): module contracts and key rules of the recording → ASR → polish → paste chain; for the state machine matrix see [voice-session-state](VoiceInput/voice-session-state.md), for the Mac runtime see [speech-runtime](VoiceInput/speech-runtime.md), for cross-side events/fields/timing see [speech-websocket-protocol](VoiceInput/speech-websocket-protocol.md), for dictation records see [dictation-records](VoiceInput/dictation-records.md), for scene routing see [scene-routing](VoiceInput/scene-routing.md), for the target state of the capture line and settlement see [capture-settlement](VoiceInput/capture-settlement.md) ([ADR 0006](../adr/0006-dictation-capture-line-and-settlement.md)), and for automatic dictionary addition see [dictionary-auto-learn](VoiceInput/dictionary-auto-learn.md).

## Related

- Related: [[adr/0003-retain-four-target-layout]]
- Related: [[modules/VoiceInput/speech-runtime]]
