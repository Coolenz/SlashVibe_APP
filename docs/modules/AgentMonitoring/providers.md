---
doc_type: architecture
status: accepted
project: slashvibe
scope: module
module: AgentMonitoring
tags:
  - agent-monitor
  - providers
---

# Provider Integration Profiles (Features × Resources × Paradigms)

## How We "See" an Agent

An AI coding agent leaves three kinds of traces on the local machine, and everything Agent Monitor perceives comes from them:

1. **Live check-ins (hooks)** — we install a small forwarding program (the relay) into the agent's configuration. Every step the agent takes (the user submitted a prompt, an operation needs approval, a tool finished) notifies us in real time. Events that need our "nod" (such as approvals) pause and wait for our answer.
2. **Session record files** — the agent continuously writes the whole conversation to disk (Claude writes a transcript, Codex writes a rollout). We follow the file incrementally, so after SlashVibe restarts we can restore the state from the file.
3. **Process and system state** — the process table, file modification times, and whether the desktop app is running. These answer "is this session still alive?" and "has the user looked at it?".

Each of the three lines has a blind spot: hooks are live but are missed across a restart, files are complete but delayed, and process probing is reliable but only tells us "alive". All of the design work fills in the blind spots of these three lines.

This document records three things: which traces we read for each agent (the Claude / Codex profiles); how each capability is wired if a new agent is to be supported (features × paradigms); and the pitfall rules (the acceptance table at the end, each row written as "what happens → what we guarantee"). The rule text is authoritative in [design.md](design.md).

**About numbering**: identifiers such as "pitfall A1" and "scenario T3" in the text are stable anchors for external files (test file names, code comments, lab documents). You can ignore them when reading the text; when a test run shows a number, look it up in the acceptance table at the end.

## How to Use (Process for Onboarding a New Agent)

The operating procedure: data-source stability grading, drift design for private-contract data sources (the [drift contract](design/read-layer.md#drift-contract-for-private-contract-resources) in design/read-layer.md), the version matrix, per-number declarations, and the deliverables checklist. This section keeps the division of documents — what each layer reads and which layer to change:

| Layer | Document | Role |
|---|---|---|
| Binding text | [design.md](design.md) Part A chapters | Provider-agnostic paradigms; general policies (such as the [drift contract](design/read-layer.md#drift-contract-for-private-contract-resources)) go only here |
| Reference for landing | Part B chapters + the provider profiles in this document | Reference for fulfilling the paradigms; resource tables / resident-read ledger |
| Pitfall rules | The acceptance table in this document | "What happens → rule" rows; declare applicability per number, and give an explicit reason when a number does not apply |

Three coverage levels (shared by the acceptance table): **Code** = the behavior is fixed by the shared layer, so a new agent inherits it by reuse; **Test** = a shared regression already exists; **To build** = the regression has not been written yet. The criterion is "will a new agent inherit it", independent of "did Codex implement it".

> [!NOTE]
> **Declare each number against the clause, not against the literal symptom**: each row of the acceptance table
> states a concrete data source in its symptom (a file envelope, a SQLite column, IPC semantics). When a new
> provider's data source differs, answering "not applicable" based on the literal symptom
> lets the same pitfall through. OpenCode once declared the file-type scenarios not applicable because "the session
> list reads SQLite and does not follow files", but the lesson "an upstream upgrade changes the private format" (row C9) does not depend on the file
> type; OpenCode's `session_v2` table then lacked `time_busy` on local 2.0.x, which stopped the list
> from being read (row C12). The test: when reading a symptom row, ask "if the data source were a different type, would
> the root cause still be there?".

## Features × Paradigms

| Feature | Already shared (a new provider uses it directly) | What a new provider writes itself | Regression |
|---|---|---|---|
| Live check-in reception | Receiving channel + automatic pairing of parallel approvals | A "translator" (`HookObservationAdapter`): translates the provider's own hook events into unified events | T1–T5 |
| Session file following | Incremental reads, reverse-scan recovery after restart, admission / expiry rules | A "file reader" (conform to `PersistedSessionOwner`): finds the file, parses the format, hooks into the lifecycle | T8–T10, T12, T13 |
| Session list | List port + the unified list cap rule "show at most 24" | A list source, implemented after the existing actor template | — |
| Liveness | All decision logic is shared (how long until counted as gone, zombie turns judged dead, admission) | An "evidence source" (`SessionLivenessEvidenceSource`): answers "held by what" per session | T11, T12, T14 |
| Discovery and pairing | The "discovered means actionable" type contract (`AgentPresenceClaim`) | The discovery condition: what counts as truly held / truly in the list | T11, T12 |
| Approval / question / plan write-back | Write-back chain and failure semantics | Declare which events need our answer (blocking allowlist) + the write-back route | T1, T2, T7, T13 |
| Async questions | Card-closing rule (close only when all questions have answers) | The steer write-back channel | — |
| MCP form / authorization | The unified "act externally" type | Each provider's channel integration (Codex IPC / Claude non-blocking hook) | — |
| Jump back to the agent | Executor and priority merging | Push (the hook carries window identity) + reverse lookup (recover the window from the agent's own metadata) | — |
| Read signal | Port + merge outlet | An on-disk evidence source for "the user really looked" | — |
| Quota | Reduction and snapshots | A quota source (Claude statusLine hook / Codex app-server and IPC) | — |
| Token usage | Fully shared (derived from line increments of the followed session file) | None | — |
| Card copy | Stripping and the title fallback chain | Add rules only after the format is confirmed; no speculation | — |

## Domain Mapping Boundary

"Reusable" means the business semantics fit an existing type; selection semantics that cannot be expressed are marked as gaps first. Multiple external events can map to the same business type, and the same external event may also map to different types depending on content (for Codex numbering see the [codex-contracts](design/codex-contracts.md) catalogue):

| Business meaning | Corresponding external behavior | Domain outbound | Mapping conclusion and boundary |
|---|---|---|---|
| Approve or deny an operation | Operation permissions with clear semantics in the Codex catalogue C01–C04, C08; Claude `PermissionRequest` | `ApprovalSubmission` (approve / deny) | The binary form is reusable. Choices such as scope and validity period have no outbound expression today; extend Domain when a decision is made to support them |
| Answer a question / choose content | The questions in Codex catalogue C05, C06; Claude `AskUserQuestion`; simple questions in MCP elicitation | `QuestionSubmission` | Existing answer content is reusable. For complex forms, first check required fields, data types, validation, and cancellation semantics, and mark a gap if they cannot be preserved |
| Confirm a plan and decide how to continue | Codex catalogue C07; Claude `ExitPlanMode` | `PlanApprovalSubmission` | The same business through different native paths. Claude's four options already exist; the Codex response path stays read-only until verified, and the options are not copied over |
| Answer a question while the agent keeps working | Codex catalogue C06 | Answer submission, returned through the dedicated steer channel | Message anchor + per-question accumulation; partial submission is legal, empty answers are not reported |
| Go outside to fill in, authorize, or complete an operation | Codex catalogue C09/C11; Claude MCP elicitation | `.userAction`; Claude `.sourceOnly` has no write-back | Existing types are reusable. Claude form/url are both `.mainWindow`; notify, then return to Claude; Result closes the card; a form without a request ID is paired by batch. Codex catalogue C10 stays without a card. See [MCP Elicitation](design/reduction.md#mcp-elicitation-useraction--persist-tier) |
| A person is known to be needed, but there is no specific question content | Claude background input notifications, etc. | None | Domain gap. All three input kinds require concrete content, so a single notification cannot build a Question or Approval |
| Messages, plan updates, or activity information | The message and auxiliary-event tables in each monitoring-point document | No submission needed | Use existing observation types; no UserInput card is created |
| A pending item has ended | Request removal, signals that the original app handled it | `UserInputActivityUpdate.resolved` | Close the card with a known result or resolvedAtSource; a request disappearing cannot be used to infer approve or deny |

## Claude Profile (hook + transcript dual source)

Claude leaves three kinds of traces on disk: session records (`~/.claude/projects/`, a JSONL per conversation), the live-session registry (`~/.claude/sessions/`, which disappears when the process exits and can be used to tell "which terminal process holds which session"), and the desktop app's session list files (an on-disk mirror of the GUI's left-hand list). We also installed hooks in `~/.claude/settings.json` so Claude checks in live; account subscription quota is received only through the standalone statusLine channel that Claude Code pushes to actively; when Desktop provides no reporting, we do not read login state to fill it in.

| Category | Resource | Supported feature | Integration | Driver |
|---|---|---|---|---|
| Process | `claude` CLI (`pgrep -x`; npm / Homebrew installs a native binary) | Liveness holding, headless entry filtering | `ClaudeProcessDetector` → `ClaudeEvidenceSource` | Engine 3s + immediate |
| Process | Claude Desktop (`com.anthropic.claudefordesktop`) | GUI scan domain, GUI evidence, deep-link gate | `ClaudeAppRunningDetector` | With the liveness probe |
| File | `~/.claude/projects/**/*.jsonl` (session records) | Session discovery, turns and progress, token derivation | `FileTailPool` → `ClaudeTranscriptIngress` | Engine 3s follow; over-age eviction 10s (eviction idles while the gate is off) |
| File | `~/.claude/sessions/<pid>.json` (live-session registry, self-cleaning on exit) | Session list, liveness holding, jump reverse lookup | `ClaudeSessionRegistryOwner` | FSEvents + TTL 10s |
| File | `~/Library/Application Support/Claude*/claude-code-sessions/**/local_*.json` (GUI session list. The root forks by subscription form: the official login writes `Claude`, a third-party provider (custom-3p) writes `Claude-3p`, and the two forms can coexist — one `ClaudeGUISessionStoreOwner` per root, with entries deduplicated across roots by `cliSessionID`) | Session list, GUI evidence, read signal, GUI deep link | `ClaudeGUISessionStoreOwner` (one per candidate root) | FSEvents + TTL 10s |
| Config | `~/.claude/settings.json` | Hook installation | `HookConfigInstaller` ProviderSpec | Startup self-check installs what is missing; 60s health patrol (drift self-heals, and if it cannot be fixed repeatedly the provider's switch is turned off automatically, a single provider's failure does not affect the other; CLI not installed = normal steady state, installed automatically once the config directory appears) |
| socket | `state/claude-code.sock` | Hook live check-in | `HookTransport` | Resident listener |
| socket | `state/claude-quota.sock` | Quota push (statusLine) | `ClaudeStatusLineQuotaSource` | Resident listener |
| File | `state/claude-quota-cache.json` | Restores the latest usage that has not yet reset after a restart; stores no credentials or sessions | `ClaudeQuotaCache` (exclusive to the source) | Source restores at startup; valid pushes are written atomically; withdrawn when the real reset time passes |
| File | `Claude/Cache/Cache_Data/*_0` and `Claude/plan-usage-history.json` (official-login root; custom-3p has no such data) | Official usage responses, real reset time, and organization anchor; login credentials are not read | `ClaudeDesktopUsageCacheReader` | 15s while the Claude integration is enabled; read-only, never sends requests |
| Hook event | MCP elicitation non-blocking hooks | Form / URL reminder jump-back (`.userAction`) | `ClaudeElicitationTracker` | With check-ins |

Processes we launch: the relay `agent-hook-bridge` (the forwarding program installed into the agent configuration, source in `Sources/SlashVibeAgentBridge/`, atomically overwritten from the app bundle at every launch); the osascript subprocess used for jumping (shared).

Remaining integration items: the regression test for sensitive-information leakage has not been written yet (scenario T6, common to both providers). Other measured items are closed as "handle when a problem appears": the background event shape, the SessionEnd cost, and the title fallback; their rules remain carried by the corresponding rows of the acceptance table, and the terminal jump is verified on real device.

## Codex Profile (hook + rollout + IPC three sources; the CLI and the desktop app share a source, routed by session form)

Codex's traces are more varied: session rollout files, a sqlite database (the session list, titles, and working directories are all in it), and a global state JSON (which sessions are unread in the GUI). Hooks are installed in `~/.codex/hooks.json`. Notably, the desktop app also has a local IPC channel — native approvals, question write-back, forms, and quota push all go through it, a third source that Claude does not have; the CLI instead judges its form by "which terminal window holds which file".

| Category | Resource | Supported feature | Integration | Driver |
|---|---|---|---|---|
| Process | `codex` CLI (`lsof` + ps TTY filtering) | CLI window holding, scan range switching with form, jump reverse lookup | `CodexCLIWindowDetector` (probe and admission gate share it) | Engine 3s + immediate |
| Process | Codex desktop host (`com.openai.codex`) | GUI scan domain fully open, GUI running evidence | `CodexAppRunningDetector` | With the liveness probe |
| File | `~/.codex/sessions/**/rollout-*.jsonl` | Session discovery, turns and progress, task list, async questions, read-only approvals | `FileTailPool` → `CodexRolloutIngress` | Engine 3s follow; over-age eviction 10s (eviction idles while the gate is off) |
| Database | `~/.codex/state_<N>.sqlite` threads table | Session list, titles, cwd, archive bit | `CodexThreadsIndexOwner` | FSEvents + TTL 3s |
| File | `~/.codex/.codex-global-state.json` | Read signal | `CodexGlobalStateOwner` | FSEvents + TTL 10s |
| Config | `~/.codex/hooks.json` + `~/.codex/config.toml` | Hook installation (8 managed events) + trust marker (including a read-only trust check) | ProviderSpec (for pitfalls see codex-hooks-flag-and-trust) | Startup self-check installs what is missing; 60s health patrol (drift / trust-invalidation self-heals, and if it cannot be fixed repeatedly the provider's switch is turned off automatically, a single provider's failure does not affect the other; CLI not installed = normal steady state, installed automatically once the config directory appears; trust pending = an in-design degraded state blocked by the version gate, recorded in the manifest as exempt from patrol and not counted as a failure, and verification resumes once re-assertion succeeds) |
| socket | `state/codex-cli.sock` | Hook live check-in | `HookTransport` | Resident listener |
| socket | `~/.codex/ipc/ipc.sock` (desktop app channel) | Native approval / question write-back, forms, quota push | `IPC/` lane (a disconnect only revokes the write-back capability) | Resident connection |
| Subprocess | codex app-server (stdio) | Quota observation | `CodexAppServerQuotaSource` | Resident subprocess + 60s |

Processes we launch: the relay `agent-hook-bridge` (same as Claude); the jump osascript (shared).

Known gaps / to-do (the source of truth is registered in the status column of the [codex-contracts](design/codex-contracts.md) monitoring-point catalogue, where every kind of behavior has a full status row):

- Option picker (catalogue C12): the source confirms that the desktop app has this kind of interaction, but whether the hook fires and whether the snapshot is visible have not been sampled, so its classification is left open — nothing is done before sampling; for the format-generation sample rule see row C9 of the acceptance table, and add samples for both generations promptly on upgrade.

Catalogue C13 (computer use) belongs to tool approval and is integrated; the tool name is not extracted and the message is shown directly.

## OpenCode Profile (server plugin + SQLite; 2.2.5)

OpenCode 2.x has a local background service (`opencode serve --service`) hold all sessions and the agent loop; the TUI, `opencode run`, and the web are all just clients. We install two plugin files into `~/.config/opencode/plugins/slashvibe/`: `server.js` subscribes to events inside the background service, fills in fields, and checks in through the relay, and after an approval is answered on the island it calls `ctx.permission.reply` inside the service process (not over HTTP, and without touching the service password); `tui.js` reports "which session is being viewed + terminal position" from each TUI, and executes the session-switch command for a jump. The event catalogue, the field-filling contract, and the sampling conclusions are carried by the adapter code (`OpenCodeObservationAdapter` / `OpenCodeHookPayload`) and the plugin templates embedded in `OpenCodePluginTemplates`.

| Category | Resource | Supported feature | Integration | Driver |
|---|---|---|---|---|
| Process | Background service `opencode serve` | Liveness (service absent = all sessions absent); the relay's parent process is the turn executor (service killed → zombie turn judged aborted) | `OpenCodeServiceDetector` (`pgrep -f`) | With the liveness probe, 3s |
| File | `<state>/opencode-viewers/<pid>.json` (written by the TUI plugin, deleted on exit) | Jump (anchor, TUI selection, switch command `<pid>.cmd.json`), holding evidence, persistent discovery | `OpenCodeViewerRegistry` (pid + start time guards against reuse, stale records cleaned up) | Engine 3s (`opencode.viewers` / `opencode.liveness`) |
| Database | `session_v2` in `~/.local/share/opencode/opencode.db` | Session list for persistent discovery: title, working directory, archive bit, activity time (`max(time_busy, time_idle)`); column contract = only `id` / `parent_id` are required (reading stops only when the table or a required column is missing), the other columns are optional and a missing column is set to empty — when 2.0.x has no `time_busy` the activity time falls back to `time_idle`, and a session missing both columns has no activity value and is skipped by discovery; jumping does not read it | `OpenCodeSessionIndexOwner` → `OpenCodeSessionIngress` | TTL 3s; over-age eviction 10s |
| Config | `~/.config/opencode/plugins/slashvibe/{server.js,tui.js}` | Plugin installation (templates embedded in `OpenCodePluginTemplates`) | ProviderSpec plugin-file form (an unmarked file with the same name is refused, and only our own files are deleted) | Startup self-check installs what is missing; 60s health patrol self-heals by byte comparison |
| socket | `state/opencode.sock` | Live check-in, approval write-back | `HookTransport` | Resident listener |

Not read: the two `service.json` files (which contain the service password), SSE `GET /api/event`, and the database `event` table. Processes we launch: the relay (same as Claude / Codex, once per forwarded event); the jump osascript (shared).

Key rules:

- Whichever side answers first wins: OpenCode's native approval still appears as usual and a card is also shown on the island; `permission.replied` (sent when any client answers) closes the card and ends the pending relay. Deny on the island = OpenCode's native `reject`: it ends all pending approvals of the same session and interrupts the turn. `always` has no outbound expression in Domain and is not offered.
- Discovery gate = a live TUI exists (including one parked on the home screen, use case UC-41): the TUI has its own session list and can switch to sessions in any working directory, which is the same nature as the Codex GUI list — all non-archived sessions in the list's display window are discovered and held by the TUI (bestEffort, capped at 200 rows). With no TUI, the list builds no cards (same gate as D4 / UC-04) and sessions are brought onto the island by live frames; when the service is running but there is no TUI, already-discovered sessions report `absent(bestEffort)` and are present only within the activity validity window of live activity. After all TUIs close, the holding signal (bestEffort) is cleared after about 3 probe cycles.
- Jumping reads only the TUI plugin's holding records, not the database. The only hard dependencies on OpenCode are the TUI routes `router.current()` and `router.navigate()`; `session.root` is used only to attribute a child-session page to the top-level session, and when it cannot be obtained the child session id is recorded and the jump still works. An unreadable database only affects persistent discovery.
- The jump anchor `TerminalJumpAnchor.openCodeSession(host:sessionID:)` can only be obtained by reverse lookup: the terminal fields of the relay frame belong to the background service process and are the environment of the terminal where it was first started, not the TUI's terminal. For sessions in "discovered ∪ shown by a TUI", an anchor is re-issued every 3s through `AgentPresenceClaim.persistedJumpAnchorObservation` (repeated anchors are ignored by the reducer); a session reopened by live frames is not in the list's discovery set and gets its anchor from the fact that it is "being shown" (UC-31). The anchor host = the TUI currently showing that session, otherwise the TUI that most recently switched sessions (the same rule as selecting the TUI to execute the switch; host only feeds the island card label, and the executor reselects by sessionID). Issuing it on every tick is to recover lost anchors: when a session is reopened by live frames after it ended, the old presence is discarded together with its anchor ([perception.md](design/perception.md) "A2.3 Revocation on end: revival and reopening").
- TUI selection at execution time: the TUI currently showing that session takes priority, otherwise the TUI that most recently switched sessions (a TUI can switch to sessions in any working directory); locate the terminal first and then write the switch command, and report `.targetNotFound` when no TUI with an identifiable terminal exists. Rejected shapes: a new top-level `JumpAnchor` case (breaks the terminal/application split and requires changing Application), and storing the TUI pid/tty in the anchor (becomes wrong as soon as the session is switched).
- A sub-agent is a child session with a `parentID`: a child session's turn hangs under the parent session's current turn, and the child session itself builds no card. Questions (forms) are read-only, and the user returns to answer; forms whose `sessionID` is `"global"` are ignored.
- The device dashboard does not show OpenCode sessions (excluded at the `AgentMonitorDisplayProjection` entry); there is no quota source, no read signal, and no token usage accounting.

Known gaps: when SlashVibe restarts, an in-progress turn waits for the next live frame to fill it in (it is not replayed from the database); the desktop app (`ai.opencode.desktop`) has only "see + approve", with no holding and no precise jump; a tool frame inside the plugin hot-reload window that lacks the tool name is rejected as a whole. Per-number applicability of the acceptance table is declared per the [onboarding procedure](#how-to-use-process-for-onboarding-a-new-agent).

## Grok Bot Profile (read-only local cache, single source)

Grok Bot (`com.anysphere.sand`) has no hooks, no list stream, and no public interface; we only read its own local cache, treating **each bot as one session** and its most recent round of conversation as the current Turn. The format is based on measurements of Grok Bot 1.2.3; rules and mapping are in `Sources/SlashVibeInfrastructure/AgentMonitoring/ReadLayer/Grok/`.

| Category | Resource | Supported feature | Integration | Driver |
|---|---|---|---|---|
| Process | Grok Bot desktop host (`com.anysphere.sand`) | Discovery gate, GUI liveness evidence, process-generation death guard | `CodexAppRunningDetector(bundleIdentifier:)` | With the read tick and the liveness tick |
| File | `~/Library/Application Support/Grok Bot/sand-client-persistence/*.blob` (`roster.last-roster` v4, `transcript.replicas.<botId>` v1) | Session discovery, title, latest turn (start / reply / completion), conversation file mtime guard | `GrokBotIngress` (no parsing while the file name + mtime + size fingerprint and the running state are all unchanged) | Engine `grok.cache` 3s; over-age eviction 10s; `grok.liveness` 3s |

Mapping:

| Grok record | Agent Monitor |
|---|---|
| roster row (except those hidden / removed in the sidebar) | Session: `SessionID(.grokBot, botId)`, title = bot name, activity time = `lastActivityAt` (falling back to `updatedAt`), anchor `.application(.grokBot(id:))` (`grokbot://app/v1/agent?id=`), surface `.gui` |
| `message` role=user | New Turn: turnKey = `requestId` (`seq:<n>` when missing), taskPrompt = content |
| `send-message` text | In progress = progress; once the bot has output afterwards it is completed, and the completion text = the last reply |
| Unhandled secret / email / the last form / widget | completed, with the text stating the to-do (`Secret needed: …` etc.): Domain has no type for "needs a person but has no specific question" (see "Mapping Boundary"), so it shows on the device as pending review, and the user jumps back to Grok Bot to handle it |
| connector, attachment, notice, `event`, and unknown kinds | No observation produced |

Rules:

- Discovery gate: cards are built only while Grok Bot is running; no cards are built outside the 24h window; no over-age eviction when it is not running.
- Cache directory absent = not installed or never used: end the tracked sessions, no error. Version number or required structure mismatch = skip this whole tick and keep existing cards, logged under category `GrokBotIngress` / `grok_cache_format_mismatch`, once per same reason; a single bot's conversation file mismatch only skips that bot's turn.
- Settings page switch: Settings › Agent Connection has a standalone Grok Bot switch, on by default and effective immediately. There are no hooks to install, so it does not enter the consent set; the switch value is stored in `agentIntegration.grokBotEnabled` (`HookIntegrationStore.grokBotEnabled`), the data plane reads it through `ProviderDataPlane.readOnlySwitch`, and changes go through the same `onConsentChanged` callback to start / stop incrementally.
- On-device screen output reuses the existing snapshot transaction channel, and the provider encoding reuses 3 (the firmware has no Grok encoding; the icon asset of encoding 3 is reused, and no new wire-protocol encoding is added).
- Known limitations: when a bot replies once and then keeps working, the cache looks complete and it is shown as completed (the exploration version corrected this by reading the sidebar `Working` label through accessibility, which this integration does not do); the device's remote scrolling of the Mac conversation (HostConversationScroll) does not support Grok; there is no approval / question write-back, quota, or token usage.

## Resident Read Ledger (Governance)

Governance rule (the [unified read layer](design/read-layer.md)): **every resident read gets one registration entry** — one row of a provider profile table is one registration entry. A new resident read must first be registered in the corresponding profile; cross-provider shared reads and exemptions are registered in the "Shared and Exempt" table; an exemption must state a reason. On-demand reads (querying the terminal, jump triggers) are outside the registration scope.

Liveness evidence and jump reverse lookup read the list source's **snapshot port** (they do not touch the disk directly); the Codex-side process probe is folded into a shared memo, and the admission gate and liveness evidence share the same probe round.

### Shared and Exempt

| Read | Driver | Notes |
|---|---|---|
| Unified tick engine `AgentReadTickEngine` | Scheduler (pure wake-up, no IO) | No Domain port, by design |
| Token usage derivation `SessionTokenUsageTracker` | No own loop (subscribes to the list stream + follows line increments) | Zero direct reads and zero enumeration; counts only lines observed at runtime; the monitoring switch is gated through the same `applyConsent` entry — off = release follows, stop reading, stop accounting; turning it back on resumes counting from the end without backfill |
| Embedded snapshot projection | Standalone loop 30s | Exempt: a display projection, not an agent provider read |

## Acceptance Table (Pitfalls A–F × Scenarios T#)

Each row pairs a symptom with the rule that guards it: **Symptom** = the scenario in which it is encountered, **Rule** = what we guarantee. The number at the end of the row is an anchor: pitfall numbers (A1–F4) are for code comments and lab documents to reference; scenario numbers (T1–T14) correspond to the regression tests in `Tests/SlashVibeLogicTests/SlashVibeTests/AgentMonitor/Conformance/` and the samples in `Tests/Fixtures/AgentMonitor/conformance/` — **when onboarding a new provider, declare applicability per number, and a number left undeclared makes the test fail outright**. To change a rule, change the body clause first, then sync this row.

### A. Live Check-in (hook frames)

| Symptom | Rule | Anchor |
|---|---|---|
| Two commands in the same turn both need approval; each approval travels on its own connection and arrival order is not guaranteed; pairing by arrival order attaches "approve" to the wrong command (real deadlock of 124 seconds) | An approval that cannot be paired is still delivered as usual (marked "unpaired" to await later pairing); pairing is by tool name + operation content, and only when the content is identical does it fall back to first-come-first-served | A1  /  Code  /  T1 ✅ both providers |
| After the user clicks deny, the agent never sends any "end" event for that tool (a denied Claude Write stays silent forever) | The approval card does not hang waiting; and it is not wrongly marked resolved just because "the tool started" — it is resolved only when the tool truly ends | A2  /  Code  /  T2 ✅ |
| An agent's background / transient processes also trigger check-ins (for example a batch of probe processes when the desktop app starts), and such events lack a session file path | An event without an identity anchor is ignored entirely and builds no card | A3  /  Code  /  T3 ✅ (Codex) |
| A sub-agent has its own set of ids, and its "end" event may arrive late, even in the next turn | Sub-agent events are always attributed to the parent turn by derivation (agent_id), never by the sub-agent's own turn id | A4  /  Test  /  T4 ✅ |
| Upgrades / relays deliver hook events with missing fields or unknown event names | Always reject and log a readable diagnostic; it is forbidden to force a parse failure into a "natural-language description" that masks the error | A5  /  Test  /  T5 ✅ |
| Events may carry environment variables and secret-type fields | Secrets and forbidden fields must not enter the event metadata we store | A6  /  To build  /  T6 to build |
| Events from multiple sources can be duplicated, late, or out of order | An observation earlier than the already accepted state is ignored idempotently and does not overwrite the result | A7  /  Test |
| When the user presses Ctrl+C, each provider leaves different traces (some have a failure event, some only have session end) | An interruption is uniformly expressed as "this turn terminated"; when hook-side signals are insufficient, session file evidence is used to complete the judgment | A8  /  Test  /  interruption sample to be collected |

### B. Write-back (sending the user's decision back to the agent)

| Symptom | Rule | Anchor |
|---|---|---|
| Sending the answer's decision times out or the transport fails | A timeout does not prove the other side denied; the user must not be automatically denied | B1  /  Code |
| Approve was clicked but cannot be delivered to the agent | The request stays pending; one failure does not revoke the write-back capability | B2  /  Test |
| A view-only request arrives first and blocks the buttons of a later actionable request | A read-only request must not cover a write-back-capable request; "approve all" counts only write-back-capable ones | B3  /  To build  /  T7 to build |
| A session is in auto-approval mode, but the hook we installed is still waiting for the user's decision, so both sides wait on each other and deadlock | On such sessions the hook yields directly (takes no position and builds no card); this policy applies to Codex only and is not copied to other providers | B4  /  Code + Test |

### C. Session Files (rollout / transcript)

| Symptom | Rule | Anchor |
|---|---|---|
| The interruption marker may be written in the middle of a long file, and reading from the tail during restart recovery misses it | On recovery, scan backward to the start of this turn first and then read forward; the turn's outcome is determined by the file | C1  /  Code  /  T8 to build |
| The first-line metadata of a file can be very long (a Codex instance), and truncating by bytes makes parsing fail | Read the first line in full, with no limit | C2  /  To build  /  T9 to build |
| Reading the whole session file every round is costly (read amplification) | Stat for changes first and then read the increment; hand-written tail loops are forbidden, and the shared one must be used | C3  /  Code |
| An ended session gets a card built again because its file was dug up | Disk evidence must not penetrate the "ended" marker; hooking in a file reader inherits this semantics automatically | C4  /  Code + Test |
| An agent truncates, rotates, and periodically cleans up session files | Following resets automatically, without crashing or replaying; a file disappearing does not mean the session ended (closing out belongs to liveness probing) | C5  /  Code  /  T10 to build |
| The user resumes yesterday's session the next day | Live events from real activity may penetrate and rebuild; pure disk evidence may not | C6  /  Test  /  next-day sample to be collected |
| Both the hook and the file report the same question | Either source alone can close the loop; arriving in either order neither duplicates nor reopens | C7  /  Test  /  T13 ✅ (Claude) |
| Claude's AI title may be written beyond the first 64KB of the file, and the first scan cannot get it | The title's backward scan must reach far; if it cannot, fall back to the directory name, and an empty title is not allowed | C8  /  Code |
| An agent upgrade changes the event format in the file (Codex 0.149 changed the envelope) | The parser keeps old and new formats side by side and does not delete the old branch; on a format difference, first align the host version before concluding. The drift-design criterion that is not tied to a data-source type is in the [drift contract](design/read-layer.md#drift-contract-for-private-contract-resources) (row C12 has the same cause) | C9  /  Code + Test |
| Opening the GUI incidentally refreshes the file's "modification time", and historical sessions are misjudged as just active | "Recent activity" counts only real turns; when there is no source of truth, treat it as missing rather than use a value that only refreshed the file time | C10  /  Code + Test |
| Hand-written subscription dispatch easily deadlocks while holding a lock | A list source follows the shared actor template and does not build its own lock | C11  /  Code + Test |
| Private database tables gain or rename columns with host versions, and a list source that requires all columns stops reading on older versions (OpenCode 2.0.x `session_v2` lacks `time_busy`, the cold-start list fails) | A private-contract list source is designed per the [drift contract](design/read-layer.md#drift-contract-for-private-contract-resources): the required set is compressed to the semantic minimum (identification + layering), a missing optional degrades but still delivers, and a stop of reading is explicit | C12  /  To build  /  — |

### D. Process and Liveness

| Symptom | Rule | Anchor |
|---|---|---|
| After force-killing the agent, the card stays "working" forever | Check whether the agent process recorded on the turn (pid + start time) is dead; for a reliable probe signal, clear it on a single miss, for a flappy one, on two consecutive | D1  /  Code + Test |
| When the agent program has fully exited no session should be shown; with only the CLI open only those hanging in a terminal should be shown | Scan range = whether the agent program is running: GUI open means all are visible; CLI only means look at window holding; all closed means empty | D2  /  Code + Test |
| Installing hooks actually slows the agent (Codex with SessionEnd hooks makes switching sessions noticeably slower) | Before managing any hook, measure the cost on the host side | D3  /  To be measured |
| When SlashVibe starts it builds cards for all historical sessions within 24h on disk, and clears them a few seconds later (startup flash) | Disk records may only build "hidden candidates"; they are promoted to shown only after a live process or a real activity event is detected | D4  /  Test  /  T11 ✅ real chain + T12 ✅ fallback |
| A session opened in the GUI but not activated has no entry in the registry and is wrongly cleared (card frozen) | Desktop app running ∧ session in the GUI list → treated as alive | D5  /  Code + Test  /  T14 ✅ |
| Treating "we subscribed to it" as "the user has seen it" marks unseen things as read | Read counts only direct evidence of the user viewing (the diff of the unread state the GUI persists to disk); the first read builds a baseline silently | D6  /  Code + Test |

### E. Projection and Jump

| Symptom | Rule | Anchor |
|---|---|---|
| Codex's prompts carry a protocol wrapper header, which looks ugly when shown directly | The original text goes into Domain; the display layer strips it and recognizes only formats confirmed by samples, no speculation | E1  /  Test |
| AppleScript errors are silently dropped, so clicking jump does nothing and does not say why | Report errors truthfully; match terminals by tty; say so plainly when the target is not found, with no silent fallback | E2  /  Test |
| SlashVibe starts after the agent and misses the window-open event, so a live card cannot be jumped back to | Jump = push at startup + reverse lookup afterwards from the agent's own metadata; both safeguards are indispensable | E3  /  Test |
| When probing is half-open, all historical sessions within 24h become cards "without a jump target", shown but not actionable | Discovery must pass the session-level discovery condition (truly held by a process, or in a running GUI's list); a provider may not assemble anchors itself | E4  /  Code + Test |

### F. Installation and Environment

| Symptom | Rule | Anchor |
|---|---|---|
| Another tool rewrites the agent configuration and deletes our hook | Self-check and reinstall at every startup; do not preempt automatically on conflict | F1  /  Test |
| Boundaries of repeated install / uninstall | An installed hook stays; the relay is atomically overwritten from the app bundle each time; uninstall deletes only our own entries | F2  /  Test |
| Time-sensitive tests flake under parallel execution | Poll and wait, with a wait condition that holds only after the target transition completes (pitfall) | F3  /  Discipline |
| Making observe-only events blocking as well, so the agent waits for us on every step (Claude measured 30 seconds stuck on every step) | Only events that need our answer block; the event list is declared as data | F4  /  Code |

## Related

- Authority: [design.md](design.md)
- Related: [overview.md](overview.md)
- Related: [[modules/AgentMonitoring/design/codex-contracts]]
- Implemented by: `Sources/SlashVibeApp/Composition/AgentComposition.swift`
