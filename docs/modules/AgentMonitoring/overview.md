# AgentMonitoring module contract

AgentMonitoring reduces three kinds of traces left by coding agents — hook and plugin events, session files and caches on disk, and process liveness probes — into one snapshot, `AgentMonitorSnapshot`, and writes the user's decisions on a card back to the agents. This page is the entry point of the module. It keeps the responsibilities, the pipeline and the display formula. The process itself is in [design/process.md](design/process.md): twelve steps, each with the part that is the same for every agent and the part the agent supplies. Every rule has one home in the [design.md](design.md) chapter family, and this page links to it.

The device screen is the user-facing surface; Agent Island is a debug surface. What each surface shows and offers today, and which agent supports which request, is in [support-status.md](support-status.md).

## Responsibilities

AgentMonitoring integrates four agents: Claude Code, Codex, OpenCode and Grok Bot. A fifth agent adds one chapter and one column; the shared rules stay as they are (see [How to add an agent](design/process.md#how-to-add-an-agent)). It reduces each agent's live events and on-disk records into one `AgentPresence` per session: which sessions are present, what each is doing, and whether it is waiting for a user decision. The code lives in `Sources/SlashVibe{Domain,Application,Infrastructure}/AgentMonitoring/`.

The card list holds only sessions the user can see: those listed in the agent's desktop app, or running in a terminal. It does three things for the user:

- **See.** A card shows the session's current turn and whether it waits for the user. The Agent Island card also shows the tools, subagents, task list, approval level and quota.
- **Act.** A request that has a write-back channel is answered on a card and written back to the agent; a request without one is shown read-only, and the user jumps back to the agent. Which surface offers which request is in the [display-surface table](support-status.md#display-surfaces).
- **Jump back.** `JumpAnchor` takes the user from a card to the terminal tab or desktop session it belongs to.

### Pipeline

The diagram shows the flow as the code sees it. Read as a process, it is twelve steps in four phases, facts in, state, action and runtime, in [the process](design/process.md).

```mermaid
flowchart LR
    Hook["Hook and plugin events"] --> In["AgentMonitorBridgeIngress"]
    In --> C
    Files["Session files and caches<br/>(unified read layer)"] --> C
    Probe["Liveness probes<br/>one round every 3 s"] --> C
    C["AgentMonitorCoordinator<br/>reduce, execute effects, publish"] --> S["AgentMonitorSnapshot"]
    S --> Screen["Device screen"]
    S --> Island["Agent Island (debug)"]
    Island -->|"approve, answer"| W["Writeback chain"]
    W --> Agent["Agent"]
```

- **Hook chain.** The agent's hook calls the relay `agent-hook-bridge`; a frame that needs the user's decision waits on the relay for the reply. `HookTransport` receives frames, `AgentMonitorBridgeIngress` validates the lane, decides the approval yield, pairs frames and registers write-back routes, and the agent adapter turns a frame into an `AgentObservation`.
- **File tailing.** The unified read layer gives each physical resource one owner, and business code only subscribes to shared streams. The session manifest (capped by the agent's list source, most active first) decides the discovery scope. A discovered session receives its jump anchor at once (`AgentPresenceClaim`), and incremental reads fill in the content.
- **Liveness probing.** Every 3 seconds each session gets exactly one merged verdict.

> [!NOTE]
> **Why there is frozen**: it means "this probe did not see clearly" — some probe channel did not cover this session this time, and no channel saw it held.
>
> For example, Claude has a CLI channel (reading the `~/.claude/sessions/` registry) and a GUI channel (reading the desktop app session list). When the registry directory cannot be read, the CLI channel reports silent as a whole for that probe, and the session running in a terminal is left with only the GUI channel saying "not seen". Treated as absent, it would be judged ended and removed a few seconds later. A blind spot is not evidence of absence, so the two are merged into frozen: the verdict pauses in place and does not declare death.

Two pure-function reducers own the two axes, content and presence. `AgentMonitorCoordinator` (an actor, serial) reduces route losses first, then the inputs one by one, executes the effects together and publishes the snapshot once. Quota and token usage go through an independent channel (`AgentQuotaCoordinator`) and stay out of `AgentMonitorSnapshot`.

### Document map

| Scope | Question it answers | Document |
|---|---|---|
| Entry | Chapter map and glossary | [design.md](design.md) |
| Process | The twelve steps; at each step what is shared and what the agent supplies | [design/process.md](design/process.md) |
| Agents | What each agent fills in, one column per agent | [agent-matrix.md](agent-matrix.md) |
| | How one agent fills the steps, section by section | [design/agents/codex.md](design/agents/codex.md), [design/agents/claude.md](design/agents/claude.md), [design/agents/opencode.md](design/agents/opencode.md), [design/agents/grok-bot.md](design/agents/grok-bot.md) |
| | The Codex-side protocol facts | [design/agents/codex-contracts.md](design/agents/codex-contracts.md) |
| Status | What each agent and display surface supports today | [support-status.md](support-status.md) |
| Shared rules | Which sessions are shown; how presence and end are judged | [design/perception.md](design/perception.md) |
| | How observations reduce into `AgentPresence`; how requests build a card, close and write back | [design/reduction.md](design/reduction.md) |
| | Engineering means and constants reused across agents | [design/mechanisms.md](design/mechanisms.md) |
| | How physical reads converge into "one resource, one owner" | [design/read-layer.md](design/read-layer.md) |
| | What an agent registers with the runtime | [design/data-plane.md](design/data-plane.md) |
| System | How the targets work together and what the end-to-end chain looks like | [design/system.md](design/system.md) |
| Testing | Target design of end-to-end testing, not in place yet | [end-to-end-testing.md](end-to-end-testing.md) |

## Core Contract

### Display formula: present ∧ fresh

- **Present = not ended ∧ (within the probe validity ∨ within the activity validity).** A probe that reports alive refreshes the probe validity. Its length follows the signal's reliability: 6 seconds for an authoritative signal, 9 seconds for an external probe (best effort, such as `lsof`), so it takes 2 or 3 consecutive absent probes to expire. A live activity event refreshes the activity validity (5 minutes). An existence declaration (file discovery, `SessionStart`) opens a candidate record only and is no presence evidence, so a ghost session can never be present.
- **Two judgment clocks.** The probe validity is computed on the probe clock; the activity validity and freshness on the content clock (`latestInputAt`). While frozen, the probe clock stops at the freeze start and declares no death; only a continuous freeze beyond the cap is treated as absence.
- **End and revival.** `endedAt` is written only by an explicit end on the source side (`SessionEnd`, archiving, or the session file disappearing; content is kept). Expiry is not persisted: "both windows have passed" is what `PresenceFacts` computes against the judgment clocks. A probe alive after the expiry keeps the session present, and a live event rebuilds the whole record; a record read from disk cannot.
- **Candidates are never shown.** A candidate that never obtained presence evidence and has left the window is swept after each input.
- **Fresh = the last activity is within 24 hours** (DEBUG builds relax it to 7 days; a missing value counts as fresh). The discovery window and the stop-tailing window share one criterion, `SessionFreshnessPolicy`.
- **The producer gate** (whether the agent program is running) is a resource decision; the formula guarantees what is shown.

### Data model

```text
AgentPresence
├── session: SessionDescriptor          title and working directory; live values that follow the manifest stream
├── turns: [TurnID: Turn]               the main turn and its subagent turns; at most one main turn
│   ├── taskPrompt · progress · todoList
│   ├── executor                        the agent process running the turn (pid + launch time), or nil
│   ├── activityLog                     tools and user-input requests; `inputInbox` is its unresolved projection
│   └── state                           working | completed | failed | aborted
├── promptHistory                       the latest 5 main-turn prompts
├── jumpAnchor: JumpAnchor?
├── approvalMode · approvalsReviewer · rawApprovalPolicy      the approval-level snapshot
└── surface                             GUI | CLI | unknown; feeds hook yield and the GUI jump anchor
```

`UserInputInbox` is a read-only projection of the unresolved requests in `TurnActivityLog`, not a second copy of state. The normalization of agent-native identities is in [design/reduction.md](design/reduction.md#identity-and-ids).

### Key mechanisms

- **Zombie-turn check.** A working main turn records the agent process that runs it (pid and launch time, from the hook frame's ancestor chain). When that process is dead, the turn is declared aborted. A failed query is skipped, and a turn with no process record is closed when a new main turn replaces it.
- **Hook yield.** Each agent declares, per session surface, whether a hook approval steps aside for the agent's own approval flow. Codex declares the rule for its surfaces; the other agents declare none (rule: [Hook lane yielding](design/reduction.md#hook-lane-yielding)).
- **Writeback semantics.** A request resolves only when the write-back succeeds; a failure leaves it pending. The write-back capability is revoked only when the route is invalid. For a native desktop approval (authority `.source`) a successful write-back means delivery only, and the card closes when the request leaves the desktop's pending list.

> [!NOTE]
> **Why the zombie-turn check exists**: turn state is derived from observations, and process death produces none — a force quit or a crash writes neither rollout nor hook. After a force quit and reopen, the session's presence is restored, yet this turn never receives an input that could change it, and the card stays on working. The derivation is in [design/perception.md](design/perception.md) under "Zombie-turn check".

> [!NOTE]
> **Why yielding**: yield closes this blocking hook connection and writes no decision, so Codex runs its own approval flow; an empty response means "no decision", not approval. In a desktop session the app shows its own native approval; a hook that intercepted the request would hide it from the user and leave a card nobody waits on. An auto-mode session has nobody to answer, and a blocking hook waiting for a person hangs the agent. The rule matrix is in [design/reduction.md](design/reduction.md#hook-lane-yielding).

## Related

- Authority: [design.md](design.md)
- Related: [design/process.md](design/process.md), [agent-matrix.md](agent-matrix.md), [support-status.md](support-status.md)
- Related: [[modules/AgentMonitoring/design/agents/codex-contracts]]
- Implemented by: `Sources/SlashVibe{Domain,Application,Infrastructure}/AgentMonitoring/`; assembled in `Sources/SlashVibeApp/Composition/AgentMonitorComposition.swift`, with one registration per agent in `AgentRegistration.swift`, `DisplayComposition.swift` (the display side)
- Tests: `Tests/SlashVibeLogicTests/App/AgentMonitor/` and `Tests/SlashVibeTests/AgentMonitor/`, unit tests flat and integration tests under `Integration/` in each. In the hostless target those drive a real socket, real files through FSEvents or the real clock; in the hosted target they are the scenarios under `Integration/`: the hook lane's, driven by the packaged relay; the display side's, which carries a question onto the real screen firmware through the simulated device and answers it with the device's keys; the runtime's suspend and resume; and the Claude data plane's, which replays a captured transcript. The end-to-end slice, the packaged app with the real `claude` CLI against a mock model, lives under `Tests/E2E/` (`./Scripts/testing/run_e2e.sh`); replay fixtures under `Tests/Fixtures/AgentMonitor/replay/`
