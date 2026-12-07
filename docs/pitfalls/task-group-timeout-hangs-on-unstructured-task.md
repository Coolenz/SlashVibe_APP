# A task-group timeout hangs when a child awaits an unstructured task

## Symptom

- A helper that races one event against a timeout never returns when the event does not come. It returns as usual when the event arrives before the timeout, and returns late when it arrives after it.
- The test runner reports a stall: the last log line is `◇ Test … started.`, the host sits at 0 % CPU, and the stall detector ends the run.
- `sample` of the host shows no thread inside a system call: every cooperative thread is in `__workq_kernreturn`. Nothing is blocked; the group is waiting for a child that cannot end.

## Root cause

The helper created an unstructured `Task` for the event and had a child of the task group await its `value`. `cancelAll()` cancels the children of the group, and cancellation does not reach a task a child is waiting on. When the timeout child threw first, the child that awaited the event task kept the group open, and the event task itself waited on a stream that had nothing to deliver. Cancelling the event task in the helper's own `defer` came too late: that `defer` runs after the group has ended.

## Clues

- A `group.addTask { await someTask.value }` next to a `group.addTask { try await Task.sleep(for: timeout); throw … }`.
- The caller that hangs is the first one that expects no event. Every earlier caller received one, so the timeout branch had never run to the end.
- `nextHookFrame` in `Tests/SlashVibeTests/AppShell/AgentHookBridgeRelayTests.swift` was the reference failure. It now reads the stream inside the group child.

## Rules

- **Do the waited work inside the group child.** Read the stream, or await the cancellable operation, in the child itself, so that `cancelAll()` ends it.
- **Race a timeout only against work the group can end.** An unstructured task outlives the cancellation of the group, and a child that awaits it keeps the group open.
- **A negative assertion needs a helper whose timeout branch has run before.** "No frame arrives" is checked by waiting a bounded time for nothing.

## Related

- Related: [Layered testing](../architecture/testing.md)
- Related: [[pitfalls/swift-concurrency-wait-until-exit-hang]]
- Tests: `Tests/SlashVibeTests/AppShell/AgentHookBridgeRelayTests.swift`
