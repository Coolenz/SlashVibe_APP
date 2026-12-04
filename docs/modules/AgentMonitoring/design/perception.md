# Visible sessions and presence derivation

Agent-independent rules for which sessions are shown and how presence and end are judged.

## First principle: the visible session set

**The visible session set is the set of sessions the user can perceive.** Display is built on it: display = present ∧ fresh (see [Display formula](#display-formula)). A user perceives a session through two channels only:

- **Channel G (GUI)**: sessions in the agent's GUI that can be seen and clicked into. Each agent's Perception section says which sessions those are.
- **Channel CLI (terminal)**: the agent's running terminal sessions, which the user can see in the terminal and keep typing into.

Three consequences hold for every agent:

- **All agent programs exited → the display set is empty.** When neither channel exists, nothing is shown and no new session is discovered; the index owners and the liveness probes keep running while the consent switch is on.
- **End means leaving the visible session set.** A session perceived by neither channel disappears from the list. `working`, `idle` and `attention` are derived by the reducer from observations; the visibility decision answers only "is it in the set".
- **A jump target is not required for display.** A session that a live process holds but that has no exact target (`heldWithoutAnchor`, such as one in the VS Code integrated terminal) is shown with its jump disabled.

An agent that has only one of the two channels is still described by them: the other channel is simply empty. "Scan scope = whether the agent program is running" is one instance of the principle, not the principle itself.

### Display formula

The first principle decomposes into two orthogonal axes, and display is their conjunction. The code source of truth is `PresenceFacts` (presence, the sole bookkeeping place of presence facts) and `SessionFreshnessPolicy` (freshness); `AgentPresenceIndex.shownPresences` derives the snapshot from them.

```text
display = present ∧ fresh

present = not ended ∧ (probe validity not expired ∨ activity validity not expired)
    probe validity   = refreshed whenever a probe sees the session alive;
                       length = (tolerated absences + 1) × probe interval
    activity validity = refreshed by live activity events; length = a product constant
    frozen            = a channel is not covered and nothing holds it:
                        validity stops at the freeze start; not judged dead

fresh = no real activity record ∨ now − lastActivityAt ≤ recentSessionWindow

An end can be revoked: presence evidence no earlier than endedAt makes "no end later than that contact" hold again.
A probe alive keeps the record in place; a live event deletes both rows and rebuilds them.
```

- **The presence axis** answers "should it be shown": is the session in the visible session set. Its facts (probe validity, activity validity, freeze start, end time; whether a validity has expired is a view derived against the judgment clock) change only inside `PresenceFacts` (Domain). `LivenessReducer` and `AgentObservationReducer` only deliver probe and live-activity facts (see [Bookkeeping](#bookkeeping) and [End and presence contact](#end-and-presence-contact)).
- **The freshness axis** answers "is it worth showing now": a pure time criterion. `lastActivityAt` takes the real turn time; a load write that only refreshes the file time does not count (each agent's Record reading section states which of its times is activity). The `now` of the formula is the index's logical clock, the arrival time of the latest input; the reducer reads no wall clock.
- **Four properties**:
  - The two axes are orthogonal and do not derive from each other.
  - Direction: the base decides eligibility, and narrowing only subtracts.
  - On conflict, narrowing wins. A session still perceivable but too old is not shown: a three-day-old idle session in the GUI stays hidden even when `.alive` probes keep it present. Merging the two axes into one criterion would break this.
  - The intersection is a result of the formula, not a rule. A live activity event carries the turn time and advances `lastActivityAt`, so it is naturally fresh. `.alive` does not advance the activity time, so an ended session flipped back to present after leaving the window stays hidden.
- **The three phases are a derived view.** The candidate, present and ended phases exposed by `AgentPresenceIndex.sessions` are computed from presence facts and used only by diagnostics and tests. They are no writable state and have no state-transition code.

### Three-layer adjudication

The visibility decision for a session has three layers with a one-way implication: shown implies present, and present implies there was once presence evidence. Each layer has one question, one authority and one code source of truth, and an upper layer does not derive the layer below it: present need not be shown, and having a record need not be present.

The index is split into two physical tables by sessionID: the **content table** (`contentRecords`: `AgentPresence` plus the content-side reconciliation bookkeeping) and the **presence table** (`presenceRecords`: `SessionPresenceRecord` = presence facts + probe binding, with keys a subset of the content table's keys). The three-layer decisions are all results of joining the two tables, and a candidate is not a stored phase.

| Layer | Question | Code source of truth | When it does not hold |
|---|---|---|---|
| Existence (candidate) | Is there a content row | `AgentPresenceIndex.contentRecords`; candidate = join result (content row ∧ never obtained presence evidence) | Never projected; swept once out of the window if it never obtained presence evidence |
| Present | Is a validity unexpired | `PresenceFacts` of the presence-table row (two validities, freeze, `endedAt`) | Not in the display set |
| Shown | Present ∧ fresh | `AgentPresenceIndex.shownPresences`, a derived view | Not on a card, no completion card |

The entry vocabulary of presence bookkeeping is `PresenceInput` (contact, probe, sourceEnd, tick), and the reduction entry is `PresenceReducer.ingest`. Every change of a validity lands on the presence-table row through this vocabulary, and the clock advance and the wrap-up after each input run uniformly at the reduction entry for both kinds of input: validities and wrap-up change in this one place only. How the content fold handles an ended record (reject the merge, or reset the whole row) is driven by the revival decision of `PresenceInput.contentDecision`. The decision and the bookkeeping share one source (a direct input reopens only when its fact time is no earlier than the expiry: the source-side end, else the computed expiry), and the content fold reads no presence facts directly.

## Derivation rules

The rules unfold along the presence lifecycle: how presence facts are booked, how end is judged, how an end is revoked, and how a turn left over after a revival is judged dead. The jump anchor and abort follow. How a new agent is integrated is in [the process](process.md#how-to-add-an-agent).

### Bookkeeping

A record read from disk can only prove that a session once existed, not that it is alive now. Display is derived from the formula above, and the reducer only does bookkeeping: who may write which presence fact is the whole rule here (content fold `AgentObservationReducer`, presence fold `PresenceReducer`).

Three kinds of evidence, with three bounds of probative force:

- **Live activity events (direct)**: events the agent process itself emits. They prove "emitting events right now"; arriving after an end they also prove "new content after death" (direct reopen, see [Revoking an end](#revoking-an-end)).
- **Probe**: the merged judgment of an external observing process. It proves only "looked and held", "looked and not held" or "not seen this time", and no content fact. A probe revival only revokes the end and touches no content.
- **Source-side declarations** (SessionStart, SessionEnd, file discovery): they only declare "existed" or "announced end". SessionStart is no proof of presence (the ghost invariant below). SessionEnd writes `endedAt` only when it is later than the latest contact; a stale declaration is not written.

| Input | Bookkeeping |
|---|---|
| Existence declaration: a `started` record read from disk, the SessionStart bundle (started, descriptor, jumpAnchor; any evidence) | Open a content row when there is none. **No presence fact is written**: the row is a candidate (content row ∧ never obtained presence evidence) and is never projected. |
| Live activity event (direct): `.turn` or `.activity` (UserPromptSubmit, PreToolUse, …, PermissionRequest) | Open a content row when there is none; the presence fold then refreshes the activity contact (presence row, carrying fact time and arrival time). Emitting events means present at once, continuously within the validity. |
| Probe alive | Bind or rebind the identity (a CLI window PID change does not overwrite the binding; a GUI host identity change means the agent program restarted, so the rebind is accepted). Refresh the hold contact (length = (tolerated absences + 1) × probe interval), then run the [zombie-turn check](#zombie-turn-check). |
| Probe absent | The contact decays in place and is not refreshed. End is a computed criterion and needs no wrap-up write. |
| Probe frozen | A channel is not covered and nothing holds it: record the start of the continuous freeze (the hold-validity judgment stops at the start and declares no death). Alive or absent clears the freeze. |
| `session.ended` (direct, archived, file disappeared) | A candidate that never obtained presence evidence has its record deleted: a candidate was never shown, and a left record would only block a legitimate rediscovery. Otherwise the content is sealed, and `endedAt` is written by the presence fold as `sourceEnd`, the sole writer of `endedAt`. |
| Disk turn or activity (persisted) | Merge content only; **no presence fact is written**. Writing presence facts requires direct evidence, and a disk record structurally cannot reach the presence table. When there is no content row, one is opened (a candidate, swept once out of the window). |
| approvalPolicy, surface | Content merge. They are no existence declaration and open no content row. |

- **Ghost invariant.** A ghost session's id never receives an event other than SessionStart (a ghost's only events are `SessionStart` and `SessionEnd`; where it was observed is recorded in the agent chapters). SessionStart writes no presence fact, so a ghost can never be present. A ghost whose SessionEnd was lost is swept after each input: never obtained presence evidence ∧ out of the window → delete the record. Anything shown was present and anything present obtained presence evidence, so the sweep cannot touch a session being shown.
- **User-visible effects are separate from bookkeeping.** Completion notifications and withdrawals are decided by `DisplayEffectGate` from the before/after difference of the display set. `upsertCompletion` passes if and only if shown after ∧ (shown before ∨ this input is a live event); when a session leaves the display set and its main turn is terminal, `removeCompletion` is sent as well. A completion pushed out by a replay while hidden is not news and raises no notification. The same holds for a death found by the zombie-turn check on a session that was hidden or ended; a session already shown gets the completion.
- **The discovery window and stopping tailing on the ingress side are resource decisions.** They decide which files to watch, not admission. The discovery window (`SessionFreshnessPolicy.windowEligible`) decides whether tailing starts; leaving the window stops tailing and removes the session from tracking, and no event reaches the reduction layer. Hiding an out-of-window session is handled by the freshness term of the formula. A real source-side end (archive, file disappeared) still sends `session.ended`. When all agent programs have exited there is no eviction: the gate is kept at program level.

### End and presence contact

- **Three presence facts, one home.** Hold contact (the latest probe alive), activity contact (the latest live activity event, carrying fact time and arrival time) and source-side end (`endedAt`, written by SessionEnd or archive eviction) all land in `PresenceFacts` of the presence-table row. Judgments are not persisted: present, expiry and phase are computed by the `PresenceFacts` criteria on (facts, judgment clock). Expiry = source-side end ?? the computed expiry of the last contact (arrival time + validity); a computed value never overrides a declaration.
- **End has one definition** (derived): had a contact ∧ not present now. The phase view and the direct reopen gate (`PresenceInput.contentDecision`) read the same computed criterion, so no phase is stored. A session omitted from a probe batch (no longer covered by this source) receives no absent probe of its own, and its contact still expires with the global judgment clock. A stale source-side end (not later than the latest contact) is not written.
- **A direct reopen resets the whole row before bookkeeping.** Both rows are deleted together and rebuilt from this input by the content-row creation rules. The activity contact of the live event the reopen relied on is then booked by the presence fold onto the rebuilt presence row. The reset and the bookkeeping live in two tables and do not erase each other's product.
- **Two judgment clocks, both on the arrival-time axis.** The **probe clock** (`AgentPresenceIndex.latestProbeAt`, the latest liveness `checkedAt`, advancing only with probes) evaluates the hold validity and the freeze: the hold validity decays by probe interval, and arriving observations do not advance it, so a GUI-held session is not judged dead by a mere observation gap. The **content clock** (`latestInputAt`, the maximum of observation `observedAt` and liveness `checkedAt`) evaluates the activity validity and the freshness term. Judgments use the locally generated monotonic arrival time, never truncated; the hook timestamp's second truncation does not affect them. Fact time (`occurredAt`) orders the observations of one stream, the content merges and their late-arrival guards (`SessionObservationState.latestAcceptedOccurredAt`, `orderingStreams`). It also decides the presence-side facts: a direct activity refreshes its contact only when its fact time is later, and an end counts only when it is later than the latest contact.
- **The unified wrap-up after each input** (`AgentPresenceIndex.settle`, triggered by `PresenceReducer.ingest` for observation and liveness inputs alike) is left with the candidate sweep only: expiry is a computed criterion and has no wrap-up write.
- **Hold validity = (tolerated absences + 1) × probe interval; the evidence carries its own reliability** (`ProbeSignalReliability`, `AgentMonitorConstants.probeInterval`, Domain). Authoritative signals (GUI desktop app via `NSRunningApplication`, GUI list members, kernel process table) get 6 seconds (2 probe intervals); external probe signals (a CLI window found by file holding, or by a live-session registry crossed with the process table) get 9 seconds (3 probe intervals). The extra probe absorbs ordering within one probe batch (other sessions' events in the batch advance the judgment clock first while this session's refresh is still queued) and probe-interval jitter, so an intermediate snapshot drops no live session. Reliability and identity kind are declared by each channel and do not derive from each other: `ProbeResult.held` carries both `AgentProcessIdentity` (pid, start time, kind; kind decides whether a pid change is a rebind or is ignored) and reliability.
- **Activity validity is the presence validity after a live activity event** (`AgentMonitorConstants.activityWindow`, 5 minutes, on the arrival-time axis). It is refreshed by live activity events (turn, activity), so a session inside a probe gap (rollout rename, `lsof` jitter) does not flicker out. The cost: the working card of a crashed CLI lingers at most this long (stale cards in the display are swept away by the freshness axis as a fallback).
- **Frozen means not seen is not judged dead.** A probe channel is not covered and nothing holds it (merged frozen; see [Liveness evidence source protocol](mechanisms.md#liveness-evidence-source-protocol)) → record the start of the continuous freeze, and the hold-validity judgment stops at that start. Alive or absent clears the freeze. A continuous freeze beyond the cap (`PresenceWindowPolicy.frozenCap`, aligned with the magnitude of the discovery window) means the probe coverage of that session has wholly died out and is handled as absent; the cap is applied in `isPresent`. Frozen (an explicit declaration) and omission from a probe batch are two different things: the former pauses the judgment, the latter decays as usual.
- **Liveness does not evict candidates.** For a candidate that never obtained presence evidence, absence only records the binding and writes no fact: a candidate was never present and has nothing to end, so wrap-up is left to the sweep after each input; the first `.alive` makes it present. When a discovery source finds a session before the evidence source reports it, because one channel opens the gate while the other is not ready, the candidate does not disappear because of absence.
- **A file that stops growing only means "no new observation".** A session still in the visible session set stays shown; the reducer derives its state as idle or terminal, and file growth never judges it dead.

### Revoking an end

An end is a derived criterion. A probe alive that is later than the end makes "no source-side end later than that contact" hold again, and presence flips back through the single criterion `PresenceFacts.isPresent`; the record stays in place. A live event later than the expiry resets both rows instead (Direct reopen below). The two kinds of evidence treat **content** differently, on purpose: content after a short gap is trustworthy, content after a long gap or a re-broadcast may be stale.

- **`.alive` continuation.** The agent program reopens and the probe reports alive again → the refreshed hold contact revives presence, kept as is; the zombie-turn check then runs (after a force kill, a reopened zombie working turn is judged dead here). Whether it is shown is decided separately by the freshness term: a session whose last real activity is outside the 24h window stays hidden after flipping back to present.
- **Direct reopen.** A record that once had contact and has ended (derived) receives a direct existence declaration or activity event no earlier than the expiry (source-side end ?? computed expiry) → the whole record is reset and then booked as a new record (old presence discarded). The decision is read from `PresenceInput.contentDecision`, the same source as the criterion. A SessionStart-only reopen is a candidate that waits for evidence; an activity-event reopen is present at once. A disk record (rollout rediscovery) cannot reopen; a direct event earlier than the expiry is stale; a repeated SessionEnd after the end is ignored idempotently.
- **Revival evidence must be session-level.** A global broadcast of "any process starts → all revive together" would revive sessions the user cannot perceive, and `SessionLivenessEvidence` keyed by SessionID makes it inexpressible in the type. A probe stamped earlier than the last accepted probe of the same session is rejected by the binding guard (`PresenceReducer.accepts`), and an absent never reopens. The guard compares probe times only: a stale alive that is later than the last probe but earlier than the end refreshes the hold contact and does not bring the session back.
- **Arrival order does not matter.** Alive first then direct, and direct first then alive, both converge to present: facts + formula are insensitive to the order, a structural fact and not a property to verify.

### Zombie-turn check

**Scenario.** A session is in progress and its card shows working → the agent program is killed (no Stop, no abort) → the session leaves the visible session set and ends → it is reopened → the same session revives with presence restored as is. The working turn has no terminal observation, and the card stays a zombie working for a long time.

**Why observations cannot cover it.** Turn state is derived entirely from observations, and process death produces none: a kill writes no file and sends no hook. After revival the working turn comes back as is, and no input that would change it will ever arrive.

**The reliable signal is the agent process recorded on the turn × the kernel process table, not time arithmetic:**

- **Process record on the turn.** When the hook connection is established, the transport takes the sender process's ancestor chain from the kernel (the frame already carries it, shared by the frames of one connection). The relay's direct parent process is the agent process that invoked the frame; it lands with the observation in `Turn.executor` (pid + start time). CLI and GUI are isomorphic: under the GUI it may be a backend process such as app-server rather than the desktop app itself.
- **Criterion.** The working main turn carries this record ∧ the agent process that executed the turn is dead — the pid in the record has no such process (`gone`), or the pid has been reused by a new process (start time mismatch) → judged dead, and the turn is declared `.aborted`: the remaining pending user input resolves as `resolvedAtSource`, response routes drain, and the turn state becomes `.aborted(TurnCompletion)`. Its completion goes through the display gate: a session already shown gets the card; a session revived from hidden or ended does not. No event clock is involved (no tolerance), and there is no comparison with the host binding identity: a session bound by the GUI but executed by the CLI is handled correctly.
- **Trigger = an identity (re)binding.** First binding (the first `.alive` after SlashVibe starts), revival, identity change (app restart, resume): the same check in all three places. The binding fact is reported by the presence fold, and every probe that reports alive may trigger it, so there is no starvation window.
- **The query has three values.** `alive` (the process exists with this start time), `gone` (no such pid; supports a death verdict), `unknown` (a query failure is indistinguishable from nonexistence) → conservatively skipped.
- **A turn with no process record is not judged dead** (disk replay, ancestry unavailable). The fallback: a new main-turn start replaces the old main turn, and session-level presence facts are cleared with the record reset.
- **Judged dead is `.aborted`, with no distinction between force kill and crash.** The process side cannot tell a user force kill from the agent's own crash (liveness has one fact: "the agent program was restarted"), and the two behave alike. No source field is set.
- **Idempotent.** After a death verdict the turn is terminal and no longer matches working; a repeated `.alive` has no side effect.
- **Accepted residual risks** (no guard added): a turn with no process record is not judged dead; the record rests on "the relay's direct parent process = the agent process that executed the frame" (by how the two hosts spawn hooks; a wrong record errs on the conservative side — mistaking a live process only skips the death verdict and never kills by mistake); a sub-agent turn is not judged dead.

How the kernel way of taking the ancestor chain (`LOCAL_PEERPID` + walking the chain) and the process-existence query (`proc_pidinfo`, three values) are implemented is in `ProcessAncestryWalker` and `ProcessStartTime` (Infrastructure); the query is shared by every agent.

### JumpAnchor

1. **The anchor is obtainable from two sources.**
   - **Push**: the agent proactively carries the terminal window identity through a hook (SessionStart), and it is taken directly. Whether a GUI deep link may also come from a hook frame is the agent's decision; its User actions section states it.
   - **Reverse inference**: SlashVibe looks up the agent's own on-disk information in reverse to confirm the session and derive the window. When SlashVibe starts late or restarts midway, the push has been missed; reverse inference covers "agent opened first, SlashVibe opened later", so the jump is not lost.

   Push alone degrades the jump with start order (one order can jump, the other cannot), and stability must not be claimed on it.
2. **CLI first.** When the same session holds both a terminal anchor and a GUI deep link, jump to the CLI.
3. **Honestly none.** A missing anchor disables the jump. `JumpAnchorExecutor` reports `targetNotFound` only when it selects the target again at execution and finds none, and `hostUnavailable` when a pane can no longer be selected. An AppleScript jump ends with status 0 when no window matches, and a jump whose session id cannot be resolved falls back to activating the app, so both report success. Which jumps behave which way is stated in each agent's chapter.

**Reduction rule.** Jumping has one abstraction, `JumpAnchor`, at session granularity; turn and activity carry no anchor. `mergeJumpAnchor` is kind first (a terminal anchor always takes precedence over an application anchor); within the same kind the newer time wins, and at the same time the direct event wins; a missing new value clears no existing anchor. A rebuilt anchor is disk evidence (persisted): for an unknown session it opens a hidden candidate only and writes no presence fact. Each agent's reverse-inference evidence sources and one-time anchoring trade-offs are in the agent chapters.

**Discovery is pairing.** Presence and operability discovered from disk are delivered paired as `AgentPresenceClaim` (Domain): `anchorable(JumpAnchor)` or `heldWithoutAnchor` (actively held but with no exact target, such as the VS Code integrated terminal). The type requires the caller to declare one of the two explicitly, yet the external anchor and process facts are still proven by the session-level discovery conditions of Infrastructure and cannot be self-certified by the enum value. The first claim → observation goes through the canonical entry `persistedObservations` (started and descriptor use the session's real start time; jumpAnchor and surface use the discovery time, the same convention as the push path's SessionStart bundle; surface carries only definite values, and `.unknown` produces no observation). When an already-tracked `heldWithoutAnchor` session later gains a GUI target, `persistedJumpAnchorObservation` adds the anchor. An agent whose anchor follows a changing host calls it on every tick for its tracked sessions. An agent must not bypass these two entries to assemble a persisted `started` or `jumpAnchor` itself.

### Abort

Abort is a **turn-level terminal outcome** with the meaning "the user actively interrupted this turn"; it is not an agent failure. It is observed from the agent side only (purely inbound): SlashVibe has no outbound channel to initiate a stop.

**Trigger sources.** `.aborted` has four trigger sources. The first three are user-initiated interruptions (the semantics of this section) and the fourth is system-initiated (the [zombie-turn check](#zombie-turn-check)). They differ in where the authoritative signal comes from and whether the interrupted tool gets a terminal observation, and the reducer must converge on each:

| # | Trigger | Initiator | Authoritative signal | Hook-side signal | Terminal event of the interrupted tool |
|---|---|---|---|---|---|
| 1 | Mid-tool interruption (Esc or Ctrl+C during tool execution) | User | Yes (shape in [codex.md](agents/codex.md), [claude.md](agents/claude.md)) | Varies by agent; unreliable | Not guaranteed: depends on whether the file side writes a tool terminal line |
| 2 | Mid-approval interruption (Esc while an approval is pending; the tool never ran) | User | Yes (same as above) | `SessionEnd`; Post* and Stop missing | Not guaranteed: the tool is `started` (PreToolUse) but never executed, and a terminal line is not necessarily written |
| 3 | Permission denial (Deny clicked in the agent UI) | User | Yes (the file side writes a tool terminal line and an interruption line) | May be entirely silent | Late: the file-side terminal line → `.failed`, while the hook has zero signal during the live window |
| 4 | Agent program death (killed or crashed) | System | **None** (a dead process writes no file) | **None** (a dead process sends no hook) | **None**: no later terminal observation will ever arrive; the zombie-turn check judges death and writes `.aborted` |

Reduction rules:

- **The judgment reads the agent's own explicit signal, never a combination of hooks**: the session record for an agent that has one ([Codex](agents/codex.md#judgment), [Claude](agents/claude.md#judgment)), a live event otherwise ([OpenCode](agents/opencode.md#judgment)). On abort the hook side sees only `SessionEnd`, possibly with `Stop` (mapped to `.completed`) and without `PostToolUse` or `StopFailure`, so no judgment can rest on it. Sources 1–3 are user-initiated and the file-side signal is authoritative; the hooks may be silent, and source 3 has a blind window before the file side is written. The signal shapes are in the agents' Judgment sections.
- **Source 4 has no file-side signal and no hook signal**, and no later terminal observation arrives. The `.running` state of the interrupted tool cannot self-heal through a late terminal activity, so it converges only through the force-close below.
- **Tool and subagent activity have no interrupted state.** No agent reports an interruption reliably at activity level (`is_interrupt` is decoded and never read), so an activity-level "was interrupted" cannot be judged. The turn-level abort is already decided by the authoritative signal, and the interrupted tool is a necessary consequence of the turn terminal: it takes `.aborted` directly (same name and meaning as `TurnState.aborted`).
- **Force-close running tools when the turn is `.aborted`.** After `TurnTerminationReducer` writes the turn as `.aborted`, it walks `activityLog` and force-closes `.running` tool activity to `ExecutionActivityState.aborted(at: turnEndedAt)`. A tool that is already `.ended` or `.failed` is not overwritten: it has its own terminal signal. Only turn `.aborted` triggers it, never `.completed` or `.failed`: there the process is still alive and a late `tool_result` can arrive, so a force-close would settle too early. It covers three abort paths: observation-driven (the terminalizer), the zombie-turn check (the terminalizer), and the rejudge completed → aborted.
- **`.aborted` is a soft terminal.** A late real terminal signal refines it: `.aborted` + late `.ended` → `.ended`; `.aborted` + late `.failed` → `.failed`. The tools of sources 1–3 (process alive, transcript catching up) are completed with the real results; the tools of source 4 (process dead, no late event) stay `.aborted`, which is correct. The `reduceActivity` gate lets late terminal updates of existing tools through when the turn is terminal. A new tool start is rejected (`turnAlreadyTerminal`), and so is a terminal update for a tool the turn never started (`activityStartMissing`). The gate and the force-close take effect together: the force-close converges the running tools of source 4, and the gate lets the late real terminal states of sources 1–3 in.
- **Type shape.** `TurnObservation`'s `.aborted(TurnCompletionObservation)` is symmetric with `.completed` and `.failed`; `TurnState`'s `.aborted(TurnCompletion)` is the third terminal case; `TurnCompletion` stays `(text, endedAt)` with no outcome field.
- **Rejudgment applies to sessions still in the registry.** When the working main turn receives `.aborted`, the remaining user input resolves as `resolvedAtSource`, `TurnCompletion` is written, pending routes are drained and the completion card is upserted. An `.aborted` for which the session has no turn is ignored (`turnNotCurrent`). A disk record that arrives after the session has ended does not reactivate it; a live `.aborted` does, like any live activity.
- **Conflict rule, the abort-specific exception.** For the same turn, the hook `Stop` may report `.completed` first (direct) and the file-side abort arrives later (persisted); the turn **may be rejudged** completed → aborted. This is the one case where persisted takes precedence over direct. Other outcome conflicts are ignored: a terminal turn accepts no second outcome. The rejudge emits the completion again and produces no `removeCompletion`. Once abort takes effect, a late `.completed` or `.failed` does not change it back.
- **Aborted is terminal.** It never returns to working. Progress that arrives after it is ignored; a to-do list snapshot dated no later than the end is still accepted. A repeated `.aborted` changes nothing.

## Related

- Related: [[modules/AgentMonitoring/design]]
- Implemented by: `Sources/SlashVibeDomain/Host/AgentMonitoring/Lifecycle/`
- Implemented by: `Sources/SlashVibeApplication/AgentMonitoring/Presence/`
- Implemented by: `Sources/SlashVibeApplication/AgentMonitoring/Registry/`
