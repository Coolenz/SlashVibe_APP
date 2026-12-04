# Module-level Design

This directory records the current contracts of SlashVibe's capabilities and host subsystems. It is organized by **business capability / subsystem**, not by Xcode target; target import boundaries live in [layer guidance, section 1](../architecture/layer-guidance.md#1-target-dependency-matrix) and are enforced by `Scripts/checks/check-layer-boundaries.sh`.

```mermaid
flowchart TB
    SlashVibeApp --> SlashVibeApplication
    SlashVibeApp --> SlashVibeInfrastructure
    SlashVibeApp --> SlashVibeDeviceProtocols
    SlashVibeApp --> SlashVibeDomain
    SlashVibeApplication --> SlashVibeDomain
    SlashVibeApplication --> SlashVibeDeviceProtocols
    SlashVibeInfrastructure --> SlashVibeDeviceProtocols
    SlashVibeInfrastructure --> SlashVibeDomain
    SlashVibeDeviceProtocols --> SlashVibeDomain
```

## Reading order

1. Read the [knowledge-base index](../README.md) first. Its "Recommended Reading Order" names the documents to read before any capability.
2. Find the user action in "Business Entry Points" below, then read that capability's `overview.md`: `VoiceInput/`, `AgentMonitoring/`, `Device/`, `Plugins/`, `Auth/`, or `App/`.
3. Follow that overview's `## Related` links only as far as the change requires. For cross-layer rules and coordinator conventions across all capabilities, read [Layer guidance](../architecture/layer-guidance.md) and [State and data flow](../architecture/state-and-data-flow.md).

## Business Entry Points (Coordinator)

To understand how a feature works end to end, start from its Coordinator rather than a target folder:

| User action | Coordinator | Result |
|----------|-------------|------|
| Hotkey / device voice-key recording | `VoiceSessionCoordinator` | Transcription → polish → paste into the focused input field |
| Local Agent running | `AgentMonitorCoordinator` | Dashboard state, permission requests, state transitions |
| Embedded screen downlink and Screen input | `DisplayCoordinator` | Screen snapshot encoding and input dispatch; production wires it over `DeviceRuntimeIPCClient` / `ActiveDeviceEndpoint` (`CDCTransport` runs inside `SlashVibeDeviceRuntime`) and calls `start()` at app launch |
| Menu bar / workbench | `MenuBarExtra`, `Window(id: "home")` / `AppRootView` | Settings, visualization, model management |

There is also the Xcode CLI helper target `SlashVibeAgentBridge` (product `agent-hook-bridge`, the hook stdin↔Unix socket helper shared by Claude / Codex / OpenCode).

## Current Documents

1. **[VoiceInput](VoiceInput/overview.md)** — recording → ASR → polish → paste chain and custom dictionary:
   - Session: [capture-settlement](VoiceInput/capture-settlement.md) (the rules) and [voice-session-state](VoiceInput/voice-session-state.md) (the state matrix) ([ADR 0006](../adr/0006-dictation-capture-line-and-settlement.md)).
   - Capture and delivery: [audio-capture](VoiceInput/audio-capture.md), [text-delivery](VoiceInput/text-delivery.md).
   - Context, records, and dictionary: [scene-routing](VoiceInput/scene-routing.md), [dictation-records](VoiceInput/dictation-records.md), [dictation-source-context](VoiceInput/dictation-source-context.md), [dictionary](VoiceInput/dictionary.md), [dictionary-auto-learn](VoiceInput/dictionary-auto-learn.md).
   - Recognition engine: [speech-websocket-protocol](VoiceInput/speech-websocket-protocol.md); speech recognition plugins: [custom-speech](VoiceInput/custom-speech.md), [custom-speech-guide](VoiceInput/custom-speech-guide.md), [speech-adapter-protocol-v1](VoiceInput/speech-adapter-protocol-v1.md).
2. **[AgentMonitoring](AgentMonitoring/overview.md)** — observation, reduction and writeback for several coding agents:
   - Domain design authority: [`AgentMonitoring/design.md`](AgentMonitoring/design.md) (chapter map + glossary, with chapters under [`AgentMonitoring/design/`](AgentMonitoring/design/)); the process and what each agent fills in: [process](AgentMonitoring/design/process.md), [agent matrix](AgentMonitoring/agent-matrix.md); one chapter per agent under `AgentMonitoring/design/agents/`; Codex external contracts in [codex-contracts](AgentMonitoring/design/agents/codex-contracts.md). What each agent can do today: [support-status](AgentMonitoring/support-status.md).
   - Target E2E design: [end-to-end-testing](AgentMonitoring/end-to-end-testing.md) (mock LLM service, official agent CLI, three assertion surfaces — not in place yet).
3. **[Device](Device/overview.md)** — Screen USB CDC link, subprocess runtime, settings, and OTA:
   - Wire and link contracts: [wire-protocols](Device/wire-protocols.md) (`SlashVibeDeviceProtocols` codecs and shared test vectors), [SV-cdc-display-downlink](Device/links/SV-cdc-display-downlink.md), [controller-input-interface](Device/links/controller-input-interface.md).
   - Isolated device runtime: [device-runtime-ipc-v1](Device/runtime/device-runtime-ipc-v1.md) (local IPC contract) and [device-runtime-performance](Device/runtime/device-runtime-performance.md) (latency and recovery SLOs).
   - Configuration and updates: [device-settings](Device/device-settings.md), [device-initialization](Device/device-initialization.md), [device-firmware-update](Device/device-firmware-update.md), [update-distribution](Device/update-distribution.md).
4. **[Plugins](Plugins/overview.md)** — unified plugin system for device plugins and speech-recognition plugins ([ADR 0007](../adr/0007-third-party-integration-sdk.md)):
   - Host contracts: [third-party-sdk-architecture](Plugins/third-party-sdk-architecture.md), [plugin-link-v1](Plugins/plugin-link-v1.md), [plugin-package-v1](Plugins/plugin-package-v1.md), [plugin-process-lifecycle](Plugins/plugin-process-lifecycle.md).
   - Author-facing SDK, client libraries, and templates: [sdk/README.md](../../sdk/README.md).
5. **Auth** — SlashVibe account sign-in and backend JWT authentication:
   - [backend-auth](Auth/backend-auth.md): JWT access/refresh token source, refresh single-flight, and the 401 retry boundary.
   - [browser-sign-in](Auth/browser-sign-in.md): authorization code + PKCE, 127.0.0.1 loopback callback, token host allowlist.
6. **[App](App/overview.md)** — macOS app shell, dependency composition, UI design system, permissions, and local persistence:
   - Shell and UI: [application-shell](App/application-shell.md), [design-system](App/design-system.md), [agent-island](App/agent-island.md), [debug-ui-hot-reload](App/debug-ui-hot-reload.md).
   - Platform and local state: [permissions](App/permissions.md), [preferences](App/preferences.md), [persistent-state](App/persistent-state.md), [usage-stats-system](App/usage-stats-system.md).

## Related

- Related: [[adr/0003-retain-four-target-layout]]
- Related: [[architecture/layer-guidance]]
- Related: [[architecture/state-and-data-flow]]
