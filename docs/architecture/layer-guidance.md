---
doc_type: architecture
status: accepted
project: slashvibe
scope: system
tags:
  - layering
  - ddd
  - module-boundaries
---

# Layer isolation and architecture rules

> This document is the long-form expansion of the repo's module-boundary rules. When rules conflict, the output of the boundary check script (`Scripts/checks/check-layer-boundaries.sh`) prevails.

## 1. Target dependency matrix

The enforced copy of the dependency rules is the check script `Scripts/checks/check-layer-boundaries.sh`; section 9 restates them. What follows expands on those rules.

- Combine in `SlashVibeApplication` is used only for state publishing via `ObservableObject` / `@Published`; it does no view layout.
- Test targets may import all modules, but test doubles should preferably depend on Domain protocols.
- The dependency rules are also the acceptance standard for Xcode target dependencies: the `SlashVibeApplication` target does not depend on `SlashVibeInfrastructure`.

## 2. OS framework boundaries

- Domain may use Foundation only.
- Application may use Foundation + Combine only; OS/UI frameworks such as AppKit, SwiftUI, CoreGraphics, CoreBluetooth, AVFoundation and Network are not allowed.
- Infrastructure owns OS / network / file I/O; App owns SwiftUI/AppKit views and assembly.
- Typical violation: writing a default `CGEvent` implementation inside an Application coordinator. The injection point is in Composition, and the implementation lives in Infrastructure (precedent: `CGEventInputAdapter`, `Infrastructure/Hardware/`).
- Domain owns business vocabulary that holds across platforms; host environment facts live in Infrastructure. Precedents for host environment facts: disk path layout (`AgentMonitorPaths`, `Infrastructure/AgentMonitoring/`), endpoints injected at build time via `Bundle.main` (`BackendEndpointConfiguration`, `Infrastructure/Hardware/`), process start time queries (`ProcessStartTime`). Import checks alone cannot catch this kind of semantics; review judges similar cases by precedent.

## 3. Domain error rules

- Each Domain protocol is paired with a domain error enum, e.g. `CapabilitiesError`, `SpeechSessionStartError`, `AuthTokenError`.
- Infrastructure adapters translate underlying errors (`URLError`, HTTP status, decoding errors, storage errors) into domain errors at the boundary; underlying types must not leak across layers.
- Application only maps "domain error → `SpeechFailure` / user-facing copy"; it does not `as?` concrete adapter error types.
- Session-invalidation errors (such as `AUTH_REFRESH_INVALID`) must map to "re-login required" and must not fall into `.internalError` or `.connectionFailed`.
- The original error is kept on the diagnostics side: the adapter catch point logs the original error first, then throws the domain error.

## 4. Port ownership and naming

- Cross-layer ports (implemented by Infrastructure, consumed by Application / App) are declared in `SlashVibeDomain` and paired with a domain error enum per section 3.
- Intra-layer interfaces (implemented and consumed in the same layer) stay in that layer, with names that directly describe the responsibility; the `Port` suffix is reserved for cross-layer ports. Precedents for intra-layer interfaces: `CompletionNotifier`, `UserInputRouteDrain` (a closed loop inside SlashVibeApplication).
- For the three naming principles, the word-order rule and the cross-layer contract words (the fixed meanings of suffixes such as `Source`, `Port` and `Owner`), see [`architecture/naming.md`](naming.md).

## 5. Logging and diagnostics injection

- Application does not import `SlashVibeLog` directly; it outputs through an injected `logHandler` / diagnostics sink.
- Off the main thread, MainActor state must not be touched directly; calling `MainActor.assumeIsolated` off the main thread is forbidden. To return to the main thread across threads, use `Task { @MainActor in ... }` or inject a thread-safe sink.
- Infrastructure adapters may log adapter-level logs internally, but must not publish UI state.

## 6. Concurrency and task lifecycle

- `NSLock.lock()` / `unlock()` is forbidden in async contexts; use `withLock` or an actor.
- After any `await` returns, generation/session/identity must be revalidated before continuing with side effects.
- cancel / complete / fail must advance the generation or explicitly close this session's resources, so that a stale task does not keep connecting or write back old state.
- `@unchecked Sendable` must state a reason.
- Watchdog / timer tasks need a clear owner: who starts it, who cancels it, what is checked on expiry, and whether the generation advances on expiry.

## 7. Composition root rules

**General principle: Composition is a pure composition root — it only creates and wires; it does not define OS adapter behavior and does not carry runtime business source of truth.** Cross-layer injected closures (such as `returnKeyHandler`) are a legitimate seam form, but the business rules and OS behavior inside the closure body must live in the proper layer:

- OS adapter behavior (CGEvent synthesis, AX traversal, foreground process detection) always lives down in Infrastructure; Composition only references and injects it (precedent: `CGEventInputAdapter`).
- Business source of truth (step → request mapping, generation checks, etc.) belongs to Application coordinators; Composition closures keep only mechanical translation (precedents: `DeviceTutorialCoordinator.devicePollPlan`, `DisplayCoordinator.applyTutorialInputDiagnostics`).
- The "closure bundle" injection form (such as `OnboardingVoicePreview`) is not extended further; new cross-layer injection prefers protocol ports.

**Registered deviation:** `RuntimeActivationGate` (a three-state gating state machine) and `AgentMonitoringRuntime` (monitoring chain activation orchestration) remain in Composition. Both are runtime source of truth, but they directly hold a dozen-plus concrete implementations of the composition root — moving them down would require inverting dependencies for a whole batch of ports, and the benefit is lower than the cost. New code must not extend this deviation; new cross-layer business rules and OS behavior belong in the proper layer.

- Only `SlashVibeApp/Composition` creates concrete infra implementations and injects them into Application.
- Application protocols must not provide default implementations with OS side effects (e.g. a default `CGEvent` handler).
- When a test seam is needed, inject a closure or protocol double through init; do not keep production branches in the Application layer that exist only for tests.

## 8. Domain directory conventions

- Domain is organized by business capability: `Auth/`, `Hardware/`, `WindowSwitch/`, `Voice/`, `AgentMonitoring/`, etc.
- Technical layer directories (Application/Infrastructure/App) do not enter Domain.
- If one capability contains several kinds of models, it may be split into subdirectories inside the capability directory; do not flatten across businesses by "technical type".

## 9. Boundary check script

- Script: `Scripts/checks/check-layer-boundaries.sh`, wired into the pre-checks of `Scripts/testing/run_tests.sh`.
- Checked source layers (the `Sources/` directory name = target name):
  - `SlashVibeDomain` / `Sources/SlashVibeDomain`: only `Foundation` allowed.
  - `SlashVibeDeviceProtocols`: only `Foundation` + `SlashVibeDomain` allowed.
  - `SlashVibeDeviceClient` (the host-side device cooperation layer, ADR 0010): only `Foundation` + `SlashVibeDomain` + `SlashVibeDeviceProtocols` + `CryptoKit` + `Darwin` + `OSLog` allowed; any host framework and device runtime module is forbidden.
  - `SlashVibeDeviceRuntimeCore`: `Foundation` + `SlashVibeDomain` + `SlashVibeDeviceProtocols` + `OSLog` + `CryptoKit` + `Darwin` + `AppKit` + `CoreGraphics` allowed; `IOKit` only in the two files registered in the section 10 allowlist.
  - `SlashVibeDeviceRuntime`: only `Foundation` + `SlashVibeDeviceRuntimeCore` + `SlashVibeDomain` + `SlashVibeDeviceProtocols` allowed.
  - `SlashVibeInfrastructure` / `Sources/SlashVibeInfrastructure`: `SlashVibeApplication` / `SlashVibeApp` / `SlashVibeAgentBridge` / `SlashVibeDeviceRuntimeCore` / `SlashVibeDeviceClient` are forbidden (OS frameworks are allowed; `SlashVibeDeviceRuntimeCore` must not flow back into Infrastructure).
  - `SlashVibeApplication` / `Sources/SlashVibeApplication`: only `Foundation` + `Combine` + `SlashVibeDomain` + `SlashVibeDeviceProtocols` allowed (access-surface precedent: `DevicePluginCoordinator` constructs `PluginLinkAccessPoint` and injects environment variables).
  - `SlashVibeApp`: `SlashVibeDeviceRuntimeCore` is forbidden — the host app and the device side couple only through the contract (`SlashVibeDomain` ∪ `SlashVibeDeviceProtocols`), and device cooperation goes through `SlashVibeDeviceClient` (ADR 0010); there are no exceptions.
- Device runtime reference surface on the test side: `SlashVibeDeviceRuntimeCore` may appear only in device-side test roots (`Tests/SlashVibeTests/Device/`, `Tests/SlashVibeLogicTests/Device/`).
- Recognizes all Swift import variants: indented import, `@_exported import`, `@testable import`, `import struct|class|enum|protocol|typealias|func|let|var`.
- Additionally checks `project.pbxproj`: the `SlashVibeApplication` target must not depend on or link `SlashVibeInfrastructure`.
- For the import allowlist see section 10; the script returns non-zero for any newly added violating import.
- When adding an allowed exception, both the section 10 allowlist and the `ALLOWED` array in the script must be updated.

## 10. Import allowlist

`SlashVibeInfrastructure` does not reference `SlashVibeDeviceRuntimeCore`; this layer has no exceptions.

Registration of OS frameworks on the `SlashVibeDeviceRuntimeCore` side (IOKit is allowed only in the two files for the vendor bulk pipe and serial port discovery):

| File | import |
|---|---|
| `DevicePlugins/IOKitPluginDisplayBulkVendorPipe.swift` | `IOKit` / `IOKit.usb`: user-space interface enumeration and bulk OUT writes for the pixel-frame vendor bulk; the rest of Core code accesses it via the `PluginDisplayBulkConnection` port |
| `Transport/IOKitSerialPortEnumerator.swift` | `IOKit`: user-space node enumeration and USB identity tracing for CDC serial port discovery; the discovery entry is injected via the `CDCPortDiscovery` seam |

Device-cooperation code that lives outside `SlashVibeDeviceRuntimeCore` and so needs no entry here: `RemoteDeviceFirmwareStager` (`SlashVibeInfrastructure`; inlines the same-algorithm CRC-16/XMODEM, see the `TXRXFirmwareImageInspector.crc16` contract pair), `DirectoryEventWatcher` (`SlashVibeInfrastructure`; owns its own `DirectoryEventFanout`), `FileTailPool` (`SlashVibeInfrastructure`; does not record `BackgroundWorkGauge`, whose reader lives in the device helper process), `BundledDeviceFirmwareCatalog` (`SlashVibeInfrastructure`; inlines the display resource byte limit).

When adding an exception, both this section and the `ALLOWED` array in the script must be updated.

Current home of the device contract pieces ([ADR 0010](../adr/0010-host-device-contract-separation.md)): the wire codec (session, snapshot transaction, input state, navigation change, control message and maintenance frames under `USBHDLC/`) lives in `SlashVibeDeviceProtocols`, the session driver / inspector / projection publisher / IPC client family lives in `SlashVibeDeviceClient`, and `HostDisplayPowerMonitor` and the process singleton lock live in `SlashVibeInfrastructure`; `SlashVibeApp` holds no direct `SlashVibeDeviceRuntimeCore` references. On the test side, `SlashVibeDeviceRuntimeCore` is imported only by tests under `Tests/SlashVibeTests/Device/` and `Tests/SlashVibeLogicTests/Device/`; the remaining tests depend only on `SlashVibeDomain` and `SlashVibeDeviceProtocols`.

## Related

- Related: [[modules/VoiceInput/speech-runtime]]
- Related: [[modules/Auth/backend-auth]]
