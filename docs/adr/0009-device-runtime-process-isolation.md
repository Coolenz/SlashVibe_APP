---
doc_type: adr
status: accepted
project: slashvibe
tags:
  - device-runtime
  - process-isolation
---

# 0009 Device runtime subprocess isolation

## Status

Accepted. This decision is a prerequisite for the third-party plugin SDK ([0007](0007-third-party-integration-sdk.md) / [0008](0008-source-switching-and-audio-session.md)).

## Context

Main-process scheduling load has already made device input/output latency unstable. The current thread-level isolation only covers physical byte I/O: read, write and keepalive each have a dedicated serial queue (outside the cooperative pool), and the write path is callback-driven with decomposed telemetry (wait / syscall / eagain, `CDCLinkDiagnostics`). But upstream events still cross the cooperative pool between decoding and Application consumption, and when the main process is CPU-saturated the dedicated queues have no reserved compute. Thread-level hardening cannot shield against the process's own load.

The embedded side is also being refactored, and the wire, USB endpoint layout and device capability shape after it are unknown. The constraints that do not change: the device has one USB connection at a time, held exclusively by the host; the lease / fenced-write atomicity of `CDCTransport` + the six handlers + `CDCRuntimeGateway` is an in-process design (see the "CDC runtime state ownership" section of the [EmbeddedSystemIntegration overview](../modules/EmbeddedSystemIntegration/overview.md)).

Goal: before the embedded refactor and the third-party SDK start, isolate the device transport resource domain from the main process. This task only serves existing traffic (voice, Agent Monitor, settings, OTA); SDK integration is a follow-up task and is not designed in this decision.

## Decision

1. **The cut is at the six capability ports; the whole device runtime moves into a subprocess.** The six ports runtime / projection / settings / audio / debug / maintenance (Domain shapes) become the IPC contract surface; `CDCTransport`, the six handlers, `CDCRuntimeGateway`, and the Unix socket services for screen debug and OTA move unchanged into a subprocess launched by the host. The Application coordinators swap port calls for IPC stubs and the business logic does not change; Domain value types gain Codable as cross-process payloads. The lease / generation fence that prevents stale writes stays whole inside the subprocess and is not split.
2. **IPC runs over Unix domain sockets**, following the in-repo helper precedent (`slashvibe-device-bridge`, `agent-hook-bridge`); message definitions go through the protocol spec process. Streaming surfaces (inbound events, connection state, audio) use dedicated channels with bounded buffers; overflow is dropped and reported, and never blocks the read loop.
3. **Dictation audio uplink uses a dedicated high-priority channel**: the highest-priority business path accepts one extra IPC hop and uses a ring buffer and a priority channel to hold the latency budget.
4. **Lifecycle is bound to the host; no resident service.** The subprocess is started by the host and exits with it, consistent with the "host exit means disconnect" semantics; a subprocess crash equals a device disconnect, follows the existing disconnect / reconnect path, and the host restarts the subprocess per policy. No resident launchd service is introduced.
5. **Moving does not change behavior contracts**: wire bytes, retry / timeout, audio buffering and drop semantics, and handler state machines are all preserved; hostless logic tests keep passing in place (handler code is unchanged).
6. **The embedded refactor is confined inside the subprocess**: the refactor changes the wire, endpoints and transport form, all confined to adapters and codecs inside the subprocess; the IPC contract surface is Domain-shaped and does not change with the wire version. Cut first; when the refactor happens, only the subprocess internals change.
7. **Thread-level hardening still happens**: dedicated physical I/O lanes, callback-driven writes and write telemetry are kept inside the subprocess. The process boundary is hard isolation, not a replacement for hardening.

## Consequences

- Positive: the main process's own load, hangs and lock contention are decoupled from device transport, giving the same class of latency incident a hard boundary.
- Positive: the blast radius of the embedded refactor is limited to the subprocess internals, so refactor uncertainty no longer blocks Mac-side scheduling.
- Positive: handler and wire semantics are untouched, so hostless logic tests and the existing contracts are preserved.
- Negative: dictation audio uplink gains one IPC hop, and buffering and the priority channel must hold the latency budget.
- Negative: a new executable target means one more deliverable to build, sign and notarize; the OTA / debug CLI bridges connect to the subprocess instead of the app.
- Negative: the IPC contract test surface grows (six ports × normal / disconnect / subprocess crash); cross-process logs and diagnostics need to be merged.
- Negative: whole-machine CPU saturation still slows the subprocess — isolation shields against the main process's own load and does not promise latency under global resource shortage.

## Alternatives Considered

- **In-process scheduling hardening only** (raise I/O queue QoS, decouple the consumption chain, locate issues with existing telemetry): lowest cost, kept as an accompanying measure; but it cannot shield against main-process CPU saturation and hangs, is not a hard boundary, and is not the sole measure.
- **Move only byte I/O** (CDC read/write in the subprocess, lease / gateway stay in the main process): lightest on paper; in practice it cuts the stale-write fence in half and has to rebuild atomicity across processes, which is exactly the protection the six-phase split established, with the highest cost and risk. Rejected.
- **Wait for the embedded refactor to finish before cutting**: the cut (six ports) is independent of the refactor result; cutting first confines the refactor changes to the subprocess, while waiting means working against a moving target and blocks the SDK schedule twice. Rejected.
- **XPC / launchd resident service**: conflicts with "lifecycle bound to the host" and adds extra machinery; Unix socket + subprocess follows in-repo precedent.

## Related

- Depends on: [[adr/0001-macos-app-as-business-source]]
- Related: [[adr/0007-third-party-integration-sdk]]
- Related: [[adr/0008-source-switching-and-audio-session]]
- Related: [[modules/EmbeddedSystemIntegration/overview]]
- Related: [[modules/EmbeddedSystemIntegration/runtime/device-runtime-isolation-plan]]
