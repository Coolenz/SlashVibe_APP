# Process.waitUntilExit() can hang forever under Swift concurrency

## Symptom

- During a full test run, logs stop advancing after a test that spawns a child process; `xctest` sits at 0% CPU until the phase timeout (default 600 s) kills it.
- Running that test in isolation passes in tens of milliseconds.
- `sample <xctest pid>` shows the cooperative thread blocked inside `-[NSConcreteTask waitUntilExit]` → `CFRunLoopRunSpecificWithOptions` even though the child process has already exited.

## Root cause

- `Process.waitUntilExit()` waits on an internal Foundation exit notification. Under Swift concurrency, any `await` between `run()` and `waitUntilExit()` can resume on a different cooperative thread, where the exit notification can be lost permanently. Synchronous call sites with no `await` between `run()` and `waitUntilExit()` have not shown this loss.
- The failure rate scales with cooperative thread-pool width: a standalone test runs with a narrow pool and rarely hangs, whereas a full suite expands the pool and triggers intermittent hangs.
- Reproduced with a minimal standalone program on macOS 26.6.2 and Xcode 27.2; this is an OS/runtime behavior unrelated to project code.

## Clues

- Check `logic.log` or `shard-N.log` in the test result directory: the last line is `◇ Test … started.` with no matching `passed` or `failed`.
- `ps -axo pid,etime,pcpu,command | grep xctest` shows `xctest` still alive at 0% CPU.
- Run `sample <pid> 2 -file /tmp/xctest.txt` and search for `waitUntilExit`.
- If a hang happens while `monitor-heartbeat.txt` keeps updating yet no `stall-report.txt` is written, verify that `Scripts/testing/phase_monitor.py` (`is_test_process`) still matches the current Xcode's hostless runner path (Xcode 27 runs `…/Library/Xcode/Agents/xctest` with no `.xctest` argument).

## Rules

- **In tests that wait on a spawned child across `await`, launch with `posix_spawn` and reap with `waitpid` instead of `Process.waitUntilExit()`** (precedent: `Tests/SlashVibeLogicTests/Device/EmbeddedSystemIntegration/Integration/DeviceRuntimeIPCContractTests.swift`, `connectionLossFailsInFlightAndSynthesizesDisconnected`), or install `terminationHandler` before `run()` with an explicit timeout (precedent: `Tests/SlashVibeLogicTests/DevicePlugins/Integration/PluginSDKConformanceTests.swift`, `runTool`).
- **When calling `Process.waitUntilExit()` synchronously, keep `run()` and `waitUntilExit()` free of any `await` between them**, and drain stdout/stderr pipes before waiting so a full pipe cannot deadlock the child.
- **Watch resident supervisors that rely on `Process.terminationHandler`** (`DeviceRuntimeHelperSupervisor`, `DevicePluginProcessHost`): if a helper exits and the supervisor fails to restart it, suspect a dropped Foundation exit notification first.

## Related

- Related: [[architecture/testing]]
- Implemented by: `Scripts/testing/phase_monitor.py`
- Tests: `Tests/SlashVibeLogicTests/Device/EmbeddedSystemIntegration/Integration/DeviceRuntimeIPCContractTests.swift`
- Tests: `Tests/SlashVibeLogicTests/DevicePlugins/Integration/PluginSDKConformanceTests.swift`
