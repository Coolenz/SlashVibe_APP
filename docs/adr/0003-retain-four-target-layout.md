---
doc_type: adr
status: accepted
project: slashvibe
tags:
  - swiftpm
  - module-boundary
  - composition
---

# Retain the Four-Target Layout

## Status

Accepted.

## Context

The app-side layering targets in the Xcode project:

- `SlashVibeDomain`
- `SlashVibeApplication`
- `SlashVibeInfrastructure`
- `SlashVibeApp` (the app executable, product `SlashVibe`)

The device side is outside this decision: it has its own targets (`SlashVibeDeviceProtocols`, `SlashVibeDeviceRuntimeCore`, `SlashVibeDeviceClient`, `SlashVibeDeviceRuntime`, `SlashVibeDeviceBridge`) per [0009](0009-device-runtime-process-isolation.md), [0010](0010-host-device-contract-separation.md) and [0012](0012-usb-pw-hdlc-link.md), and the helper executable `SlashVibeAgentBridge` stands alone.

This decision evaluates whether to split the app side further, for example into a `SlashVibeComposition` library or `AgentMonitorDomain` / `EmbeddedDisplayDomain` targets.

## Decision

Keep the four app-side layering targets unchanged, and add no further library target on the app side.

Evaluation conclusions:

| Candidate | Conclusion | Reason |
|------|------|------|
| Add a `SlashVibeComposition` library | Not done | `SwitchableSpeechProviders` is tightly coupled with Settings stores such as `SpeechSettingsStore`; splitting a target needs a large-scale migration, and the benefit is mainly reducing the tests' dependence on the executable, at a high cost |
| Split `AgentMonitorDomain` / `EmbeddedDisplayDomain` | Not done | `SlashVibeDomain` is already organized by subdirectory; a separate target adds build complexity, with no cross-project reuse or independent compilation need |
| Keep the existing 4 targets | Adopted | Layering is consistent with ADR-0001; the directory layout and Composition split solve the navigation problem |

Composition builders live in `SlashVibeApp/Composition/`, as a directory-level split rather than a new target.

## Consequences

Benefits:

- The SwiftPM dependency graph stays simple, consistent with the layering of ADR-0001.
- Tests can continue to `@testable import SlashVibeApp` to cover provider switching and store logic.
- Avoids introducing extra compilation units and cross-target visibility adjustments just to "look clean".

Costs:

- The `SlashVibeApp` executable target still contains UI, Settings stores and Composition adapters, so the compilation unit is large.
- If Composition needs to be reused across apps or distributed as a standalone framework in the future, the split needs to be re-evaluated.

## Triggers for Revisit

The target boundaries should be re-evaluated in the following situations:

- Composition or provider-switching logic needs to be reused in a second executable / framework.
- A subsystem needs strong compilation isolation (for example, shipping an SDK separately or forbidding the UI target from depending on some adapter).

## Alternatives Considered

- Add a `SlashVibeComposition` library: rejected. The adapters are too tightly bound to the app Settings, and the benefit of splitting does not cover the migration cost.
- Split `SlashVibeDomain` into multiple domain targets: rejected. The file count is small, and subdirectories already express the boundaries.

## Related

- Authority: [[adr/0001-macos-app-as-business-source]]
- Related: [[modules/SlashVibeApp/overview]]
- Implemented by: `Package.swift`
- Implemented by: `Sources/SlashVibeApp/Composition/AppDependencies.swift`
