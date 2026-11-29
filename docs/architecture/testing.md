---
doc_type: architecture
status: in-progress
project: slashvibe
scope: system
tags:
  - testing
  - fixtures
---

# Test system layered architecture

Four layers: static pre-checks → hostless logic tests → CLI end-to-end → Desktop end-to-end. The layering follows the assertion surface: provider format contracts are pinned in the hostless layer, workflow and writeback loops in the end-to-end layer, and GUI-internal actions go to the manual checklist.

## Problems solved

1. Code agents (claude / codex / opencode) update frequently: replay fixtures from real captures go stale with every update, and re-capturing is a manual process with high cost.
2. Real captures contain user session content and live under `lab/agent-monitoring/fixtures/`; synthetic, provider-independent test data lives under `Tests/Fixtures/`.
3. The three verification goals need different layers: provider format drift must turn red early; SlashVibe's own UI workflows must be clickable; the writeback loop must be proven to work end to end.

## Current implementation

**Tier 0 static pre-checks**: `run_tests.sh` first runs the layer-boundary and localization checks.

**Tier 1 hostless logic tests**: `SlashVibeLogicTests`, about 1,920 `@Test`, sharded in parallel, about 75 seconds; hosted exceptions go to `SlashVibeTests` (about 240 cases, on the order of 20 seconds). Assertions land on phase, display and effect (pipeline tests enter only through the public entry and exit through the public view).

**Fixture home rules** (single source of truth):

| Category | Location | Rationale |
|---|---|---|
| Synthetic contract fixture | `Tests/Fixtures/AgentMonitor/conformance/` | Does not change with agent updates; lowest running cost in the hostless layer |
| Replay of real captures | `lab/agent-monitoring/fixtures/replay/` | Contains real session content; tests resolve it from the repository checkout, not as bundle resources |

> [!IMPORTANT]
> **Put data fixtures in `Tests/Fixtures/`, not in directories covered by an Xcode synced group** (such as under `Tests/SlashVibeLogicTests/`). A synced group copies non-source files into the test bundle, and same-named fixtures from different providers collide during the copy; path resolution goes through the repository checkout location (relative to `#filePath`) and is independent of bundle resources. `Tests/ScriptTests` is a precedent of the same kind.

### Where test cases go

- Tests use Swift Testing (`import Testing`, `@Suite`, `@Test`) and are split across two targets. New tests go to the hostless `Tests/SlashVibeLogicTests/` by default, keeping the business-domain subpath; only tests that genuinely depend on `SlashVibeApp`, `Bundle.main` or an AppKit / packaged-helper contract go to the hosted `Tests/SlashVibeTests/` (including the hosted device suites in `Tests/SlashVibeTests/Device/`).
- Shared doubles and fixtures live in `Tests/SlashVibeTests/Support/`, which both targets compile; for the home of data fixtures see the table above.
- Device and embedded suites are placed by business domain: hostless ones in `Tests/SlashVibeLogicTests/Device/`, hosted ones in `Tests/SlashVibeTests/Device/`.
- Test files are named after the object under test (e.g. `VoiceSessionCoordinatorTests.swift`), and test names describe behavior.
- Behavior changes must add tests, especially coordinator state transitions, provider switching and adapter boundaries.
- Suite identifiers are constrained by the `run_tests.sh` startup check: a Suite display name contains only `[A-Za-z0-9_]`, or has no display name — the identifier matching of `xcodebuild -only/-skip-testing` cannot match display names containing spaces, hyphens or CJK, so range filtering and sharding would silently fail; every type containing `@Test` carries an explicit `@Suite` — implicit suites are invisible to the script's suite enumeration.

**Test assets are in English**: JSON/JSONL under `Tests/Fixtures/`, inline manifests / protocol samples in test code, and the README in each fixture directory are all in English — this is data shared across ends (firmware, plugin SDK), and Chinese blurs encoding, escaping and diff judgments. Chinese stays only in test code comments, `#expect` failure messages, and product copy that simulates user speech (the latter is itself a test of Chinese input). Assets do not contain absolute development-machine paths; use placeholders such as `/Users/example`.

## Origin of test cases

Every test must be able to answer "why do I exist". The answer determines its category, marking and retention:

| Category | What it answers | How to mark | Retention |
|------|-----------|--------|------|
| Pins a contract | Which externally observable contract it pins | Point to the source: in domains with a use-case table write the use-case number, elsewhere write the design doc's "file + section name" | Keep |
| Guards a pitfall | Which real failure it guards against | `.bug(id: "<failure id>", "<one-line description>")` | Keep permanently |
| Cannot answer either | — | — | It pins implementation shape: do not add; existing ones are handled under "Test case boundaries and budget" |

Source of a contract pin: write the source as "file + section name" so that readers can locate and verify it; in domains that maintain numbered use cases (such as the `UC-…` entries in AgentMonitoring's design docs), cite the number together with the file.

Marking for pitfall guards, example:

```swift
@Test(.bug(id: "agent-island-open-during-orb-drag-loses-mouse-up", "auto-expands while dragging the orb, the drag handle is removed mid-drag, the release is never received, and the drag state is stuck forever"))
func openDuringOrbDragEndsDragOnRelease() { … }

@Test(.bug(id: "docs/pitfalls/suspend-resume-silent-death.md", "monitoring silently dies after the gate is deactivated and resumed"))
func reactivatedGateKeepsStreaming() { … }
```

Fill `id` with a stable identifier of the failure: write the number if there is an issue number, otherwise a repo-unique kebab-case short name (or, when the failure is documented in a pitfall entry, the entry's repo-relative path); the second string describes the failure symptom in one sentence. `id:` must come first: the first positional argument of `.bug` is validated as a URL, and writing `.bug("title", id: …)` produces a warning.

Pitfall guards are registered on demand: an entry earns its place when meeting the failure again would waste more than 30 minutes, the symptom is far from the root cause, or the avoidance rule affects the build or an external integration.

Reverse registration applies only to tests that have a registered source: where a use-case table exists, a row registers the `Suite.function` that pins it. Write once in each direction, so that the source can be found from the test and the test from the source.

## Test case boundaries and budget

A test case answers one question: does it pin an externally observable contract, or the shape of the current implementation? A case that pins implementation shape has to be carried along in every refactor, and its maintenance cost exceeds its deletion cost.

**Pin contracts** (keep):

- Cross-process, cross-version formats: USB CDC shared vectors (`Tests/Fixtures/DeviceProtocols/`), the local IPC contract, PluginLink golden frames, provider events and fixtures, Conformance T1–T13.
- Persistence schema, migration, data-loss invariants.
- Terminal states and error surfaces of user-visible state machines: one happy path per main flow, plus the key failure branches.
- Security and permission boundaries, module-boundary error translation, firmware update safety gates.
- Pin one behavior at one layer only: a new test first answers which row of the use-case table it belongs to; one that cannot answer is a regression test — after the fix lands, fold it into a case anchor or retire it, and do not keep both long term.
- Pipeline tests enter only through the public entry and exit through the public view: fields of value types are interfaces, while the internals of reducers / ingest are not — assertions land on phase / display / effect, not on intermediate states.

**Do not pin implementation shape** (delete or consolidate):

- Internal phases, intermediate states, mock call counts and order, logs and copy text, layout coordinates, animation frames, generated-code shape, field-by-field projection.
- Shapes already guaranteed by the type system: Codable round trips, default values, rawValue, field presence.
- The same behavior repeated across layers: for coordinator, model and projection, keep only the highest layer.
- Cell-by-cell exhaustive matrices: use table-driven `@Test(arguments:)` with representative rows and assert invariants (terminal state, exactly one publish, no second completion), without asserting publish counts per cell.

**Budget**: the number of `@Test` declarations per domain must not exceed the table below. When over budget, merge same-layer duplicates first, then add new cases.

| Domain | Limit |
|---|---:|
| AgentMonitor | 650 |
| Device domain (display/firmware/IPC/debug/hardware) | 930 |
| Voice | 200 |
| App presentation layer (Onboarding/shell/records/update/settings) | 220 |
| Other App feature domains (Auth/dictionary/keymap/stats/notices/storage/hardware/host environment) | 160 |
| DevicePlugins | 240 |

The limits sit 5–8% above the actual counts per domain. The budget is guarded by `Scripts/checks/check_test_budget.sh` in the `run_tests.sh` pre-checks; the domain → path mapping lives in the script's `DOMAINS`.

When deleting a case that pins only implementation shape, if it guarded visuals or motion, register it in the manual checklist; if it guarded timeouts, permissions or data invariants, replace it with one coarser contract case and leave no hole.

## Target state

### Tier 2: CLI end-to-end (mock LLM + official agent)

```
Scenario script → mock LLM service → official agent CLI → SlashVibe (relay→ingress→island)
                ↑                                        ↓ AX click approve/answer
                └──── writeback returns, agent continues ←──────────┘
```

- **Mock LLM service**: a local HTTP service with dual-protocol encoding (Anthropic Messages SSE, OpenAI Responses). A scenario script is a declarative turn sequence (tool call → tool needing approval → approve → wrap-up); it generates the agent's responses on the fly per script and records a request log.
- **Official agent CLI**: the real binary runs a complete turn, and the hook frames / rollout / session files are the real output of the current version. The version can be pinned (stable track) or follow the latest (drift-detection track).
- **AX automation drives only SlashVibe's own UI** (island, approval card); it does not click third-party GUIs.
- **Three assertion surfaces**:
  - A event level: observation / snapshot assertions; provider format drift must turn red, and silent degradation is forbidden.
  - B workflow: card phase and display.
  - C terminal state: the tool is actually executed in the agent transcript, plus the mock service's request log (tool_result returned), proving the writeback loop.

> [!NOTE]
> **Why scripts can replace replay fixtures**: the value of replay is "fresh capture", but static data starts aging the moment it is captured; a script drives the official agent so that every run produces the truth of the current version, and the re-capture process is dropped. The script itself is an executable scenario definition.

### Tier 3: Desktop end-to-end (incremental contracts)

CLI and Desktop share the files under `~/.claude` and `~/.codex`, and the shared read paths (rollout tail reading, hooks config) are covered by Tier 2. The Desktop layer adds only incremental contracts:

- Claude.app: shape of the GUI session store, `claude://resume` jumps, liveness probing, GUI context of hook frames.
- ChatGPT.app: shape of rollouts / threads produced by the desktop.
- Mechanisms to verify (two probes): whether the Codex runtime of ChatGPT.app reads the custom provider of `~/.codex/config.toml`; whether the Claude Code embedded in Claude.app honors `ANTHROPIC_BASE_URL`. If they pass, Desktop is fully orchestrated against the mock backend; if not, it falls back to a small-scale smoke test against the real backend.

### Exceptions and manual checklist

- **Codex IPC lane**: the IPC server is the ChatGPT.app main process and cannot be replaced by a mock. Semi-automatic verification: the real app triggers traffic, and an assertion script checks client behavior.
- **Codex GUI-internal approval actions** (the execute button of exit_plan_mode): stay inside the GUI, unobservable by any external client, and go to the manual checklist.
- **Visuals and motion**: Onboarding playback geometry, recording overlay glyphs and layout, and panel coordinates are pinned only by pixels and frames and are checked by hand; before release, manually check the three places: onboarding playback, the recording overlay, and the settings page.

## Current constraints

- Tier 2 / Tier 3 are not in place; `ClaudeElicitationTests` reads replay fixtures from `lab/`.
- Voice-context AX scenarios run on synthetic AX trees (`ScreenContextPipelineTests`: chat layout and document app); live capture from real apps is not part of the repository.
- End-to-end does not enter hostless CI: AX automation needs accessibility permission and a real WindowServer, so it is positioned as local and nightly tracks.
- Starter slice: Anthropic SSE single protocol + claude CLI single agent + a single Bash approval script, with at least one assertion each for surfaces A/B/C.

## Related

- Related: [[architecture/layer-guidance]]
- Related: [[modules/AgentMonitoring/design]]
