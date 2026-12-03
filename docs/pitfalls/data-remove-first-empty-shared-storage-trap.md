# Foundation Data traps when emptied with removeFirst on shared storage then cleared in place

## Symptom

- The process exits with `SIGTRAP` (shell exit code 133) and no error output; the crash report shows exception type `EXC_BREAKPOINT`.
- The crash stack bottoms out in Foundation (`__DataStorage.ensureUniqueBufferReference` → `replaceBytes` → `Data._Representation.replaceSubrange`) and tops out at application code calling `Data.removeAll(keepingCapacity:)`.
- In test runs, the test runner exits unexpectedly and `xcodebuild` restarts it: the offending test emits no assertion failure, and if an async teardown task triggers the trap, it lands at the start of the next test and misattributes the failure.

## Root cause

`Data` shares backing storage through Foundation's `__DataStorage` using copy-on-write. When another `Data` value or slice still references that storage, emptying one `Data` from the front with `removeFirst` and then calling `removeAll(keepingCapacity: true)` hits a runtime trap inside Foundation (`removeSubrange(...)` emptying from the front behaves the same way).

All three conditions must hold together (reproduced on macOS 26.6.2 / Apple Swift 6.4.2):

| Trigger condition | Forms that do not trigger |
|---|---|
| Another value still holds a reference to the backing storage | Never copied/sliced, or all copies are released before clearing |
| `removeFirst` removes all remaining bytes | Bytes remain after slicing; reassigning `Data(d.dropFirst(n))`; using `removeLast` |
| Followed by in-place `removeAll(keepingCapacity: true)` | `removeAll()` without keeping capacity; calling `append` before clearing; assigning `= Data()` |

Because `Foundation` loads dynamically from the user's macOS runtime and the app ships with `MACOSX_DEPLOYMENT_TARGET = 13.0`, this remains a production hazard on older systems even when fixed in newer ones: macOS 27.2.1 Foundation no longer reproduces the trap, so code that passes all tests locally on macOS 27+ can still crash macOS 26 users.

## Clues

- Exit code 133 with empty stderr, crash top frame in application code mutating `Data` in place, bottom frame in `__DataStorage.ensureUniqueBufferReference`.
- The crashing `Data` variable first hands out a copy or slice (`let copy = d`, `Data(d.prefix(n))`, or a slice subscript) retained elsewhere, then empties via `removeFirst` and clears with `removeAll(keepingCapacity: true)`.

## Rules

- **Use `[UInt8]` for byte accumulation buffers that repeatedly consume a prefix and keep the remainder.** `[UInt8]` uses Swift standard library array storage rather than Foundation's `__DataStorage` slice representation, and `Data(buffer.prefix(n))` copies bytes into independent storage.
- **Reassign `Data` instead of emptying in place with `keepingCapacity: true`.** Write `buffer = Data(buffer.dropFirst(n))` to drop a prefix and `buffer = Data()` to clear whenever another value may still reference the buffer.
- **Cover the "consume to zero bytes, then immediately clear" boundary in unit tests**, and guard the pattern during code review because local test runs on macOS 27+ will not catch regressions that crash macOS 26.

## Related

- Implemented by: `Sources/SlashVibeApplication/DeviceAudio/DeviceMicStreamFanout.swift` (`pcmRemainder: [UInt8]`)
- Tests: `Tests/SlashVibeLogicTests/DeviceAudio/DeviceMicStreamFanoutTests.swift`
