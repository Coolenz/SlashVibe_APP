---
doc_type: adr
status: accepted
project: slashvibe
tags:
  - device-runtime
  - module-boundary
  - contract
---

# 0010 The host app and the device side couple only through contracts

## Status

Accepted. The device-cooperation layer is its own module.

## Context

[ADR 0009](0009-device-runtime-process-isolation.md) isolated the Screen CDC device runtime into a subprocess launched by the host: the transport resource domain (transport, six handlers, RuntimeGateway, OTA, screen debug) lives in `slashvibe-device-runtime`; the IPC frame contract (frames, envelope, hello, op catalog) already sits in `Sources/SlashVibeDeviceProtocols/DeviceRuntimeIPC/`. The device-side module `SlashVibeDeviceRuntimeCore` links only `SlashVibeDomain`, `SlashVibeDeviceProtocols` and `libzstd` — the device side already depends only on contracts.

But the build graph and the process graph are still inconsistent, entirely on the host-app side:

1. **The host app still links the device module.** `SlashVibeDeviceRuntimeCore.framework` is embedded into `dist/SlashVibe.app/Contents/Frameworks/` because the main app target links it. There are 6 places where host-app files import Core (5 in `SlashVibeApp`, 1 in `SlashVibeInfrastructure`: `ControllerTransportRuntime.swift`). After verifying symbol by symbol, what `SlashVibeApp` references falls into three kinds — **all of it is code that was lumped into Core wholesale during the 0009 move but actually executes in the host-app process**:
   - Session drivers and artifact parsing: `MicFirmwareMaintenanceSession` / `ScreenFirmwareMaintenanceTransfer` / `CDC*SessionProvider` / `TXShippingCommandClient` / `ScreenTXUSBDiagnostics` / `DeviceRuntimeIPCFirmwareMaintenance` / the firmware inspector family — session bytes are forwarded over IPC, but the flow logic has always run in the host process;
   - Wire codecs and projection encoding: `EmbeddedDisplayEncoder`, `DeviceRuntimeIPCProjectionPublisher`, the SVBIN / snapshot encoding family;
   - Host-app collection and feeding: `HostDisplayPowerMonitor`, `DeviceRuntimeIPCHostStateRelay`, the `DeviceRuntimeIPCClient` family, `POSIXExclusiveFileLease` (app single instance).
   The six-port protocol shapes (`ScreenDebugTransport`, `FirmwareMaintenanceSessionStarter`, `ScreenFirmwareDeviceInspector`, etc.) already live in `Sources/Device/Domain/` and are in the Domain target — the shapes are not leaking, the implementations are.
   `ControllerTransportRuntime.swift` is an exception already registered in the boundary script: Controller UART reuses Core's POSIX serial machinery (the `CDCConnection` family), and its retirement path is isolating Controller UART into the device side with the same pattern (see section 10 of [`layer-guidance`](../architecture/layer-guidance.md)).
2. **The `Sources/Device/` slice name does not match its content.** The slice's `Domain/Infrastructure/Application` (about 17,000 lines) is still compiled into the host-app framework and coexists with same-named business directories in the framework — `Sources/SlashVibeApplication/Display/` and `Sources/Device/Application/Display/` belong to one target in two directories. The root AGENTS.md, the device scope of `run_tests.sh` and the test directories all need special cases for the slice; the slice is an ongoing change tax.
3. **Device tests live in three places.** `Tests/Device/` and `Tests/SlashVibeTests/Device/` belong to the same `SlashVibeTests` target and the names do not reflect the difference.

Meanwhile, the third-party SDK of [ADR 0007](0007-third-party-integration-sdk.md) / [0008](0008-source-switching-and-audio-session.md) needs "contract + device runtime" as an independently separable deliverable; device code mixed into the host-app framework makes that cut unclean.

**Replaceability requirement.** Device hardware and firmware may be replaced wholesale. The blast radius of a replacement should converge to "the device side + the corresponding section of the contract + the host app's device-cooperation layer", leaving the host app proper (Domain business vocabulary, Application coordinators, generic Infrastructure, App) untouched. This requires that "host-app code that speaks to one generation of device" be a module with a clear boundary rather than dissolved in the host-app framework.

> [!NOTE]
> **Industry reference.** The common solution for systems of the same shape (host application + independent device runtime/firmware) is "share the contract, not the implementation": Trezor has the `trezor-common` contract repo depended on by both the firmware repo and the host repo, with a separate device client library `trezorlib` on the host side; Chromium EC's host tools and firmware share only protocol headers; Rust embedded projects make a `protocol` crate the only shared artifact between firmware and host tools; an Apple XPC Service's app and service process share a small framework containing only protocol definitions. Common principle: **the build dependency graph equals the runtime communication graph** — the two sides talk through a protocol at runtime, so at build time they depend only on the protocol; the host-side "client library that drives the device" is its own library, and when the device generation changes it is a unit rewritten together with the device side.

## Decision

1. **Contract = `SlashVibeDeviceProtocols` (wire codecs + purely cross-process shapes), with `SlashVibeDomain` at the bottom.** The criterion is "business vs mechanism": mechanisms that get rewritten when the communication method or hardware generation changes (wire codecs, CDC frame family, SVBIN, HostInternal IPC, pure snapshot shapes) live in `SlashVibeDeviceProtocols`; device business schemas that evolve with the product rather than with wire-format generations (the firmware distribution policy `DeviceFirmwareReleaseSet` family, update planning, Screen business state) live in the device business-domain subdirectory of `SlashVibeDomain`. Like every host-app module, the contract may reference `SlashVibeDomain` vocabulary (such as `AgentProvider`); `SlashVibeDomain` is Foundation-only. The device side keeps "link only contract + Domain".
2. **A new framework `SlashVibeDeviceClient` is established: the host app's device-cooperation layer.** It holds the host-app code that "knows this generation of device implementation" — the IPC client family (`DeviceRuntimeIPCClient` / `Connection` / `HelperSupervisor`), session drivers and firmware artifact inspectors, the projection publisher, the host-state feeding relay, and the screen-debug port adapter. Its only dependencies are the contract (`SlashVibeDomain` + `SlashVibeDeviceProtocols`) plus system primitives (Foundation / CryptoKit / Darwin / OSLog), enforced by `Scripts/checks/check-layer-boundaries.sh`. Replacing a device generation = rewriting `SlashVibeDeviceClient` + `SlashVibeDeviceRuntimeCore` + the corresponding sections of `SlashVibeDeviceProtocols`. This framework is also the host half of the third-party SDK cut ([third-party-sdk-architecture](../modules/EmbeddedSystemIntegration/third-party-sdk-architecture.md)).
3. **Host-app targets must not import `SlashVibeDeviceRuntimeCore`** — covering `SlashVibeApp`, `SlashVibeApplication`, `SlashVibeInfrastructure`, `SlashVibeDeviceClient` and the two test targets. The host app reaches device capabilities only through `SlashVibeDeviceClient` (which internally depends only on the contract); generic Infrastructure must not import `SlashVibeDeviceClient` either (device-cooperation parts must not flow back into the host app proper).
4. **The device module sheds non-device parts, and dependency direction may only point from both sides toward the contract:**
   - Session drivers / codecs / inspectors / publisher / IPC client / feeding relay move into the new framework from item 2;
   - `HostDisplayPowerMonitor` depends on AppKit and is a host display power fact: it stays in the host app's `SlashVibeInfrastructure/HostEnvironment/` for collection and is fed to the subprocess through the host-state feeding relay of `SlashVibeDeviceClient` (the data direction is host→device anyway);
   - `StreamFanout` and `BackgroundWorkGauge` have zero host-app references and stay in the device-side RuntimeCore as purely internal generic parts;
   - `POSIXExclusiveFileLease` is held separately on both sides (the app single-instance lock lives in Infrastructure, the subprocess CLI server lock stays in Core): process locks do not share code across worlds, following the same rule as the P5 small-piece inlining precedent.
5. **`Sources/Device/` is retired to a purely device-side module tree**: it contains only `Runtime/` (RuntimeCore implementation), `RuntimeMain/` (subprocess entry) and `Bridge/` (CLI, part of the device-side world, may depend on RuntimeCore). The slice's `Domain/Infrastructure/Application` subdirectories are merged into existing directories by the rule "knows the device implementation → `SlashVibeDeviceClient`, otherwise → the corresponding host-app framework"; `Tests/Device/` merges into `Tests/SlashVibeTests/`. The repo returns to a single classification axis: host app proper / contract / host-app device-cooperation layer / device side.
6. **The business orchestration line stays as in 0009**: coordinators that consume device state and drive the UI stay in the host app and only import the contract; the SDK is a capability library, not a business library. If orchestration is ever handed to third-party processes, a separate decision is made.

## Consequences

- Positive: the replacement unit takes shape — replacing the device generation no longer touches the host app proper; the SDK deliverable can be cut directly — the two contract frameworks + `SlashVibeDeviceClient` + RuntimeCore + subprocess + CLI, with no host-app proper code mixed in; the main app bundle no longer embeds RuntimeCore because of a direct app link (it exits completely once the Infrastructure serial-machinery exception is cleared); the slice special cases (AGENTS paragraphs, script branches, tests in three places) are all retired.
- Positive: the blast radius of the embedded refactor narrows further to "device side + contract + device-cooperation layer", consistent at the build level with the process boundary established in 0009.
- Negative: contract changes become explicit cross-boundary events — changing a port signature means touching `SlashVibeDomain`, changing a wire format means touching `SlashVibeDeviceProtocols`, and RuntimeCore internal types can no longer be changed on the side.
- Negative: target count 11→12 (amends the four-framework wording of [0003](0003-retain-four-target-layout.md): `SlashVibeDeviceClient` is the host-app half of the device world, the counterpart of `SlashVibeDeviceRuntimeCore`); the one-time directory move produces a large diff (use `git log -M` to trace); types in `Sources/Device/Domain/` used only inside the device need to be ruled on one by one by "does it cross processes".
- Negative: error classification in session drivers and wire codecs changes to matching by IPC domainTag (device-side errors cross the wire by case name via `DeviceRuntimeIPCGlue`) and no longer holds the device module's error types — the tag vocabulary is maintained jointly by the glue on both sides and pinned by contract tests.
- Risk, resolved: retiring the `ControllerTransportRuntime` exception (shared POSIX serial) no longer depends on isolating Controller UART into the device side — the UART demo link was removed with [0012](0012-usb-pw-hdlc-link.md), so the exception is gone and `SlashVibeDeviceRuntimeCore` has fully left the main app bundle.

## Alternatives Considered

- **Keep the slice as is**: the change tax keeps accumulating and the SDK cut stays unclean. Rejected.
- **Dissolve the device-cooperation parts into `SlashVibeInfrastructure`**: when the device changes, edits scatter into the host-app proper framework and the replacement radius gets out of control. Rejected (an intermediate form during the drafting of this ADR, rejected on the replaceability requirement).
- **Thick device side (move whole session flows into the subprocess, upgrade IPC to whole-flow ops)**: the host app would no longer know the SVDBG line grammar at all and IPC round trips would drop; but it flips the 0009 decision line of "orchestration stays in the host app" and doubles the workload. This decision first converges the replacement radius by establishing DeviceClient, and the thick device side is left as an independent evolution (at which point session drivers move wholesale into RuntimeCore and DeviceClient shrinks to the IPC client).
- **Create a standalone `DeviceContract` target**: the contract role is already carried by the two existing lowest-layer frameworks, and in the spirit of [0003](0003-retain-four-target-layout.md) "do not add contract targets", a third is not needed.
- **Split repos (Trezor's three-repo style)**: the firmware source is not in this repo anyway; at the current scale a single repo with two worlds has clearly better cost/benefit.

## Related

- Depends on: [[adr/0009-device-runtime-process-isolation]]
- Related: [[adr/0003-retain-four-target-layout]]
- Related: [[adr/0007-third-party-integration-sdk]]
- Related: [[adr/0008-source-switching-and-audio-session]]
- Related: [[modules/EmbeddedSystemIntegration/runtime/device-runtime-isolation-plan#Contract Layering]]
- Related: [[modules/EmbeddedSystemIntegration/runtime/device-runtime-ipc-v1]]
- Related: [[modules/EmbeddedSystemIntegration/third-party-sdk-architecture]]
- Related: [[architecture/layer-guidance]]
