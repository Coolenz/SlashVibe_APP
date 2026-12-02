# 0010 Host App and Device Side Couple Only Through Contracts

Separate the build graph to match the process boundary from [0009](0009-device-runtime-process-isolation.md): the host app and device runtime share only contracts (`SlashVibeDomain` and `SlashVibeDeviceProtocols`), and host-side device-specific code lives in its own `SlashVibeDeviceClient` framework.

## Context

After [0009](0009-device-runtime-process-isolation.md) moved the device runtime into the `slashvibe-device-runtime` subprocess, the build graph still coupled the two worlds: the main app target linked `SlashVibeDeviceRuntimeCore` directly to reach host-side session drivers, codecs, and IPC clients, while a parallel `Sources/Device/` slice split business directories and tests across multiple locations.

Because device hardware and firmware generations may be replaced wholesale—and the plugin SDK ([0007](0007-third-party-integration-sdk.md) / [0008](0008-source-switching-and-audio-session.md)) requires a clean device boundary—the build dependency graph must match the runtime communication graph: both sides depend only on shared contracts.

## Decision

1. **Contracts live in `SlashVibeDeviceProtocols` and `SlashVibeDomain`**: Wire codecs, USB/HDLC framing, IPC envelopes, and pure cross-process shapes live in `SlashVibeDeviceProtocols`. Product-level device schemas (firmware release policy, update planning, screen business state) live in Foundation-only `SlashVibeDomain`.
2. **Establish `SlashVibeDeviceClient` as the host-side device-cooperation layer**: Host code that knows a specific device generation (IPC client, helper supervisor, session drivers, firmware inspectors, projection publisher, host-state relay, debug adapters) lives in `SlashVibeDeviceClient`. It depends only on `SlashVibeDomain`, `SlashVibeDeviceProtocols`, and system frameworks.
3. **Enforce strict build boundaries**: Host targets (`SlashVibeApp`, `SlashVibeApplication`, `SlashVibeInfrastructure`, `SlashVibeDeviceClient`, and host tests) must not import `SlashVibeDeviceRuntimeCore`, and `SlashVibeInfrastructure` must not import `SlashVibeDeviceClient` (enforced by `Scripts/checks/check-layer-boundaries.sh`). `SlashVibeDeviceRuntimeCore.framework` is embedded in `Contents/Frameworks/` solely for the bundled `slashvibe-device-runtime` subprocess.
4. **Retire `Sources/Device/`**: Device-side targets live at top level (`Sources/SlashVibeDeviceRuntimeCore/`, `Sources/SlashVibeDeviceRuntime/`, `Sources/SlashVibeDeviceBridge/`), and device tests live under `Tests/SlashVibeTests/Device/` and `Tests/SlashVibeLogicTests/Device/`.
5. **Keep business orchestration in the host app**: Coordinators that consume device state and drive UI remain in `SlashVibeApplication` and depend only on contracts, as decided in [0009](0009-device-runtime-process-isolation.md).

## Consequences

- **Positive**: Replacing a device generation is confined to `SlashVibeDeviceClient`, `SlashVibeDeviceRuntimeCore`, and the relevant parts of `SlashVibeDeviceProtocols`, leaving host business logic untouched.
- **Positive**: The build graph matches the runtime process boundary, and the repo has one clear classification axis (host app / contracts / device client / device runtime).
- **Negative**: Cross-boundary changes are explicit—changing a port touches `SlashVibeDomain`, changing wire/IPC shapes touches `SlashVibeDeviceProtocols`, and device-side errors cross IPC as tagged domain errors pinned by contract tests.
- **Negative**: Adds `SlashVibeDeviceClient` as a dedicated framework target alongside the four app-side targets in [0003](0003-retain-four-target-layout.md).

## Alternatives Considered

- **Keep the `Sources/Device/` slice as is**: Rejected. Ongoing maintenance tax across scripts, tests, and build rules, with no clean SDK cut.
- **Fold device-cooperation code into `SlashVibeInfrastructure`**: Rejected. Hardware generation changes would scatter across generic host infrastructure.
- **Move whole session flows into the subprocess ("thick device side")**: Rejected for now. Reverses [0009](0009-device-runtime-process-isolation.md)'s host-orchestration line and doubles migration cost; can be evaluated independently later.
- **Create a standalone `DeviceContract` target**: Rejected. `SlashVibeDomain` and `SlashVibeDeviceProtocols` already serve the contract role.
- **Split into multiple repositories**: Rejected. Firmware already lives outside this repo; at current scale a single repo with enforced target boundaries has lower overhead.

## Related

- Depends on: [[adr/0009-device-runtime-process-isolation]]
- Related: [[adr/0003-retain-four-target-layout]]
- Related: [[adr/0007-third-party-integration-sdk]]
- Related: [[adr/0008-source-switching-and-audio-session]]
- Related: [[modules/EmbeddedSystemIntegration/runtime/device-runtime-isolation-plan#Contract Layering]]
- Related: [[modules/EmbeddedSystemIntegration/runtime/device-runtime-ipc-v1]]
- Related: [[modules/EmbeddedSystemIntegration/third-party-sdk-architecture]]
- Related: [[architecture/layer-guidance]]
