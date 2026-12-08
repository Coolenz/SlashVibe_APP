# Silent failure after suspend/resume gate recovery

## Symptom

- After the launch gate suspends the runtime and starts it again, as it does while the onboarding guide is run again, Agent Monitoring stops updating the session list, liveness stops, or device channels stop responding until the app is restarted.
- After the same suspend and resume, a question or approval that was waiting keeps its answer control, and answering it fails with `routeUnavailable`.
- No crash and no error logs occur; every call appears to return normally.

## Root cause

Two bugs produce the same symptom by turning the post-resume `activate()` into a silent no-op:

- **Cancelling an `AsyncStream` consumer task in `deactivate()` and re-iterating the same stored stream property on `activate()`.** `AsyncStream` is a single-consumer sequence: cancelling the consuming task terminates the stream instance (`onTermination(.cancelled)` fires and subsequent `yield` calls return `.terminated`). Even when the producer still holds the continuation, a later `for await` on that stored stream exits immediately with zero elements. Attaching two concurrent `for await` loops to one stored stream splits elements unpredictably between them, dropping entries on cold start.
- **Calling a terminal method on a resumable path while `activate()` silently ignores the terminal state.** When renaming lifecycle methods by word rather than by meaning (for example, renaming a resumable pause method to terminal `shutdown()`), a suspend sets `isShutdown`. When `activate()` silently returns on `guard !isShutdown else { return }`, component-level `deactivate → activate` tests still pass while the orchestration bug stays hidden in production.

A third leaves a waiting request answerable:

- **Stopping a handler that has already revoked routes when the lane's generation changes.** The connection-lost handler of `AgentMonitorBridgeIngress` removed the routes and returned at its next generation check, and `deactivate()` then found no route left to report. The suspend closes the transport's connections before the ingress deactivates, so the handler is mid-flight each time; `AgentMonitoringRuntimeTests` found it on its first run.

## Clues

- Functionality goes silent only after a gate transition (such as the onboarding guide run again) and recovers on app restart → first check whether the orchestration layer's suspend path calls `deactivate()` or `shutdown()`.
- A component holds a terminal flag (`isShutdown`, `isStopped`, `isTerminated`) and `activate()` returns silently when it is set → that silent return can mask lifecycle verb drift.
- Orchestration verbs are right yet resumed components receive nothing → check whether `deactivate()` cancels a consumer task and `activate()` re-iterates the same stored stream property, or whether a second consumer iterates the same stored stream property.
- A waiting request stays answerable after the resume, and answering fails with `routeUnavailable` → look for a path that revokes a route and returns before it reports the revocation.

## Rules

- **Follow [layer-guidance.md, Stream shape](../architecture/layer-guidance.md#stream-shape) for every multi-consumer or suspend/resume-gated stream.** Expose a subscription method that returns a fresh stream with an explicit bounded `bufferingPolicy`, or keep one resident consumer and toggle a gate flag on suspend.
- **Crash immediately on revival after terminal shutdown.** Call `preconditionFailure` when `activate()` runs after `isShutdown` (following the *Let it crash* priority in `AGENTS.md`) so orchestration drift fails loudly (see `ClaudeTranscriptIngress.activate`, `CodexRolloutIngress.activate`, and `SessionTokenUsageTracker.activate`).
- **Audit lifecycle renames by call-site semantics.** When unifying or renaming lifecycle verbs, check each call site to confirm whether it intends a resumable pause or an irreversible teardown.
- **Cover the orchestration layer's real verb sequence in regression tests.** Alongside component state-machine tests (`IngressLifecycleConformanceTests`, `CodexGlobalStateOwnerTests.deactivateKeepsBaselineAndLateDiffStillEmits`), verify the actual suspend/resume sequence invoked by the orchestrator. `AgentMonitoringRuntimeTests` does: it suspends and resumes the monitoring runtime itself, with the hook lane live.
- **Whoever revokes a route reports it.** A handler reports the routes it revoked under the generation it started in: `deactivate()` waits for in-flight handlers, and reports only what is still registered when it runs.

## Related

- Related: [[architecture/layer-guidance#Stream shape]]
- Related: [[architecture/state-and-data-flow]]
- Related: [[modules/AgentMonitoring/design/read-layer#Unified Admission and Lifecycle]]
