---
doc_type: architecture
status: accepted
project: slashvibe
scope: module
module: EmbeddedSystemIntegration
tags:
  - device-runtime
  - process-isolation
---

# Device Runtime Isolation and Contract Layering

[ADR 0009](../../../adr/0009-device-runtime-process-isolation.md) isolates the Screen CDC from the Mac main process into a helper; [ADR 0010](../../../adr/0010-host-device-contract-separation.md) then tightens build dependencies so the host and the helper talk through a shared contract.

## Process Isolation

The host's `AppDependencies` creates the IPC client and the `DeviceRuntimeHelperSupervisor`. The helper entry creates the sole `CDCTransport`, and six kinds of ports share this connection: runtime, projection, settings, debug, maintenance, pluginDisplay. The serial port, write permit, generation, and maintenance session are validated within the same process, and the read/write loops can run independently when the host is busy. UAC audio and HostConversation's AX/system event adapters remain on the host side. [Hardware bridge](../overview.md#hardware-bridge)

At startup the host passes in the Unix socket path for this run. Requests are paired by ID; inbound, connection state, and debug streams are each delivered per their buffering policy. The existing debug/OTA CLI keeps its fixed socket and `--socket-path`, received by the helper and forwarded back to the host business handler. When the helper exits, in-flight requests end as disconnects; the supervisor restarts it with backoff, the client re-handshakes, replays `runtime.start`, and rebuilds the snapshot, and existing subscriptions can survive the restart. When the host exits the helper exits with it. [IPC handshake, channels, and error contract](device-runtime-ipc-v1.md)

The latency budget this isolation must hold, the collection method, and the measured results are in [Performance acceptance](#performance-acceptance).

## Contract Layering

| Module | Final responsibility |
| --- | --- |
| `SlashVibeDomain` | Cross-module business vocabulary, firmware distribution policy, version planning, and product state. |
| `SlashVibeDeviceProtocols` | The USB CDC transport and business codecs shared by both sides (`USBHDLC/`), the firmware maintenance session shapes, and the HostInternal IPC message, port, and snapshot shapes; may reference Domain. |
| `SlashVibeDeviceClient` | The host-side device cooperation layer: the IPC client and helper supervision, session driver, artifact resolution, projection publishing, screen debug adaptation, and host state feeding. Depends on the contract and system primitives. |
| `SlashVibeDeviceRuntimeCore` | The physical CDC connection, writer, six port implementations, the IPC server, and the debug/maintenance services. Runtime logging, concurrency, and write diagnostics belong to this module. |
| `SlashVibeDeviceRuntime`, `SlashVibeDeviceBridge` | The former is the helper entry launched by the host, and the latter is the engineering CLI. |
| `SlashVibeInfrastructure` | Adapters for host files, network, audio, power, and so on. |
| `SlashVibeApplication`, `SlashVibeApp` | Application holds business state and orchestration, and App assembles the device client at the composition root and displays state. |

**Codec and session driver.** The byte rules of USB CDC are shared by both sides. Taking `ScreenUIResourceBundleCodec` as an example, the wire-format constants and encoding are in DeviceProtocols, while `beginPayload` and `identity`, which depend on disk artifacts and SHA-256, are in the DeviceClient extension. Host power facts are collected by `HostDisplayPowerMonitor`, and `DeviceRuntimeIPCHostStateRelay` feeds them to the helper through the client.

**Cross-process errors.** `DeviceRuntimeIPCGlue` maps device-side error cases to `domainTag`; on the host side they are translated by `DeviceRuntimeIPCClientMapping` and each port adapter. Error tags are a two-sided contract, and when they change the mappings on both sides and `DeviceRuntimeIPCContractTests` must be updated together.

**Reference surface on the test side.** The normal usage scope of `SlashVibeDeviceRuntimeCore` is `Device/` in the two test targets; existing exceptions are registered by [section 10 of the layering rules](../../../architecture/layer-guidance.md) and the [boundary check script](../../../../Scripts/checks/check-layer-boundaries.sh).

**Ownership details behind the table.** Directory event fan-out, CRC-16/XMODEM, and the firmware catalog cap are maintained by their own adapters; `BackgroundWorkGauge` is kept only for the device runtime's reader and writer. The host and the subprocess each maintain `POSIXExclusiveFileLease`, and a change to lock semantics needs review on both sides. If inbound events, joystick, screen settings responses, or firmware health types used only on the device side are sunk further, the references and test ownership of host tests must be checked at the same time.

## Performance Acceptance

The values below are the acceptance run of the isolation: same collection method and instrumentation throughout, all SLOs met.

### Collection Method

- Machine: 4P+6E (10 logical cores); real P4 over USB CDC (`cu.usbmodemSLASHVIBE_11`), firmware 0.3.147; app dev build.
- Instrumentation: `CDCLinkDiagnostics` periodic percentiles, 5 s rolling window;
  write breakdown (wait / io / resume / syscall / total) takes p50/p99, and end-to-end input is the p50/p99 of
  "host uptime − device event time" with the cross-clock difference normalized by the window minimum
  (`floor_ms` is the offset between the two clocks + the fastest real latency in the window).
- Write pressure: `slashvibe-device-bridge debug screen health` every 250 ms
  (full chain: CLI socket → helper → IPC reverse → host handler → IPC forward → device write).
- Busy injection ([benchmark script](../../../../Scripts/dev/p0_busy_benchmark.sh)):
  - Main thread busy: lldb attaches to the host main thread and runs a busy loop for 10 s;
  - Process saturation: the lldb expression `DispatchQueue.concurrentPerform(iterations: 20)` burns cores for
    10 s (host process ~8.5 cores; the motivating scenario of ADR 0009 — the main process's own load saturating the cooperative pool).
- Input: a human continuously draws circles with the joystick.

### Measured Results

p99 in ms; write = `p99_total_ms`; input = normalized `p99_ms`; CLI = single round trip.

| Scenario | Write p99 | Input p99 | CLI p99 | Notes |
|---|---:|---:|---:|---|
| Idle | 0 | 43–62 | 55 | 22–24 writes/window, 0 failures |
| Main thread busy 10 s | 0 | 41–64 | 3183 | Write cadence does not drop; CLI is slow at the host handler surface (an unprotected area, as expected) |
| Process saturation 10 s | 105→257 | 80→450 | 24 176 (including backlog during the host freeze) | **The device link stayed alive throughout** (percentiles kept being emitted); the degradation comes from the whole machine lacking cores (8.5 of 10 cores burned), not from an isolation failure |

### Failure Recovery

- `kill -9` of the helper → 0.5 s backoff restart → new helper handshake + `runtime.start` replay →
  device back to ready within 8 ms; streams subscribed across the restart survive.
- Host freeze (SIGSTOP 10 s): the helper stays alive, and no recovery action is needed after CONT.
- A whole-machine host freeze while an input stream is active is the one case that reads as connection death to the helper:
  the host IPC read stalls, the socket send buffer fills, and the helper's sender hits its send timeout and exits cleanly.
  The backoff restart plus `runtime.start` replay restores the link within about a second, and write / input percentiles
  return to normal immediately after. A main-thread busy or host suspend alone does not freeze the host reader, so it does not trigger this.

### Conclusions

1. **The main process's own load** (the surface ADR 0009 commits to): under main-thread busy the write path is stable,
   and under whole-process saturation the device link survives and write p99 stays at the hundred-ms level
   (the whole-machine core shortage contributes). The process boundary is what keeps a host hang from cascading into a device link cut.
2. **Unprotected surface**: the full CLI chain includes the host app handler, so p99 is in seconds when the host is busy/saturated —
   isolation does not improve the host's own responsiveness, which is expected (ADR decision 2 negative list).
3. Whole-machine saturation degradation (write ~250 ms, input ~450 ms) is a matter of the machine's total resources,
   and isolation blocks "the main process's own load" without promising protection against global shortage (as ADR 0009 states explicitly).

### SLO

| Metric | Limit | Basis |
|---|---:|---|
| Write latency p99 (normal / main process busy) | ≤ 5 ms | Both scenarios observed 0 ms, leaving 5× margin |
| End-to-end input p99 (normalized; normal / main process busy) | ≤ 100 ms | Observed 40–64 ms |
| Helper crash recovery (kill → device ready) | ≤ 1 s | Observed ~0.6 s |
| Whole-machine saturation (observation item, not acceptance) | Write p99 ≤ 300 ms, input p99 ≤ 500 ms | Regression budget; exceeding it indicates a total resource problem, not an isolation failure |

The acceptance run used this benchmark (same script, same instrumentation); all SLOs were met, and the saturation scenario stayed within the observation budget.

## Related

- Depends on: [[adr/0009-device-runtime-process-isolation]]
- Depends on: [[adr/0010-host-device-contract-separation]]
- Related: [[modules/EmbeddedSystemIntegration/runtime/device-runtime-ipc-v1]]
- Related: [[modules/EmbeddedSystemIntegration/overview]]
- Related: [[modules/EmbeddedSystemIntegration/third-party-sdk-architecture]]
- Related: [[architecture/layer-guidance]]
