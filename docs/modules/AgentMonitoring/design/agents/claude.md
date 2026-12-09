# Claude

How Claude fills in the twelve steps of [the process](../process.md). Claude Code runs in a terminal and inside Claude Desktop; the two leave different traces, so perception reads two channels and the jump anchor is inferred from both. The sections follow the steps of the process in the same order.

Claude leaves four kinds of traces: session records under `~/.claude/projects/` (one JSONL per conversation), the live-session registry under `~/.claude/sessions/` (which disappears when the process exits and tells which terminal process holds which session), the desktop app's session list files (an on-disk mirror of the GUI's sidebar), and hooks in `~/.claude/settings.json`.

## Facts in

### Hook installation

- **Configuration.** `~/.claude/settings.json`.
- **Events.** Thirteen are managed: `SessionStart`, `UserPromptSubmit`, `PreToolUse`, `PermissionRequest`, `Elicitation`, `ElicitationResult`, `PostToolUse`, `PostToolUseFailure`, `SubagentStart`, `SubagentStop`, `Stop`, `StopFailure` and `SessionEnd`. Only `PermissionRequest` is blocking. `Elicitation` and `ElicitationResult` are installed non-blocking, so an MCP form cannot be answered through a hook.
- **Relay.** The hook relay is called on `state/claude-code.sock`; the statusLine channel has its own listener on `state/claude-quota.sock`.
- **No hot reload.** A running Claude Code CLI session does not reload `settings.json`: a new CLI session is needed after hooks are installed or repaired.

### Perception

| Channel | Discovery | Verdict |
|---|---|---|
| GUI (`com.anthropic.claudefordesktop` running) | GUI Code list: `~/Library/Application Support/Claude*/claude-code-sessions/<account>/<org>/local_*.json` | Desktop running, list member and not archived → held by the agent program identity, reliability `authoritative`. When the app quits the probe is absent |
| CLI | Session registry `~/.claude/sessions/<pid>.json`, crossed with `pgrep -x claude` and the kernel start time | An entry that passes the headless filter with a live pid → held with that identity (kind `cliWindow`), reliability `bestEffort`; otherwise absent |

- `ClaudeReachabilityDetector` is also the channel probe. It produces both channels from the owner snapshots (`ClaudeSessionRegistryOwner.rawSnapshot()` and the union of the GUI store owners) and declares them with the registry first: `ProbeMerge.merge([cliResult, guiResult])`. `MergingEvidenceSource` merges them; the verdicts are made by the shared `SessionLivenessScanner` and `LivenessReducer` (see [Liveness evidence source protocol](../mechanisms.md#liveness-evidence-source-protocol)).
- **One probe per round.** `ClaudeReachabilityDetector` is the probe owner: one `pgrep -x claude` and one desktop app lookup per round ([Process probes](../mechanisms.md#process-probes)). The admission gate, the GUI discovery condition, the jump anchor, the liveness evidence and the token widgets read it.
- **Registry reconciliation probes for itself.** `ClaudeSessionRegistryOwner` runs the same `pgrep -x claude` once per reconciliation, outside the detector: a registry file event usually means a process that has just started, and a memoized process set would hide it until the next round.
- **Root fork.** An official login writes `Claude`, a custom third-party login `Claude-3p`. The candidate roots are these two, present or not, plus every existing `Claude*` directory. Each root has one `ClaudeGUISessionStoreOwner`; their entries are deduplicated by `cliSessionID`, and each snapshot is cut to the manifest limit by `lastActivityAt`.
- **A registry entry follows activation, not session life.** It is written when a session becomes active and is not removed at once when the user switches away, so an inactive GUI session may have no entry when SlashVibe starts. The GUI list is the second piece of evidence for that case.
- **Registry missing** (no `~/.claude/sessions`): the CLI channel reports `absent`, the same as a session no window holds, and the GUI channel still produces evidence. CLI sessions are then admitted only through hook events; GUI sessions are still admitted by the GUI list.
- **Registry unreadable** (entry files exist and none parses): the CLI channel reports `silent`, which merges to `frozen` for a session the GUI list does not hold, and the owner logs the reason once. A freeze that lasts past the frozen cap is closed out as absent (see [End and presence contact](../perception.md#end-and-presence-contact)).
- **List missing** (desktop app running, and no `claude-code-sessions` directory under any candidate root): the GUI channel reports `absent`, the same as a session outside the list, so a session whose CLI process has exited leaves the board. The desktop app has not written a list yet, or has moved it to a path that is not a candidate root; in the second case the sessions the GUI holds leave the board when their hold contact expires.
- **List unreadable** (a list directory is there and cannot be read): the GUI channel reports `silent`, and the owner logs the reason once.
- The CoWork list (`local-agent-mode-sessions/`) is outside the scan scope.

#### Headless entry filter

`ClaudeSessionHolding.isInteractive` rejects an entry in either of two cases; an unknown value passes.

- `kind` is `bg`, `daemon` or `daemon-worker`.
- `entrypoint` is `sdk-cli`, `sdk-ts` or `sdk-py`.

`entrypoint` is a verbatim copy of the environment variable `CLAUDE_CODE_ENTRYPOINT`. A `claude -p` started under the desktop app inherits `claude-desktop` and passes the filter. `kind` is written only when `CLAUDE_CODE_SESSION_KIND` is set, and a `-p` session leaves it `interactive`. The filter therefore blocks background task kinds and does not block a headless one-shot started from the desktop app.

Other rules of the same verdict:

- **PID reuse.** The entry's self-reported session start must not be more than 60 seconds earlier than the kernel start time of the pid. When either value is missing, the check is skipped.
- **Several matching entries.** The lowest pid is taken.
- **Drift observation.** `ClaudeSessionRegistryOwner` logs a warning once per unknown `entrypoint` or `kind` value and an info line once per new `version` value.

### Discovery

- **Sources.** The registry manifest and the GUI store manifest (FSEvents and a 10-second TTL; see [unified read layer](../read-layer.md)). `ClaudeTranscriptIngress` tails `~/.claude/projects/<munged-cwd>/<uuid>.jsonl`.
- **Admission gate.** Nothing is discovered and nothing is evicted while neither the desktop app nor a `claude` process is running.
- **Discovery condition.** A session is discovered when the registry holds it, or when the desktop app runs and the session is a GUI list member. The 24-hour window follows; a missing activity value is admitted, because the registry's hold outweighs time.
- **Launch writes are not activity.** The registry `updatedAt` also moves when the GUI opens an old session. Before admission the ingress compares it with the timestamp of the transcript's last real turn line.
- **Title.** `ai-title` or `custom-title` in the transcript; on discovery it is searched backwards through the file, past its head.
- **GUI-only members** (list entry with no `recordPath`) are discovered only while the desktop app runs. Their `occurredAt` is the store `createdAt`, else the discovery time. They are evicted by the manifest activity value, else by the discovery time; the archive flag is the only deletion marker.
- **Surface.** Set with the claim by the same decision as the discovery condition.
- **CLI history is not discovered**: the ingress enumerates no directory tree.

**Follow.**

- A transcript file that disappears ends the session. The archive flag ends only GUI-only sessions; a tracked transcript session retires by a liveness miss. A session past the window stops being tailed and is dropped without an event.
- A tracked session that was anchorless (`heldWithoutAnchor`) and later appears in the running GUI list gets one application anchor.

### Record reading

| Transcript line | Observation |
|---|---|
| `user` with a `promptId` whose `origin.kind` is `human` or absent | Turn `.started`; the turn key is the `promptId` |
| `assistant` `tool_use` | Tool or question `.started` |
| `user` whose content is a `tool_result` | Tool `.ended` |
| `toolUseResult.answers` | Resolves the `AskUserQuestion` |
| `assistant` with `stop_reason` `end_turn` and reply text | `.completed` |
| `user` prompt starting with `[Request interrupted by user` | `.aborted` |
| `ai-title`, `custom-title` | Session title |

- A tool result is also a `type: user` line. It is told apart by `message.content[].type`.
- A new session's header may have neither a title nor a working directory. The descriptor is then not emitted until tail lines fill it.
- Sidechain lines are skipped.
- Reading starts at the last line that starts a main turn (tool results, sidechain and interrupt lines excluded; offset 0 when none is found), so the latest turn is replayed with its own end state.
- The transcript carries no task list.

### Live events

- `ClaudeObservationAdapter` maps the thirteen managed events. `SubagentStart` and `SubagentStop` build the subagent turn and its activity; `PostToolUseFailure` and `StopFailure` end a tool or a turn as failed.
- `Elicitation` and `ElicitationResult` become a `.userAction` reminder with no write-back. `HookElicitationPairer` pairs the frames of one form batch.
- A ghost session, one whose only events are `SessionStart` and `SessionEnd`, was first observed on Claude ([anthropics/claude-code#23932](https://github.com/anthropics/claude-code/issues/23932)); the rule that keeps it off the card is in [Bookkeeping](../perception.md#bookkeeping).
- An `AskUserQuestion` is a question request with write-back, anchored to its tool activity.
- A frame without `session_id` is rejected with a diagnostic.
- **Yield rule.** Claude declares none: a hook approval always keeps the blocking connection and builds a card.
- **Executor.** Every observation of a frame carries the process that sent it, from the frame's ancestry chain.

**Approval level from the hook payload.** `permission_mode` is a field of most hook events. Every handled event that carries it appends an `.approvalPolicy` snapshot, except `Elicitation` and `ElicitationResult`; a mid-session switch is picked up by the next event that carries the field, and the reduction absorbs repeats. Claude has no reviewer concept, so the reviewer is always unknown.

| `permission_mode` | `ApprovalMode` |
|---|---|
| `default` | `askAlways` |
| `acceptEdits`, `auto` | `autoWithExceptions` |
| `bypassPermissions` | `autoAll` |
| `plan`, `dontAsk` | unknown |

## State

### Reduction

- Session = `session_id`; turn = `prompt_id` of a human user message; a tool activity = `tool_use_id`.
- A `PermissionRequest` carries no tool id: the adapter emits an `unbound:` key, and `HookToolPermissionBinder` binds it to the `PreToolUse` of the same turn by tool name and operation content. The request key then becomes that tool's `activityKey`.
- A question takes its native question id, else the question text, as key.

### Judgment

- **No file holding.** `claude` does not hold a transcript file handle, so holding by file cannot be used; the registry gives the pid instead.
- **Executor.** The process that sent the hook frame, from its ancestry chain.
- **End of a turn.** `assistant` with `stop_reason` `end_turn` and reply text is `.completed`. The transcript has no structured abort event; an interrupted turn simply has no `end_turn`.
- **Abort.** A `user` prompt that starts with `[Request interrupted by user`. The hooks add the real-time completion notice only.

## Action

### Presentation

`AgentUserPromptDisplay` passes Claude's prompt text through unchanged: no wrapper is confirmed for it. A session without a title shows the project directory name on the island.

### User actions

| Request | Capability |
|---|---|
| Tool or network approval (`PermissionRequest`) | `writeBack` |
| Question (`AskUserQuestion`) | `writeBack` |
| Plan approval (`ExitPlanMode`) | `writeBack` when the hook is blocking, else `sourceOnly` |
| MCP form or link (`Elicitation`) | `sourceOnly`: a reminder to the main window |
| Background input notification | Not integrated; no card |

#### Plan approval

- **Source.** A blocking `PermissionRequest` for `ExitPlanMode` becomes a plan approval request with write-back, anchored to the tool activity. `PreToolUse` arrives first with `tool_use_id`; `HookToolPermissionBinder` matches the same-turn `PreToolUse` by tool name and rewrites the anchor key. A non-blocking request is `.sourceOnly` with no options.
- **Plan body.** Claude Code 2.1.283 and earlier sent the plan in `tool_input.plan` (the captures under `Tests/Fixtures/AgentMonitor/replay/claude/`). 2.1.319 and 2.1.337 send `tool_input` empty: the plan is written to a file under `~/.claude/plans/`, and its path reaches the hooks only in the `PostToolUse` `tool_response.filePath`, after the decision. The request is built without a plan body ([reduction.md "Plan approval"](../reduction.md#plan-approval)).
- **Options.** SlashVibe's own catalog (`ClaudePlanApprovalOptions`): `auto`, `manual`, `revise` (takes feedback) and `reject`. `PlanApprovalSubmission` requires feedback for `revise` and forbids it for the others.
- **Reply.** `RelayResponseSerializer` writes `{"kind":"planApproval","responseOptionKey":…,"feedback":…}`. `auto` → `allow` with `updatedInput` and mode `auto`; `manual` → `allow` with `updatedInput` and mode `default`; `revise` → `deny` with the feedback as message; `reject` → `deny` with `interrupt: true`. `allow` must return `updatedInput`, which echoes `tool_input`; Claude ignores a bare `allow`. An empty `tool_input` echoes as `{}`, which 2.1.337 accepts for all four options. An unknown option key produces no reply.
- **Closing.** `PostToolUse` or `PostToolUseFailure` for `ExitPlanMode` resolves the request as `resolvedAtSource`. A successful write-back resolves it first.
- A reject on the desktop has the same effect as Esc in the CLI: the transcript shows `[Request interrupted by user for tool use]` and the turn ends as aborted.

#### JumpAnchor

**Push.** `ClaudeContextAnchor` builds the anchor from the frame: for `com.anthropic.claudefordesktop` an application anchor (`.claudeDesktopSession`), otherwise the terminal anchor of `TerminalContextAnchor`. Claude is the only agent that derives a GUI deep link from a hook frame.

**Back-inference** (`ClaudeTerminalAnchorResolver`), CLI first:

- **CLI.** The registry gives the session's pid; `lsof` gives the pty on fd 0, 1 and 2 (`/dev/ttys<N>`); `CodexCLIWindowDetector` walks the parent chain to the host terminal and builds the same anchor as for Codex. The verdict shares `ClaudeSessionHolding` with the liveness probe, and the live processes come from `ClaudeReachabilityDetector`.
- **GUI.** When the CLI does not hold the session and the desktop app runs, the session's `cliSessionId` is looked up in the GUI list; a member that is not archived gets `.application(.claudeDesktopSession)`. An unavailable registry does not block this branch.
- **Attachment.** The transcript ingress emits the anchor as persisted evidence when it discovers a session, running the resolver first and falling back to the GUI deep link. A session that cannot be resolved and is not in the GUI list (the VS Code integrated terminal) is `heldWithoutAnchor`.
- **Once.** The anchor is sought at discovery. An existing anchor is neither sought again nor replaced, and a terminal attached later is not picked up.

**Execution.** The anchor carries the `cliSessionId`. Before firing, `JumpAnchorExecutor` resolves it to the GUI `sessionId` through `ClaudeGUISessionStoreOwner.guiFireSessionID`; only a GUI `sessionId` focuses the existing session, and a `cliSessionId` would import a duplicate. It then opens `claude://resume`, whose handler activates Claude Desktop. When the id cannot be resolved the app is activated without a deep link; when firing fails the error is `hostUnavailable`.

### Write-back

Every write-back is the reply of the relay on the blocking hook connection.

- An approval reply carries the decision.
- For an `AskUserQuestion`, the reply carries the whole tool input: the relay echoes the original `tool_input.questions` and merges the answers in, because Claude rejects the answers alone.
- For a plan approval, see [Plan approval](#plan-approval). A success records the decision on the request.

## Runtime

### Side channels

#### Viewed signal

`ClaudeGUISessionStoreOwner` implements `SessionViewedSource`. It diffs `lastFocusedAt` in the `local_*.json` entries: the first read builds a baseline, and a later change emits one `SessionViewedEvent` to `SessionViewedFanout`.

#### Quota observation (Claude statusLine)

The 5-hour and 7-day windows come from the official [statusLine JSON](https://code.claude.com/docs/en/statusline#rate-limit-usage). When no recent complete push exists, the app reads the usage response that Claude Desktop has already cached. The chain ends in the shared `AgentQuotaCoordinator` (see [Quota and usage observation](../system.md#quota-and-usage-observation-side-channel)).

- **Chain.** Claude Code statusLine → the relay's `--statusline` mode → `state/claude-quota.sock` → `ClaudeStatusLineQuotaSource`. The transport reuses the hook envelope; a quota frame never reaches the session hook adapter.
- **Install.** `ClaudeStatusLineConfig` saves the user's original statusLine command inside its own command and chains it with `--forward-command`, so the original command keeps its stdin, stdout, stderr and exit code. Uninstall restores the original. A statusLine that someone else replaced in the meantime is left alone.
- **Data.** Only `session_id` and `rate_limits` are forwarded: `used_percentage` (0…100) and `resets_at` (Unix seconds) of `five_hour` and `seven_day`. `context_window` is context occupancy and is not used. A missing, invalid or already reset window is unavailable; an absent `rate_limits` keeps the latest observation; an empty object is an unavailable snapshot; malformed JSON produces nothing.
- **Cache.** `state/claude-quota-cache.json` (mode 0600, at most 16 KiB) holds the last observation without session ids or credentials, keyed by a SHA-256 of the data directory and the organization. Corrupt, unknown-version and expired windows are not restored; a transient read failure keeps the unexpired ones. The cache is checked at startup and every 15 seconds; a complete statusLine push from the last 120 seconds is preferred. Turning the switch off cancels the polling.
- **Desktop cache.** `ClaudeDesktopUsageCacheReader` reads the official usage response from Chromium Simple Cache v5 under `~/Library/Application Support/Claude/Cache/Cache_Data` (`*_0` files), with `plan-usage-history.json` beside it. The body is read only on a URL hit and is validated (EOF, SHA-256, CRC32, HTTP 200, Date); the content is identity or Zstandard compressed (`facebook/zstd`). Bounds per round: a 2 KiB URL, 64 KiB decompressed, 8192 files. The database is not rewritten.
- **Boundaries.** The reader opens no keychain, login file, token, cookie or conversation and makes no network request. `Claude-3p` has no official usage response, so its quota is unavailable (see [Claude Desktop userData directory forks by subscription form](../../../../pitfalls/claude-desktop-userdata-fork.md)).
- **Token usage** is counted from the transcript lines observed while running (`SessionTokenUsageTracker`).

### Start, pause and exit

Nothing beyond the plane. Claude registers the registry owner, one GUI store owner per root, the transcript ingress and the evidence source as one plane; the GUI store owners are also its viewed sources.

## Resources

One row per resident read.

| Category | Resource | Supported feature | Integration | Driver |
|---|---|---|---|---|
| Process | `claude` CLI (`pgrep -x`) | Admission gate, liveness holding, headless entry filtering, jump reverse lookup | `ClaudeReachabilityDetector` (runs `ClaudeProcessDetector`; the registry owner runs the same tool once per reconciliation) | Engine 3s + immediate |
| Process | Claude Desktop (`com.anthropic.claudefordesktop`) | GUI scan domain, GUI evidence, deep-link gate | `AgentAppRunningDetector`, read through `ClaudeReachabilityDetector` | With the liveness probe |
| File | `~/.claude/projects/**/*.jsonl` (session records) | Session discovery, turns and progress, token derivation | `FileTailPool` → `ClaudeTranscriptIngress` | Engine 3s follow; over-age eviction 10s (eviction idles while the gate is off) |
| File | `~/.claude/sessions/<pid>.json` (live-session registry, self-cleaning on exit) | Session list, liveness holding, jump reverse lookup | `ClaudeSessionRegistryOwner` | FSEvents + TTL 10s |
| File | `~/Library/Application Support/Claude*/claude-code-sessions/**/local_*.json` (GUI session list. The root forks by subscription form: the official login writes `Claude`, a third-party login (custom-3p) writes `Claude-3p`, and the two forms can coexist — one `ClaudeGUISessionStoreOwner` per root, with entries deduplicated across roots by `cliSessionID`) | Session list, GUI evidence, viewed signal, GUI deep link | `ClaudeGUISessionStoreOwner` (one per candidate root) | FSEvents + TTL 10s |
| Config | `~/.claude/settings.json` | Hook installation | `HookConfigInstaller` ProviderSpec | Startup self-check installs what is missing; 60s health patrol (drift self-heals, and if it cannot be fixed repeatedly the agent's switch is turned off automatically, a single agent's failure does not affect the other; CLI not installed = normal steady state, installed automatically once the config directory appears; running Claude Code CLI sessions do not hot-reload `settings.json` — open a new CLI session after installing or repairing hooks) |
| socket | `state/claude-code.sock` | Hook live check-in | `HookTransport` | Resident listener |
| socket | `state/claude-quota.sock` | Quota push (statusLine) | `ClaudeStatusLineQuotaSource` | Resident listener |
| File | `state/claude-quota-cache.json` | Restores the latest usage that has not yet reset after a restart; stores no credentials or sessions | `ClaudeQuotaCache` (exclusive to the source) | Source restores at startup; valid pushes are written atomically; withdrawn when the real reset time passes |
| File | `Claude/Cache/Cache_Data/*_0` and `Claude/plan-usage-history.json` (official-login root; custom-3p has no such data) | Official usage responses, real reset time, and organization anchor; login credentials are not read | `ClaudeDesktopUsageCacheReader` | 15s while the Claude integration is enabled; read-only, never sends requests |
| Hook event | MCP elicitation non-blocking hooks | Form / URL reminder jump-back (`.userAction`) | `HookElicitationPairer` (via `AgentMonitorBridgeIngress`) | With check-ins |

Processes we launch: the relay `agent-hook-bridge` (shared by all agents, atomically overwritten from the app bundle at every launch) and the osascript subprocess used for jumping (shared).

## Related

- Related: [[modules/AgentMonitoring/design]]
- Implemented by: `Sources/SlashVibeInfrastructure/AgentMonitoring/ReadLayer/Claude/`
- Implemented by: `Sources/SlashVibeInfrastructure/AgentMonitoring/Providers/Claude/`
