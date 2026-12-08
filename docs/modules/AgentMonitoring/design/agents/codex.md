# Codex

How Codex fills in the twelve steps of [the process](../process.md). Codex has two entry points, the desktop app and the CLI, and only the desktop app has a write-back channel. The sections follow the steps of the process in the same order; where Codex supplies nothing, the section says so. The Codex-side protocol facts (method names, envelopes, correlation keys) are in [codex-contracts.md](codex-contracts.md).

Codex leaves four kinds of traces: rollout files, a SQLite database that holds the session list, titles and working directories, a global state JSON that says which sessions are unread in the GUI, and hooks in `~/.codex/hooks.json`.

## Facts in

### Hook installation

- **Configuration.** `~/.codex/hooks.json` holds the hooks; `~/.codex/config.toml` holds their trust state.
- **Events.** Eight are managed: `SessionStart`, `UserPromptSubmit`, `PreToolUse`, `PostToolUse`, `PermissionRequest`, `SubagentStart`, `SubagentStop` and `Stop`. Only `PermissionRequest` is blocking. `SessionEnd` is not installed: the desktop fires it on every session switch, and it slows switching down.
- **Trust.** Codex 0.129 and later skip an untrusted hook handler. When the user turns the Codex switch on, `CodexHookTrustWriter` writes the `trusted_hash` entries into `config.toml`, with idempotent edits. If Codex changes the hash format, recalibrate against the output of a manual `/hooks`.
- **Relay.** The hook relay is called on `state/codex-cli.sock`, a resident listener.

### Perception

| Channel | Discovery | Verdict |
|---|---|---|
| GUI (`com.openai.codex` running) | threads table of `~/.codex/state_<N>.sqlite` | Every unarchived session is held (the idle baseline), reliability `authoritative` |
| CLI (GUI not running) | `lsof -c codex` matches a process to a rollout file | A session whose file a CLI window holds is held with that process identity (pid + launch time, kind `cliWindow`), reliability `bestEffort`; every other session is absent |

- `CodexReachabilityDetector` is also the channel probe. It produces both channels and declares them GUI first, so the CLI result never competes with an open GUI. `MergingEvidenceSource` merges them; the verdicts are made by the shared `SessionLivenessScanner` and `LivenessReducer` (see [Liveness evidence source protocol](../mechanisms.md#liveness-evidence-source-protocol)).
- **TTY filter.** In CLI mode a process counts only when `ps` shows a TTY (`/dev/ttys<N>`). The GUI's resident `app-server` holds rollout files without a TTY and means no window.
- **One probe per round.** `CodexReachabilityDetector` is the probe owner: one `lsof` run and one desktop app lookup per round ([Process probes](../mechanisms.md#process-probes)). Discovery, the admission gate, the jump anchor, the liveness evidence and the token widgets read it, and `lsof` runs in GUI mode too.
- **Immediate probe.** Opening the Agent Island and activating the app each trigger one probe at once, instead of waiting for the next 3-second tick.
- **Session surface.** The listing discovery delivers the surface with `AgentPresenceClaim`: window held → `.cli` (also when the terminal host cannot be resolved, as `heldWithoutAnchor`); GUI running → `.gui`.

### Discovery

- **Index.** `CodexThreadsIndexOwner` opens the highest-versioned `~/.codex/state_<N>.sqlite` read-write, because a cleanly closed WAL database cannot be opened read-only, and issues only SELECT. FSEvents and a 3-second TTL drive it.
- **Listing.** `ORDER BY recency_at_ms DESC LIMIT 24`. The query has no archive filter: an archived row inside the top 24 is delivered with `isArchived`, and the ingress ends a tracked one and ignores the rest. Rows whose `thread_source` is `subagent` or `guardian_review` are dropped in Swift, after the limit. When `recency_at_ms` is 0, `recency_at` (seconds) is used.
- **Title and working directory** come from the same row: a non-empty `name`, else a non-empty `title`; and `cwd`. A schema without the `name` column is a drift: the owner stops delivering and reports it.
- **Record path.** A row's `rollout_path` is delivered as `recordPath` only while that file is on disk. Codex compresses an idle rollout to `<rollout>.jsonl.zst` and leaves the `.jsonl` path in the table; such a thread reaches the manifest without a record path, so nothing tails it and the token tracker leaves it alone. The path returns with the first reconciliation after the file is back.
- **Admission gate.** Nothing is discovered and nothing is evicted while neither the GUI nor a CLI window is open. With only the CLI open, the sessions followed are those whose file a window holds.
- **Discovery condition.** An unarchived session inside the 24-hour window. The window is measured on the listing `recency`, the time of the real turn start.
- **Anchor at discovery.** The anchor is computed once, here (see [User actions](#user-actions)).

**Follow.**

- Every listed session that passes the gate subscribes to the tail pool; there is no second cap and no paging.
- The eviction baseline of a tracked session is the later of the listing `recency` and the timestamp of the last turn boundary line seen in the tail (`task_started`, `turn_started`, `task_complete`, `turn_aborted`). Session context lines (`turn_context`, `thread_settings_applied`) do not renew, so a GUI reopen cannot keep a dead card alive.
- `evictStaleSessions` runs every 10 seconds and does nothing while the gate is closed.
- When a tracked thread delivers a new `recordPath` (resume, continue, compaction rename), the tail switches to the new file and the session is not rebuilt.

#### Known trade-offs

- A turn that started more than 24 hours ago is evicted and rediscovered at its next turn start.
- The anchor is computed at discovery only. A CLI window attached later (`codex resume`) gets none.
- A compaction rename makes the card flicker once: the old tail ends before the new path is delivered.

### Record reading

The rollout (`~/.codex/sessions/**/rollout-*.jsonl`) is read through the tail pool, starting at the last `task_started` or `turn_started` line. `CodexRolloutParser` turns each line into observations; `occurredAt` is the line timestamp.

| Rollout line | Observation |
|---|---|
| `session_meta` | Session descriptor fields; creates no session |
| `event_msg` `task_started`, `turn_started` | Turn `.started` |
| `event_msg` `user_message`, or `item_completed` `UserMessage` | Turn `.started` carrying the prompt; a `<send_user_message_question_reply>` envelope instead answers an async question |
| `event_msg` `agent_message`, or `item_completed` `AgentMessage` | Turn `.progress`; with `delivery: async` and `questions`, a question request |
| `item_completed` `CommandExecution`, `FileChange`, `McpToolCall`, `Extension` | Tool terminal: `status: "failed"` → `.failed`, otherwise `.ended`; the activity key is the item `id` |
| `item_completed` `Reasoning` | Ignored |
| `response_item` `function_call`, `custom_tool_call` | Tool `.started`; `request_user_input` builds a question request (`.sourceOnly`); `update_plan` builds a to-do list snapshot and a tool activity |
| `response_item` `function_call_output` | Tool `.ended`; the output of `request_user_input` resolves the question; an `agent_id` starts a subagent turn |
| `response_item` `message` with `role: assistant` and `<proposed_plan>` | Plan approval request, `.sourceOnly`, no options |
| `event_msg` `task_complete`, `turn_complete` | `.completed`, or `.failed` when an `error` object is present |
| `event_msg` `turn_aborted` | `.aborted`; the reason is not read |
| `turn_context`, `event_msg` `thread_settings_applied` | Approval policy, main thread only |
| Manifest `isArchived` | Session `.ended` |

- Both envelopes are parsed: the `event_msg` messages of Codex CLI before 0.149 and the `item_completed` items. The legacy `event_msg` tool and approval variants are not handled.
- `require_escalated` builds no approval. An approval comes from the hook `PermissionRequest` or from the desktop IPC snapshot.

**Approval level.**

| Source | Refresh | Values read |
|---|---|---|
| rollout `turn_context` | every turn | `approval_policy`, `sandbox_policy.type` (else `active_permission_profile.id` without the leading colon), `approvals_reviewer` |
| `event_msg` `thread_settings_applied` | session settings change | the same, from `thread_settings` |

`untrusted` → `askAlways`; `on-request` and `on-failure` → `autoWithExceptions`; `never` → `autoAll`; anything else → unknown. `approvalsAutoDecided` is true only for `never`. The sandbox policy goes into the raw values for diagnostics. Child threads emit no policy: Guardian review threads run `never` with a read-only sandbox, which is not a tier the user chose.

### Live events

`CodexObservationAdapter` maps the eight managed events into observations.

- A frame without `transcript_path` is dropped. It comes from the desktop's ambient suggestion sessions, which write no rollout.
- The turn identifier is `turn_id`. `PermissionRequest` carries no `tool_use_id`, so the adapter emits an `unbound:` key and `HookToolPermissionBinder` binds it to the `PreToolUse` of the same turn. That tool-permission pairing is the only pairing the Codex lane needs.
- The hook payload's `permission_mode` is decoded and not used; the approval level comes from the rollout.
- **Yield rule.** Codex declares `{gui: always, unknown: always, cli: autoDecidedOnly}` (`HookLanePolicy`): a GUI session's approval always yields to the desktop's own card, a CLI session's yields only when the session decides approvals automatically, and an unknown surface is treated as GUI. The rule is in [Hook lane yielding](../reduction.md#hook-lane-yielding).
- **What the yield filter skips.** The approval is dropped before the binder, the route registration and the delivery, so no card flickers. `require_escalated` builds no approval card. Sync questions and plan approvals keep their path.
- **A mode switch.** When a CLI session is switched to auto, the blocking hooks not yet submitted are released and their cards ended. A switch back to manual affects new requests only.
- **Failures.** An IPC failure restores no GUI blocking hook and neither approves nor denies. A Codex blocking frame that fails to parse, or has no writable input, returns with no decision. Each yield is logged as `hookLane.yielded`, with the surface.

## State

### Reduction

- Session = `session_id`; turn = `turn_id`; a tool activity = `tool_use_id`, or the item `id` for an `item_completed` tool item.
- A native desktop approval or elicitation takes `codex-ipc:int:<id>` or `codex-ipc:string:<id>` as request key, which keeps the JSON-RPC id type. Its `toolActivityKey` is a separate reference, so one tool can carry several approvals.
- An async question takes the message item id plus the question index, the protocol's own identity string.
- A subagent rollout file is read under its parent thread: the parent is the session, the file's own thread id is the subagent turn key.

### Judgment

- **Executor.** The process that sent the hook frame, taken from its ancestry chain.
- **Process query.** `ProcessStartTime.query` uses `proc_pidinfo`: `ESRCH` means gone, any other failure means unknown and is skipped.
- **Rebind.** A change of the GUI host identity is accepted as a rebind, because the app was reopened.
- **Abort.** Rollout `turn_aborted`, whatever its reason. The hook side has no abort signal: `SessionEnd` is not installed.
- **Failure.** `task_complete` or `turn_complete` with an `error` object. An empty `{}` counts.
- **Limit.** A turn replayed from the rollout carries no executor, so after a SlashVibe restart the zombie-turn check does not fire for it.

## Action

### Presentation

When the user attaches files, Codex wraps the submitted text in an attachment list that ends with `## My request:` or `## My request for Codex:`. Domain and Registry keep the original text. `AgentUserPromptDisplay` (the App projection layer) strips the wrapper for Codex by taking the text after the earliest of the two markers. Wrappers that are not confirmed are not stripped.

### User actions

| Request | Where it comes from | Capability |
|---|---|---|
| Command, file or network approval | Hook `PermissionRequest` (CLI), desktop IPC (GUI) | `writeBack` |
| Synchronous question (`request_user_input`) | Rollout; handle from the desktop IPC | Rollout `sourceOnly`, desktop `writeBack`, CLI read-only |
| Asynchronous question (`request_user_input_async`) | Rollout | `writeBack` through a steer; CLI read-only |
| Plan confirmation (`<proposed_plan>`) | Rollout | `sourceOnly`, no options |
| MCP tool approval (`mcp_tool_call`) | Desktop IPC | `writeBack`; the `session` tier when the request allows it |
| MCP form, identity check | Desktop IPC | `dismissOnly`: decline or cancel on the island; the form is filled in on the desktop |
| Extra permission grant, MCP login link, option picker | — | Not integrated; no card |

The contract of each row is in the [monitoring point catalog](codex-contracts.md#monitoring-point-catalog).

**JumpAnchor.**

- `ps eww` cannot read another process's environment, so the anchor is rebuilt from one `lsof -c codex -F pfn`: the CLI process, its TTY and the rollout files it holds. The host terminal is found by walking the parent chain with `ps -o ppid=`, over at most 12 hops.
- The reconstruction runs when the listing discovers a new session, in GUI mode too. The `ps` walk uses the same `CodexCLIWindowDetector` as the reachability detector.
- Terminal.app → `.appleTerminalTab(tty:)`; iTerm → `.iTermSessionByTty(tty:)`. Without a TTY both fall back to `.application(host)`. tmux v1 does not jump to the pane; ghostty, warp and wezterm jump to the application. The VS Code integrated terminal has no anchor (`heldWithoutAnchor`).
- Not held and GUI running → the GUI deep link, by session surface. It is never derived from a hook frame.
- After the process exits the anchor is kept. How a jump reports an invalid target is in [JumpAnchor](../perception.md#jumpanchor).

### Write-back

The desktop channel is the Unix socket `~/.codex/ipc/ipc.sock`, carrying 4-byte little-endian length-prefixed JSON. SlashVibe connects, sends `initialize`, then `follow`, and receives a snapshot of the pending requests and patches to it. SlashVibe never creates or takes over the socket.

**Synchronous question.** The rollout carries only the `call_id`; the write-back handle is the JSON-RPC request id in the desktop snapshot (`item/tool/requestUserInput`). When the snapshot's question id set equals the question keys of a pending `.sourceOnly` question, `CodexIPCRouteIngress` registers a route and replays one `.writeBack` observation. A mismatch stays `.sourceOnly` and is logged; there is no retry. The request id keeps its type, `String` or `Int`: an integer id sent as a string is dropped by the app-server although the router replies ok.

**Asynchronous question.** The answer is submitted as a steer (`thread-follower-steer-turn`). The card closes when every question has an answer; a submission closes it optimistically, and the turn's terminal state is the fallback.

**Native approvals and elicitations.** `CodexIPCApprovalIngress` follows every monitored Codex session that has an active turn, with its own follow lease on the shared `CodexIPCReplyClient`. A CLI session with no desktop owner receives nothing.

- **Closing basis.** A complete snapshot is accepted; a patch only from the same owner with a contiguous `baseRevision`. A request missing from a complete list resolves as `resolvedAtSource`. An omission in an increment, a disconnect, a revision gap and a parse error close nothing.
- **Recovery.** When synchronization is lost, the card stays, the route is revoked and follow is retried; a decision is never resent. A new snapshot restores only requests that were not submitted, and an old epoch cannot write back.
- **Methods.** Commands and files: `thread-follower-command-approval-decision` and `thread-follower-file-approval-decision` with `accept` or `decline`. MCP: `thread-follower-submit-mcp-server-elicitation-response`. Write-back is granted when `availableDecisions` contains `accept` and `decline` or `cancel`, and also when it is absent. `acceptWithExecpolicyAmendment` is not mapped.
- **Idempotency.** At most one submission is in flight per request. An RPC success means dispatched; a failure or an unknown result neither resends nor closes the card.

**Failures.** `socketUnavailable` and `connectionLost` map to `.routeUnavailable`: the capability is downgraded to `.sourceOnly` and the request stays pending. `submitFailed` maps to `.transportFailed`: pending and retryable. A connection reset revokes every IPC route and clears the attempted set, so routes are resolved again on the new connection. A reset that arrives while the lane is suspended revokes nothing, because deactivation has already revoked every route; it is logged as `connectionResetIgnored`. After `socketUnavailable` the same route is not attempted again.

## Runtime

### Side channels

- **Viewed signal.** `CodexGlobalStateOwner` is the only reader of `~/.codex/.codex-global-state.json`. `electron-thread-read-state-v1.unreadByIdentity` is Codex GUI's persisted unread set: a thread id that leaves the set between two reads is a viewed event. The first read builds the baseline and emits nothing. The file has no view time, so `viewedAt` is the observation time. FSEvents drive the owner, with a reconciliation every 10 seconds and a stat before every read. A missing file produces no events and is not an error.
- **Quota.** The Codex account quota is read from the app-server (`account/rateLimits/read`) every 60 seconds; the chain is in [Quota and usage observation](../system.md#quota-and-usage-observation-side-channel). `CodexCLILocator` is the one definition of the Codex CLI install locations; the trust writer and the quota client share it.
- **Token usage** is counted from the rollout lines observed while running (`SessionTokenUsageTracker`).

### Start, pause and exit

Nothing beyond the plane. Codex registers its manifest sources (the threads index and the global state), the rollout ingress and the evidence source as one plane.

## Resources

One row per resident read.

| Category | Resource | Supported feature | Integration | Driver |
|---|---|---|---|---|
| Process | `codex` CLI (`lsof` + ps TTY filtering) | CLI window holding, scan range switching, admission gate, jump reverse lookup | `CodexReachabilityDetector` (runs `CodexCLIWindowDetector`) | Liveness 3s + an immediate probe |
| Process | Codex desktop host (`com.openai.codex`) | GUI scan domain fully open, GUI running evidence | `AgentAppRunningDetector`, read through `CodexReachabilityDetector` | With the liveness probe |
| File | `~/.codex/sessions/**/rollout-*.jsonl` | Session discovery, turns and progress, task list, async questions, read-only approvals | `FileTailPool` → `CodexRolloutIngress` | Follow 3s; over-age eviction 10s (idles while the gate is off) |
| Database | `~/.codex/state_<N>.sqlite` threads table | Session list, titles, cwd, archive bit | `CodexThreadsIndexOwner` | FSEvents + TTL 3s |
| File | `~/.codex/.codex-global-state.json` | Viewed signal | `CodexGlobalStateOwner` | FSEvents + TTL 10s |
| Config | `~/.codex/hooks.json` + `~/.codex/config.toml` | Hook installation (8 managed events) + trust marker (including a read-only trust check) | `ProviderSpec` + `CodexHookTrustWriter` (idempotent `config.toml` edits; recalibrate hashes against manual `/hooks` output if Codex changes the format) | Startup self-check installs what is missing; 60s health patrol (drift / trust-invalidation self-heals, and if it cannot be fixed repeatedly the agent's switch is turned off automatically, a single agent's failure does not affect the other; CLI not installed = normal steady state, installed automatically once the config directory appears; trust pending = an in-design degraded state blocked by the version gate, recorded in the manifest as exempt from patrol and not counted as a failure, and verification resumes once re-assertion succeeds) |
| socket | `state/codex-cli.sock` | Hook live check-in | `HookTransport` | Resident listener |
| socket | `~/.codex/ipc/ipc.sock` (desktop app channel) | Native approval / question write-back, forms, quota push | `IPC/` lane (a disconnect only revokes the write-back capability) | Resident connection |
| Subprocess | codex app-server (stdio) | Quota observation | `CodexAppServerQuotaSource` | Resident subprocess + 60s |

Processes we launch: the relay `agent-hook-bridge` (shared by all agents, atomically overwritten from the app bundle at every launch) and the osascript subprocess used for jumping (shared).

## Related

- Related: [[modules/AgentMonitoring/design]]
- Related: [[modules/AgentMonitoring/design/agents/codex-contracts]]
- Implemented by: `Sources/SlashVibeInfrastructure/AgentMonitoring/ReadLayer/Codex/`
- Implemented by: `Sources/SlashVibeInfrastructure/AgentMonitoring/Providers/Codex/`
- Implemented by: `Sources/SlashVibeInfrastructure/AgentMonitoring/IPC/`
