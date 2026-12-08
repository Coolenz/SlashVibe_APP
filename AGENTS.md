# SlashVibe App — agent guide

SlashVibe is the macOS companion app for the SlashVibe device: it drives the device's screen and reads its buttons, joystick and microphones over USB, and runs the product features on top of them. The current feature list is in the [README](README.md#what-it-does). This file is the entry point for a coding agent: how to work here, and where each rule lives. The rules themselves are in `docs/`; this file states each in one line and links to the full one. A few — the priorities below among them — live only here.

## Priorities

When a change involves a trade-off, these decide it.

- **Let it crash.** Fail fast with `preconditionFailure` / `fatalError` when a build-time contract is broken: a required bundled resource is missing, an invariant is violated. Anything that depends on runtime external state — files, processes, network, permissions, devices — gets an explicit error surface instead, because that state differs from machine to machine. No silent fallback that hides a broken contract.
- **Errors go to whoever can fix them.** Match the response to the scope of the fault: a bad payload earns a payload-level report, not a torn-down session. A missing capability disables only the step that depends on it.
- **Nothing fails silently.** When a boundary cannot do its job, it leaves a record that can be found afterwards and either throws or degrades explicitly with the reason. An empty value, a default, or a no-op is never how a failure is reported.
- **Unknown is not a value.** When something cannot be read, show it as unknown or unavailable, never as 0, a default, or a stale value.
- **Business reality first.** Escalate anything that breaks dictation, text insertion, persisted data, or a user-visible workflow. De-escalate theoretical races in best-effort background features. Describe a problem by its business effect first — what a user sees or what data is at risk; the mechanism is evidence, not the headline.
- **Ask the primary question, settle the secondary ones, leave the trivial ones.** When a question could go to the requester and they have given no direction, sort it by what its answer changes. A question whose answer changes what a user sees, or the shape of the system the change leaves behind, is primary: ask, with a recommendation. One that matters to correctness or to the next reader of the code is secondary: settle it by the priorities in this file — including leaving a fix that costs more than the behavior it protects — and state the choice in the delivery report. One that changes nothing a user or the next reader would notice is trivial: leave it.
- **Minimal feature first.** Build the smallest version that satisfies the current business need; extend it only when a real case shows the gap.
- **Merge before you add.** A new feature starts with the features that already exist: is this one of them under another name, or a wider case of one of them? Widen or merge an existing feature instead of adding a sibling; the goal is the smallest model that carries the business. This is about shape — how many concepts — where minimal feature first is about scope — how much to build.
- **Right for the part is not right for the whole.** Each special case, flag or parallel path is defensible on its own; ten of them are complexity nobody chose. Before adding one, count its siblings; at the third of a kind, generalize instead of adding another. Review a change by the system it leaves behind, not by whether the change alone is reasonable.
- **Prefer the direct path.** Extra code pays for itself through clearer invariants, simpler reasoning, or protection of a real product behavior.
- **Your machine is not the user's.** Passing locally says nothing about a fresh install with no data, no permissions and no device, or about a machine with other paths, third-party versions, persisted data, device firmware, accounts, language or network. When a change could behave differently there, the delivery report lists each risk — trigger, what the user would see, mitigation, what is unverified — or "none", and states what was verified where.

## Commands

- Build and run: open `SlashVibe.xcworkspace`, scheme `SlashVibe`.
- Tests: `./Scripts/testing/run_tests.sh [software|device|all]`. It runs the pre-checks first. The default `software` scope skips every Device suite; run `device` or `all` before landing changes under `SlashVibeDevice*` or a `Tests/*/Device/` folder.
- One feature area: `./Scripts/testing/run_tests.sh --filter <Substring>`. One test: `./Scripts/testing/run_single_test.sh <TestIdentifier>`.
- The test runners sign the test run themselves: a project that names no development team is signed ad-hoc so the app-hosted tests build, and the choice is printed at startup.
- Do not call `xcodebuild test -only-testing:` directly: the default parallel workers can run the same test twice and fail spuriously.
- Build, sign, package and release: [Scripts/README.md](Scripts/README.md).
- Plugin SDK: `cd sdk/node && npm test`; start from [sdk/AGENTS.md](sdk/AGENTS.md).

## Code style

- 4-space indentation, one primary type per file, `UpperCamelCase` types, `lowerCamelCase` members. There is no SwiftLint or SwiftFormat config; match the surrounding code. Names follow [Naming principles](docs/architecture/naming.md).
- A comment carries constraints, invariants, ordering dependencies and traceable sources, never the development process: [Code comments](docs/architecture/code-comments.md).
- UI uses the design system as it is: [Design system rules](docs/modules/App/design-system.md).
- `SlashVibe.xcodeproj/project.pbxproj` is maintained in Xcode. Filesystem-synced groups pick up new files under `Sources/` and `Tests/` automatically; add targets and build phases in Xcode, never regenerate the project from a script.
- Repo automation lives only under `Scripts/`; register a shipped script in [Scripts/README.md](Scripts/README.md).

## Testing

- Test behavior, not details: [Layered testing](docs/architecture/testing.md). A test asserts what the observer of its layer can see, once, in the layer that owns the kind of mistake it catches.
- Shape code so a test can reach the behavior: [Testability](docs/architecture/testability.md). A seam exists only for a behavior that cannot be verified without it.
- A behavior change comes with a test whose name says what the observer of its layer would see if the behavior broke; a name that cannot be written that way means no test. A guard for a real-world bug carries `.bug(id:)`.
- A new test goes to the hostless `Tests/SlashVibeLogicTests/` by default. The hosted `Tests/SlashVibeTests/` is for what needs `SlashVibeApp`, `Bundle.main`, or an AppKit or packaged-helper contract. An integration test file sits in `Integration/` under its feature folder; a unit test file sits flat.

## Documentation

- `docs/` is the knowledge base; start at [docs/README.md](docs/README.md). When a document conflicts with the implementation, fix the document in the same change.
- Before adding or changing a document, read [Documentation rules](docs/governance.md): what may enter `docs/` (presence means adopted — designs that are not in the code stay out), the kind of document, its budget, its skeleton. `./Scripts/checks/check_docs.sh --report` lists what breaks them.
- A failure mode that could recur is recorded under `docs/pitfalls/` ([index](docs/pitfalls/README.md)), following the pitfall skeleton.

## Read before you change

| Before you | Read |
|---|---|
| add or move a module, or change what a layer may import | [Layer guidance](docs/architecture/layer-guidance.md) |
| change how state reaches the screen, or add a multi-step flow | [State and data flow](docs/architecture/state-and-data-flow.md) |
| add a seam, a protocol double or an injection so a test can reach a behavior | [Testability](docs/architecture/testability.md) and [Layer guidance, section 7](docs/architecture/layer-guidance.md#7-composition-root-rules) |
| work in `Sources/SlashVibeApplication` or `Sources/SlashVibeInfrastructure` | [Layer guidance](docs/architecture/layer-guidance.md), [State and data flow](docs/architecture/state-and-data-flow.md), and the owning capability under [docs/modules](docs/modules/README.md) |
| work in `Sources/SlashVibeApp` | [App overview](docs/modules/App/overview.md); for an overlay panel, [Design system rules](docs/modules/App/design-system.md#floating-panels) |
| change the Mac ↔ firmware wire format | [Wire protocols](docs/modules/Device/wire-protocols.md) and the shared vectors in [Tests/Fixtures/DeviceProtocols](Tests/Fixtures/DeviceProtocols/README.md); the contract tests of both ends pass before merge |
| touch the device link, settings, or firmware update | [Device overview](docs/modules/Device/overview.md); for firmware, [Device firmware update](docs/modules/Device/device-firmware-update.md) |
| touch the plugin host or plugin protocols | [Plugins overview](docs/modules/Plugins/overview.md); for author-facing SDK changes, [sdk/README.md](sdk/README.md) → [sdk/AGENTS.md](sdk/AGENTS.md) |
| touch Agent Monitor | [AgentMonitoring overview](docs/modules/AgentMonitoring/overview.md) → [the process](docs/modules/AgentMonitoring/design/process.md): twelve steps, at each what is shared and what the agent supplies → [design.md](docs/modules/AgentMonitoring/design.md), the sole authority → the agent's chapter under `docs/modules/AgentMonitoring/design/agents/` and the [agent matrix](docs/modules/AgentMonitoring/agent-matrix.md) |
| touch microphone routing or audio capture | [Audio capture](docs/modules/VoiceInput/audio-capture.md) |
| touch how text is pasted into the target app | [Text delivery](docs/modules/VoiceInput/text-delivery.md) |
| touch dictation records | [Dictation records](docs/modules/VoiceInput/dictation-records.md) |
| touch backend auth | [Backend auth](docs/modules/Auth/backend-auth.md) |
| change app launch, permissions, or signing | [Application shell](docs/modules/App/application-shell.md), [Permissions](docs/modules/App/permissions.md), [signing pitfalls](docs/pitfalls/local-signing-and-permissions.md) |
| hit or fix a pitfall | [pitfalls](docs/pitfalls/README.md) |

## Pull requests

Follow [CONTRIBUTING.md](CONTRIBUTING.md): Conventional Commits, a sign-off on every commit, one change per pull request, opened as a draft while the approach is under discussion.

The pull request description, not the commit messages, carries the user-visible changes, the verification steps, whether it was tested on a real SlashVibe device and on which firmware, screenshots for UI changes, and the environment risks listed under "Your machine is not the user's".

## Security and boundaries

- Never hardcode API keys or secrets. Keep machine-specific configuration — signing identities, keychains, keys, absolute paths — out of the repository.
- Business clients do not read tokens directly and do not build their own 401 retry; the credential flow is in [Backend auth](docs/modules/Auth/backend-auth.md).
- Do not commit generated `dist/` or `release/` artifacts unless the release process requires them.
- A change to the device protocol or the plugin protocol starts with an issue: the app, the firmware and existing plugins are all affected ([CONTRIBUTING.md](CONTRIBUTING.md)).
