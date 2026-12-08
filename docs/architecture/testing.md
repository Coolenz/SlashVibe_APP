# Layered testing

A test pins behavior, not details: what the observer of its layer can see, never how it is produced ([Behavior at each layer](#behavior-at-each-layer)). Each behavior has one home: the layer that owns the kind of mistake it catches ([Placing a test](#placing-a-test)). Tests come in three layers: unit, integration and end-to-end.

## The three layers

A layer is decided by what the test replaces, and that decides what a red test tells you to fix.

| Layer | Subject | Replaced | Answers | A red test means |
|---|---|---|---|---|
| Unit | one type | every other part of ours | Is this decision right? | a decision is wrong: a rule, a formula, a parse, a reduction |
| Integration | one subsystem, real inside and assembled by the production recipe | the outside world: the agent's files and processes become real captures or fixtures in the agent's format; the OS stays real, inside a sandbox (a temporary directory, our own socket and child process); time is injected | Are the parts wired right? | a joint is wrong: assembly order, a skipped step, an effect that never arrived, a second publish, a wrong assumption about the OS |
| End-to-end | the deliverable: the packaged app and its helpers | as little as possible; on Agent Monitor only the LLM backend | Do our assumptions hold in reality? | an assumption is wrong: a third party drifted, the real agent rejects what we wrote, packaging, signing, permissions, multi-process timing |

- An integration test enters through the public entry of a flow and exits through its public view: a snapshot, a stream, a written file, the bytes on a connection. It asserts no intermediate state and leaves no double inside the subject.
- An end-to-end test enters through the user and exits through what the user sees. On Agent Monitor that surface is the device screen, and the simulated device stands in for it: it runs the screen firmware, so only the hardware track needs a real device ([Agent Monitor end-to-end testing](../modules/AgentMonitoring/end-to-end-testing.md)).

## Placing a test

Ask in order; the first hit decides:

1. Does a third party take part for real: the agent, the device, permissions, the packaged build? End-to-end.
2. Would a red test be fixed in one type's decision, and does the test assemble that one type alone? Unit.
3. Everything else is integration.

To assemble is to connect two or more production types that each hold logic, in the test or in its harness; what a type calls inside itself is part of that type. Behavior produced by a system we do not own counts as a second participant: passing time, event delivery, a process, a socket. A file that only holds an input or an output does not.

## Behavior at each layer

Behavior is what the observer of the layer can see; detail is how it is produced.

| Layer | Observer | Behavior | Detail |
|---|---|---|---|
| Unit | the caller of the type | the return value, the thrown error, one effect on a boundary the type owns (one publish, one write) | private helpers, intermediate state, the calls between internal parts |
| Integration | the consumer of the flow | the public outcome: a snapshot, a published state, a file, a record | intermediate states, the order of calls between real parts |
| End-to-end | the user | what the device screen shows, what lands at the cursor | logs, timings, the inside of a helper process |

A call on a double is behavior only when the outside world would receive it — a paste, a frame sent to the device; the conversation between internal parts is detail.

## What each layer covers

- **Unit tests carry no quota.** They grow with the code, and each one says why it exists.
- **Integration tests cover every standard business flow**, from its public entry to its public outcome: device firmware update, sign-in and software update, the dictation round trip, an agent event onto the device screen and its answer written back, device plug and the display session, plugin install and configuration.
- **End-to-end tests cover the important product paths**, Agent Monitor and device firmware update first, and stay few. They run on a development machine on demand, not on every commit: they need a real WindowServer and the real agent CLI.

The in-process full-chain suites for the flows above are not in place yet, except four scenarios of the agent-monitor flow under `Tests/SlashVibeTests/AgentMonitor/Integration/`: the hook lane, driven by the packaged relay and a real capture; the display side, which carries a captured question onto the real screen firmware through the simulated device and answers it with the device's keys; the runtime's suspend and resume, which stops the lane while a question waits and starts it again; and the Claude data plane, which replays a captured transcript from the directories Claude Code keeps, while the runtime is suspended and started again. Each starts and stops the lane through the monitoring runtime itself. The end-to-end layer lives under `Tests/E2E/` (run via `./Scripts/testing/run_e2e.sh`), with its first slice `scenarios/agent_monitor/claude_choice_question.json`: the packaged app and the real `claude` CLI against a mock model, one choice question answered on the simulated device. These rules are what the four are built against.

## Each behavior is verified once

A test costs writing and every later change. These rules keep the suite as small as the behaviors it pins:

- Each behavior has one home, the layer that owns its kind of mistake ([The three layers](#the-three-layers)), and is never verified again in another. The seams that already exist decide how low a test can sit without opening a new one ([Testability, The budget](testability.md#the-budget)); a test that sits in a higher layer for that reason is placed and named as that layer.
- A joint is verified through the production recipe, never through a harness that wires the parts by hand: such a test proves the harness, and the real wiring stays unverified.
- Whatever a static check can catch is not written as a test.
- What the type system already guarantees gets no test: Codable round trips, default values, `rawValue`, field presence.
- The same behavior across layers is kept once: for a coordinator, its model and its projection, keep one.
- **Unexpected flows are not enumerated as tests.** A flow is kept from getting stuck by design: it is re-entrant and recoverable ([State and data flow](state-and-data-flow.md#flows-are-re-entrant-and-recoverable)).
- A table-driven `@Test(arguments:)` takes representative rows and asserts invariants — terminal state, exactly one publish, no second completion — rather than a cell-by-cell matrix.

## Why a test exists

Before adding a test, finish this sentence in its name: *the observer of this layer would see ___ if this behavior broke*. Nothing to write — the type system, a static check, or the way the code is built already answers it — means no test.

Two kinds of test carry more than a name:

- **A pitfall.** A guard for a real-world bug carries `.bug(id: "<stable id>", "<one line>")`; `id:` comes first, because the first positional argument is validated as a URL. The id is an issue number or a repo-unique kebab-case slug; the path of a `docs/pitfalls/` entry may serve as the id.
- **A cross-end format.** A test of a format the firmware or a plugin also implements cites the document that states it — `// Contract pinned: docs/modules/Plugins/plugin-link-v1.md "Message catalog".` — so the two sides change together.

## What to pin and what to leave out

Keep:

- Cross-process and cross-version formats: the USB CDC shared vectors under `Tests/Fixtures/DeviceProtocols/`, the local IPC contract, PluginLink golden frames.
- Persistence schema, migration and data-loss invariants.
- The terminal states and error surfaces of user-visible state machines: one happy path per main flow, plus the key failure branches.
- Security and permission boundaries, module-boundary error translation, firmware update safety gates.

Leave out:

- Internal phases and intermediate states; calls between internal parts, their counts and order; logs and copy text; layout coordinates and animation frames; generated-code shape.

## Fakes speak the counterpart's format

A fake for something we do not control answers in the counterpart's real format. The output of a third-party CLI or an OS API comes from a real capture, a trailing newline included, never from an idealized retyping: a stub without the newline once let a version-parsing failure pass a whole test group for a week. Fixtures shared with another repository are versioned and checked on both sides.

## Writing a test

- Tests use Swift Testing (`import Testing`, `@Suite`, `@Test`). Every type containing `@Test` carries an explicit `@Suite`, and a suite's type name is what the runners address it by: `xcodebuild -only/-skip-testing` matches every suite whose type name contains the given name, so no suite name may sit inside another one's. `suite_selection.py` lists suites by type name, takes no account of display names, and rejects a name inside another.
- Wait on a condition, never on a fixed `Task.sleep`, choose a predicate that holds only once the transition has completed, and keep setup/handshake timeouts generous enough not to trip under parallel load. Wait on the observer the assertion reads: the reader of a state stream takes each frame in a turn of its own, so a fact of a double (a launch count, a recorded call) says nothing about the frame that reader holds. Wait for a listener with a connection that succeeds, never with its socket's file ([the file exists before the socket listens, and a client refused in between exits 0](../pitfalls/socket-file-before-listen.md)).
- A wait on a condition goes through `eventuallyHolds` (`Tests/SlashVibeTests/Support/EventuallyHolds.swift`, which both targets compile): it fails the test at the line that waits when the condition does not hold in time. A test file carries no polling loop of its own — not a private function, not a method on a double, not an inline `while` or `for` with a sleep — and a file that calls the helper imports Testing. A condition written on one line carries no label; a longer one carries one that says what the observer of the layer would see. A test whose next steps need the state requires the result (`try #require(await eventuallyHolds { ... })`); any other drops it. `timeout:` is passed only where the time is part of what is asserted, as a wait that must end before the event which changes the state.
- A loop that sleeps and gives up without failing is not such a wait: it returns what arrived for the caller to judge, or it waits for a quiet period. It says so right above itself, `// wait-exempt: <what it is>`, as does a loop that paces work and waits for nothing. A check that a recorder is still empty waits for nothing: it is an assertion on the spot.
- `./Scripts/checks/check_test_placement.sh --report` lists a test file that polls on its own. Agent Monitor's two folders, the Device folders (`Device/`, `DeviceAudio/` and `DevicePlugins/` under `Tests/SlashVibeLogicTests/`, and `Tests/SlashVibeTests/Device/`) and `Tests/SlashVibeTests/Support/` are held to the rule (`WAIT_ENFORCED` in the script), so a finding there fails the check; another folder is added once its report is clean.
- A child process a test starts is reaped with `posix_spawn` and `waitpid`, not with `Process.waitUntilExit()` ([Process.waitUntilExit() can hang forever under Swift concurrency](../pitfalls/swift-concurrency-wait-until-exit-hang.md)).
- Tests are not more defensive than the product: inject the global state a test depends on (such as an ephemeral `UserDefaults` suite) instead of reading the shared one or adding guards the product does not have.
- The firmware rendering library is an in-process singleton: a test that drives it sits in one serialized suite (`DisplayCompositionTests`) and stands in for the simulated device window with `SimulatedScreen`, beside the scenarios in `Tests/SlashVibeTests/AgentMonitor/Integration/`. The runners hand the library to the test host by path ([Running](#running)).
- Test files are named after the object under test; test names describe behavior.

## Where tests and fixtures live

- Hostless `Tests/SlashVibeLogicTests/` by default, keeping the feature-domain path. Hosted `Tests/SlashVibeTests/` only for tests that need `SlashVibeApp`, `Bundle.main`, or an AppKit or packaged-helper contract. Device and embedded suites sit in the `Device/` folder of either.
- Layer and host are two independent choices. A unit test file sits flat in its feature folder; an integration test file sits in `Integration/` under it, in whichever target its host needs. `./Scripts/checks/check_test_placement.sh --report` lists a flat file that uses what only integration may use. Agent Monitor's two folders and the Device folders are held to the rule (`ENFORCED` in the script), so a finding there fails the check; another folder is added once its report is clean.
- Shared doubles live in `Tests/SlashVibeTests/Support/`, which both targets compile — so nothing there may need `SlashVibeApp`, the module only the hosted target links. A helper that does sits next to the hosted tests that use it.
- Data fixtures live under `Tests/Fixtures/<feature>/` (synthetic contract fixtures and real capture replays alike, separated into subfolders such as `conformance/` and `replay/`).
- A data fixture never sits in a directory covered by an Xcode synced group, such as under `Tests/SlashVibeLogicTests/`: the synced group copies non-source files into the test bundle, same-named fixtures from different agents collide, and tests resolve fixtures from the repository checkout through `#filePath` anyway.
- Test assets are in English — JSON and JSONL under `Tests/Fixtures/`, inline protocol samples, fixture READMEs — because they are shared across ends: the firmware and the plugin SDK. Chinese stays in test code comments, `#expect` messages, and product copy that simulates user speech. No absolute development-machine paths; write `/Users/example`.

## Running

`./Scripts/testing/run_tests.sh [software|device|all] [--layer unit|integration]` runs the pre-checks and then the suites. The default `software` scope skips every Device suite; `--filter <Substring>` runs one feature area; `--layer` runs one layer and combines with both. Details are in [Scripts/README.md](../../Scripts/README.md).

A scenario that drives the simulated device's screen needs the firmware rendering library, which the test host does not carry. When `.build/firmware-screen/` holds it (`./Scripts/firmware-screen/build_firmware_screen.sh`), the runners hand its path to the hosted tests and the scenario runs; without it the scenario is skipped with a reason, and `--layer integration` run as a whole stops before running and names the build script.

`./Scripts/checks/check_test_budget.sh --report` prints the number of `@Test` declarations per domain, split by layer, next to a reference ceiling on the total, to show where tests concentrate. It is a report, not a gate: no layer has a quota, `run_tests.sh` runs it in report mode, and a domain near its ceiling is a signal to merge same-layer duplicates before adding cases. The ceilings are set in the script.

## Related

- Related: [[architecture/testability]]
- Related: [[architecture/state-and-data-flow]]
- Related: [[modules/AgentMonitoring/end-to-end-testing]]
