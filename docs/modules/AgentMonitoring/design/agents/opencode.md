# OpenCode

How OpenCode fills in the twelve steps of [the process](../process.md). OpenCode 2.x has a local background service (`opencode serve --service`) that holds all sessions and the agent loop; the TUI, `opencode run` and the web are clients. The event catalog and the field contract are in `OpenCodeObservationAdapter`, `OpenCodeHookPayload` and the templates in `OpenCodePluginTemplates`.

## Facts in

### Hook installation

- **Configuration.** Two plugin files in `~/.config/opencode/plugins/slashvibe/`: `server.js` subscribes to events inside the service, fills in fields and checks in through the relay; `tui.js` reports from each TUI which session it shows and where its terminal is, and runs the session-switch command for a jump.
- **Only the default config root.** `$OPENCODE_CONFIG_DIR` and `$XDG_CONFIG_HOME` overrides are not followed.
- **Driver.** The installer's plugin-file form: a file of the same name that carries no marker is refused, and only our own files are deleted. The startup self-check installs what is missing; the 60-second health patrol repairs by byte comparison.
- **Relay.** The plugin calls the relay on `state/opencode.sock`, once per forwarded event.

### Perception

- **One channel: the TUI viewers.** `tui.js` writes `<state>/opencode-viewers/<pid>.json` and deletes it on exit. `OpenCodeViewerRegistry` reads the records (pid + start time guards against reuse; stale records are cleaned up). A session that a live TUI shows is held, `bestEffort`.
- **One probe per round.** `OpenCodeReachabilityDetector` is the probe owner: one read of the viewer records and one service lookup per round ([Process probes](../mechanisms.md#process-probes)). Persistent discovery, the admission gate, the eviction gate and the liveness evidence read it. Jumping reads the viewer records directly, because it must act on the TUI of this moment.
- **Service.** `OpenCodeServiceDetector` finds the service with `pgrep -f "opencode serve"`, every 3 seconds with the liveness probe. No service means every session is `absent(authoritative)`.
- **No TUI, service running.** Discovered sessions report `absent(bestEffort)` and stay present only within the activity validity of live activity. After the last TUI closes, the hold clears after about three probe cycles. A viewers directory the TUI plugin has not written holds nothing. A directory that is there and cannot be read leaves the channel `silent`, and a record that cannot be read is left out and logged once.
- **Channel probe.** `OpenCodeReachabilityDetector` is also the channel probe, with one channel: the result is the shared decision on the read of the viewer records, and `MergingEvidenceSource` delivers it (see [Liveness evidence source protocol](../mechanisms.md#liveness-evidence-source-protocol)).
- **Executor.** The relay's parent process is the service process, so it is the executor of every turn: a killed service makes the zombie-turn check abort the turn.

### Discovery

- **Index.** Table `session_v2` in `~/.local/share/opencode/opencode.db`, read by `OpenCodeSessionIndexOwner`: title, working directory, archive bit and activity time (`max(time_busy, time_idle)`). Only `id` and `parent_id` are required; a missing optional column is empty. On 2.0.x without `time_busy` the activity time falls back to `time_idle`; a session missing both has no activity value and is skipped. Jumping does not read this database.
- **Cap.** At most 200 rows are delivered.
- **Admission gate: a live TUI exists**, including one parked on the home screen. The TUI has its own session list and can switch to sessions in any working directory: every unarchived session in the list's window is discovered and held by the TUI. With no TUI the list builds no card, and sessions come in through live frames.
- **Missing activity time** skips the row.
- **Child sessions** (a row with a `parent_id`) build no card; their turns hang under the parent's current turn.
- **Anchor at discovery.** Re-issued on every tick (see [User actions](#user-actions)).
- **Eviction.** Index TTL 3 seconds; over-age eviction 10 seconds, through the shared `PersistedSessionOwner` implementation ([unified read layer](../read-layer.md#unified-admission-and-lifecycle)). A live TUI is the gate: nothing is evicted for age while no TUI is open.

### Record reading

None. OpenCode is not followed through a session file, and nothing is replayed from the database: after a SlashVibe restart an in-progress turn waits for its next live frame.

### Live events

- `OpenCodeObservationAdapter` maps the plugin's frames. Each event carries its `sessionID`; the plugin adds a `slashvibe` supplement with the turn key, the tool name, the parent session and the parent turn key. A frame without `sessionID` is rejected, and so is a tool frame that arrives inside the plugin hot-reload window without a tool name.
- `session.execution.interrupted` is the interruption signal, a direct event (see [Judgment](#judgment)).
- **Yield rule.** None: an approval always keeps its blocking connection and builds a card.
- **First answer wins.** OpenCode's native approval still appears and a card is shown on the island. `permission.replied`, sent when any client answers, closes the card and ends the pending relay.

## State

### Reduction

Session = the OpenCode session id. A sub-agent is a child session: its turns are reduced under the parent's current turn, and it has no card of its own.

### Judgment

- **Executor.** The service process.
- **Abort.** The live event `session.execution.interrupted`, not a record.

## Action

### Presentation

The device screen does not show OpenCode sessions (`AgentMonitorDisplayProjection`). No prompt display rule.

### User actions

| Request | Capability |
|---|---|
| Approval | `writeBack` |
| Question, form | Read-only: the user goes back to OpenCode |
| Plan approval | None produced |

- **Deny** on the island is OpenCode's native `reject`: it ends every pending approval of the session and interrupts the turn.
- **`always`** has no Domain expression and is not offered.
- Forms whose `sessionID` is `"global"` are ignored.

**JumpAnchor.** The anchor comes only from reverse lookup: `TerminalJumpAnchor.openCodeSession(host:sessionID:)`. It cannot be pushed, because the terminal fields of a relay frame belong to the service process and describe the terminal where it was first started, not the TUI's.

- For discovered and TUI-shown sessions an anchor is re-issued every 3 seconds through `AgentPresenceClaim.persistedJumpAnchorObservation`; the reducer ignores a repeat. A session brought back by live frames gets its anchor from being shown.
- **Host.** The TUI showing the session, else the TUI that switched most recently.
- **Execution.** The executor selects the TUI again by the same rule, locates the terminal, writes the switch command, and reports `.targetNotFound` when no TUI has an identifiable terminal. The TUI pid and tty are not stored in the anchor, because they change with every session switch.
- **Dependencies.** The hard dependencies on OpenCode are the TUI routes `router.current()` and `router.navigate()`. `session.root` only attributes a child page to its top-level session; when it cannot be read, the child id is recorded and the jump still works.

### Write-back

An approval is answered by `ctx.permission.reply`, called inside the service process: not over HTTP, and without the service password. A question or a form has no write-back.

## Runtime

### Side channels

None: OpenCode has no quota source, no viewed signal and no token usage.

### Start, pause and exit

Nothing beyond the plane. OpenCode registers the session index owner, the session ingress and the viewer registry as one plane.

The plane starts with the user's consent, like every agent that has hooks, and OpenCode has no switch: Settings shows no row for it, because the device screen shows none of its sessions ([Presentation](#presentation)). Until the device screen can show them, a user cannot turn OpenCode on: in an installed app the consent set never contains it, so the plugins are never written and the plane never starts.

## Resources

One row per resident read.

| Category | Resource | Supported feature | Integration | Driver |
|---|---|---|---|---|
| Process | Background service `opencode serve` | Liveness (service absent = all sessions absent); the relay's parent process is the turn executor | `OpenCodeServiceDetector` (`pgrep -f`), read through `OpenCodeReachabilityDetector` | With the liveness probe, 3s |
| File | `<state>/opencode-viewers/<pid>.json` (written by the TUI plugin, deleted on exit) | Jump (anchor, TUI selection, switch command `<pid>.cmd.json`), holding evidence, persistent discovery, the admission and eviction gates | `OpenCodeViewerRegistry` (pid + start time guards against reuse); discovery, the gates and liveness read it through `OpenCodeReachabilityDetector` | Engine 3s (`opencode.viewers`, `opencode.liveness`) |
| Database | `session_v2` in `~/.local/share/opencode/opencode.db` | Session list for persistent discovery | `OpenCodeSessionIndexOwner` → `OpenCodeSessionIngress` | TTL 3s; over-age eviction 10s |
| Config | `~/.config/opencode/plugins/slashvibe/{server.js,tui.js}` | Plugin installation (templates embedded in `OpenCodePluginTemplates`) | ProviderSpec plugin-file form | Startup self-check installs what is missing; 60s health patrol self-heals by byte comparison |
| socket | `state/opencode.sock` | Live check-in, approval write-back | `HookTransport` | Resident listener |

Not read: the two `service.json` files (they contain the service password), SSE `GET /api/event`, and the database `event` table.

Processes we launch: the relay `agent-hook-bridge` (shared by all agents, atomically overwritten from the app bundle at every launch) and the osascript subprocess used for jumping (shared).

## Related

- Related: [[modules/AgentMonitoring/design]]
- Implemented by: `Sources/SlashVibeInfrastructure/AgentMonitoring/ReadLayer/OpenCode/`
- Implemented by: `Sources/SlashVibeInfrastructure/AgentMonitoring/Providers/OpenCode/`
