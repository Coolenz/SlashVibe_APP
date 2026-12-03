# Device Runtime Performance and Recovery

The device runtime subprocess `slashvibe-device-runtime` exists so that host load cannot stall Screen link I/O ([ADR 0009](../../../adr/0009-device-runtime-process-isolation.md)). This page records the latency and recovery targets that isolation must hold, how they were measured, and the measured results of the acceptance run.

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
- Related: [[modules/Device/runtime/device-runtime-ipc-v1]]
- Related: [[modules/Device/overview]]
- Related: [[architecture/layer-guidance]]
