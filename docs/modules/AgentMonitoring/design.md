# AgentMonitoring design: chapter map and glossary

This file is the entry point of the AgentMonitoring design. The design is split into chapters under [`design/`](design/), and those chapters are the sole authority for the domain rules: to change a rule, change its chapter first, then the code and the tests. This file keeps the chapter map, the glossary and the maintenance rules, and carries no rule text. The reader entry is [overview.md](overview.md) (the contract summary); the integration profiles are in [agent-matrix.md](agent-matrix.md) and the support status in [support-status.md](support-status.md). The source of truth in code is `Sources/**/AgentMonitoring/`.

## How to read

Start with [the process](design/process.md). It has twelve steps in four phases. Each step states its shared part and links to the rules, and lists what the agent supplies. To see how one agent fills the steps, read its chapter: the sections are the steps, in the same order. To compare the agents at one step, read that row of the [agent matrix](agent-matrix.md).

The shared rules are in the agent-independent chapters. They do not change with the agent, and a difference between agents is never written there.

A rule is cited by file and section name, never by a number, in documents and in code comments alike.

## Chapter map

| Chapter | Scope | Sections | Question it answers |
|---|---|---|---|
| [design/process.md](design/process.md) | The process | Facts in: hook installation, perception, discovery, record reading, live events. State: reduction, judgment. Action: presentation, user actions, write-back. Runtime: side channels, start, pause and exit. How to add an agent | Which steps the flow has; at each step what is shared and what the agent supplies |
| [design/perception.md](design/perception.md) | Shared rules | First principle: the visible session set (display formula, three-layer adjudication, why no single agent's implementation can be taken as the principle); derivation rules (bookkeeping, end and presence contact, revoking an end, zombie-turn check, JumpAnchor, abort) | Which sessions are shown; how presence and end are judged; what the authoritative signals for jump and abort are |
| [design/reduction.md](design/reduction.md) | Shared rules | Pipeline and observation (sender process ancestor chain); model; identity and IDs; session, turn, activity; requests; plan approval; approval mode; hook lane yielding; dual-source lifecycle; writeback | How observations reduce into presence; how requests build a card, close and write back |
| [design/mechanisms.md](design/mechanisms.md) | Shared rules | File read abstraction, disk write amplification control, hook installation, startup / pause / exit, liveness evidence source protocol, parameters, persistence | Engineering means and numeric constants reused across agents |
| [design/read-layer.md](design/read-layer.md) | Shared rules | Star structure, four kinds of shared streams, title rules, discovery responsibility split, unified tick engine and read scope, token usage counting, unified admission and lifecycle, owner vocabulary, resident read ledger, drift contract for private-contract resources | How physical reads converge into "one resource, one owner; business only subscribes to streams" |
| [design/data-plane.md](design/data-plane.md) | Shared rules | Data-plane bundle, liveness evidence owner, hook lane declarations, ordering stream, where an agent is registered, onboarding criterion | What an agent registers with the runtime, in code |
| [design/agents/codex.md](design/agents/codex.md) | Agent | The twelve steps, then its resources | How Codex fills each step |
| [design/agents/claude.md](design/agents/claude.md) | Agent | The twelve steps, then its resources | How Claude fills each step |
| [design/agents/opencode.md](design/agents/opencode.md) | Agent | The twelve steps, then its resources | How OpenCode fills each step |
| [design/agents/grok-bot.md](design/agents/grok-bot.md) | Agent | The twelve steps, then its resources | How Grok Bot fills each step |
| [design/agents/codex-contracts.md](design/agents/codex-contracts.md) | Agent | Four entry points; monitoring point catalog; messages and auxiliary events; approval chain; sync and async questions; plan confirmation; MCP elicitation; cross-channel correlation; current limits; verification basis | What the Codex-side external mechanisms look like; what to recheck after a version upgrade |
| [design/system.md](design/system.md) | System | Module responsibility table, bridge ingress, persisted ingress, outbound, quota and usage side channel, current constraints | How the targets work together and what the end-to-end chain looks like |

[agent-matrix.md](agent-matrix.md) holds the agent matrix: one row per item the process hands to the agent, one column per agent.

## Glossary

The body text uses many project-internal terms. The table below gives a plain explanation of each; the chapters do not re-explain them on first appearance. Code identifiers are cited so a term can be traced to the code.

| Term | Meaning |
|---|---|
| Visible session set | The set of sessions the user can perceive: those visible and clickable in the GUI (channel G), or running in a terminal (channel CLI). The Island shows only sessions within the visible session set. |
| Present | The session is still within the visible session set -- presence evidence (hold contact or activity contact) was obtained within the validity window. Presence is a necessary condition for display, computed on demand by `PresenceFacts.isPresent`. |
| Fresh | The most recent real activity is within the 24h window (`AgentMonitorConstants.recentSessionWindow`). Display = present ∧ fresh. |
| Contact | Evidence that makes a session present: a probe alive, or a live activity event. An existence declaration does not count as contact. Facts are recorded in `PresenceFacts` (`holdContact` / `activityContact`). |
| Hold contact | Contact refreshed when a probe reports alive. Probe validity = (tolerated absences + 1) × probe interval of 3 seconds: authoritative signal 2 intervals (6 seconds), external probe signal 3 intervals (9 seconds). |
| Activity contact | Contact refreshed by events sent live by the agent process (direct); activity validity is 5 minutes (`activityWindow`, arrival timeline). |
| Probe validity / activity validity | The validity windows of the two kinds of contact. The values are defined in `AgentMonitorConstants`, and `PresenceWindowPolicy` derives the probe validity from the signal's reliability. When both windows have passed the session has ended (derived, not persisted): expiry = source-side end ?? computed expiry of the last contact; `endedAt` is written only by source-side end (SessionEnd / archive eviction). |
| Ended | Had contact ∧ not present now (derived). There is no "ended" flag in storage -- `endedAt` stores the fact of source-side end. |
| Revival | A probe alive later than the end makes "no source-side end later than that contact" hold again, and presence flips back with the record left in place. A live event later than the expiry resets both rows instead (see [Revoking an end](design/perception.md#revoking-an-end)). |
| Candidate | A record with only an existence declaration (file discovery, SessionStart) that never obtained any contact. Never displayed, swept once it leaves the window. |
| Live activity event (direct) | Events the agent process sends live through hooks (UserPromptSubmit, PreToolUse, etc.); as opposed to disk records. |
| Disk record (persisted) | Historical lines read from Codex rollout / Claude transcript files. Prove only that it "existed", not that it is "alive now". |
| Probe | A judgment obtained by SlashVibe actively observing processes (held / absent / silent), merged by the evidence source at its exit into one `MergedLiveness` per session per probe; probe interval 3 seconds. |
| Frozen | In this probe a channel did not cover the session and no channel holds it: not judged dead, the probe validity judgment stops at the freeze start; only after a continuous freeze exceeds the cap (equal to the discovery window) is it treated as absent, and the cap is applied on demand in `isPresent`. |
| Ghost session | A session with only SessionStart and SessionEnd that never receives real events (an artifact of an agent background bug). SessionStart writes no presence fact, so ghosts are structurally never displayed. |
| Zombie turn check | The death check for "turns still shown as working after the agent program restarted" ([design/perception.md](design/perception.md), "Zombie-turn check"; code `ZombieTurnReducer`). The turn records the agent process executing it (`Turn.executor`, pid + launch time -- taken when the hook connection is established as the direct parent process of the relay in the sender process's ancestor chain, resolved by `AncestryExecutor`); death = the kernel process table no longer has the process, or has it under another launch time (the pid was reused) (`ProcessLaunchTimeQuery` three values: alive / gone / unknown), involving no event clocks. |
| Bookkeeping | The write rules for presence facts (hold contact, activity contact, source-side end, freeze start), with the sole bookkeeping place being `PresenceFacts`. |
| Two-table split | The index is split into two physical tables by sessionID: the content table (`AgentPresence` + content reconciliation) and the presence table (`SessionPresenceRecord` = `PresenceFacts` + probe binding). The display judgment is the result of joining the two tables. |
| Yield | The hook approval does not build a card or write a decision for the session in its surface, closes the blocking connection, and hands it to the agent's native UI. |
| Session surface | Whether the session belongs to GUI or CLI (`SessionSurface`). Both hook yield and the GUI deep link anchor are judged by it. |
| JumpAnchor / anchor | The target identity needed to jump from the Island back to the corresponding terminal tab or GUI session. Push = brought by the hook; back-inference = looked up from the agent's own persisted information. |
| Discovery-as-pairing | When manifest discovery finds a session it must at the same time declare an anchor or "live hold but no exact target" (`AgentPresenceClaim`); creating a card first and finding the anchor later is not allowed. |
| Star read | Physical resource → owner → shared stream → consumer. A physical resource has only one owner doing IO, and business only subscribes to streams. |
| Owner / Source | Owner = a component that holds a physical resource and does IO directly; Source = a component that subscribes to others' streams and publishes domain streams. For naming rules see [architecture/naming.md](../../architecture/naming.md). |
| Session manifest | The stream of session entries delivered by the agent's native index (identity, title, activity time, file path, archive flag), capped by the agent's list source (`AgentMonitorConstants.manifestLimit`: 24 for Codex and for each Claude GUI store root, 200 for OpenCode; the Claude registry is bounded by its live processes). The manifest is the follow scope. |
| Tail | Stat-first incremental read of an append-only session file, delivering only newly added complete lines (code `FileTailSource`). |
| Admission / eviction | The ingress decides whether to start tracking a discovered session (admission) and when to stop (eviction). Criterion = the 24h activity window; eviction only stops reading and sends no events to the reduction layer. |
| Boundary line | Lines in the rollout that mark turn boundaries (`task_started` / `turn_started` / `task_complete` / `turn_complete` / `turn_aborted`). Renewal and activity criteria recognize only boundary lines; loading writes that merely refresh the file time do not count as activity. |
| Build card / retire card | Create / remove a card (session card, approval card, completion card, etc.) on the Island. |
| Island / island card | SlashVibe's session floating panel and its cards. It is a debug surface; see [support-status.md](support-status.md). |
| Completion card | The completion notification card popped up at a turn terminal state; whether to emit it is decided by `DisplayEffectGate` from the before/after difference of the display set. |
| Viewed signal | A one-time event that "the user has viewed the session in the agent GUI" (`SessionViewedEvent`), used to clear unread dots; unread dots are synthesized only in the device and App-layer debug pieces, and the monitoring domain synthesizes no unread state. |
| Writeback | Sending the user's decision on the Island (approve, answer) back to the agent. `.writeBack` means it can be submitted on the island, `.dismissOnly` means only decline or cancel can be submitted, and `.sourceOnly` means it can only be shown and jump back. |
| Three-phase lifecycle | activate / deactivate (gate pause) / shutdown (process-level termination) of `MonitoringLifecycle`. |

## Maintenance rules

1. **The chapters are the sole authority.** To change a domain rule, first change its chapter, then implement in `Sources/` and add tests. The overview keeps the summary; this file keeps the map, the glossary and these rules.
2. **The split.** The agent-independent chapters (process, perception, reduction, mechanisms, the read layer, the data plane) carry no agent name, bundle id, path or measured value. Whatever differs between agents lives in that agent's chapter, in the order of the process steps, and in its column of the [agent matrix](agent-matrix.md). Adding an agent does not edit an agent-independent chapter.
3. **Process narratives stay out.** Migration steps, smoke records and experiment logs stay out of the chapters; a chapter keeps conclusions, criteria and traceable sources.
4. A failure mode that could recur is recorded under [`pitfalls/`](../../pitfalls/README.md), not in the chapters.
5. Replay and conformance fixtures go to `Tests/Fixtures/AgentMonitor/`.
6. **Pitfall promotion.** When a pitfall is recorded, decide once whether only one agent can hit it, or a second agent with a different data-source type would hit it too. In the latter case distill the rule into the matching agent-independent chapter (the same discipline as rule 2) and make the pitfall cite the chapter.

## Abstraction criterion

The same problem rewritten by a second agent is an abstraction candidate; rewritten and answered wrongly pays off highly. A candidate is worth a code change only when all three hold:

1. **The shape can encode the invariant.** The interface or type signature makes a wrong implementation impossible to write — for example the per-session boundedness of liveness evidence (`[SessionLivenessEvidence]`, one `sessionID` plus one `MergedLiveness` each) leaves no room for a global broadcast. Something that cannot be encoded, such as the timing of "when to call", gets no binding force from abstraction.
2. **There is a real consumer.** Shared logic consumes it now or soon; a protocol without consumers is dead code.
3. **It reduces per-agent code and tests.** After the abstraction each agent is thinner, rather than each having one more protocol to implement.

A candidate that does not qualify stays a rule in a chapter, without a "reminder protocol": the existence of an interface does not make implementers think one step more, and it would institutionalize the illusion that implementing the interface equals handling the pitfall.

The liveness evidence protocol met the three points and landed: `SessionLivenessEvidenceSource`, the one `MergingEvidenceSource` behind it, and the shared `SessionLivenessScanner` (see [Liveness evidence source protocol](design/mechanisms.md#liveness-evidence-source-protocol)). Event contract declaration, one-off backfill and clock normalization did not qualify and stayed rules in the chapters: the event contract as data in [agent-matrix.md](agent-matrix.md) ("Hook installation"), and ordering by fact time in [reduction.md](design/reduction.md) ("Observation").

## Related

- Related: [overview.md](overview.md)
- Related: [design/process.md](design/process.md)
- Related: [agent-matrix.md](agent-matrix.md)
- Related: [support-status.md](support-status.md)
- Implemented by: `Sources/SlashVibeDomain/Host/AgentMonitoring/`
- Implemented by: `Sources/SlashVibeApplication/AgentMonitoring/`
- Implemented by: `Sources/SlashVibeInfrastructure/AgentMonitoring/`
