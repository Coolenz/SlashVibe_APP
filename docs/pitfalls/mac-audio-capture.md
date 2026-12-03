# macOS audio capture and playback: device binding, configuration changes, and upload timing

## Symptom

**A. Sample-rate mismatch (16 kHz works; 48 kHz and 44.1 kHz return empty results)**

- Recording finishes normally (waveform moves, captured byte count is normal, no errors), yet transcription is empty and the UI reports no speech detected.
- Switching back to 16 kHz in Settings restores transcription immediately; 48 kHz and 44.1 kHz reproduce consistently.

**B. Main-actor upload lag (recording succeeds, but transcription is empty or a single garbled character)**

- Capture, upload, and the server all appear healthy (normal input levels, no send errors, WebSocket closes cleanly), yet the final transcript is empty or a single replacement character (such as ``).
- Server logs show the WebSocket lifetime matches the server's no-speech timeout (for example, 10 s), closed by the server watchdog rather than the client finalize flow.

**C. Engine stops itself after device rebinding (start succeeds, no audio)**

- After rebinding an `AVAudioEngine` IO unit to another device with `AudioUnitSetProperty`, `engine.start()` returns without throwing while `engine.isRunning` is `false`.
- For speaker output, host logs show `plugin.speaker output started`, the round finishes with `played=0B`, and once the buffer fills, `blocks dropped reason=bufferFull` repeats.
- Intermittent: most runs of the same start sequence keep the engine running.

**D. Explicit device capture silently falls back to the system default input after plugging or unplugging another device**

- Capture explicitly bound to a specific device (the hardware device's UAC microphone or a chosen input device in Settings) starts recording from the system default input after plugging or unplugging any other audio device, or after the hardware device disconnects and reconnects. Only restarting the app restores it.
- Capture starts without errors. When the system default input is silent or a virtual device, capture fails only when waiting for non-zero audio times out (`startupTimedOut`).

## Root cause

- **A. Declared rate and byte rate come from different sources.** When capture converts PCM to a hardcoded 16 kHz while `session.start` declares the user-selected sample rate from Settings, the server decodes 16 kHz bytes as 48 kHz (3× speed-up) or 44.1 kHz (2.75× speed-up), shifting pitch beyond recognition.
- **B. Per-chunk sends contend on the main actor, letting finalize overtake queued audio.** When upload calls `await client.send` chunk by chunk on the main actor, UI work, monitoring, or diagnostics stall sending far behind capture speed. On key-up, the finalize frame reaches the server ahead of the backlog; because the server ignores audio arriving after finalize, the remaining audio is dropped.
- **C. Rebinding triggers an engine configuration change that stops the engine.** The IO unit is initialized for the system default device, so rebinding changes its sample rate and channel count. As documented in `AVFAudio.framework`'s `AVAudioEngine.h` (`AVAudioEngineConfigurationChangeNotification`), when the IO unit observes a hardware format change, the engine stops itself before posting `AVAudioEngineConfigurationChange`. Without an observer registered before `engine.start()`, the engine frequently stops about 10 ms after `engine.start()` returns; registering an observer makes self-stops rare but still possible. Leaving the engine stopped causes `AVAudioPlayerNode` to log `Engine is not running … Cannot play yet!` and never complete queued buffers. Calling `engine.start()` again in place returns success, yet `AVAudioPlayerNode` still fails to render queued blocks. Microphone capture uses the same IO-unit rebinding path and follows the same rule.
- **D. `AVAudioEngine` follows the system default input and overrides explicit device binding.** Whenever the system default input changes, `AVAudioEngine` switches its IO unit to the new default device, clearing any prior `AudioUnitSetProperty(kAudioOutputUnitProperty_CurrentDevice)` binding. Caching the "last requested device UID" misjudges whether rebinding is needed: the cached UID still matches the target after a default-device change or after the hardware device reconnects (with the same UID), so subsequent starts skip binding.

## Clues

- Sample-rate mismatch: spectrum energy clusters below 1 kHz (for a 48 kHz / 16 kHz mismatch, ~97% of energy falls under 1 kHz instead of typical 1–4 kHz speech formants).
- Main-actor upload lag: total bytes sent are far smaller than total bytes captured, while replaying dumped capture bytes offline produces a full transcript (the bytes are intact; timing is broken).
- Server side: WebSocket lifetime matches the no-speech timeout with no final or error event.
- Silence after device rebinding: system logs show `start, was running 0` immediately followed by `iounit configuration changed > stopping the engine`, then repeated `com.apple.avfaudio:avpln` messages `Engine is not running … Cannot play yet!`:

```bash
/usr/bin/log show --start "<launch-time>" --style compact \
  --predicate 'process == "SlashVibeApp" AND subsystem == "com.apple.avfaudio"'
```

- Source switch after device plug/unplug: AUHAL logs show `caller requesting device change from <device> to <aggregate>` (initiated by `AVAudioEngine`, not host code), followed by `setPlayState Started Input {CADefaultDeviceAggregate-…}` showing capture running on the system default input:

```bash
/usr/bin/log show --start "<launch-time>" --style compact \
  --predicate 'process == "SlashVibeApp" AND subsystem == "com.apple.coreaudio" AND (category == "AUHAL" OR category == "as_client")'
```

## Rules

- **Derive capture conversion rate and `session.start` sample rate from one source.** `SystemMicCaptureSource` and `UACAudioInputSource` obtain `targetSampleRateProvider` from `SpeechSettingsSnapshot.storedSampleRate(from:)`, matching the runner's `settings.sampleRate`. Any new sample-rate option must update both the converter target and the declared rate together.
- **Keep the audio pump off the main actor and drain before finalizing.** `VoiceCaptureSessionRunner.pumpAudio` stays `nonisolated` so audio chunks go directly to the client actor while the capture stream buffers handshake-window audio. Ending capture (`drainAndFinalize`) always follows the sequence: stop capture (finish stream) → wait for the pump to drain → send `session.finalize`.
- **Decide rebinding from the IO unit's current device, never a cached UID.** Keep a single process-wide `AVAudioEngine` with idempotent start/stop. Default-input capture lets `inputNode` follow the system default without rebinding. Explicit-device capture queries the IO unit's live device on every start and calls `AudioUnitSetProperty` only when it differs from the target (`CaptureDeviceBinding`).
- **Register an `AVAudioEngineConfigurationChange` observer before `engine.start()` whenever rebinding an IO unit.** Observing the notification prevents most post-start self-stops and lets the owner detect the remaining ones.
- **Rebuild rather than restarting in place when `engine.isRunning` is `false` on notification.** Every start after rebinding emits a configuration-change notification; ignore it while `engine.isRunning` is `true`. When `isRunning` is `false`, speaker output ends the round, drops queued blocks, and builds a fresh engine on the next PCM block (`UACSpeakerOutput.handleEngineConfigurationChange`); microphone capture finishes the stream with an explicit error so subscribers receive a clear failure (`SystemMicCaptureSource.handleEngineConfigurationChange`).
- **Only dispatch work asynchronously inside the configuration-change callback.** The callback runs on an internal engine queue; stopping or releasing the engine inside it deadlocks (`AVAudioEngine.h`). Both capture and playback forward handling to their own serial queue, where capture teardown is also serialized.

## Related

- Related: [[modules/VoiceInput/speech-runtime]]
- Related: `Tests/SlashVibeLogicTests/App/Voice/AudioCaptureArchitectureTests.swift` (`CaptureDeviceBinding` regression)
- Implemented by: `Sources/SlashVibeInfrastructure/Voice/Audio/SystemMicCaptureSource.swift`
- Implemented by: `Sources/SlashVibeInfrastructure/Voice/Audio/CaptureDeviceBinding.swift`
- Implemented by: `Sources/SlashVibeInfrastructure/Voice/Audio/UACAudioInputSource.swift`
- Implemented by: `Sources/SlashVibeInfrastructure/Voice/Audio/UACSpeakerOutput.swift`
- Implemented by: `Sources/SlashVibeApplication/Voice/VoiceCaptureSessionRunner.swift`
