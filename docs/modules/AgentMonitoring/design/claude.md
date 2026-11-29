---
doc_type: architecture
status: accepted
project: slashvibe
scope: module
module: AgentMonitoring
tags:
  - agent-monitor
  - domain
---

# Part B2 Claude implementation

> This chapter answers the questions in [A2.7 onboarding checklist](perception.md#a27-new-provider-integration-checklist)
> (channel G / channel CLI / jump back-inference / abort signal), and records mechanism details and measured parameters.
> A new provider only needs to read its own chapter plus Part A.

## Perception channels fulfilled (A2 questions 1/2)

| Channel | Evidence source | Verdict |
|------|--------|------|
| G (GUI perception) | **GUI Code list membership**: `~/Library/Application Support/Claude*/claude-code-sessions/<account>/<org>/local_*.json` (non-archived; `cliSessionId` = transcript file stem. The root forks by subscription form: official login writes `Claude`, custom-3p writes `Claude-3p`; candidate roots = the two canonical roots (whether or not they exist) + existing `Claude*` variants, one owner per root, entries deduplicated across roots by `cliSessionID`) | Desktop app running (`com.anthropic.claudefordesktop`, `AgentAppRunStateSource` port) ∧ list member ∧ not archived → held by the GUI program (agent program identity, matching Codex GUI allow-all; when the app quits the probe turns absent, and the session is swept once the validity period expires) |
| CLI (terminal perception) | **Session registry holding**: `~/.claude/sessions/<pid>.json` (maintained by Claude Code itself, cleaned up when the process exits) × pgrep live-process set × kernel start time, **triple cross-validation** | Entry hit → held by the CLI channel (pid + start time, zombie-turn check applies) |

- Evidence is produced by `ClaudeEvidenceSource` (Infrastructure; combines the ingress mapping + registry
  reader + GUI list reader + `AgentAppRunStateSource`); all verdicts are made in the shared
  `SessionLivenessScanner` + `LivenessReducer` (see [A5 liveness evidence source protocol](mechanisms.md#liveness-evidence-source-protocol-determination-reduction)). When both pieces of evidence
  hit, registry holding takes priority (identity = the agent process executing that turn, so the zombie-turn check is more accurate).

- **A registry entry is an "activation-following" signal, not a session-alive signal**: the entry is written only when switching to a GUI session and is not cleared immediately on switching away. An inactive GUI session has no entry when SlashVibe
  starts, so relying on registry holding alone would remove it silently after absent ×2, and a hook-only empty session would freeze
  at READY. This is why the second piece of evidence in channel G is required.
- **Headless entry filter**: when `entrypoint` belongs to the SDK direct-connect family `{sdk-cli, sdk-ts, sdk-py}` and the
  registry's self-reported `kind` is in `{bg, daemon, daemon-worker}` (background task / daemon class), it is not
  treated as holding evidence; unknown values pass (blacklist strategy). The calibrated value domain was extracted from the claude 2.1.308 binary
  (a Bun single-file executable with embedded plaintext JS; anchor strings `Wbn`/`yG` and the registry writer `N2()`).
  Two key upstream facts: ① `entrypoint` is a **verbatim passthrough** of the environment variable `CLAUDE_CODE_ENTRYPOINT`
  — a `claude -p` spawned under the desktop app's process tree inherits the `claude-desktop`
  marker, which the SDK family cannot block (one-shot sessions spawned this way have slipped through the triple
  validation and appeared on screen); ② the writer writes the corresponding kind only when env `CLAUDE_CODE_SESSION_KIND` is explicitly
  bg/daemon/daemon-worker; `-p` one-shot sessions do not set this variable, so kind
  is always `"interactive"` — kind can block background-task classes but **cannot** block headless. Known gap
  (environment inheritance leaking through the desktop entrypoint) is pending: candidate criterion "`entrypoint` is
  `claude-desktop` / `claude-desktop-3p` and not a GUI list member → late admission after N probes" — the GUI store `local_*.json`
  is bookkept by the desktop app, so env pollution cannot forge it; not implemented.
- **Value-domain drift observation**: a registry entry whose entrypoint / kind falls outside the calibrated value domain → warning
  (the entry still passes); each new `version` field value → info (a new CLI version is on the scene, and the verdict
  calibration needs a recheck — rerun the binary extractor to verify the anchor strings). Reporting happens in the
  `ClaudeSessionRegistryOwner` reconcile path, deduplicated once per value.
- **Registry unavailable** (directory missing / all entries broken = version format change) → **channel narrowing**: the GUI
  list branch still produces evidence (a deterministic signal, decoupled from the registry), while the CLI channel for the other sessions self-reports
  `.silent`, which merges into `.frozen` — no death verdict during the freeze; if the freeze exceeds the limit continuously it is closed out as absent
  ([A5 liveness evidence source protocol](mechanisms.md#liveness-evidence-source-protocol-determination-reduction)),
  no broadcast is sent, and admission goes only through hook directEvent; admitted cards beyond the window stop reading and retire
  (criterion = manifest activity time, see [the unified read layer](read-layer.md), not mtime). Narrowing is expressed inside `ClaudeEvidenceSource` (the channel
  result self-reports), with no provider special-casing in the shared verdict layer.
- The CoWork list (`local-agent-mode-sessions/`) is an independent sandbox; the three chains are naturally independent,
  with zero code isolation.
- The resurrection ban is removed together with session-level evidence: registry holding (matched by sessionId against the entry) and GUI list
  membership (matched by cliSessionId) are both single-session evidence, so there is no risk of collective resurrection.

## Zombie-turn check landing (A2.4)

- claude **does not hold** a transcript file handle (lsof shows empty in measurement), so Codex's lsof holding
  detection does not apply.
- The criteria and execution are all in the shared layer ([A2.4](perception.md#a24-zombie-turn-check)): the CLI channel binds pid + kernel start time via the
  registry (i.e. the identity of the process executing that turn), and the binding fact triggers the check;
  once the probe port (`AgentAppRunStateSource`) is ready the same rule takes effect directly, with no Claude-specific
  logic.

## Persisted ingress (transcript)

- **Disk is the source of truth**: discovery goes through the registry source + GUI store source manifest stream ([the unified read layer](read-layer.md), FSEvents + TTL),
  and `ClaudeTranscriptIngress` consumes manifest entries to build cards from `~/.claude/projects/<munged-cwd>/
  <uuid>.jsonl` and tail incremental lines. File disappears / archived → `session.ended`;
  beyond the 24h activity window → stop tailing and drop from tracking (no event is sent; hiding is handled by the fresh-item rule of the display formula).
  CLI history is not provided (the [discovery responsibility split](read-layer.md#discovery-responsibility-split-by-session-entry-point):
  zero-tree enumeration is the conclusion, to be designed when there is a real need).
- **Session-level discovery domain (mirrors Codex `cliHeldPaths`, the carrier of the "discovery implies operable"
  invariant)**: below the process-level gate (a live process or the desktop app) there is a session-level discovery condition —
  registry holding (`ClaudeTerminalAnchorResolver.heldSessionKeys`, the same `ClaudeSessionHolding` verdict as anchor back-inference and
  liveness), or the desktop app running and the session being a GUI list member.
  On top of the discovery condition is the `SessionFreshnessPolicy` 24h activity window ([Parameters "scan window"](mechanisms.md#parameters)),
  a gate applied uniformly before the observation mode forks, to both transcript and GUI-only discovery — GUI list
  membership is a discovery condition and does not exempt the 24h activity window; stale sessions beyond the window build no card; a missing activity value is
  admitted by source (registry = holding outweighs time; GUI store = no better criterion for a zero-turn new session). The registry source's
  `updatedAt` includes launch writes (opening an old session in the GUI launches the host process and can slip an old session into the window) — before admission, verify against the timestamp of the last real turn line of the transcript
  (`SessionManifestEntry.lastActivityAt` semantic contract: a write that only refreshes file time must not
  pose as an activity value).
  With a half-open gate (only terminal claude alive, GUI not open), indiscriminately discovering transcripts from the last 24h builds cards that
  have neither an anchor nor a holder — when the GUI is opened later they are only kept alive by probing, and jump is permanently broken
  (measured bug). Registry unavailable → the CLI-mode registry manifest produces nothing (no discovery); the GUI
  list branch is an independent evidence plane and is not blocked. GUI-only discovery (list members with
  `recordPath == nil`) is also subject to the `guiRunning` gate: the GUI list file remains after the app quits and cannot
  serve alone as presence evidence; claim `occurredAt` = store `createdAt` (falls back to discovery time if missing,
  per the `AgentPresenceClaim` convention); GUI-only is also subject to over-age eviction (basis = manifest activity value,
  falling back to discovery time if missing); the archive flag is the only deletion marker on the list side, and hard deletion is closed out by liveness miss.
  For an already tracked
  `heldWithoutAnchor` session that later enters the running GUI list, one application
  anchor is added; otherwise the `tracked` short-circuit would leave the same bug in hosts such as the VS Code integrated terminal.
- Parsing facts: human `user` + `promptId` + `origin.kind == "human"`
  starts a turn (tool results are also `type:user` lines, but without `promptId` / `origin`, which is how they are told apart;
  turnKey = promptId); `assistant` `tool_use` starts a tool / question; `user`
  `tool_result` ends a tool, and `toolUseResult.answers` resolves AskUserQuestion.
  Titles come from `ai-title` / `custom-title` (fields are camelCase `aiTitle` / `customTitle`; on discovery
  `RolloutFileLocator` scans backwards for the last title line to fill it in). **Empty meta header**: a freshly created
  session's header may have neither title nor cwd; the descriptor requires at least one field, and if missing it is not emitted, waiting for
  tail lines to fill it in. Sidechain lines are embedded in the same file; they are not expanded.
- **Turn terminal state self-sufficient**: `assistant.message.stop_reason == "end_turn"`
  → `.completed`; an Esc interrupt line (`[Request interrupted by user…]`, promptId =
  the interrupted turn; measured `[Request interrupted by user for tool use]` / `[Request
  interrupted by user]`) → `.aborted` — isomorphic to Codex `task_complete` /
  `turn_aborted`. On discovery, unconditionally locate backwards the start of the last main turn and replay it (excluding
  tool_result / sidechain / interrupt lines; on failure fall back to 0).
  The Claude transcript has no structured abort event (verified by exhaustively enumerating type/subtype;
  `stop_hook_summary` / `turn_duration` are written only when hooks are installed and cannot serve as a general signal);
  an interrupted turn has no `end_turn`, so it is not misjudged as completed. Hooks are only responsible for real-time completion notification.
- Token: usage statistics belong to the read-layer consumer `SessionTokenUsageTracker` (subscribes to the manifest stream and tail pool
  shared with this ingress; late joiners count only new lines).

## JumpAnchor (push + back-inference)

**Push (hook path)**: `ClaudeContextAnchor` forks by `bundleIdentifier` —
`com.anthropic.claudefordesktop` → `.application(.claudeDesktopSession(sessionID: cliSessionId))` (same shape as `CodexContextAnchor` forking by bundle id); otherwise → `TerminalContextAnchor` (terminal anchor).

**Back-inference (E3)**: CLI first; if the CLI has no holding, fall back to GUI.

- **CLI back-inference**: the session registry gives session ↔ pid (the liveness verdict is already consumed) → lsof finds that process's stdio
  pty device (fd 0/1/2 attached to `/dev/ttys<N>`, measured; the same evidence plane as Codex reconstruction)
  → walk up the process tree to identify the host terminal → reuse Codex's reconstructed anchor mapping
  (`CodexCLIWindowDetector.resolveHost` / `reconstructJumpAnchor`). The verdict
  shares `ClaudeSessionHolding` with the liveness probe to prevent drift.
- **GUI fallback**: when the CLI has no holding, desktop app running ∧ cliSessionId in the GUI list (not archived)
  → `.application(.claudeDesktopSession(sessionID: cliSessionId))`.
  An unavailable registry no longer blocks the GUI branch (the GUI list is an independent evidence plane, the same source as liveness channel G).

Attachment point is isomorphic to Codex: when the transcript ingress manifest discovers a new session it emits `.jumpAnchor`
(persisted evidence; unknown sessions build no card). **Discovery is pairing**: after the discovery condition
(see §Persisted ingress, session-level discovery domain) passes, a holding session goes through back-inference (including the GUI fallback and the
"CLI first, jump to CLI" priority); a pure GUI list member gets a deep link constructed directly by the ingress (membership is the
discovery condition, so the target necessarily exists; no back-inference); the GUI-only discovery path is likewise paired with a deep link.
If back-inference fails and the session is not in the list (e.g. held by the VS Code integrated terminal) → honestly anchorless (`heldWithoutAnchor`
semantics: a live process is perceivable, but there is no precise jump target). **One-shot anchoring**: the anchor is sought at the moment of manifest discovery;
an existing anchor is neither re-sought nor replaced, and attaching mid-resume is not rechecked (the same trade-off as Codex). The only
upgrade is when a session that was initially `heldWithoutAnchor` later becomes "GUI running ∧ list member", in which case one
application anchor is added — this is missing → present and does not compete with the existing CLI priority. The anchor stays in the ended slot together with presence,
and a sweep-then-resurrect restores it as is.

**Execution (fire-only, cliSessionId → GUI sessionId resolution)**: the open-url handler of `claude://resume`
itself activates Claude and focuses the window (`V.show()/focus()` at the end), so no raise is needed —
Claude Desktop is a single-window Electron app with no per-session window to raise. The `sessionID` carried by the anchor
is the cliSessionId (the CLI-side identity key); before firing, the executor looks up the GUI store (`ClaudeCodeGUISessionStoreReader`)
and resolves it into the GUI `sessionId` (`local_<uuid>`, prefix stripped) before firing. Only a GUI sessionId hits
the dedup key of `importCliSession` (`local_ + <id>`; the GUI session's in-memory key is its `sessionId`)
and focuses the existing session; passing the cliSessionId triggers an import that creates a new one (producing a duplicate "General coding session" item,
confirmed by comparison). On resolution failure (store unavailable / entry missing)
→ degrade to activating the app without firing a duplicate; a fire failure reports `hostUnavailable`.

## Task list (TodoList)

Claude transcripts do not parse the task list (not wired); the domain types and reduction rules are general (see the
[Codex task checklist](codex.md#persisted-ingress-rollout)), to be wired in later on demand.

## Permission mode (refreshed per event)

`permission_mode` is a common hook field (the official docs note that not all events carry it). Any event carrying
this field appends an `.approvalPolicy` snapshot; SessionStart is just the earliest example. A mid-session switch of
permission mode (shift+tab / `/permissions` / Desktop UI) is refreshed
naturally by the next event carrying the field, and reduction absorbs duplicates idempotently. claude has no `approvals_reviewer` concept, so reviewer
is always `.unknown`. Six measured values: `default` → askAlways, `acceptEdits` →
autoWithExceptions, `bypassPermissions` → autoAll, `auto` →
autoWithExceptions (automatic inside the sandbox + escalate to a human, isomorphic to codex `on-request`),
`plan` → unknown (read-only planning, not approval semantics), `dontAsk` → unknown (semantics not verified in practice,
to be assigned a tier after one measurement, not guessed blindly).

To be measured: switch tiers once mid-session in a Claude Desktop embedded session and confirm the hook still carries
`permission_mode` (CLI semantics have been cross-verified by fixtures; Desktop is unverified).

## Plan approval

Claude `ExitPlanMode` goes through a blocking hook chain and can write back four response options (three map to native
options + the SlashVibe extension `reject`):

- **Source**: `PermissionRequest(ExitPlanMode)` blocking →
  `PlanApprovalAnchor.toolActivity(key: requestKey, toolName: "ExitPlanMode")`,
  `responseCapability = .writeBack`. `PreToolUse(ExitPlanMode)` arrives first carrying `tool_use_id`;
  `HookToolPermissionBinder` uses `anchor.toolName` to match the same-turn PreToolUse and rewrites
  `anchor.key` to `tool_use_id` (keeping toolName); requestKey is rewritten in sync. fireAndForget
  (non-blocking) → `.sourceOnly` (options empty).
- **Response options (SlashVibe catalog, four options; not extracted from communication content)**: `auto` / `manual` /
  `revise` (allowsFeedback) / `reject` (`ClaudePlanApprovalOptions`, copy in its own style).
  `PlanApprovalSubmission` forces a non-empty `feedback` for revise and forbids it for the other options (Domain validation);
  the written-back content is `{"kind":"planApproval","responseOptionKey":…,"feedback":…(optional)}`.
  `RelayResponseSerializer` translates by key: `auto` → `allow + updatedInput +
  setMode(auto)`, `manual` → `allow + updatedInput + setMode(default)`, `revise` →
  `deny + message=user feedback`, `reject` → `deny + interrupt:true` (= GUI reject /
  CLI ESC interrupt). ExitPlanMode is a "requires user interaction" tool (hooks reference: a bare allow
  has no effect), and allow must return `updatedInput` (echoing the plan/
  planFilePath of `tool_input` verbatim; without it Claude does not recognize the decision and the native dialog keeps waiting).
  An unknown / missing `responseOptionKey` → returns nil without translating (Let It Crash; it is not silently forced into a deny,
  to avoid masking corrupted communication content).
- **Closure**: `PostToolUse(ExitPlanMode)` → the adapter emits `.resolvedAtSource` (idempotent,
  covering both the native approval path and the write-back path); on a successful write-back the coordinator has already resolved first.

Native option copy and variants (looked up from the claude 2.1.237/2.1.245 binaries):

- The copy of options 1/2 switches by context variant: `exit-plan-resume` → "Yes, and use auto mode";
  `workflow` → "Yes, and switch to auto mode"; `plan-keep-context` →
  "Yes, auto-accept edits" / "Yes, manually approve edits"; the default assembles
  "Yes, and switch to <mode> for this session". The catalog takes the `exit-plan-resume` variant,
  which is not guaranteed to match the native UI verbatim (matching functional semantics is enough).
- Native option 3 is a compound option with an input box: label "No, keep planning" + placeholder
  "Tell Claude what to change" (shift+tab submits with feedback). The catalog's `revise` is exactly that
  feedback path (deny + message=user feedback); the native "keep planning with no feedback" submission carries no
  SlashVibe option, and the user acts in Claude's native UI.
- **GUI reject == CLI ESC** (transcript evidence: right after reject comes
  `[Request interrupted by user for tool use]` and the turn is interrupted; with option 3/revise the model continues).
  If the island needs an "interrupt" semantic in the future, the hook decision supports `deny + interrupt: true`.

## Quota observation (Claude statusLine)

The 5h / 7d windows receive the official [statusLine JSON](https://code.claude.com/docs/en/statusline#rate-limit-usage); when there is no recent complete push, the app only reads the official usage response already cached by Claude Desktop; it does not depend on login credentials. The chain's exit is the shared `AgentQuotaCoordinator` (see [system.md](system.md) Part C "Quota and usage observation" for the general chain).

- **Chain**: Claude Code statusLine → the shared relay's `--statusline` mode → the independent
  `state/claude-quota.sock` → `ClaudeStatusLineQuotaSource`. Transport reuses the v2 IPC
  envelope; usage is not sent to the session hook adapter and produces no session activity or completion events.
- **Data contract**: only `session_id` and `rate_limits` are forwarded; `used_percentage` of `five_hour` / `seven_day`
  is already 0…100, and `resets_at` is Unix seconds; `context_window` is
  context occupancy and must not be mixed in. A missing / invalid / already reset window is
  unavailable and is not filled in as 0%; absent `rate_limits` does not overwrite the latest observation, an explicit empty object produces an
  unavailable snapshot, and corrupted JSON produces nothing.
- **Onboarding lifecycle**: follows the Claude onboarding consent switch. On install the original statusLine command and
  options are preserved (the original config is saved in the managed command's comment and written atomically; uninstall restores it; if the user has replaced it, it is not overwritten),
  and the relay hands the complete raw stdin to the original command and preserves its stdout/stderr/exit code; forwarding does no
  terminal process probing, and when the app is not running or the connection is busy this push is skipped.
- **Local cache**: successful results are normalized and written atomically to `state/claude-quota-cache.json` (0600),
  without session IDs, raw account text or credentials; read at most 16 KiB; corrupted / unknown-version / already reset windows
  are not restored; a transient read failure keeps unexpired readings, and no fixed validity period is introduced.
- **Desktop cache reading**: `ClaudeDesktopUsageCacheReader` reads the official usage response in Chromium Simple
  Cache v5 under `~/Library/Application Support/Claude/Cache/Cache_Data` (the body is read only on a URL hit; EOF / SHA256 / CRC32 / HTTP
  200 / Date are validated; identity and Zstandard are supported — the pinned version of `facebook/zstd` is integrated
  via SPM); parsing is bounded (URL 2 KiB, decompression 64 KiB, at most 8192 candidate files per round), and the Desktop
  database is not rewritten.
- **Organization and window**: the cache and `plan-usage-history.json` both store SHA-256 hashes of the local directory and the organization identifier
  (schema 2), which must match the current organization anchor before restoring, preventing cross-account / cross-organization
  window backfill; quota takes `utilization` of `five_hour` / `seven_day` and the real `resets_at`.
- **Scheduling**: the local cache is checked at startup and every 15s with no quota network request; if a complete statusLine
  two-window push arrived within the last 120s it is preferred; after being disabled, polling is cancelled and late results are discarded.
- **Privacy and limits**: does not read the keychain, plaintext login files, tokens, cookies or conversations, and does not actively open
  pages; the custom-3p form (`Claude-3p`) has no official usage response, so unavailable is the expected result
  (for the directory fork see Claude Desktop userData directory forks by subscription form).

## Related

- Related: [[modules/AgentMonitoring/design]]
- Implemented by: `Sources/SlashVibeInfrastructure/AgentMonitoring/ReadLayer/Claude/`
- Implemented by: `Sources/SlashVibeInfrastructure/AgentMonitoring/Providers/Claude/`
