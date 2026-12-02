# Testability

Code is test-friendly within a complexity budget: a seam is added only to verify a concrete behavior, never just in case, and [The budget](#the-budget) says which seams earn their place. Testable is a property of the code; whether a test is written is decided in [Layered testing](testing.md#why-a-test-exists). The rules apply when adding code and when a module is touched to land integration or end-to-end tests. They do not trigger refactoring ahead of that.

## Rules

- **Separate decisions from effects.** Parsing, reduction, state transitions, and planning are pure logic. I/O, time, randomness, and processes stay at the edge.
- **One entry per external dependency.** Its interface is shaped by the operations the product needs, not by the surface of the system API.
- **Inject only at boundaries.** Internal collaborators are constructed directly; what gets injected is what we do not control.
- **Time is a dependency.** Code that decides on timeouts, retries, or cadence receives a clock or injectable durations. Code that only measures or logs does not.
- **State machines are explicit.** The legal states and transitions of a lifecycle or workflow live in one place, and an illegal transition crashes.
- **One composition root.** Production and tests assemble from the same recipe and differ only in what is plugged in at the boundaries ([layer guidance, section 7](layer-guidance.md#7-composition-root-rules)).

## The budget

- **Decisions must be testable; adapters need not be.** An adapter is the code that only talks to an external interface, on the condition that it holds no decisions: those are extracted and tested on their own. Reference: `CaptureDeviceBinding` isolates the audio IO unit rebind decision behind injectable closures so tests cover the decision without touching CoreAudio, while `SystemMicCaptureSource` simply calls `CaptureDeviceBinding.live`.
- Open a seam only for a concrete behavior to verify.
- A test sits in the lowest layer the seams that already exist reach; opening a new seam to reach a lower layer is a separate decision, taken under this budget. For a decision that sits next to an effect — a timeout, a retry, a write — extracting the decision into a pure function comes before injecting a double.
- Prefer the changes that also lower complexity (pure functions, explicit state machines). Be skeptical of the ones that only add indirection (protocols, wrappers, containers).
- The test for a seam is to remove it: if no behavior loses the only place it can be verified, the seam should not exist.

## What this means per layer

- **Application** ([module overview](../modules/SlashVibeApplication/overview.md)): lifecycle and workflow states are an explicit state machine. Timeouts, backoff, confirmation windows, and cadence come in through `init` as durations or a clock, so tests never wait on wall-clock time.
- **Infrastructure** ([module overview](../modules/SlashVibeInfrastructure/overview.md)): an adapter makes calls and translates failures into the domain error at the boundary. It holds no branching, retries, backoff, or state that decide product behavior. An adapter that cannot do its job reports it; it never answers a failure with an empty or default value.
- **Composition**: when a test seam is needed, inject a closure or protocol double through `init` ([layer guidance, section 7](layer-guidance.md#7-composition-root-rules)).

Which layer of tests verifies what is in [Layered testing](testing.md).

## Related

- Related: [[architecture/layer-guidance]]
- Related: [[architecture/testing]]
- Related: [[architecture/state-and-data-flow]]
- Implemented by: `Sources/SlashVibeInfrastructure/Voice/Audio/CaptureDeviceBinding.swift`
