# Layer isolation and architecture rules

Every target in SlashVibe owns one layer of responsibility and imports only the layers below it. When this document and `Scripts/checks/check-layer-boundaries.sh` conflict, the script prevails.

## 1. Target dependency matrix

This table is the single copy of the dependency matrix; `Scripts/checks/check-layer-boundaries.sh` enforces it ([section 9](#9-boundary-check-script)). [Module-level design](../modules/README.md) shows the business targets as a graph.

| Target | Allowed imports | Owns | Forbidden |
|---|---|---|---|
| `SlashVibeDomain` | Foundation | Domain types, protocols, events, snapshots, config models (including device business schemas) | Any business target, UI/OS frameworks |
| `SlashVibeDeviceProtocols` | Foundation, `SlashVibeDomain` | Wire codecs (`USBHDLC/`) and cross-process contracts (`DeviceRuntimeIPC/`); contract scope is decided in [ADR 0010](../adr/0010-host-device-contract-separation.md) | Transport, business truth |
| `SlashVibeDeviceClient` | Foundation, `SlashVibeDomain`, `SlashVibeDeviceProtocols`, CryptoKit, Darwin, OSLog | Host-side device companion: IPC client, session driving, firmware artifact parsing, projection encoding, host-state feeding ([ADR 0010](../adr/0010-host-device-contract-separation.md)) | Host UI/OS frameworks, `SlashVibeDeviceRuntimeCore` |
| `SlashVibeDeviceBridge` | Foundation, Darwin | Device CLI tool ([ADR 0010](../adr/0010-host-device-contract-separation.md)) | Any business or device target, UI frameworks |
| `SlashVibeDeviceRuntime` | Foundation, `SlashVibeDeviceRuntimeCore`, `SlashVibeDomain`, `SlashVibeDeviceProtocols` | Entry point of the `slashvibe-device-runtime` subprocess ([ADR 0010](../adr/0010-host-device-contract-separation.md)) | — |
| `SlashVibeDeviceRuntimeCore` | Foundation, `SlashVibeDomain`, `SlashVibeDeviceProtocols`, OSLog, CryptoKit, Darwin, AppKit, CoreGraphics (`IOKit` allowlisted in [section 10](#10-import-allowlist)) | Device runtime core; host-side device code lives in the matching business-domain subdirectories of the host layers | Import by any target other than `SlashVibeDeviceBridge` and `SlashVibeDeviceRuntime` |
| `SlashVibeAgentBridge` | Foundation, Darwin | Standalone CLI target (`agent-hook-bridge`): stdin ↔ Unix socket relay for agent hooks | Any business or device target, UI frameworks |
| `SlashVibeInfrastructure` | Foundation, OS frameworks, `SlashVibeDomain`, `SlashVibeDeviceProtocols` | OS, network, and file I/O adapters | `SlashVibeApplication`, `SlashVibeApp`, `SlashVibeAgentBridge`, `SlashVibeDeviceClient`, `SlashVibeDeviceRuntimeCore`, UI state |
| `SlashVibeApplication` | Foundation, Combine, `SlashVibeDomain`, `SlashVibeDeviceProtocols` | Coordinators and runtime business truth (`Combine` is for `ObservableObject` / `@Published` only, never view layout) | `SlashVibeInfrastructure`, UI/OS frameworks (AppKit, SwiftUI, CoreGraphics, CoreBluetooth, AVFoundation, Network) |
| `SlashVibeApp` | All lower layers except `SlashVibeDeviceRuntimeCore`, plus AppKit and SwiftUI | SwiftUI shell and composition root | `SlashVibeDeviceRuntimeCore`, owning business truth |

- Xcode target dependencies match the table: `SlashVibeApplication` neither depends on nor links `SlashVibeInfrastructure`.
- Test targets may import host modules as needed, with `SlashVibeDeviceRuntimeCore` restricted to `Tests/SlashVibeTests/Device/` and `Tests/SlashVibeLogicTests/Device/`; test doubles prefer Domain protocols.

## 2. OS framework boundaries

Import checks enforce framework imports mechanically; review enforces the semantic boundary between Domain vocabulary and host-environment facts.

- OS-side behavior stays in Infrastructure, even when an Application coordinator triggers it through an injected closure. Keep default OS implementations (such as `CGEvent` synthesis) out of Application protocols and coordinators; inject the Infrastructure adapter from Composition (precedent: `CGEventInputAdapter` in `Sources/SlashVibeInfrastructure/PhysicalControls/`).
- Domain holds cross-platform business vocabulary; Infrastructure holds host-environment facts such as disk path layout (`AgentMonitorPaths`), build-time bundle endpoints (`BackendEndpointConfiguration`), and process start-time queries (`ProcessStartTime`).

## 3. Domain error rules

Infrastructure translates external failures into typed Domain errors at the boundary; underlying error types stay inside Infrastructure.

- A port method that can fail throws the Domain error enum paired with its port (e.g. `SpeechCapabilitiesError`, `SpeechSessionStartError`, `AuthTokenError`).
- A stream port does not throw and declares no error enum. Its failure is carried in the stream's own vocabulary, such as a `silent` probe result or a stream that ends, and the adapter logs the cause at the boundary.
- Log the original error (`URLError`, HTTP status, decode or storage error) at the adapter catch point, then throw the domain error.
- Application maps domain errors to user-facing failures or copy (e.g. `SpeechFailure`) and never casts (`as?`) concrete adapter error types.
- Map session-invalidation errors (e.g. `AUTH_REFRESH_INVALID`) explicitly to "re-login required" rather than generic internal or connection errors.

## 4. Port ownership and naming

Cross-layer ports live in `SlashVibeDomain`; intra-layer interfaces stay in the layer that both implements and consumes them.

- Declare cross-layer ports (implemented in Infrastructure, consumed by Application or App) in `SlashVibeDomain`; a port that throws pairs with a domain error enum ([section 3](#3-domain-error-rules)).
- Keep intra-layer interfaces in their own layer and name them after their role; reserve the `Port` suffix for cross-layer ports (precedents in `SlashVibeApplication`: `CompletionNotifier`, `UserInputRouteDrain`).
- Naming principles, word order, and cross-layer contract suffixes (`Source`, `Port`, `Owner`, etc.) live in [Naming Principles](naming.md).

## 5. Logging and diagnostics injection

Application emits logs through an injected closure or diagnostics sink, keeping UI and adapter logging out of Application.

- `SlashVibeLog` lives in `SlashVibeInfrastructure`, so Application emits logs through an injected `logHandler` or diagnostics sink.
- Touch `MainActor` state only on the main thread; calling `MainActor.assumeIsolated` off the main thread is forbidden. Hop back with `Task { @MainActor in ... }` or inject a thread-safe sink.
- Infrastructure adapters write adapter-level logs internally and leave UI state publishing to Application and App.

## 6. Concurrency and task lifecycle

Every async boundary validates that its session or generation is still current before causing side effects, and every background task has one explicit owner.

- Use `withLock` or an actor in async contexts; calling `NSLock.lock()` / `unlock()` across suspension points is forbidden.
- Revalidate generation, session, or identity after every `await` before performing side effects.
- Advance the generation or close session resources on cancel, complete, or fail so stale tasks stop connecting and writing back state.
- Document the safety invariant on every `@unchecked Sendable` type.
- Give every watchdog or timer task a clear owner: who starts it, who cancels it, what expiry checks, and whether expiry advances the generation.

### Stream shape

`AsyncStream` / `AsyncThrowingStream` is a single-consumer sequence: two concurrent `for await` loops split elements between them, and cancelling the consuming task terminates the stream so later `for await` loops receive nothing.

- Expose any multi-consumer or suspend/resume-gated stream as a subscription method that returns a fresh stream and replays the current snapshot. Choose the fan-out mechanism by entry point:
  - **Actor** (reference `CodexThreadsIndexOwner`): use when entry points are async (Tasks, tick engine, stream consumption). Actor isolation handles synchronization, `onTermination` only spawns a cleanup Task, and `shutdown()` ends the stream explicitly.
  - **Layer-local lock fan-out**: use when the entry point is a synchronous callback or borrows the owner's lock. Inside `SlashVibeDeviceRuntimeCore`, reuse `StreamFanout` (`Sources/SlashVibeDeviceRuntimeCore/Concurrency/StreamFanout.swift`, reference `CDCInboundChannel`). Host targets cannot import `SlashVibeDeviceRuntimeCore` ([ADR 0010](../adr/0010-host-device-contract-separation.md)), so each layer keeps one small helper: `DirectoryEventFanout` (`SlashVibeInfrastructure`, FSEvents callback), `EndpointStreamFanout` (`SlashVibeApplication`), and `DeviceRuntimeIPCStreamFanout` (`SlashVibeDeviceClient`).
  - **Per-subscriber state exception**: `FileTailPool` (`SlashVibeInfrastructure`) manages per-subscriber cursors directly. Justify any new exception against this precedent.
- Pass an explicit bounded `bufferingPolicy` on every fan-out subscription (`.bufferingNewest(1)` for state streams; a bounded size for event streams) so a stalled subscriber never causes unbounded memory growth.
- Resume a gated consumer either by re-subscribing through the subscription method or by keeping one resident consumer and toggling the gate (references: `AgentMonitorBridgeIngress`, `AgentQuotaCoordinator`).
- Reuse the layer's fan-out helper instead of writing ad-hoc locked continuation tables inside owners. Never cancel a consuming task in `deactivate()` and re-iterate the same stored stream property in `activate()`, and never attach a second `for await` to a stored single-stream property.

## 7. Composition root rules

`SlashVibeApp/Composition` creates and wires concrete dependencies; OS adapter behavior lives in Infrastructure and runtime business truth lives in Application.

- Only `SlashVibeApp/Composition` instantiates concrete Infrastructure adapters and injects them into Application.
- Injected closures (e.g. `returnKeyHandler`) are valid seams, provided OS behavior lives in Infrastructure (precedent: `CGEventInputAdapter`) and business decisions live in Application coordinators, leaving only mechanical translation in Composition (precedents: `DeviceTutorialCoordinator.devicePollPlan`, `DisplayCoordinator.applyTutorialInputDiagnostics`).
- Use protocol ports for new cross-layer seams instead of adding more closure-bundle wrappers (such as `OnboardingVoicePreview`).
- Inject test seams through `init` rather than adding test-only branches in Application ([Testability](testability.md)).
- **Registered deviation**: `RuntimeActivationGate` and `AgentMonitoringRuntime` stay in Composition because each coordinates over a dozen concrete composition types whose port inversion costs more than it returns. The Island is the one type reached through a protocol (`AgentIslandLifecycle`): its controller opens windows, and the runtime has to be assemblable where none may open. Keep new runtime truth in Application rather than extending this deviation.

## 8. Domain directory conventions

`Sources/SlashVibeDomain/` is organized by facing side first, business capability second:

- `Host/` — vocabulary the Mac side owns; it remains meaningful without a device connected.
- `Device/` — vocabulary for the device side and the link to it; it has no meaning without the device.
- `Shared/` — foundational vocabulary both sides use (e.g. `LogLevel`).

`Host` and `Device` name the side a type faces, not the machine its code runs on: `SlashVibeDeviceRuntimeCore` runs in a host subprocess but faces `Device`, and a host-owned type embedded in a device payload (e.g. `AgentProvider` in the display snapshot) stays in `Host/`. Never add a side-less capability folder at the top level; split large capabilities into subdirectories within their capability folder rather than flattening models across businesses by technical type. The naming rules for the side words are in [Naming principles](naming.md#domain-directory-words).

## 9. Boundary check script

`Scripts/checks/check-layer-boundaries.sh` runs in the pre-checks of `Scripts/testing/run_tests.sh` and fails on any unallowlisted violation.

- Enforces the target import matrix in [section 1](#1-target-dependency-matrix) across `Sources/<TargetName>`, covering indented imports, `@_exported import`, `@testable import`, and `import struct|class|enum|protocol|typealias|func|let|var`.
- Verifies in `SlashVibe.xcodeproj/project.pbxproj` that `SlashVibeApplication` neither depends on nor links `SlashVibeInfrastructure`.
- Restricts `SlashVibeDeviceRuntimeCore` imports in tests to `Tests/SlashVibeTests/Device/` and `Tests/SlashVibeLogicTests/Device/`.
- Enforces `UserDefaults` preference hygiene under `Sources/` (rules and allowlist in [AppPreferenceKeys.swift](../../Sources/SlashVibeApp/Stores/AppPreferenceKeys.swift)).
- Keep [section 10](#10-import-allowlist) and the script's `ALLOWED` array in sync whenever an import exception changes.

## 10. Import allowlist

Only `SlashVibeDeviceRuntimeCore` carries import exceptions (`IOKit` in two files); every other checked layer and test root has no exceptions.

| File (`Sources/SlashVibeDeviceRuntimeCore/`) | Import | Reason |
|---|---|---|
| `DevicePlugins/IOKitPluginDisplayBulkVendorPipe.swift` | `IOKit`, `IOKit.usb` | User-space interface enumeration and bulk OUT writes for pixel-frame vendor bulk; callers use `PluginDisplayBulkConnection` |
| `Transport/IOKitSerialPortEnumerator.swift` | `IOKit` | User-space node enumeration and USB identity tracing for CDC serial port discovery; injected via `CDCPortDiscovery` |

Update both this table and `ALLOWED` in `Scripts/checks/check-layer-boundaries.sh` when adding or removing an exception.

## Related

- Related: [[adr/0003-retain-four-target-layout]]
- Related: [[adr/0010-host-device-contract-separation]]
- Related: [[architecture/naming]]
- Related: [[architecture/state-and-data-flow]]
- Related: [[architecture/testability]]
