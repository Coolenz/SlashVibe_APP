# Layered testing

A test pins behavior, not details: what the observer of its layer can see, never how it is produced ([Behavior at each layer](#behavior-at-each-layer)). Each behavior is verified once, at the lowest layer that can observe it. Tests come in three layers: unit, integration and end-to-end. The layers differ in how much of the real system they include, and so in what they cost.

## The three layers

| Layer | Scope | Replaced | Answers |
|---|---|---|---|
| Unit | one decision unit | every collaborator | Is this logic right by itself? |
| Integration | real units assembled in-process, up to the whole graph | only what we do not control: the device, backends, OS interfaces, time | Do the parts work together? |
| End-to-end | the shipped product: the app bundle and its helper processes | as little as possible; a real device and real agent CLIs where available | Does the deliverable hold in the real environment? |

- An integration test enters through the public entry of a flow and exits through its public view: a snapshot, a published state, a file, a record. It does not assert intermediate states.

## Behavior at each layer

Behavior is what the observer of the layer can see; detail is how it is produced.

| Layer | Observer | Behavior | Detail |
|---|---|---|---|
| Unit | the caller of the decision unit | the return value, the thrown error, one effect on a boundary the unit owns (one publish, one write) | private helpers, intermediate state, the calls between internal parts |
| Integration | the consumer of the flow | the public outcome: a snapshot, a published state, a file, a record | intermediate states, the order of calls between real parts |
| End-to-end | the user | what the device screen shows, what lands at the cursor | logs, timings, the inside of a helper process |

A call on a double is behavior only when the outside world would receive it — a paste, a frame sent to the device; the conversation between internal parts is detail.

## What each layer covers

- **Unit tests carry no quota.** They grow with the code, and each one says why it exists.
- **Integration tests cover every standard business flow**, from its public entry to its public outcome: device firmware update, sign-in and software update, the dictation round trip, an agent event through the island to an approval written back, device plug and the display session, plugin install and configuration.
- **End-to-end tests cover the important product paths**, Agent Monitor and device firmware update first, and stay few. They run locally and nightly, not on every commit: they need accessibility permission and a real WindowServer.

The in-process full-chain suites for the flows above and the end-to-end layer are not in place yet; these rules are what both are built against.

## Each behavior is verified once

A test costs writing and every later change. These rules keep the suite as small as the behaviors it pins:

- Put each test in the lowest layer that can fully answer its question, and never repeat a behavior at a higher layer. The seams that already exist decide how low that is ([Testability, The budget](testability.md#the-budget)).
- Whatever a static check can catch is not written as a test.
- What the type system already guarantees gets no test: Codable round trips, default values, `rawValue`, field presence.
- The same behavior across layers is kept once: for a coordinator, its model and its projection, keep one.
- **Unexpected flows are not enumerated as tests.** A flow is kept from getting stuck by design: it is re-entrant and recoverable ([State and data flow](state-and-data-flow.md#flows-are-re-entrant-and-recoverable)).
- A table-driven `@Test(arguments:)` takes representative rows and asserts invariants — terminal state, exactly one publish, no second completion — rather than a cell-by-cell matrix.

## Why a test exists

Before adding a test, finish this sentence in its name: *the observer of this layer would see ___ if this behavior broke*. Nothing to write — the type system, a static check, or the way the code is built already answers it — means no test.

Two kinds of test carry more than a name:

- **A pitfall.** A guard for a real-world bug carries `.bug(id: "<stable id>", "<one line>")`; `id:` comes first, because the first positional argument is validated as a URL. The id is an issue number or a repo-unique kebab-case slug; the path of a `docs/pitfalls/` entry may serve as the id.
- **A cross-end format.** A test of a format the firmware or a plugin also implements cites the document that states it — `// Contract pinned: docs/modules/EmbeddedSystemIntegration/plugin-link-v1.md "Message catalog".` — so the two sides change together.

## What to pin and what to leave out

Keep:

- Cross-process and cross-version formats: the USB CDC shared vectors under `Tests/Fixtures/DeviceProtocols/`, the local IPC contract, PluginLink golden frames.
- Persistence schema, migration and data-loss invariants.
- The terminal states and error surfaces of user-visible state machines: one happy path per main flow, plus the key failure branches.
- Security and permission boundaries, module-boundary error translation, firmware update safety gates.

Leave out:

- Internal phases and intermediate states; calls between internal parts, their counts and order; logs and copy text; layout coordinates and animation frames; generated-code shape.

## Fakes speak the counterpart's format

A fake for something we do not control answers in the counterpart's real format. The output of a third-party CLI or an OS API comes from a real capture, a trailing newline included, never from an idealized retyping: a stub without the newline once let a certain failure pass a whole test group for a week ([Codex `hooks = true` 重复键与信任条目](../pitfalls/codex-hooks-flag-and-trust.md)). Fixtures shared with another repository are versioned and checked on both sides.

## Writing a test

- Tests use Swift Testing (`import Testing`, `@Suite`, `@Test`). Every type containing `@Test` carries an explicit `@Suite`, and a Suite display name, when one is given, contains only `[A-Za-z0-9_]`: the identifier matching of `xcodebuild -only/-skip-testing` cannot reach anything else, so range filtering and sharding would silently skip it.
- Wait on a condition, never on a fixed `Task.sleep`, and choose a predicate that holds only once the transition has completed ([时间敏感测试并行偶发失败](../pitfalls/time-sensitive-tests-under-parallel-execution.md)).
- A child process a test starts is reaped with `posix_spawn` and `waitpid`, not with `Process.waitUntilExit()` ([Swift 并发下 `Process.waitUntilExit()` 可能永远不返回](../pitfalls/swift-concurrency-wait-until-exit-hang.md)).
- Tests are not more defensive than the product: inject the global state a test depends on (such as an ephemeral `UserDefaults` suite) instead of reading the shared one or adding guards the product does not have.
- Test files are named after the object under test; test names describe behavior.

## Where tests and fixtures live

- Hostless `Tests/SlashVibeLogicTests/` by default, keeping the feature-domain path. Hosted `Tests/SlashVibeTests/` only for tests that need `SlashVibeApp`, `Bundle.main`, or an AppKit or packaged-helper contract. Device and embedded suites sit in the `Device/` folder of either.
- Shared doubles live in `Tests/SlashVibeTests/Support/`, which both targets compile.
- Synthetic, provider-independent data fixtures live under `Tests/Fixtures/<feature>/`. Replays of real captures contain user session content and stay under `lab/`.
- A data fixture never sits in a directory covered by an Xcode synced group, such as under `Tests/SlashVibeLogicTests/`: the synced group copies non-source files into the test bundle, same-named fixtures from different providers collide, and tests resolve fixtures from the repository checkout through `#filePath` anyway.
- Test assets are in English — JSON and JSONL under `Tests/Fixtures/`, inline protocol samples, fixture READMEs — because they are shared across ends: the firmware and the plugin SDK. Chinese stays in test code comments, `#expect` messages, and product copy that simulates user speech. No absolute development-machine paths; write `/Users/example`.

## Running

`./Scripts/testing/run_tests.sh [software|device|all]` runs the pre-checks and then the suites. The default `software` scope skips every Device suite; `--filter <Substring>` runs one feature area. Details are in [Scripts/README.md](../../Scripts/README.md).

`./Scripts/checks/check_test_budget.sh --report` prints the number of `@Test` declarations per domain next to a reference ceiling, to show where tests concentrate. It is a report, not a gate: no layer has a quota, `run_tests.sh` runs it in report mode, and a domain near its ceiling is a signal to merge same-layer duplicates before adding cases. The ceilings are set in the script.

## Related

- Related: [[architecture/testability]]
- Related: [[architecture/state-and-data-flow]]
- Related: [[modules/AgentMonitoring/end-to-end-testing]]
