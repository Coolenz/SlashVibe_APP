# 0003 Retain the Four-Target Layout

Keep the app side at four targets (`SlashVibeDomain`, `SlashVibeApplication`, `SlashVibeInfrastructure`, `SlashVibeApp`) and organize composition and domain areas by directory instead of adding library targets.

## Context

The app side of the Xcode project is split into four layering targets: `SlashVibeDomain`, `SlashVibeApplication`, `SlashVibeInfrastructure`, and `SlashVibeApp` (executable product `SlashVibe`). Device-side targets (`SlashVibeDeviceProtocols`, `SlashVibeDeviceRuntimeCore`, `SlashVibeDeviceClient`, `SlashVibeDeviceRuntime`, `SlashVibeDeviceBridge`) are governed separately by [0009](0009-device-runtime-process-isolation.md) and [0010](0010-host-device-contract-separation.md), and the `SlashVibeAgentBridge` helper executable stands alone.

This decision evaluates whether to split the app side further into a `SlashVibeComposition` library or per-feature domain targets such as `AgentMonitorDomain` and `EmbeddedDisplayDomain`.

## Decision

Keep the four app-side targets unchanged and add no further app-side library targets.

Composition wiring lives under `Sources/SlashVibeApp/Composition/`, and domain boundaries are expressed by subdirectories inside `SlashVibeDomain`.

Revisit this boundary only if composition logic must be reused in a second executable or framework, or if a subsystem requires hard compile-time isolation.

## Consequences

- **Positive**: The Xcode target dependency graph stays simple and matches the layering of [0001](0001-macos-app-as-business-source.md).
- **Positive**: Hosted tests can continue to `@testable import SlashVibeApp` to cover provider switching and settings stores without cross-target visibility churn.
- **Negative**: `SlashVibeApp` remains a large compilation unit containing UI, settings stores, and composition adapters.
- **Negative**: Reusing composition wiring in another app or standalone framework later will require extracting it then.

## Alternatives Considered

- **Add a `SlashVibeComposition` library**: Rejected. Composition wiring (such as `SpeechComposition`) is tightly coupled to app settings stores (`SpeechSettingsStore`); extracting it requires a large migration mainly to reduce test dependence on the app executable.
- **Split `SlashVibeDomain` into feature targets (`AgentMonitorDomain`, `EmbeddedDisplayDomain`)**: Rejected. Subdirectories already express the boundaries, and there is no cross-project reuse or independent compilation need.

## Related

- Authority: [[adr/0001-macos-app-as-business-source]]
- Related: [[modules/SlashVibeApp/overview]]
- Implemented by: `SlashVibe.xcodeproj/project.pbxproj`
- Implemented by: `Sources/SlashVibeApp/Composition/AppDependencies.swift`
