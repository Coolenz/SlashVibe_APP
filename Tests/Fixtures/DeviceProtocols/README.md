# Contract Test Vectors

Shared protocol-conformance material for both sides (Mac Swift and firmware C).
Principle: **the same input byte string must decode to the same semantics on both sides.**

## How to use

| Side | Location | Responsibility |
| --- | --- | --- |
| Mac | `Tests/SlashVibeLogicTests/Device/Display/` | Runs the existing Swift contract tests |
| Firmware | firmware repo `tests/host.sh` | Runs the firmware host regression |

New vectors are read on the Mac side from the repository checkout path
(`DeviceProtocolFixturePaths`); they are not copied into the test bundle.

## Shared vector inventory

Register new vectors here with: name, fixture file, expected semantics. The same vectors are
checked by the Mac and the Screen firmware;
the two sides must never invent different expectations for the same bytes.

### USB CDC (pw_hdlc)

Each vector gives an address, the business payload `payload_hex`, the complete frame
`wire_hex`, and `deliver`: a frame with `deliver` true must decode to that address and
payload; a frame with `deliver` false must be dropped.

| Name | Input | Expected |
| --- | --- | --- |
| usb-pw-hdlc-v1 | `usb-pw-hdlc-v1-vectors.json` | 29 vectors: control messages, debug escaping, bad FCS (`invalid_crc`), snapshot and commit results, input, Screen OTA, interaction actions, sound-asset transactions, audio/PCM frames, bridge state, Other dictation. On Mac, `USBHDLCFrameCodecTests` reads them (`USBControlMessageTests` also reads the control sample); 6 address-5 samples are additionally decoded into typed requests and results by `USBMaintenanceFrameTests`, 3 snapshot samples are generated and compared by `USBSnapshotCodecTests`, 2 input samples are decoded into typed input states by `USBInputCodecTests`, 3 user-action samples and 1 operation result are decoded or generated-and-compared by `USBUserActionCodecTests`, 4 sound samples are generated or decoded-and-compared by `USBSoundAssetTransactionTests`; 1 Other dictation sample is generated-and-compared by `USBOtherDictationCodecTests`; field 8 of a snapshot sample (question kind, options, draft) is generated-and-compared by `USBSnapshotCodecTests`. |
| usb-pw-hdlc-v1-screen-v6 | `usb-pw-hdlc-v1-screen-v6-vectors.json`, address-1 samples | 7 vectors: host asleep, host awake, Other round start, Other failure, Other success (the three Other vectors are generated-and-compared by `USBOtherDictationCodecTests`), plus recording start and recording stop from firmware commit `5349bbb2` (recording state `0x2A` on address 1, SlashVibe_Screen; generated-and-compared by `USBRecordingStateCodecTests`). |
| host-display-state-v1 | `host-display-state-v1-vectors.json` | Two 4-byte payloads (asleep/awake); the complete frames are `host_display_asleep` and `host_display_awake` in the row above. On Mac they are read by `USBHostDisplayStateTests`. |

## Adding a new firmware-side vector

1. Register the vector in this table.
2. Add the case to the firmware `tests/host.sh` and the matching Swift test on Mac.
3. Only then may the implementation change be merged once both sides pass.
