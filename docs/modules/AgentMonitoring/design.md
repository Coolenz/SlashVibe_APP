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

# AgentMonitoring Domain Design (Sole Authority)

> **This file is the entry point of the AgentMonitor domain design body family.** The body is split by chapter
> under the [`design/`](design/) directory.
> This file maintains only the chapter map, glossary and maintenance rules, and does not carry rule bodies.
> Reader entry: [overview.md](overview.md) (contract summary); integration profile:
> [providers.md](providers.md).
> Code source of truth: `Sources/**/AgentMonitoring/`.

## How to read

When adapting a new provider read **each sub-chapter of Part A** (principles and derivations, must be followed) + **the sub-chapter of the corresponding
provider in Part B** (delivery reference); Part C is the current state of system collaboration. The rules of Part A do not change with the
provider -- all landing differences are in Part B. Chapter numbers (A1…A7, B1, B2, Part C) are part of the
sub-chapter headings and stay unchanged; locate the file by the table below.

## Chapter map

| Sub-chapter | Sections | What question it answers |
|---|---|---|
| [design/perception.md](design/perception.md) | A1 First principles (visible session set, display formula, three-layer ruling); A2 Derivation rules (A2.1 presence bookkeeping, A2.2 end and presence contact, A2.3 end revocation, A2.4 zombie turn check, A2.5 JumpAnchor, A2.6 abort, A2.7 onboarding checklist) | Which sessions should be displayed; how presence and end are judged; what are the authoritative signals for jump and abort |
| [design/reduction.md](design/reduction.md) | A3 General domain model (chain, Presence structure, identity); A4 Reduction invariants (Session / Turn / Activity / Adapter failure / Approval and Question / Plan Approval / async questions / MCP Elicitation / ApprovalMode / dual-source lifecycle / writeback / hook lane yield / UI projection) | How observations reduce to Presence; how approvals and questions build cards, close and write back |
| [design/mechanisms.md](design/mechanisms.md) | A5 General implementation mechanisms (file read abstraction, disk write amplification control, start/stop and exit, liveness evidence source protocol, parameters, persistence) | Engineering means and numeric constants reused across providers |
| [design/read-layer.md](design/read-layer.md) | A6 Unified read layer (star structure, four shared streams, read signals, title rules, discovery responsibility routing, tick engine, admission and lifecycle, owner vocabulary) | How physical reads converge into "one resource, one owner, business only subscribes to streams" |
| [design/provider-plane.md](design/provider-plane.md) | A7 Provider monitoring contract | Which interface bundles a new provider must implement |
| [design/codex.md](design/codex.md) | B1 Codex landing (perception channels, zombie turn check, rollout ingress, plan approval, approval policy, IPC writeback, native approval, prompt stripping, JumpAnchor back-inference, quota observation) | How Codex delivers each question of A2 |
| [design/codex-contracts.md](design/codex-contracts.md) | B1' Codex external contracts (monitoring point catalog C01–C13, approval/question/elicitation writeback contracts, verification basis) | What Codex-side external mechanisms look like; what to recheck after a version upgrade |
| [design/claude.md](design/claude.md) | B2 Claude landing (perception channels, zombie turn check, transcript ingress, JumpAnchor, TodoList, permission mode, plan approval) | How Claude delivers each question of A2 |
| [design/system.md](design/system.md) | Part C System collaboration (module responsibility table, bridge ingress, persisted ingress, outbound, current constraints) | How the four targets collaborate and what the end-to-end chain looks like |

## Glossary

The body text uses many project-internal terms. The table below gives a plain explanation of each; sub-chapters do not
re-explain them on first appearance. Code identifiers are cited in the entries so terms can be traced to the code.

| Term | Meaning |
|---|---|
| Visible session set | The set of sessions the user can perceive: those visible and clickable in the GUI (channel G), or running in a terminal (channel CLI). The Island shows only sessions within the visible session set. |
| Present | The session is still within the visible session set -- presence evidence (hold contact or activity contact) was obtained within the validity window. Presence is a necessary condition for display, computed on demand by `PresenceFacts.isPresent`. |
| Fresh | The most recent real activity is within the 24h window (`recentSessionWindow`). Display = present ∧ fresh. |
| Contact | Evidence that makes a session present: a probe alive, or a live activity event. An existence declaration does not count as contact. Facts are recorded in `PresenceFacts` (`holdContact` / `activityContact`). |
| Hold contact | Contact refreshed when a probe reports alive. Probe validity = (tolerated absences + 1) × probe interval of 3 seconds: authoritative signal 2 intervals (6 seconds), external probe signal 3 intervals (9 seconds). |
| Activity contact | Contact refreshed by events sent live by the agent process (direct); activity validity is 5 minutes (`activityWindow`, arrival timeline). |
| Probe validity / activity validity | The respective validity windows of the two kinds of contact (window values single-sourced in `PresenceWindowPolicy`: `holdWindow` / `activityWindow`). When both validities have passed the session has ended (derived criterion, not persisted): expiry = source-side end ?? computed expiry of the last contact; `endedAt` is written only by source-side end (SessionEnd / archive eviction). |
| Ended | Had contact ∧ not present now (derived). There is no "ended" flag in storage -- `endedAt` stores the fact of source-side end. |
| Revival | A later contact makes "no source-side end later than that contact" no longer hold, and presence naturally flips back -- no storage needs clearing. |
| Candidate | A record with only an existence declaration (file discovery, SessionStart) that never obtained any contact. Never displayed, swept once it leaves the window. |
| Live activity event (direct) | Events the agent process sends live through hooks (UserPromptSubmit, PreToolUse, etc.); as opposed to disk records. |
| Disk record (persisted) | Historical lines read from Codex rollout / Claude transcript files. Prove only that it "existed", not that it is "alive now". |
| Probe | A judgment obtained by SlashVibe actively observing processes (held / absent / silent), merged by the evidence source at its exit into one `MergedLiveness` per session per probe; probe interval 3 seconds. |
| Frozen | In this probe a channel did not cover the session and no channel holds it: not judged dead, the hold window judgment stops at the freeze start; only after consecutive freezes exceed the cap is it treated as absent (the cap is computed on demand in `isPresent`). |
| Ghost session | A session with only SessionStart and SessionEnd that never receives real events (an artifact of a provider background bug). SessionStart writes no presence fact, so ghosts are structurally never displayed. |
| Zombie turn check | The death check for "turns still shown as working after the agent program restarted" (A2.4, code `ZombieTurnReducer`). The turn records the agent process executing it (`Turn.executor`, pid + launch time -- taken when the hook connection is established as the direct parent process of the relay in the sender process's ancestor chain, resolved by `AncestryExecutor`); death = the kernel process table shows the process no longer exists (`ProcessLaunchTimeQuery` three values: alive / gone / unknown), involving no event clocks. |
| Bookkeeping | The write rules for presence facts (hold contact, activity contact, source-side end, freeze start), with the sole bookkeeping place being `PresenceFacts`. |
| Two-table split | The index is split into two physical tables by sessionID: the content table (`AgentPresence` + content reconciliation) and the presence table (`SessionPresenceRecord` = `PresenceFacts` + probe binding). The display judgment is the result of joining the two tables. |
| Yield | The hook approval does not build a card or write a decision for the session in its surface, closes the blocking connection, and hands it to the provider's native UI. |
| Session surface | Whether the session belongs to GUI or CLI (`SessionSurface`). Both hook yield and the GUI deep link anchor are judged by it. |
| JumpAnchor / anchor | The target identity needed to jump from the Island back to the corresponding terminal tab or GUI session. Push = brought by the hook; back-inference = looked up from the provider's own persisted information. |
| Discovery-as-pairing | When manifest discovery finds a session it must at the same time declare an anchor or "live hold but no exact target" (`AgentPresenceClaim`); creating a card first and finding the anchor later is not allowed. |
| Star read | Physical resource → owner → shared stream → consumer. A physical resource has only one owner doing IO, and business only subscribes to streams. |
| Owner / Source | Owner = a component that holds a physical resource and does IO directly; Source = a component that subscribes to others' streams and publishes domain streams. For naming rules see [architecture/naming.md](../../architecture/naming.md). |
| Session manifest | The stream of session entries delivered by the provider's native index (identity, title, activity time, file path, archive flag), at most 24 per provider in descending activity -- manifest top-24 (`manifestLimit`), manifest = display scope = tail scope. |
| Tail | Stat-first incremental read of an append-only session file, delivering only newly added complete lines (code `FileTailSource`). |
| Admission / eviction | The ingress decides whether to start tracking a discovered session (admission) and when to stop (eviction). Criterion = the 24h activity window; eviction only stops reading and sends no events to the reduction layer. |
| Boundary line | Lines in the rollout that mark turn boundaries (`task_started` / `turn_started` / `task_complete` / `turn_aborted`). Renewal and activity criteria recognize only boundary lines; loading writes that merely refresh the file time do not count as activity. |
| Build card / retire card | Create / remove a card (session card, approval card, completion card, etc.) on the Island. |
| Island / island card | SlashVibe's session floating panel and its cards. |
| Completion card | The completion notification card popped up at a turn terminal state; whether to emit it is decided by `DisplayEffectGate` from the before/after difference of the display set. |
| Read signal | A one-time event that "the user has viewed the session in the provider GUI" (`SessionViewedEvent`), used to clear unread dots; unread dots are synthesized only in the device and App-layer debug pieces, and the monitoring domain synthesizes no unread state. |
| Writeback | Sending the user's decision on the Island (approve, answer) back to the agent; `.writeBack` means it can be submitted on the island, `.sourceOnly` means it can only be shown and jump back. |
| Three-phase lifecycle | activate / deactivate (gate pause) / shutdown (process-level termination) of `MonitoringLifecycle`. |

## Maintenance notes

1. **The body family is the sole authority**: to change domain rules first change the corresponding sub-chapter,
   then implement in `Sources/` and add tests; the overview maintains only the summary; this file maintains only the map,
   glossary and rules.
2. **Structural discipline**: general strategy goes into the Part A sub-chapters (provider-independent, with no provider names,
   bundle ids, paths or measured parameters); landing goes into the corresponding Part B sub-chapter. New provider-specific content
   must not be written into Part A.
3. **Process narratives do not enter the body**: migration steps, smoke records and experiment logs stay out of the body;
   the body keeps only conclusions, criteria and traceable sources.
4. New pitfalls and evidence → [`providers.md`](providers.md)
   (acceptance cross-reference table).
5. Vertical-slice deduction and fixtures → `lab/agent-monitoring/`.
6. **Pitfall promotion obligation**: when a new pitfall enters the acceptance table, a judgment must be made once -- is the lesson provider-specific, or would a second
   provider with a different data source type also hit it? In the latter case distill it into the corresponding Part A sub-chapter (structural discipline
   same as item 2), and change the acceptance table row to cite the body clause.

## Abstraction criterion (against "interface as reminder")

The same problem being rewritten by a second provider = an abstraction candidate; rewritten and answered wrongly = high payoff. To judge whether a
candidate is worth changing code, look at three points (abstract only if all are met):

1. **The shape can encode the invariant** -- the interface/type signature makes a wrong implementation "impossible to write" (for example the per-session boundedness of liveness evidence
   `[SessionID: EvidenceFact]` leaves no room for global broadcast); something that cannot be
   encoded (such as the timing semantics of "when to call") gets no binding force from abstraction.
2. **There is a real consumer** -- shared logic consumes it now or soon; a protocol without consumers is dead code.
3. **It reduces per-provider code/tests** -- after abstraction each provider is thinner, rather than each having one more protocol that must be implemented.

Candidates that do not qualify are **reminded by documentation**, and the carriers of the reminder are the acceptance cross-reference table and the
scenario registry of [providers.md](providers.md) (invariants + coverage; per-scenario applicability declarations),
**without building a "reminder protocol"**
-- the existence of an interface does not make implementers think one step more, and would institutionalize the illusion that "implementing the interface = handling this pitfall".
Landings already made by this criterion: the liveness evidence protocol (meets the three points --
`SessionLivenessEvidenceSource` + the shared `SessionLivenessScanner`, see
[A5 liveness evidence source protocol](design/mechanisms.md#liveness-evidence-source-protocol-determination-reduction));
event contract declaration / one-off backfill / clock normalization do not qualify -- they are carried as reminders in the
providers.md acceptance rows (A7 / E3 / F4).

## Related

- Related: [overview.md](overview.md)
- Related: [providers.md](providers.md)
- Implemented by: `Sources/SlashVibeDomain/AgentMonitoring/`
- Implemented by: `Sources/SlashVibeApplication/AgentMonitoring/`
- Implemented by: `Sources/SlashVibeInfrastructure/AgentMonitoring/`
