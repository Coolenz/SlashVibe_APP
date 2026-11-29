---
doc_type: index
status: accepted
project: slashvibe
tags:
  - knowledge-base
---

# SlashVibe Knowledge Base

`docs/` is the root of SlashVibe's Obsidian vault, where long-lived design notes and decisions accumulate. The repository root [README](../README.md) covers project startup, development and build entry points; this file covers the path to understanding the system.

## Source-of-Truth Boundaries

- The current implementation facts are defined by `Sources/`, `Scripts/`, `Config/` and the stable behavior contracts.
- `docs/adr/`, `docs/architecture/` and `docs/modules/` are the main paths of the formal knowledge base.
- If a document conflicts with the implementation, fix the formal document first; historical background follows git history.

## Reading Entry Points

- [Architecture decision records](adr/README.md): important trade-offs that have been adopted, and why.
- [Global methodology](architecture/README.md): layering and module boundaries, state and data flow, concurrency and composition root rules.
- [Module-level design](modules/README.md): current contracts of Xcode targets or key code areas.

## Recommended Reading Order

When first understanding the current implementation, the suggested order is:

1. [Mac App as the business source of truth](adr/0001-macos-app-as-business-source.md) and [Retain the four-target layout](adr/0003-retain-four-target-layout.md).
2. [VoiceInput](modules/VoiceInput/overview.md) (Mac runtime, state machine, scene routing, dictation records; for cross-end messages see the [ASR and polish WebSocket protocol](modules/VoiceInput/speech-websocket-protocol.md)), [Agent Monitor](modules/AgentMonitoring/overview.md) (the sole authority for domain design is [design.md](modules/AgentMonitoring/design.md); for external signals see [Codex monitoring points and response chain](modules/AgentMonitoring/design/codex-contracts.md)), [Mac embedded domain](modules/EmbeddedSystemIntegration/overview.md) (for the Device settings contract see [DeviceSettings](modules/DeviceSettings/design.md)).
3. [SlashVibeApplication](modules/SlashVibeApplication/overview.md), [SlashVibeInfrastructure](modules/SlashVibeInfrastructure/overview.md), [SlashVibeApp](modules/SlashVibeApp/overview.md).
4. [Mac app permissions and signing](modules/SlashVibeApp/permissions.md); for release signing and notarization entry points see `Scripts/README.md`.

## Naming Reference

- Product and app bundle display name: `SlashVibe`
- executable target: `SlashVibeApp`
- bundle identifier: `com.slashvibe.desktop`
- App data directory: `~/Library/Application Support/SlashVibe/`
