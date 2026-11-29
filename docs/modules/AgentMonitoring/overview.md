---
doc_type: architecture
status: accepted
project: slashvibe
scope: module
module: AgentMonitoring
tags:
  - agent-monitor
---

# AgentMonitoring module contract

The sole reader entry for Agent Monitor. Source of truth in code: `Sources/**/AgentMonitoring/`; the sole authority for the rule text is the [design.md](design.md) chapter family. This document keeps only responsibilities, capability surface, structure diagram and display formula; rule details always link to the chapters.

> Display surface: the user-facing display surface is the device screen (the physical screen and the "simulated device" window, via
> `AgentMonitorDisplayProjection` projecting the same snapshot). The Agent Island panel on the Mac app side is a
> debug tool: toggled by the switch in Settings › Developer (`agentIsland.enabled`, off by default) and
> not presented in regular builds; the UI-side descriptions of it in this module all refer to that debug surface.

## One-line responsibility

Reduce real-time Claude / Codex hook events and on-disk session files (rollout / transcript) into one snapshot (`AgentPresence`): which sessions are present, what they are doing, and whether they are waiting for a user decision; the user's approve / answer / jump on an island card is sent back to the agent through the writeback chain.

## The three things it does for the user

1. **See**: the island shows in real time the agent sessions currently visible to the user (listed in the GUI, or run by some CLI process) — the card shows the in-progress turn, tools and subagents, task list, approval level and quota.
2. **Act**: approvals / questions / plan confirmations are submitted on the island and written back to the agent; forms with no writeback channel are shown read-only and jump back to the original app.
3. **Jump back**: `JumpAnchor` jumps from the island card back to the corresponding terminal tab or GUI session.

### Current capability comparison

Users meet five kinds of things to handle in an agent session. The table below answers one question: when this happens, can the island card act on the user's behalf directly?

| | Tool approval | Sync question | Async question | Plan confirmation | MCP form / authorization |
|---|---------|---------|---------|---------|---------------|
| Claude Code (CLI and desktop share one core) | Actionable | Actionable | — | Actionable | Read-only |
| Codex CLI | Actionable | Read-only | Read-only | Read-only | Not integrated |
| Codex GUI | Actionable | Actionable | Actionable | Read-only | Actionable |
| OpenCode (TUI / `opencode run` / Web, same background service) | Actionable | Read-only | — | — | Not integrated |
| Grok Bot (desktop App, read-only cache) | — | — | — | — | — |

Grok Bot is integrated as a read-only source: its local cache is read, each bot is one session with only the latest turn and jump back, and no writeback; for the profile see [providers.md](providers.md) "Grok Bot profile".

Meaning of statuses: **Actionable** = submitted on the island and the result sent back to the agent; **Read-only** = display + jump, with the action done back in the original app; **Not integrated** = the form has been confirmed to exist but is not yet supported; **—** = the provider has no such mechanism.

Channels and rationale for each column (for event details see [codex-contracts.md](design/codex-contracts.md) C01–C13):

- **Tool approval**: Claude and Codex CLI manual mode (approval level) decide via hook output; Codex CLI auto mode yields (yield = no card is created and the hook writes no decision, letting Codex take its own approval flow); Codex GUI creates a card from the native request and submits via the desktop interface, and the hook always yields.
- **Sync question**: Claude returns the answer via hook; Codex GUI submits via the desktop interface, and the CLI has no desktop channel so the user answers in the terminal.
- **Async question**: only Codex has this mechanism, with questions delivered asynchronously along with messages; GUI writes back via `thread-follower-steer-turn` (partial submission per question is valid, and the card is closed only when all questions are answered), and CLI is read-only.
- **Plan confirmation**: Claude offers a four-option writeback; the Codex desktop does not accept an externally initiated plan-confirmation IPC method, so there is no writeback path and it stays read-only.
- **MCP form / authorization**: Codex is integrated — desktop writeback for the form and tool-approval families, and IPC snapshot card creation (tool approval is Approve on the island, forms jump to the main window); Claude uses the non-blocking elicitation hook, only reminds and jumps back, and the action is completed on the Claude side.

## End-to-end structure

```mermaid
flowchart TB
    %% ══ Producer side: Infrastructure — produces only evidence + resource decisions, writes no Presence bookkeeping ══
    subgraph INF["Infrastructure producer side: produces only evidence + resource decisions, writes no Presence bookkeeping"]
        subgraph H["H · hook chain: Transport → BridgeIngress → Adapter"]
            F0["hook frame arrives (connectionID · blocking frame suspended awaiting reply · frame carries the sender process ancestor chain)"]
            D1{"① Frame valid?<br/>lane config · schema parsing · required fields"}
            X1["🚪 X1 Reject whole frame + diagnostic<br/>record only frameID + reason · no degrading to .described<br/>blocking → release connection"]
            DY{"② Approval yield? (declared per lane by Composition, default never · only Codex is configured non-never)<br/>gui / unknown → always yield · cli → auto mode only<br/>no record is treated as unknown = GUI, erring on the safe side<br/>Claude lane never yields"}
            Y1["🚪 Y1 Yield: filtering happens before the binder<br/>not entering the binder · no card · no route registered<br/>blocking returns empty stdout to the relay"]
            D2["③ Cross-frame pairing: ToolPermissionBinder · ElicitationPairer<br/>④ Executor identity: the relay's direct parent process in the ancestor chain → each observation's Turn.executor"]
            D3{"⑤ writeBack request<br/>atomically register route to connectionID (whole batch)"}
            X2["🚪 X2 Route conflict rejects the whole frame<br/>the request is already bound to another live connection<br/>this frame's connection is not released — the original connection answers the request"]
            OK1["Deliver coordinator.ingest (batch)<br/>blocking ∧ zero routes → release connection"]
            D4["⑥ After each frame delivery + after each snapshot publish: auto mode ∧ policy yields<br/>release the hook approval routes already registered for that session<br/>synthesize direct resolvedAtSource into reduction"]
            D5["Disconnect: remove all routes of that connection<br/>one ResponseRouteUnavailable per route into reduction"]
        end

        subgraph T["T · file-tailing ingress + manifest owner (star-shaped reading: resource → owner → shared stream)"]
            UNI["Manifest universe: bounded delivery · each provider picks its own boundary mechanism (cap 24)<br/>Codex threads = SQL activity descending LIMIT 24 · Claude GUI store = enumerate then top-N<br/>Claude registry = live-process structural boundary, no top-24<br/>hitting the cap logs truncation · manifest = display scope = tailing scope"]
            D6{"⑦ Discovery window?<br/>activity ≥ now−24h (DEBUG 7d)<br/>missing activity value: Claude = admit · Codex = skip"}
            D7{"⑧ Discovery predicate (tool-reachable domain + session-level conditions)<br/>Codex: lsof holding ∨ GUI running<br/>Claude: registry holding ∨ GUI running ∧ list member"}
            X3["🚪 X3 Not discovered / out of window stops tail<br/>no card · no tail attached · no reduction event emitted<br/>all tools off does not evict (program-level gate)<br/>untracked: file disappears, wait for manifest re-delivery<br/>tracked: file disappears ends the tail → emit ended"]
            CLAIM["Discovery pairs immediately AgentPresenceClaim:<br/>anchorable / heldWithoutAnchor + started / descriptor / surface<br/>started / descriptor use the session's real start time (fall back to discovery if missing)<br/>anchor / surface use discovery time · surface carries only definite values<br/>→ persistedObservations · startTail"]
        end

        subgraph E["E · liveness evidence sources → SessionLivenessScanner (unified tick engine driven at 3s · probeOnce immediate probe)"]
            D9["⑨ Channel three-valued → ProbeMerge merge (evidence source exit)<br/>exactly one MergedLiveness per session per tick:<br/>held → alive (identity + reliability follow the bound channel)<br/>fully covered absent → absent (take the most conservative reliability)<br/>any silent and no held → frozen"]
            X4["🚪 X4 Omitted / whole source unavailable<br/>an omitted session gets zero updates this round<br/>source unavailable = zero broadcast for the whole round"]
        end
    end

    %% ══ Reduction side: Application — bookkeeping only, display is given by a derived formula ══
    subgraph APP["Application reduction layer: bookkeeping only, display derived by formula"]
        C["C · AgentMonitorCoordinator (actor, serial)<br/>routeUnavailable first, then reduce one by one<br/>execute effects → publish snapshot · no decision duties"]

        subgraph R1["R1 · Content axis: AgentObservationReducer (pure function · split into files by payload domain)"]
            DEC{"Content admission decision (pure query)<br/>previously contacted ∧ not currently present (ended)?"}
            X5["🚪 X5 Cannot reopen: persisted replay / earlier than expiry /<br/>duplicate ended / policy snapshot / surface<br/>→ ignore(.stale | .duplicate) · content sealed"]
            REOPEN["direct reopen: delete both rows → rebuild the whole entry from the new record<br/>an activity message present on reopen · a SessionStart-only reopen is still a candidate"]
            DA{"Has a content row?"}
            CREAT["Open a content row = candidate:<br/>started / descriptor / jumpAnchor / turn / activity<br/>writes no presence fact"]
            X6["🚪 X6 Non-existence declaration first (ended / policy / surface)<br/>→ ignore(.stale) · no card"]
            MERGE["Content merge: Priority = occurredAt + evidence<br/>at equal time direct &gt; persisted<br/>keep / replace / same priority different content → reject"]
            SESS["session: started → duplicate · descriptor / anchor by priority (terminal anchor always overrides GUI)<br/>policy by orderingStream in-stream clock · surface LWW<br/>ended: candidate → remove without trace · previously contacted → hand to the presence axis to write endedAt"]
            TURN["turn tree: at most one main turn · subagent turns independent · one turnStates per turn<br/>same turn started → fill only nil fields · new main turn → replace + withdraw old card<br/>terminal accepts only late progress within endedAt · does not return to working<br/>completed → aborted reclassification exception (persisted) · aborted force-closes running tool<br/>finalization: pending → resolvedAtSource + drain (completed planApproval is an exception)"]
            ACT["activity: a terminal turn lets through only late terminal states of existing tools<br/>tool started never declares an approval resolved (no tombstone)<br/>tool terminal ∧ pending approval (.toolOrSource) → resolvedAtSource + drain<br/>tool terminal first → stash awaiting started · resolution first → stash awaiting request<br/>async questions accumulate per question · card closed only when all are answered"]
            FACT["Presence fact selection (this axis keeps no books):<br/>non-stale ∧ direct ∧ turn / activity → activity contact<br/>sourceEnd → source-side end · others → advance only the content clock"]
        end

        subgraph R2["R2 · Presence axis: LivenessReducer → PresenceReducer + Domain PresenceFacts (the only place for bookkeeping)"]
            PIN["PresenceInput: contact / probe / sourceEnd / tick"]
            DD{"Content row exists?<br/>probe also passes a binding guard: CLI pid change does not override · checkedAt monotonic"}
            X7["🚪 X7 Ignore (no bookkeeping)<br/>the decision clock still advances · closing-out still runs"]
            ALIVE["alive: refresh holding contact (clears freeze) + binding identity<br/>GUI identity change = restart and rebind · every acceptance runs the zombie-turn check"]
            OTHER["absent: clears only the freeze (contact decays in place)<br/>frozen: records the start of continuous freeze (not seen does not mean dead)<br/>contact: refresh activity contact (fact time never goes backward)<br/>sourceEnd: write endedAt (sole writer, written only if later than the latest contact)"]
            CLOCK["Two decision clocks: the content clock follows all input · the probe clock follows only liveness<br/>window = (reliability threshold + 1) × 3s (authoritative 6s / external probe 9s) · activity window 5min"]
            SWEEP["After each input, settle (index close-out):<br/>candidate sweep (never contacted ∧ out of window → delete record)<br/>a tick with no input → clock does not move, no sweep"]
            GEN{"Zombie-turn check: working main turn ∧ executor (pid + start time) known?"}
            GENK["Declare dead: reuse .aborted terminalization<br/>resolve pending + drain + completion card (via gate) · idempotent<br/>query gone / start time mismatch means dead; unknown / no record → skip"]
            DONE["Bookkeeping complete (no effect)"]
        end

        WR["Writeback chain (Coordinator.submit → writebackPort)<br/>resolve only on writeback success · failure stays pending<br/>.source: desktop ack counts only as delivery → request stream closes the card<br/>route invalid → downgrade to sourceOnly · async question → optimistic reflow"]

        subgraph IDX["IDX · AgentPresenceIndex (two-table join · no state machine)"]
            F["Display formula (derived · read-only):<br/>display = present ∧ fresh<br/>present = previously contacted ∧ ¬(endedAt &gt; latest contact) ∧ (holding window ∨ activity window)<br/>the holding window follows the probe clock latestProbeAt · stops at its start while frozen (continuous freeze beyond the cap is treated as absent)<br/>fresh = lastActivityAt ∈ content-clock window (missing = fresh)<br/>expiry = endedAt ?? the latest contact's computed expiry (not persisted)"]
            PH["Phase view: candidate (never projected) / present / ended<br/>phase is not a stored state — computed from the two-table join"]
        end

        G["G · DisplayEffectGate (before/after difference of the display set)<br/>upsert ⟺ shown after ∧ (shown before ∨ this one is direct)<br/>removeCompletion passes ⟺ shown before (a withdrawal produced by the reducer)<br/>leaving display ∧ main turn terminal → gate synthesizes a replacement withdrawal<br/>drain passes as is"]
    end

    S1["S1 · Snapshot: registry.shownPresences (the only projection outlet)"]
    CN["Completion card / withdraw stream: CompletionNotifier (before snapshot publish)"]
    UI["Island UI / device dashboard (each projects the same snapshot again)"]

    F0 --> D1
    D1 -->|"No"| X1
    D1 -->|"Valid"| DY
    DY -->|"Yes"| Y1
    DY -->|"No"| D2
    Y1 -->|"Filtered batch"| D2
    D2 --> D3
    D3 -->|"Conflict"| X2
    D3 -->|"Success"| OK1
    OK1 -->|"observation batch"| C
    OK1 -.->|"After each frame is delivered successfully"| D4
    D4 -->|"Synthesize direct resolvedAtSource"| C
    D5 -->|"routeUnavailable"| C

    UNI -->|"Per manifest item"| D6
    D6 -->|"No"| X3
    D6 -->|"In window"| D7
    D7 -->|"Holding ∨ GUI∧member"| CLAIM
    D7 -->|"CLI mode, no holding"| X3
    CLAIM -->|"persistedObservations"| C

    D9 -->|"alive / absent / frozen (stamp checkedAt)"| C
    D9 -.->|"Omitted"| X4

    C -->|"observation"| DEC
    DEC -->|"Ended ∧ cannot reopen"| X5
    DEC -->|"Ended ∧ direct ≥ expiry"| REOPEN
    DEC -->|"Present ∨ never contacted"| DA
    DA -->|"No record"| CREAT
    CREAT -.->|"ended / policy / surface"| X6
    DA -->|"Has record"| MERGE
    REOPEN -->|"Replay this one after the whole-entry reset"| MERGE
    MERGE --> SESS & TURN & ACT
    MERGE --> FACT

    C -->|"liveness event"| PIN
    FACT -->|"PresenceInput"| PIN
    PIN --> DD
    DD -->|"No"| X7
    DD -->|"alive"| ALIVE
    DD -->|"absent / frozen / contact / sourceEnd"| OTHER
    PIN -->|"tick: no fact"| CLOCK
    ALIVE --> CLOCK
    OTHER --> CLOCK
    X7 --> CLOCK
    ALIVE -.->|"Binding fact boundHost"| GEN
    GEN -->|"Hit"| GENK
    GEN -->|"Miss"| DONE
    CLOCK --> SWEEP
    SWEEP -.->|"Delete ghosts"| F

    SESS & TURN & ACT --> F
    ALIVE & OTHER -.->|"Write presence fact"| F
    F --> PH
    F -.->|"Display set before/after difference (each reduction)"| G
    G --> S1
    G -.->|"Completion card / withdraw card"| CN
    GENK -.->|"Completion card (via gate)"| G
    S1 --> UI
    UI -.->|"Approve / answer"| WR
    WR -.->|"Route invalid / optimistic reflow"| C

    N1["Holding decision is provider-specific:<br/>Claude = registry interactive-entry blacklist (bg / daemon / sdk-* excluded, unknown let through)<br/>∧ pgrep live process ∧ kernel start time guards against PID reuse (60s tolerance) · take the smallest PID of several · external probe bestEffort<br/>+ GUI list member (desktop app running ∧ not archived, authoritative 1 connection)<br/>Codex = GUI running (authoritative, all unarchived) · lsof window holding (external probe, TTY filtered)"]
    D9 -.- N1
    N2["Activity value scope: Codex = threads.recency (advances only when a real turn starts, loading/touching does not advance)<br/>Claude registry updatedAt includes GUI launch writes, so before admission it is validated with the timestamp of the last real turn in the transcript<br/>mtime is used only for stat-first incremental reads, not for death decisions"]
    D6 -.- N2
    N3["orderingStream: a policy snapshot with a stream marker is compared only with the in-stream clock<br/>(cross-source times are not comparable) · surface LWW has no priority bookkeeping"]
    SESS -.- N3
    N4["Known calibration: direct events of headless claude -p can reach the screen<br/>(the registry writer defaults to interactive) · Domain has no session-type concept"]
    DA -.- N4
    N5["Read-layer bypass (does not enter Presence):<br/>read signal = GUI on-disk diff (Codex unreadByIdentity disappears / Claude lastFocusedAt changes)<br/>→ SessionViewedFanout → device 0x26 (firmware not implemented, not sent for now) + Island debug unread<br/>token bookkeeping = the same manifest stream + tail pool → monthly table"]
    UNI -.- N5

    classDef exit fill:#fee,stroke:#c33,color:#900
    classDef note fill:#fffbe6,stroke:#d4b106,color:#7a5d00
    classDef fact fill:#efe,stroke:#3a3,color:#161
    class X1,X2,X3,X4,X5,X6,X7,Y1 exit
    class F,PH,DONE fact
    class N1,N2,N3,N4,N5 note
```

Three production inputs (for detailed rules see [design/perception.md](design/perception.md) and [design/read-layer.md](design/read-layer.md)):

- **hook chain**: the agent's hook is turned into frames by the `agent-hook-bridge` relay (a blocking frame is suspended on the relay side awaiting writeback) → `HookTransport` → `AgentMonitorBridgeIngress` (lane validation, approval yield, cross-frame pairing, writeback route registration) → the provider adapter produces `AgentObservation`.
- **File tailing**: the unified read layer (star-shaped — one owner per physical resource, business only subscribes to shared streams) delivers the session manifest (per provider at most 24 entries in descending activity) → discovery window and discovery conditions → `AgentPresenceClaim` pairs on discovery → tail increments. Leaving the window only stops reading and emits no event.
- **Liveness probing**: each probe (3-second interval) produces exactly one merged verdict per session, carrying a unified probe time.

> [!NOTE]
> **Why there is frozen**: it means "this probe did not see clearly" — some probe channel did not cover this session this time, and no channel saw it held.
>
> For example, Claude has a CLI (reading the `~/.claude/sessions/` registry) and a GUI (reading the desktop app session list) channel. When the registry directory cannot be read, the CLI channel reports silent as a whole for that probe, and the session running in a terminal is left with only the GUI channel saying "not seen" — if treated as absent, it would be taken as ended and removed a few seconds later. A blind spot is not evidence of absence, so they are merged into frozen: the verdict pauses in place and does not declare death.

Two pure-function reducers on the reduction side handle the content axis and the presence axis; `AgentMonitorCoordinator` (actor, serial) first reduces route invalidations, then reduces observations one by one, executes the effects together and publishes once. Quota / token go through an independent channel (`AgentQuotaCoordinator` → quota projection) and do not enter `AgentMonitorSnapshot` (see [design/system.md](design/system.md) Part C).

## Display formula: present ∧ fresh

Which sessions are shown is answered by one derived formula (for the glossary and full derivation see [design/perception.md](design/perception.md) A1–A2):

- **Present = not ended ∧ (within probe validity ∨ within activity validity)**. Being probed as alive refreshes the probe validity (its length follows signal reliability: authoritative signal 6 seconds, external probe (best-effort, such as lsof) signal 9 seconds, i.e. it expires only after 2 or 3 consecutive absent probes); receiving a real-time activity event (direct) refreshes the activity validity (5 minutes). An existence declaration (file discovery, `SessionStart`) only opens a candidate record and does not count as presence evidence — a ghost session structurally is never present.
- **Two decision clocks**: probe validity is computed on the probe clock, and activity validity and the freshness term on the content clock (`latestInputAt`); during frozen the probe clock stops at the freeze start and does not declare death, and only a continuous freeze beyond the cap is treated as absent.
- **End and revival**: the sole writer of `endedAt` is an explicit source-side end (SessionEnd / archive eviction, content retained); expiry is not persisted — "both validities have passed" is the computed result of `PresenceFacts` relative to the decision clock. A probe alive no earlier than expiry continues presence, and a direct event reopens the whole entry; a persisted record cannot reopen it.
- **Candidates are never shown**: a candidate that never obtained presence evidence ∧ is out of the window is deleted by the sweep after each probe.
- **Fresh = lastActivityAt ∈ 24h window** (DEBUG relaxes to 7d; missing is treated as fresh); the discovery window and the stop-reading window use the same criterion, single source `SessionFreshnessPolicy`.
- The producer gate (whether the agent program is running) is a resource decision, and display correctness is guaranteed by the formula.

## Data model

```text
AgentPresence
├── SessionDescriptor (title / working directory, live values refreshed with the session manifest stream)
├── JumpAnchor? (session-level jump anchor)
├── approvalMode / approvalsReviewer / rawApprovalPolicy? (approval level snapshot)
├── surface (session form: GUI / CLI / unknown, consumed uniformly by hook yield and GUI deep-link anchors)
└── Turn? (the latest serial main turn — the top-level turn initiated by a user prompt; subagent turns are associated to it via the derived tool, and the UI projects only the main turn)
    ├── userPrompt / TurnProgress / TodoList?
    └── TurnState: working | completed | failed | aborted
```

`UserInputInbox` filters unresolved Approval / Question from `TurnActivityLog`; it is not a second copy of state. For the normalized mapping of provider-native identities (session / turn / subagent / derived tool) see [design/reduction.md](design/reduction.md) A3 "Identity and ID".

## Key mechanisms at a glance

For the full rules see [design/reduction.md](design/reduction.md) A4; only the three mechanisms most likely to prompt "why" are listed here:

- **Zombie-turn check**: a working main turn recorded the agent process that runs it (pid + start time, from the hook frame ancestor chain) and that process is dead → declare this turn aborted; a query failure is conservatively skipped; a turn with no process record is closed out by replacement with a new main turn.
- **Hook yield**: decided by session form — `.gui` and `.unknown` (GUI erring on the safe side) always yield, `.cli` yields only in auto mode; Claude never yields.
- **Writeback semantics**: resolve only on writeback success, failure stays pending; the writeback capability is explicitly revoked only when the route is invalid; for a native desktop approval (authority `.source`) a successful writeback only means delivery, and the card closes only when the request disappears from the desktop pending list.

> [!NOTE]
> **Why the zombie-turn check exists**: turn state is entirely derived from observations, and process death produces no observation — a force quit or crash writes neither rollout nor hook. So a WORKING session on the Island, after you force-quit the agent and reopen it, has presence restored as it was, yet this turn never receives input that could change it, and the card stays on WORKING. For the full derivation see [design/perception.md](design/perception.md) A2.4.

> [!NOTE]
> **Why yielding**: yield = close this blocking hook connection and write no decision, letting Codex take its own approval flow; an empty response means "no decision", not approval. In a GUI session the desktop app pops up its own native approval, and if the hook intercepted the request, the user would not see the approval in the app and SlashVibe would be left with a card no one waits on; an auto-mode session has no one to answer, and a blocking hook waiting for a human would hang the agent. For the rule matrix see [design/reduction.md](design/reduction.md) "Hook lane yield".

For the module responsibility table and the division of labor among the four targets see [design/system.md](design/system.md) (Part C).

## Further reading

| Document | When to read |
|------|--------|
| [design.md](design.md) | Design text entry: chapter map + glossary (visible sessions / reduction invariants / implementation mechanisms / unified read layer / provider contract / Codex rules / Codex external contract / Claude / system collaboration) |
| [providers.md](providers.md) | Reference when integrating / upgrading a provider (feature × paradigm, provider resource profiles, acceptance checklist, resident read ledger) |
| [design/codex-contracts.md](design/codex-contracts.md) | Codex external contract catalog (C01–C13) and response chains; read first when troubleshooting missed reports or hung approvals |

Tests and fixtures:

- Adapter / reducer harness: `Tests/SlashVibeLogicTests/SlashVibeTests/AgentMonitor/`
- Hook replay fixture: `lab/agent-monitoring/fixtures/replay/<provider>/hook/`
- Maintainer entry (fixture capture, scenario walk-through): `lab/agent-monitoring/`, not on the main reading path

## Related

- Authority: [design.md](design.md)
- Related: [providers.md](providers.md)
- Related: [[modules/AgentMonitoring/design/codex-contracts]]
- Implemented by: `Sources/SlashVibeDomain/AgentMonitoring/`
- Implemented by: `Sources/SlashVibeApplication/AgentMonitoring/AgentMonitorCoordinator.swift`
