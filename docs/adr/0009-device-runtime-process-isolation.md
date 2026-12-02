# 0009 Device Runtime Subprocess Isolation

Run the device transport runtime (`CDCTransport`, handlers, `CDCRuntimeGateway`, and debug/OTA bridges) inside a host-managed subprocess (`slashvibe-device-runtime`) over Unix domain sockets so main-process load cannot stall device I/O and wire-protocol changes stay isolated.

## Context

Main-process scheduling load, UI work, and lock contention made device I/O latency unstable. Thread-level hardening alone (dedicated serial queues for physical I/O, callback-driven writes, and `CDCLinkDiagnostics` telemetry) could not shield device transport when the main process itself was CPU-saturated or stalled.

Meanwhile, the device holds one exclusive USB connection whose lease and fenced-write atomicity (`CDCTransport` + handlers + `CDCRuntimeGateway`) is designed as an in-process unit. Splitting byte I/O from the lease fence across processes would break that atomicity.

## Decision

1. **Cut at the capability ports; move the whole device runtime into a subprocess**: Domain-shaped capability ports (runtime, projection, settings, debug, maintenance) form the IPC boundary. `CDCTransport`, its handlers, `CDCRuntimeGateway`, and the local Unix socket bridges for screen debug and OTA run unchanged inside `slashvibe-device-runtime`. The lease and generation fence stay intact inside the subprocess; host coordinators call IPC stubs without changing business logic. (Device audio I/O bypasses this subprocess and uses CoreAudio UAC2 directly.)
2. **IPC over Unix domain sockets with bounded streams**: Following existing in-repo helper precedent, host-to-runtime IPC uses Unix domain sockets with versioned contracts in `SlashVibeDeviceProtocols`. Streaming surfaces (inbound events, connection state) use bounded buffers that drop and report overflow rather than blocking the read loop.
3. **Host-bound lifecycle, no resident service**: The host app spawns `slashvibe-device-runtime` on startup and stops it on exit ("host exit means disconnect"). A subprocess crash is handled as a device disconnect and triggers restart per policy. No `launchd` daemon is introduced.
4. **Confine wire changes inside the subprocess**: Because the IPC surface is Domain-shaped, USB framing and wire-protocol changes (such as `usb-pw-hdlc-v1`) stay inside the subprocess without changing host business coordinators.
5. **Keep thread-level hardening inside the subprocess**: Dedicated physical I/O queues, callback-driven writes, and write telemetry remain inside the subprocess; process isolation complements rather than replaces them.

## Consequences

- **Positive**: Main-process load, hangs, and lock contention are isolated from device transport by a hard process boundary.
- **Positive**: Wire-protocol and firmware-generation changes stay confined inside the subprocess.
- **Positive**: Handler state machines and hostless logic tests remain intact without splitting the fenced-write boundary.
- **Negative**: Shipping an extra executable (`slashvibe-device-runtime`) adds build, signing, and notarization surface, and CLI debug/OTA bridges connect to the subprocess rather than the app.
- **Negative**: Cross-process IPC expands the contract test matrix (normal, disconnect, subprocess crash) and requires merging logs and diagnostics.
- **Negative**: Process isolation protects against main-process load, not whole-machine CPU saturation.

## Alternatives Considered

- **In-process scheduling hardening only**: Rejected as the sole measure. Kept inside the subprocess, but cannot protect against main-process CPU saturation or hangs.
- **Move only raw byte I/O into the subprocess**: Rejected. Splits the lease/fenced-write boundary in half and forces rebuilding atomicity across processes.
- **XPC / `launchd` resident service**: Rejected. Conflicts with host-bound lifecycle semantics and adds unnecessary system-service machinery.

## Related

- Depends on: [[adr/0001-macos-app-as-business-source]]
- Related: [[adr/0010-host-device-contract-separation]]
- Related: [[adr/0007-third-party-integration-sdk]]
- Related: [[adr/0008-source-switching-and-audio-session]]
- Related: [[modules/EmbeddedSystemIntegration/overview]]
- Related: [[modules/EmbeddedSystemIntegration/runtime/device-runtime-isolation-plan]]
