---
doc_type: adr
status: accepted
project: slashvibe
tags:
  - device-runtime
  - contract
  - protocol
---

# 0012 The device USB link keeps only the pw_hdlc protocol

## Status

Accepted on a product decision: the product is not live, and both Mac and Screen speak only the new protocol.

Mac speaks only `usb-pw-hdlc-v1`; the code, contract docs and test vectors of the old carriers (HostLink V1, MC v1 and the UART demo link) are deleted. The business areas have so far been verified on the software side only; real-device acceptance has not yet run.

## Context

Screen V6 firmware replaced the entire USB CDC protocol between Mac and P4 with Pigweed `pw_hdlc`: outer framing, addressing, capability negotiation, keepalive and business messages are all replaced. The firmware does not probe the old format; the `@SV:` lines, 64-byte reports, SVF1, SVBIN shell and idle PING/PONG of the old carriers no longer exist.

In the old model, three kinds of constraints came from firmware-side design, and the host app could only follow:

- **Keepalive means health**: PING every second, degrade after 5 seconds of silence, reconnect after 10 seconds, probe health when idle. For keepalive the host app maintained a fast path on the serial I/O queue, a session health state machine and health probes.
- **Capabilities negotiated by bits**: Hello and DeviceInfo exchange two sets of feature flags, and the host app gates a dozen-plus features by bit.
- **The plugin display session belongs to the firmware**: KEY4 switches channels on the device side, and the host only follows read-only; session identity, slots and the voice mutual-exclusion watchdog are all arbitrated by the firmware, see [ADR 0008](0008-source-switching-and-audio-session.md) decisions 2, 7 and 10.

The new protocol drops keepalive, makes capabilities queried, carries real-time record/playback over UAC2, and sends whole-screen images over Vendor Bulk OUT. The product is not live, and the only existing devices are internal bench units.

## Decision

1. **Mac speaks only `usb-pw-hdlc-v1`.** Old protocol code is deleted outright. Mac does not probe the old format, does not keep an upgrade channel for the old protocol, and does not identify old-firmware devices.
2. **The control-message session follows the serial connection.** The device resets the control-message session only when DTR is deasserted or USB disconnects. Request numbers only increase within one serial connection; they are not reset on maintenance handover or when re-binding the device business session, and DTR stays high throughout.
3. **The link keeps only discovery retry.** With no connection, the device is rediscovered every second. Keepalive, silence degradation and idle health probes are all deleted; link faults are surfaced only by serial end, device removal, terminal I/O errors and actual operation failures.
4. **The serial layer emits bytes only.** All frame parsing is done in the transport layer's read loop.
5. **Plugin screen output switches to USB streaming display.** The holder, current channel and device display mode are decided by the host app: when a display session opens, the device is switched to `streaming` via address 2, and switched back to `agent_monitor` when it ends; whole-screen images go over Vendor Bulk OUT; during streaming, the device's keys and joystick go only to the holder plugin. The device-side plugin session protocol of the old carrier (called DIY mode in the firmware repo; `0x40`–`0x48`, SVD1 frames) has no counterpart on the new link.

## Consequences

- Positive: the host app carries no keepalive machinery (heartbeat, health probes, serial fast lane, interval statistics), and inbound converges to a single path.
- Positive: the firmware version is obtained directly from the handshake reply, and device inspection and upgrade reconciliation are control-message queries.
- Positive: the ADR 0008 constraint that "the channel-switch entry is on the device side and the host is read-only" no longer applies, and the host app decides for itself when to enter and leave the plugin screen.
- Negative: when the device silently hangs, the host app only finds out at the next actual operation. This is a cost the protocol decision accepts.
- Negative: the device does not cover for the host app. When the holder stops sending frames, the screen stays on the last frame; closing CDC does not make the device leave streaming, so the host app must end the display session before stopping the device runtime, and after an unexpected link drop must read back the display mode during the handshake and switch back to Agent Monitor.
- Negative: the handshake does not report capability bits, so host behaviors that depended on them (language configuration, onboarding replay) have no wire message on Screen V6.
- Risk: for four items — the address 1 mapping of host screen state, Other round-start confirmation, display mode, and the Vendor streaming format — the upstream status is "cross-side increment pending review". If the review conclusion changes bytes, the corresponding implementation must follow.

## Alternatives Considered

- **Dual stack, choose protocol per device**: modules can be developed and verified one by one, and old devices keep working meanwhile. The cost is two sets of transport code coexisting for a while; the product is not live and there are no existing devices to accommodate, so the benefit does not hold.
- **Keep an upgrade channel for old firmware**: keep only OTA for the old protocol. It matters only for devices with the old protocol; the existing devices are internal bench units that can simply be flashed.
- **Have the firmware stay compatible with the old format**: the firmware side has decided not to probe the old format, and both ends switch together.
- **One-shot full switch**: the change surface covers all transport code and all business messages of the device subprocess and cannot be verified step by step. Landing in phases lets each phase be tested independently.
- **Keep periodic keepalive**: conflicts with the protocol decision of "idle silence". The only fault keepalive could detect earlier is a hung peer, which decision 3 already accepts.

## Related

- Depends on: [[adr/0009-device-runtime-process-isolation]]
- Depends on: [[adr/0010-host-device-contract-separation]]
- Related: [[adr/0008-source-switching-and-audio-session]]
- Related: [[modules/EmbeddedSystemIntegration/overview]]
- Related: [[modules/EmbeddedSystemIntegration/third-party-sdk-architecture]]
