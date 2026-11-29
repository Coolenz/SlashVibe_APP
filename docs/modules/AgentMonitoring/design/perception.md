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

# Part A1–A2 Visible sessions and presence derivation (provider-agnostic, mandatory)

## A1 First principle: the visible session set

**Visible session set = the set of sessions the user can perceive.** Island display is built on it: display = present ∧ fresh
(see "Display formula" below). A user perceives a session through only two channels:

- **Channel G (GUI perception)**: sessions in that provider's GUI that **can be seen and clicked into** — the Codex GUI
  can show and click into all unarchived sessions; the Claude GUI Code list is the set of sessions it can show.
- **Channel CLI (terminal perception)**: that provider's **running terminal sessions** — sessions the user can see in the terminal
  and keep typing into.

From this it follows, regardless of provider:

- **All agent programs exited → the display set is empty**: when neither channel exists, nothing is shown and nothing is scanned.
- **End = leaving the visible session set**: a session no longer perceived by either channel → disappears from the list. `working` /
  `idle` / `attention` are derived by the reducer from observations, and the visibility decision answers only "is it in the
  set".
- **Jumpability is an implicit precondition of display**: a displayed session must be able to jump from the Island back to the corresponding GUI / CLI
  tab; a session that cannot be jumped to is just noise when displayed — this is why staying silent when the Claude registry is unavailable
  (see [B2](claude.md)).
- **Narrowing only subtracts and never changes the base**: "should it be shown" is answered by the presence axis, and "is it worth showing now" by the
  freshness axis; narrowing acts only on the latter; for the definitions and properties of the two axes see "Display formula" below.

### Display formula

The first principle decomposes into two orthogonal axes, and display is their conjunction. The code source of truth is `PresenceFacts`
(presence, the sole bookkeeping place of lifecycle-axis facts) and `SessionFreshnessPolicy` (freshness),
and `AgentPresenceIndex.shownPresences` derives the snapshot from them.

```
display = present ∧ fresh

present = not ended ∧ (probe validity not expired ∨ activity validity not expired)
    probe validity = refreshed whenever a probe sees it alive; duration = (tolerated absences + 1) × probe interval
    activity validity = refreshed by real-time activity events (turn / activity); duration = activity window (product constant)
    frozen      = a channel is not covered and nothing holds it: validity stops at the freeze start, not judged dead

fresh = no real activity record ∨ now − lastActivityAt ≤ recentSessionWindow

End can be revoked: presence evidence no earlier than endedAt (probe alive or a real-time event) makes "no end later than
that contact" hold again, and the session returns to present — endedAt is kept in place, and revival does not clear storage
```

- The **presence axis** answers "should it be shown": whether the session is in the visible session set. All its facts (probe
  validity, activity validity, freeze start, end time — whether a validity has expired is a
  view derived relative to the judgment clock) change only inside `PresenceFacts` (Domain, the sole bookkeeping place);
  `LivenessReducer` / `AgentObservationReducer` only deliver probe and real-time activity facts
  (see A2.1 / A2.2).
- The **freshness axis** answers "is it worth showing now": a pure time criterion, with `lastActivityAt` taking the real turn
  time (load writes that only refresh the file time do not count; see the
  `lastActivityAt` contract in [B1](codex.md) / [B2](claude.md)). The `now` in the formula is the index's logical clock (the fact time of the latest input),
  and the reducer does not read the wall clock.
- **Four properties**:
  - The two axes are orthogonal and do not derive from each other.
  - Directionality: the base decides eligibility, and narrowing only subtracts.
  - On conflict narrowing wins: a session that is still perceivable but too old is not shown, an intentional trade-off — a three-day-old
    idle session in the GUI is still hidden even if kept present by `.alive` probes (UC-36); merging the two axes into one criterion would break it.
  - The intersection is a result of the formula, not a rule: a real-time activity event carries the turn time and advances `lastActivityAt`,
    so it is naturally fresh; `.alive` does not advance the activity time, and an ended session flipped back to present by it after leaving the window is still hidden.
- **The three phases are a derived view**: the candidate / present / ended phases exposed by `AgentPresenceIndex.sessions`
  are computed from presence facts, used only for diagnostics and tests; they are not writable state and have no corresponding state-transition code.

### Three-layer adjudication

The visibility decision for a session has three layers with one-way implication — shown implies present, and present implies there was once presence evidence. Each layer
has one question, one authority, and one code source of truth, and an upper layer does not derive the layer below (present need not be shown; having a record need not be
present).

The index is split into two physical tables by sessionID: the **content table** (`contentRecords`: `AgentPresence` +
content-side reconciliation bookkeeping) and the **presence table** (`presenceRecords`: `SessionPresenceRecord` =
validity records + probe binding, with keys a subset of the content table's keys). The three-layer decisions are all results of joining the two tables,
and a candidate is not a stored phase:

| Layer | Question | Code source of truth | When it does not hold |
|---|---------|---------|---------|
| Existence (candidate) | Is there a content row | `AgentPresenceIndex.contentRecords`; candidate = join result (content row ∧ never obtained presence evidence) | Never projected; swept once out of the window if it never obtained presence evidence |
| Present | Is there an unexpired validity | `PresenceFacts` of the presence table row (two validities / freeze / `endedAt`) | Not in the display set |
| Shown | Present ∧ fresh? | `AgentPresenceIndex.shownPresences` derived view | Not on the Island, no completion card |

The entry vocabulary of presence bookkeeping is `PresenceInput` (contact / probe / sourceEnd / tick), and the reduction
entry is `PresenceReducer.ingest`: every change of validity lands on the presence table row through the vocabulary, and the clock advance and
the wrap-up after each probe run uniformly at the reduction entry for both kinds of input — validity and wrap-up are changed in this one place only. The content
fold's handling of ended records (reject merge / direct whole-row reset) is driven by the revival decision of `PresenceInput.contentDecision`
— the decision and the bookkeeping share a source (only presence evidence no earlier than `endedAt` can reopen), and the content
fold does not read validity records directly.

### Why no single provider's implementation can be taken as the principle

Codex's "scan scope = whether the agent program is running (all unarchived sessions in the GUI, CLI windows held per lsof)"
is an **instance** of channel G / CLI on Codex, not the principle itself. Claude holds no file
handles and the lsof chain does not exist at all — but "user-perceivable" still holds, so Claude honors the same principle with the local_*.json
list (channel G) and the registry × pgrep (channel CLI). If one day the Claude GUI list
changes shape, the Island follows the list and does not hold on to "all unarchived".

## A2 Derivation rules

A2.1–A2.4 unfold along the presence lifecycle: how presence facts are booked (A2.1) → how end is judged (A2.2) →
how end is revoked (A2.3) → how zombie turns left over after revocation are judged dead (A2.4). A2.5 is the jump anchor,
and A2.6 is abort. The checklist of questions to answer when a new provider is integrated is in A2.7.

### A2.1 Bookkeeping: sources of presence facts

Disk records (persisted) can only prove a Session "once existed", not that it is "alive now". Display is derived from the formula in A1,
and the reducer only does bookkeeping — who is entitled to write which presence fact is the whole rule here (content
fold `AgentObservationReducer` / presence fold `PresenceReducer`).

Boundaries of the probative force of the three kinds of evidence (the rows of the table below are organized by it; the contact / probe /
sourceEnd cases of `PresenceInput` each correspond to one kind, and tick carries no evidence):

- **Real-time activity events (direct)**: real-time events the process itself emits. They prove "emitting events right now"; arriving after
  an end they also prove "new content after death" (direct reopen, A2.3).
- **Probe**: the merged judgment of an external observing process. It only proves "watched and held / watched and not held / not seen
  this time" and cannot prove any content fact — probe revival only revokes the end (does not clear storage) and does not touch
  content (A2.3).
- **Source-side declarations** (SessionStart / SessionEnd / file discovery): only declare "existed / announced end".
  SessionStart is not proof of presence (ghost invariant, see below); SessionEnd writes `endedAt` only if later than the
  latest contact, and a stale declaration is not written.

| Input | Bookkeeping |
|---|---|
| Existence declaration: disk record `started` from file discovery, SessionStart bundle (started / descriptor / jumpAnchor, any evidence) | Open a content row (when there is none); **write no presence fact** — the row is a candidate (content row ∧ never obtained presence evidence) and is never projected |
| Real-time activity event (direct): `.turn` / `.activity` (UserPromptSubmit / PreToolUse / … / PermissionRequest) | Open a content row (when there is none); the presence fold then refreshes the activity contact (presence row, carrying fact time and arrival time) — emitting events means immediately present (continuously within the window) |
| Probe alive | Bind / rebind identity (a CLI window PID change does not overwrite; a GUI app identity change means the agent program restarted, so rebind is accepted), refresh the hold contact (window = (tolerated absences + 1) × probe interval); then run the zombie-turn check (A2.4) |
| Probe absent | The contact decays in place (not refreshed); end is a computed criterion and needs no wrap-up write (A2.2) |
| Probe frozen | A channel is not covered and nothing holds it: record the continuous freeze start (the hold-window judgment stops at the start, not judged dead); alive / absent clears the freeze (A2.2) |
| `session.ended` (direct / archived / file disappeared) | A candidate that never obtained presence evidence → delete the record (a candidate was never shown, and leaving a record would only block a legitimate future rediscovery); otherwise the content is sealed, and `endedAt` is written by the presence fold as `sourceEnd` — it is the sole writer of `endedAt` |
| Disk turn / activity (persisted) | Merge content only, **write no presence fact** — writing presence facts requires direct evidence, and disk records structurally cannot reach the presence table; when there is no content row, a content row is still opened (a candidate, swept once out of the window) |
| approvalPolicy / surface | Content merge; not an existence declaration, does not open a content row |

- **Ghost invariant**: a ghost session's session_id never receives any event other than SessionStart
  (Claude `lj("startup")` background promise bug,
  [#23932](https://github.com/anthropics/claude-code/issues/23932); observed ghosts are exactly
  `[SessionStart, SessionEnd]`).
  SessionStart writes no presence fact, so a ghost is structurally never present; ghosts whose SessionEnd was lost are wrapped up by the sweep after each
  probe — each probe sweeps the whole index, and never obtained presence evidence ∧ out of the window → delete the record
  (anything shown must have been present, anything present must have obtained presence evidence, and the sweep cannot touch a session being shown).
- **User-visible effects are separated from bookkeeping**: completion notifications / withdrawals are decided by `DisplayEffectGate` from the before/after difference of the display set
  — `upsertCompletion` passes if and only if shown_after ∧ (shown_before ∨ this input is a real-time
  event); when a session leaves the display set and its main turn is terminal, `removeCompletion` is additionally sent.
  A completion pushed out by a replay while hidden or by the zombie-turn check declaring death is not news and raises no notification.
- **The discovery window and stopping tailing on the ingress side are resource decisions** (which files to watch), not admission: the discovery window
  (`SessionFreshnessPolicy.windowEligible`) decides whether to start tailing, and leaving the window stops tailing and removes it from tracking,
  sending no event to the reduction layer; hiding of out-of-window sessions is handled by the freshness term of the formula. A real source-side
  end (archive, file disappeared) still sends `session.ended`. When all agent programs exit there is no eviction
  ([providers.md pitfall D4](../providers.md)), kept as a program-level gate.

### A2.2 End and presence contact (reliability declared by the evidence source)

- There are only three presence facts, all landing in `PresenceFacts` of the presence table row: **hold contact** (the latest
  probe alive), **activity contact** (the latest real-time activity event (direct), carrying fact time and
  arrival time), and **source-side end** (`endedAt`, written by SessionEnd / archive eviction, sole writer).
  Judgments are not persisted: present, expiry, and phase are all computed results of the `PresenceFacts` criteria on the pair (facts, judgment clock)
  — expiry = source-side end ?? the computed expiry of the last contact (arrival time + window),
  and a computed value can never override a declaration.
- **End has only one definition** (derived): had a contact ∧ now not present. The phase view and the direct reopen gate
  (`PresenceInput.contentDecision`) read the same computed criterion, with no stored phase and no need to clear anything on revival.
  A session omitted from a probe batch (no longer covered by this source) receives no absent probe of its own, and its contact still expires with the global
  judgment clock. A stale source-side end (not later than the latest contact) is not written. On a direct reopen the content
  fold executes a whole-row reset — both rows are deleted together and rebuilt from this input per the content-row creation rules. The reset comes before bookkeeping:
  the activity contact of the real-time event the reopen relied on is booked by the subsequent presence fold onto the rebuilt presence row, and the reset and
  bookkeeping live in two tables and do not erase each other's product.
- **Two judgment clocks, both on the arrival-time axis**: the **probe clock** (`AgentPresenceIndex.latestProbeAt`,
  the latest liveness `checkedAt`, advancing only with probes) evaluates the hold window and freeze — the hold window decays by
  probe interval ((tolerated absences + 1) × interval), and arriving observations do not advance it (a GUI-held session is not judged dead by a mere observation
  gap); the **content clock** (`latestInputAt`, the maximum of observation `observedAt` and
  liveness `checkedAt`) evaluates the activity window and the freshness term of the display formula. Judgments use their own
  generated monotonic arrival time — no truncation (hook timestamp second-truncation does not affect judgments). Fact time
  (`occurredAt`) is used only for same-source ordering, content-merge LWW, and late-arrival guards (content fold side,
  `SessionObservationState.latestAcceptedOccurredAt` / `orderingStream`).
  The unified wrap-up after each input (`AgentPresenceIndex.settle`, triggered uniformly by `PresenceReducer.ingest`
  for both observation / liveness inputs) is left with only the candidate sweep — expiry is a computed criterion,
  with no wrap-up write.
- **Hold contact window = (tolerated absences + 1) × probe interval, reliability carried by the evidence itself**
  (`ProbeSignalReliability` + `AgentMonitorConstants.probeInterval`, Domain):
  authoritative signals (GUI desktop app `NSRunningApplication`, GUI list members, kernel process table)
  6 seconds (2 probe intervals); external probe signals (CLI window `lsof`, Claude registry ×
  `pgrep`) 9 seconds (3 probe intervals) of tolerance. The extra probe absorbs ordering within the same probe batch
  (other sessions' events in the same batch advance the judgment clock first while this session's refresh is still queued) and probe-interval
  jitter — an intermediate snapshot does not drop a live session. Reliability and identity type are declared by each channel and do not derive from each other
  (`ProbeResult.held` carries both `AgentProcessIdentity` — pid + start time + kind,
  where kind decides whether a pid change is a rebind or ignored — and reliability); the absent signal is
  declared on `ProbeResult.absent` (Claude external probe, Codex authoritative).
- **Activity contact window = the presence window of real-time activity** (`AgentMonitorConstants.activityWindow`,
  5min, on the arrival-time axis): refreshed by real-time activity events (turn / activity); a session inside a probe gap (rollout
  rename, lsof jitter) does not flicker out. Cost: a working card of a crashed CLI lingers at most this window
  (stale cards in the display are swept away by the freshness axis as a fallback).
- **Frozen = not seen is not judged dead**: a probe channel is not covered and nothing holds it (merged frozen, see
  [mechanisms.md "Liveness evidence source protocol · probe merge"](mechanisms.md#liveness-evidence-source-protocol-determination-reduction))
  → record the freeze start (the fact that the channel declares "cannot see this time"), and the hold-window judgment stops at the start; alive
  / absent clears the freeze; continuous freezing beyond the cap (aligned with the discovery window's order of magnitude,
  `PresenceWindowPolicy.frozenCap`) = the probe coverage of that session has wholly died out, handled as absent
  — the cap judgment is computed in `isPresent`. Frozen (an explicit declaration) and omission from a probe batch are two different things:
  the former pauses judgment, while the latter decays as usual.
  the former pauses judgment, while the latter decays as usual.
- **Candidates are not evicted by liveness**: for a candidate that never obtained presence evidence, absence only records the binding and writes no fact —
  a candidate was never present and has nothing to end, so wrap-up is left to the sweep after each probe; once `.alive` arrives it is
  present. When a discovery source discovers a session before the evidence source is ready (e.g. the Claude desktop app is not open but a CLI process
  props open the `isToolReachable` program-level gate), the candidate does not disappear due to absence.
- A file ceasing to grow only means "no new observation": a session still in the visible session set stays shown,
  with its state derived by the reducer as idle / terminal, and it is not judged dead by file growth.

### A2.3 Revoking an end: revival and reopen

End is a derived criterion, and revoking it does not need to clear any storage — a later contact makes "no source-side
end later than that contact" no longer hold, and presence naturally flips back (the single criterion `PresenceFacts.isPresent`). The two kinds of evidence
handle **content** differently, intentionally (content after a short gap is trustworthy, while content after a long gap / a re-broadcast may be
stale):

- **`.alive` continuation**: the agent program reopens and the probe reports alive again → the hold contact refresh revives it,
  presence is kept as is; then the zombie-turn check runs (force-kill → a reopened zombie working turn is
  judged dead here). Whether it is shown is decided separately by the freshness term: a session whose last real activity is out of the 24h window is still hidden
  after flipping back to present — probe coverage is a stateful set of ingress and may take a dead session back in
  (threads.updated_at refreshed by GUI shuffling / a page-boundary page mixing in), and the revival window gate exists for this;
  no turn evidence adds no block.
- **direct reopen**: a record that once had contact and has ended (derived) receives a direct existence declaration or activity event no earlier than the expiry (source-side end
  ?? computed expiry) → the whole record is reset and then booked as a new record
  (old presence discarded), with the decision read from `PresenceInput.contentDecision` (the same source as the criterion).
  A SessionStart-only reopen is a candidate, waiting for evidence; an activity-event reopen is immediately present. Disk records (rollout
  rediscovery / a directory page synthesizing started) cannot reopen; a direct earlier than the expiry is stale; a repeated
  SessionEnd after the end is idempotently ignored.
- An `.alive` earlier than the expiry (intercepted by the binding monotonic guard) and any absent cannot reopen an end.
  **Revival evidence must be session-level** — a global broadcast of "any process start → all revive together" would
  revive sessions the user cannot perceive (the Claude pgrep probe holds no session identity, see [B2](claude.md)), and `SessionLivenessEvidence`
  keyed by SessionID makes it inexpressible in the type.
- Alive first then direct, and direct first then alive, both converge to present: facts + formula are
  insensitive to arrival order, a structural fact rather than a property to be verified.

### A2.4 Zombie-turn check

**Scenario** (a turn still shown as working after the agent program restarted): a session is in progress (Island shows
WORKING) → the agent program is killed (not Stop / abort) → the session leaves the visible session set and is terminated →
reopened → the same session revives, with presence restored as is — the working turn has no terminal
observation, and the Island stays at a zombie WORKING for a long time.

**Why observations cannot cover it**: turn state is derived entirely from observations; **process death produces no
observation** (kill writes no file and sends no hook). Revival = presence restored as is,
the working turn comes back as is, and no input that would change it will ever arrive.

**The reliable signal = the agent process recorded on the turn × kernel process table observation (executor-identity), not time arithmetic**:

- **Process record on the turn**: when the hook connection is established, the transport takes the sender process's ancestor chain
  from the kernel process table (the frame already carries it, shared by the same connection); the relay's direct parent process = the agent
  process that invoked the frame, and it lands with the observation in `Turn.executor` (pid + start time; CLI and GUI are isomorphic
  — under the GUI it may be a backend process such as app-server rather than the desktop app itself).
- **Criterion**: the working main turn carries this record ∧ the agent process that executed the turn is dead — query the pid in the record:
  no such process (`gone`), or the pid has been reused by a new process (start time does not match the record)
  → judged dead, and this turn is declared aborted as
  `.aborted`: resolve the remaining pending UserInput as `resolvedAtSource`, drain response
  routes, write `TurnCompletion(.aborted)`, and upsert the completion card. No event clock is involved
  (no tolerance), and there is no comparison with the host binding identity — the cross-holding scenario of a GUI binding + CLI execution is
  structurally correct (the mtime "file still growing" guard is retired accordingly).
- **Trigger point = identity (re)binding**: first binding (the first `.alive` after SlashVibe starts), revival,
  identity change (app restart / resume) — the same check in all three places (the binding fact is reported by the presence fold,
  and every probe reporting alive may trigger it, with no starvation window of "evidence attached to only one particular probe").
- **Query three values**: `alive` (process exists, with this start time) / `gone` (no such pid, which can support
  judging death) / `unknown` (query failure is indistinguishable from nonexistence) → conservatively skipped.
- **A turn with no process record is not judged dead** (disk replay, ancestry unavailable): fallback = a new main turn start replaces the old
  main turn, and session-level presence facts are zeroed with the record reset.
- **Judged dead is `.aborted`, with no distinction between force kill and crash**: the process side cannot distinguish "user force kill" from "own
  crash" (liveness has only one fact, "the agent program was restarted"), and the behavior / UI of the two are isomorphic;
  no source field is set (no consumer in the whole repo; add an optional field when diagnosis needs the distinction).
- **Idempotent**: after being judged dead the turn is terminal and no longer hits working; a repeated `.alive` has no side effect.
- **Known residual risks** (accepted, no guard added): a turn with no process record is not judged dead (see above); the record depends on
  the assertion "the relay's direct parent process = the agent process that executed the frame" (per how the two hosts spawn hooks —
  a wrong judgment errs on the conservative side: mislabeling a live process only skips judging death, never kills by mistake); a subagent turn is not judged dead (the UI only
  projects main-turn state).

The kernel way of taking the ancestor chain (`LOCAL_PEERPID` + walking the chain) and the process-existence query implementation (`proc_pidinfo`
three values) are landing details; see [B1 (Codex)](codex.md) / [B2 (Claude)](claude.md).

### A2.5 JumpAnchor: stable jump = push + reverse inference

1. **The anchor must be obtainable from both sources**:
   - **Push**: the agent proactively carries the **terminal** window identity via a hook (typically SessionStart) — obtained
     directly. A GUI deep link is not derived from the hook frame (what the codex engine replays is a session environment snapshot, and bundle
     sniffing is unreliable); it is uniformly supplied by the reverse-inference path according to the session form;
   - **Reverse inference**: the Island side looks up the agent's **own on-disk information** in reverse to confirm the session and derive the window
     — when SlashVibe starts late / restarts midway the push has been missed, and reverse inference covers "agent opened first,
     Island opened later" so the jump is not lost.
   Honoring only push → jumps degrade with start order (order A can jump, order B cannot), and stability must not be claimed.
2. **CLI first**: when the same session holds both a terminal anchor and a GUI deep link, jump to the CLI — "if there is a CLI jump to the
   CLI, otherwise jump to the GUI".
3. **Honestly none**: a missing anchor = the button is disabled; an exact target that has become invalid reports `targetNotFound` and does not silently fall back
   (the existing executor contract).

**Reduction rule**: jumping has only one abstraction, `JumpAnchor`, at Session granularity; turn / activity
do not carry an anchor. `mergeJumpAnchor` is **kind first** (`.terminal` always takes precedence over
`.application`): within the same kind "newer time wins, and at the same time direct takes precedence"; a missing new value does not clear an existing
anchor. A rebuilt anchor is disk evidence (persisted): for an unknown session it only opens a hidden candidate and writes no presence
fact. For each provider's reverse-inference evidence sources and one-time anchoring trade-offs see [B1](codex.md) / [B2](claude.md).

**Discovery is pairing**: presence and operability discovered from disk are delivered paired as `AgentPresenceClaim` (Domain)
— `anchorable(JumpAnchor)` / `heldWithoutAnchor` (actively held but with no exact target, such as the
VS Code integrated terminal). The type requires the caller to explicitly declare one of the two, but external anchor / process facts are still proven by
the session-level discovery conditions of Infrastructure, and cannot be self-certified by the enum value. The first claim → observation
goes through the canonical entry `persistedObservations` (started / descriptor use the session's real startedAt,
jumpAnchor / surface use the discovery time, with the same occurredAt convention as the push path's SessionStart bundle;
surface carries only definite values, and `.unknown` produces no observation); when an already-tracked `heldWithoutAnchor`
later obtains a GUI target, only `persistedJumpAnchorObservation` does the missing → present upgrade.
A provider must not bypass these two entries to assemble persisted `started` / `jumpAnchor` itself. For integration rules
see [providers.md pitfall E4](../providers.md).

### A2.6 Abort: file-side authoritative signal, the reducer consumes only an explicit `.aborted`

abort is a **turn-level terminal outcome**, with the semantics "the user actively interrupted this turn's execution", not
an agent failure. abort is observed only from the Agent side (**purely inbound**), and there is currently no outbound
channel for SlashVibe to initiate a stop to the Agent.

**Trigger sources** (a new provider integration first answers "which sources can occur"): `.aborted` has four kinds of trigger
sources. The first two are user-initiated interruptions (the semantics of this section), and the fourth is system-initiated and likewise declared as
`.aborted` (A2.4). The four differ markedly in "whether the file-side signal arrives" and "whether the interrupted tool can get a terminal
observation", and the reducer must be able to converge on each of the four:

| # | Trigger source | Initiator | File-side authoritative signal | Hook-side signal | Terminal event of the interrupted tool |
|---|---------|--------|---------------|------------|---------------------------|
| 1 | mid-tool interruption (Esc / Ctrl+C during tool execution) | User | Yes (for the signal shape see [B1](codex.md)/[B2](claude.md)) | Varies by provider, unreliable (see pitfalls "Abort and interruption") | Not guaranteed: depends on whether the file side writes a tool terminal line |
| 2 | mid-approval interruption (Esc while approval is pending, tool not yet executed) | User | Yes (same as above) | `SessionEnd`, missing Post\*/Stop | Not guaranteed: the tool is `started` (PreToolUse) but never executed, and a terminal line is not necessarily written |
| 3 | Permission denial (clicking Deny in the provider UI) | User | Yes (the file side writes a tool terminal line + an interruption line; see [B1](codex.md)/[B2](claude.md)) | May be entirely silent (see pitfalls "Permission and Tool timing") | Arrives late: file-side terminal line → `.failed`, but hook has zero signal during the live window |
| 4 | agent program death (killed / crashed) | System | **None** (a dead process writes no file) | **None** (a dead process sends no hook) | **None**: no subsequent terminal observation will ever arrive; the liveness zombie-turn check judges death and writes `.aborted` (A2.4) |

Reduction rules:

- **The judgment source is the file-side authoritative signal** (rollout `turn_aborted` / transcript interruption line),
  **not inferred from a combination of hooks**: on abort the hook side sees only `SessionEnd`, possibly accompanied by `Stop`
  (mapped to `.completed`), lacking `PostToolUse` / `StopFailure`, so no judgment can be based on that. #1–3
  are user-initiated and the file-side signal is authoritative; but hooks may be silent, and #3's live monitoring has a blind window before the file side is
  written. For each provider's signal shape see [B1](codex.md) / [B2](claude.md).
- **#4 is system-initiated** (A2.4): there is neither a file-side signal nor a hook signal, and no subsequent
  terminal observation will arrive — the `.running` state of the interrupted tool cannot self-heal through a late terminal
  activity (the "late terminal activity can complete history" of [reduction.md "Turn"](reduction.md#turn)
  does not work for #4), and it can only converge via the force-close below.
- **Tool / Subagent Activity has no interrupted state**: each provider's `is_interrupt`
  is unreliable (Claude measured false, Codex sends no PostToolUse), so an activity-level "was interrupted"
  cannot be judged; the turn-level abort is already determined by the file-side authoritative signal, and the interrupted tool is a necessary consequence of the turn terminal,
  taking `.aborted` directly (same name and meaning as `TurnState.aborted`).
- **Force-close running Tool when the turn is `.aborted`**: after `TurnTerminationReducer` writes the turn
  as `.aborted`, it traverses `activityLog` and force-closes `.running` ToolActivity
  to `ExecutionActivityState.aborted(at: turnEndedAt)`. A tool that is already `.ended` / `.failed`
  is **not overwritten** (it has its own terminal signal). Triggered only for turn `.aborted`, and **not** for
  `.completed` / `.failed` — in those the process is still alive and a late `tool_result` can arrive,
  so force-close would settle too early. It covers three abort paths: observation-driven (terminalizer),
  liveness zombie-turn check (terminalizer), and the rejudge completed→aborted (rejudge branch).
- **`.aborted` is a soft terminal**: a late real terminal signal can refine it —
  `.aborted` + late `.ended` → `.ended`; `.aborted` + late `.failed` → `.failed`.
  The tool terminal states of #1–3 (process alive, transcript catching up) are thereby completed with the real results; the tools of #4 (process
  dead, no late event) stay at `.aborted`, which is semantically correct. The `reduceActivity` gate lets late terminal updates of already existing tools through when the
  turn is terminal (`activityStartMissing`
  still rejects new tool starts); the gate opening and force-close take effect together — force-close lets the
  running tools of #4 converge, and the gate lets the late real terminal states of #1–3 in.
- **Type shape**: `TurnObservation`'s `.aborted(TurnCompletionObservation)` is symmetric with
  `.completed` / `.failed`; `TurnState`'s `.aborted(TurnCompletion)` is the third
  terminal case; `TurnCompletion` stays `(text, endedAt)`, with no outcome field.
- **Rejudgment timing**: effective only for **Sessions still active in the registry** (when the current working Turn
  receives `.aborted` → first resolve the remaining UserInput and clean up the response channel, then write
  `TurnCompletion`, drain pending routes, and upsert the completion card); an abort signal arriving late after the Session has ended
  does not reactivate, does not rejudge ended records, and creates no UI (kept only as a disk
  record for a future memory layer to consume); when `.aborted` is received with no current Turn, an implicit
  Turn is created and immediately terminal.
- **Conflict rule (an abort-specific exception)**: for the same Turn, the hook `Stop` reports `.completed` first
  (direct), and when the file-side abort arrives later (persisted) it **may be rejudged** completed →
  aborted — this is the abort-specific exception where persisted takes precedence over direct; other outcome conflicts
  still follow "direct takes precedence over persisted; at the same level failed takes precedence". The rejudgment only does a **content
  replacement** of the completion card (`Done` → `Interrupted`) and produces no `removeCompletion`. Once abort takes effect, it is not changed back by
  a late `.completed` / `.failed`.
- **aborted is terminal**: it accepts late progress within `startedAt...endedAt` and never returns to
  working; a repeated `.aborted` creates no duplicate card; the UI layer projects it as IDLE (`body: .ready`,
  badge `"Idle"`, no glow), and an aborted event does not trigger automatic panel pop-up
  (`collectTerminalSessions` contains only completed / failed).

### A2.7 New provider integration checklist

When integrating a new provider, each of the following questions must be answered (register in the
[providers integration dossier](../providers.md) before writing code):

| # | Question | Where the answer lands |
|---|------|----------|
| 1 | **Channel G evidence source**: which sessions can that provider's GUI show and click into? From which of its own on-disk information/interfaces are they read? | The corresponding column of Part B (pitfalls D1/D5) |
| 2 | **Channel CLI evidence source**: how are that provider's active terminal sessions recognized (process/registry/port)? How reliable is the absence signal (`MergedLiveness.absent(ProbeSignalReliability)` is declared by the evidence source and decides the probe validity duration)? | The corresponding column of Part B (pitfalls D1/D2) |
| 3 | **Jump reverse-inference evidence source**: when SessionStart was missed by a late start, how is the window inferred back from the session? (stability = push + reverse inference, see A2.5) | The corresponding column of Part B (pitfall E3) |
| 4 | **abort authoritative signal**: what is the shape of the file-side (rollout/transcript) interruption signal? (the reducer consumes only an explicit `.aborted` and does not infer from hooks, see A2.6) | The corresponding column of Part B (pitfall A8) |
| 5 | **Event contract**: which events are blocking / hosted / observed? What is the marker namespace? | Pitfall F4 |
| 6 | **Clock**: the timestamp clock source and monotonicity (ms / s / ISO)? | Pitfall A7 |
| 7 | **Background/ambient form**: frame characteristics with no identity anchor? | Pitfalls A3/T3 |

> This table and the [providers.md acceptance checklist](../providers.md) (the pitfall table) are two views of the same knowledge
> (this table = questions derived from principle, the pitfall table = a registry of pitfalls); when adding or changing a question, sync both.

## Related

- Related: [[modules/AgentMonitoring/design]]
- Implemented by: `Sources/SlashVibeDomain/AgentMonitoring/Lifecycle/`
- Implemented by: `Sources/SlashVibeApplication/AgentMonitoring/Presence/`
- Implemented by: `Sources/SlashVibeApplication/AgentMonitoring/Registry/`
