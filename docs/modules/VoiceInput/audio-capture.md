# Audio capture

This page answers one question: how sound from a microphone becomes the PCM blocks a session uploads. It has two parts: which microphone is used, and the capture and conversion chain. Who starts capture and when it stops is in [capture-settlement](capture-settlement.md#capture-line-component).

Device plugins that subscribe to the microphone are a separate consumer and do not go through the routing on this page: `DeviceMicStreamFanout` holds its own capture-source instances, at a fixed 16 kHz, and its `systemMic` only follows the system default input. The subscription rules are in the Audio channel section of [plugin-link-v1](../Plugins/plugin-link-v1.md#audio-channel).

## Which microphone

`SwitchableAudioInputSource` chooses between two capture sources: the device microphone (`UACAudioInputSource`, the microphone the Screen provides over USB) and the system input (`SystemMicCaptureSource`). The choice is made once, when a capture starts.

- **A capture started from Screen KEY1 is forced onto the device microphone unless the policy is Mac-only**, ignoring the Mac-side selection ([ADR 0013](../../adr/0013-dictation-microphone-policy.md)). If it fails to start, the session fails instead of switching to the Mac's microphone: the user is speaking into the device, and another microphone would not pick it up.
- **Other triggers follow the dictation microphone policy** (Settings › Voice › Input source): automatic, the default, uses the system input; device microphone first uses the device microphone when the device is present; Mac microphone only always uses the system input.
- **When a non-forced device microphone fails to start, capture falls back to the system input.** A denied microphone permission is the exception: another microphone must not become a way around the permission.
- **System input**: the Mac input device chosen under developer mode is used if there is one, and a missing selected device fails the start; with no selection the system default input is followed.

The route each capture actually took, and the fallback reason, are written to the audio routing diagnostics (`AudioInputRoutingSnapshot`).

## Capture chain

Both capture sources run the same chain; only the device's native format differs.

1. **Bind the device.** The system input follows the system default input device by default and does not rebind; `AudioUnitSetProperty` is called only when the expected device differs from the device the IO unit is currently connected to. The device microphone binds the `AVAudioEngine` to the SlashVibe UAC device and requires the device to provide 32 kHz mono; otherwise it reports an error.
2. **Install the tap.** A tap is installed on `engine.inputNode` in the device's native format, 1024 frames per block. When the engine start fails with -10868, it retries once after 150 ms.
3. **Convert.** The tap callback copies the buffer and dispatches it to the serial `processingQueue`: downmix to mono Float32 at the native rate, then `AVAudioConverter` to Int16 mono at the target sample rate.
4. **Emit blocks.** Each converted block becomes one `AudioChunk` (s16le bytes plus a sequence number), yielded into an `AsyncThrowingStream`. Block size depends on the device's native rate: 2048 bytes per block from a 16 kHz device, about 683 bytes from a 48 kHz device converted to 16 kHz. The same samples produce an RMS and a peak level, yielded as `AudioLevelSample` into `audioLevels`.
5. **Level window.** `VoiceSessionCoordinator` keeps level samples in a window of 24 samples, refreshed no more often than every 50 ms, for the waveform of the recording overlay. Levels are not part of the session snapshot.

The failures around device rebinding, the engine stopping itself and the default input being overridden, and the rules that avoid them, are recorded in [mac-audio-capture](../../pitfalls/mac-audio-capture.md).

## Sample rate

- The conversion target comes from `targetSampleRateProvider`. In production wiring both capture sources are connected to `SpeechSettingsSnapshot.storedSampleRate`, the sample rate stored in the voice settings.
- `session.start.sampleRate` is derived by the request builder from the same setting, then clamped to `caps.sampleRates`. When the setting is outside `caps.sampleRates`, the declaration takes the first caps entry while capture still converts at the setting's rate. The consequences of a mismatch and how to troubleshoot it are in [mac-audio-capture](../../pitfalls/mac-audio-capture.md).

## Related

- Related: [[modules/VoiceInput/capture-settlement]]
- Related: [[pitfalls/mac-audio-capture]]
- Related: [[modules/Device/overview]]
- Related: [[adr/0008-source-switching-and-audio-session]]
- Related: [[modules/Plugins/plugin-link-v1]]
- Implemented by: `Sources/SlashVibeInfrastructure/Voice/Audio/` (`SwitchableAudioInputSource`, `SystemMicCaptureSource`, `UACAudioInputSource`, `AudioPCMProcessor`, `CaptureDeviceBinding`), wired in `Sources/SlashVibeApp/Composition/PhysicalControlComposition.swift`
- Tests: `Tests/SlashVibeLogicTests/App/Voice/AudioCaptureArchitectureTests.swift`, `FileBackedAudioInputSourceTests.swift`
