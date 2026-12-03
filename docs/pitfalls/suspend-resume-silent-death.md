# Silent failure after suspend/resume gate recovery

## Symptom

- After signing out and signing back in (when the activation gate resumes from a suspended state), Agent Monitoring stops updating the session list, liveness stops, or device channels stop responding until the app is restarted.
- No crash and no error logs occur; every call appears to return normally.

## Root cause

Two bugs produce the same symptom by turning the post-resume `activate()` into a silent no-op:

- **Cancelling an `AsyncStream` consumer task in `deactivate()` and re-iterating the same stored stream property on `activate()`.** `AsyncStream` is a single-consumer sequence: cancelling the consuming task terminates the stream instance (`onTermination(.cancelled)` fires and subsequent `yield` calls return `.terminated`). Even when the producer still holds the continuation, a later `for await` on that stored stream exits immediately with zero elements. Attaching two concurrent `for await` loops to one stored stream splits elements unpredictably between them, dropping entries on cold start.
- **Calling a terminal method on a resumable path while `activate()` silently ignores the terminal state.** When renaming lifecycle methods by word rather than by meaning (for example, renaming a resumable pause method to terminal `shutdown()`), signing out sets `isShutdown`. When `activate()` silently returns on `guard !isShutdown else { return }`, component-level `deactivate → activate` tests still pass while the orchestration bug stays hidden in production.

## Clues

- Functionality goes silent only after a gate transition (such as sign-out and sign-in) and recovers on app restart → first check whether the orchestration layer's suspend path calls `deactivate()` or `shutdown()`.
- A component holds a terminal flag (`isShutdown`, `isStopped`, `isTerminated`) and `activate()` returns silently when it is set → that silent return can mask lifecycle verb drift.
- Orchestration verbs are right yet resumed components receive nothing → check whether `deactivate()` cancels a consumer task and `activate()` re-iterates the same stored stream property, or whether a second consumer iterates the same stored stream property.

## Rules

- **Follow [layer-guidance.md, Stream shape](../architecture/layer-guidance.md#stream-shape) for every multi-consumer or suspend/resume-gated stream.** Expose a subscription method that returns a fresh stream with an explicit bounded `bufferingPolicy`, or keep one resident consumer and toggle a gate flag on suspend.
- **Crash immediately on revival after terminal shutdown.** Call `preconditionFailure` when `activate()` runs after `isShutdown` (following the *Let it crash* priority in `AGENTS.md`) so orchestration drift fails loudly (see `ClaudeTranscriptIngress.activate`, `CodexRolloutIngress.activate`, and `SessionTokenUsageTracker.activate`).
- **Audit lifecycle renames by call-site semantics.** When unifying or renaming lifecycle verbs, check each call site to confirm whether it intends a resumable pause or an irreversible teardown.
- **Cover the orchestration layer's real verb sequence in regression tests.** Alongside component state-machine tests (`IngressLifecycleConformanceTests`, `CodexGlobalStateOwnerTests.deactivateKeepsBaselineAndLateDiffStillEmits`), verify the actual suspend/resume sequence invoked by the orchestrator.

## Related

- Related: [[architecture/layer-guidance#Stream shape]]
- Related: [[architecture/state-and-data-flow]]
- Related: [[modules/AgentMonitoring/design/read-layer#Unified Admission and Lifecycle]]
