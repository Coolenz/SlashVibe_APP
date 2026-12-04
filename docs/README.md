# SlashVibe Knowledge Base

`docs/` is the root of SlashVibe's Obsidian vault, where long-lived design notes and decisions accumulate. The repository root [README](../README.md) covers project startup, development and build entry points; this file covers the path to understanding the system.

## Source-of-Truth Boundaries

- The current implementation facts are defined by `Sources/`, `Scripts/`, `Config/` and the stable behavior contracts.
- `docs/adr/`, `docs/architecture/`, `docs/modules/` and `docs/pitfalls/` are the main paths of the formal knowledge base.
- If a document conflicts with the implementation, fix the formal document first; historical background follows git history.
- A document here is adopted by existing: a design that is not in the code yet stays out of `docs/` (an issue or a draft PR instead), and a superseded document is updated in place or deleted outright. The rules are in [Documentation rules](governance.md).

## Reading Entry Points

- [Architecture decision records](adr/README.md): important trade-offs that have been adopted, and why.
- [Global methodology](architecture/README.md): layering and module boundaries, state and data flow, concurrency and composition root rules.
- [Module-level design](modules/README.md): current contracts of each business capability and host subsystem.
- [Pitfalls](pitfalls/README.md): recurring failure modes and how to avoid them.
- [Documentation rules](governance.md): which kind of document to write, its budget and skeleton, and what checks it. Read before adding or changing a document.

## Recommended Reading Order

When first understanding the current implementation, the suggested order is:

1. [Mac App as the business source of truth](adr/0001-macos-app-as-business-source.md), [Retain the four-target layout](adr/0003-retain-four-target-layout.md), and [Layer guidance](architecture/layer-guidance.md).
2. [VoiceInput](modules/VoiceInput/overview.md) (runtime, state machine, scene routing, dictation records, dictionary; for cross-end messages see [speech-websocket-protocol](modules/VoiceInput/speech-websocket-protocol.md)), [Agent Monitor](modules/AgentMonitoring/overview.md) (domain design authority: [design.md](modules/AgentMonitoring/design.md); Codex external signals: [codex-contracts](modules/AgentMonitoring/design/agents/codex-contracts.md)), [Device](modules/Device/overview.md) (Screen link, runtime, [device settings](modules/Device/device-settings.md), [wire protocols](modules/Device/wire-protocols.md)), and [Plugins](modules/Plugins/overview.md).
3. [App](modules/App/overview.md) (lifecycle, composition root, design system, view-state boundary) and [Backend auth](modules/Auth/backend-auth.md).
4. [Mac app permissions and signing](modules/App/permissions.md); for release signing and notarization entry points see `Scripts/README.md`.

## Naming Reference

- Product and app bundle display name: `SlashVibe`
- Executable target: `SlashVibeApp`
- Bundle identifier: `com.slashvibe.desktop`
- App data directory: `~/Library/Application Support/SlashVibe/`
