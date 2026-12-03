# Screen Input, Audio and Host App Feedback

This page defines input handling, UAC2 audio paths, hardware dictation, and semantic actions by the logical key names Mac receives. Physical silkscreen-to-GPIO mapping lives in firmware. Rules below apply to normal operation; while the onboarding tutorial is active, it intercepts practice input first.

## Input Path

The Screen's KEY1–KEY4 and five-state joystick report over P4 USB CDC: `CDCTransport` in the device subprocess → runtime IPC event stream → `DisplayCoordinator`. Key edges pass through `KeymapInputGate` and `ScreenInputRouter`; joystick directions, host scroll requests, and navigation changes dispatch per event; semantic interactions (`0x1d`) validate against the latest applied task binding and report results over `0x28` when required. For transport rules see [CDC Screen downlink](SV-cdc-display-downlink.md); wire codecs live in `Sources/SlashVibeDeviceProtocols/USBHDLC/`.

The hardware topology is AW TX ↔ RX ↔ P4 ↔ Mac, with Mac connecting only to P4 over USB. Screen microphone capture and speaker output run over UAC2; see [Audio](#audio).

## From Input to Mac Action

| Input | Mac action |
| --- | --- |
| KEY1 press / release | Handled as paired `key1Down` / `key1Up` PTT events. `ScreenVoiceInputCoordinator` holds recording ownership by capture UUID until completion; when pressed on a question card's `Other` row, `DisplayCoordinator` starts inline dictation instead. |
| KEY2 press | Produces `pressSecondary`. Ignored during Screen-owned recording; while idle, forwarded to the host only when the target is `.focusedInput` or an unconfirmed paste is pending (`hasUnconfirmedPaste`). |
| KEY3 single click | Accepts only the matching release after `key3Down` and emits `dismissSelected`. Cancels an active Screen-owned recording first; while idle, forwarded to the host unless the target is `.unresolvedDetail` with no unconfirmed paste. |
| KEY3 double click | Calls `undoCurrentInput()` once to undo the current input. |
| KEY4 press | Cycles the active display source: built-in → enabled plugin 1 → … → built-in (see [plugin-link-v1](../../Plugins/plugin-link-v1.md), "Display source switching"). Consumed directly by the host, bypassing keymap and plugins. |
| Joystick left / right | Handled locally on the Screen; produces no Mac action. |
| Joystick up / down | Handled locally on the Screen; on a detail page, also sends a host scroll request so Mac scrolls the handed-over host session for that task. |

**KEY1 depends on hold duration; KEY3 depends on click count.** The voice key's tap-versus-hold threshold is 400 ms (`VoiceCaptureSessionRunner`): releasing within 400 ms latches tap-to-toggle so the next press stops recording; holding past 400 ms ends recording on release. Under the default keymap, KEY3 waits 350 ms after the first release to decide a single click (`Button3GestureCoordinator`); pressing again within that window cancels the pending single click and fires double click on the second release. Disconnect resets all gesture state ([Input router](../../../../Sources/SlashVibeApplication/Display/ScreenInputRouter.swift), [KEY3 gesture](../../../../Sources/SlashVibeApplication/Voice/Button3GestureCoordinator.swift), [Hardware dictation](#hardware-dictation)).

For wiring between gesture callbacks and voice intents, see [AgentComposition](../../../../Sources/SlashVibeApp/Composition/AgentComposition.swift) and [VoiceSessionCoordinator](../../../../Sources/SlashVibeApplication/Voice/VoiceSessionCoordinator.swift).

## Input and Navigation via P4

P4 reports state rather than discrete events: `0x19` carries the full state of the four keys and five-state joystick, and `0x1a` carries the active page and detail task. P4 sends a baseline on binding setup and reports only on state changes thereafter, staying silent while held. For transport-side edge extraction, see [Input and navigation](SV-cdc-display-downlink.md#input-and-navigation).

- **Key mapping.** Outside the tutorial, key edges enter `KeymapInputGate` first. It takes over only keys modified for the frontmost app and configured modifier chords (using a 300 ms double-press window and 400 ms hold threshold), forwarding unmodified keys straight to `ScreenInputRouter`. On a Screen detail page (`screenOwnsCoreActions`), per-app overrides keep global core actions (say, confirm, cancel); during active recording, only say, confirm, and cancel execute.
- **Joystick direction.** Up/down deflections and return-to-center emit direction changes used only as tutorial browsing evidence during normal operation.
- **Host scroll.** On a detail page, vertical joystick deflection also raises a host scroll request carrying the task ID and viewed snapshot number. `HostConversationScrollCoordinator` scrolls the handed-over session for that task: a 60 ms ramp to 480 px/s, then after 1 second a 0.5-second linear ramp to 1920 px/s; short taps (< 200 ms) finish with a Hermite curve of at least 144 px over ~220 ms, and long holds decelerate over 80 ms on release. Scrolling stops when the request ends, the page or detail task changes, the session returns, selectable waiting options appear, or the link drops; tasks with selectable options scroll locally on the Screen.
- **Chat area locating contract.** Gesture state and motion curves live in `Sources/SlashVibeApplication/Display/` (`HostConversationScrollCoordinator`, `HostConversationScrollMotion`), while host-app adapters live in `Sources/SlashVibeInfrastructure/Display/HostConversation/` behind `HostConversationScrollPort` (dispatched by `HostConversationScrollRouter` from `JumpAnchor`). After a Screen-initiated handoff succeeds, the adapter locates the scrollable chat area via Accessibility, subscribes to window changes, and posts pixel scroll-wheel events only while the target remains foreground. Focus loss, window close, returning to Screen, a new handoff, or reconnect invalidates the target; if locating or observer registration fails, no guessed coordinates are used. Supported Agent hosts and per-host capabilities belong to the Agent capability documentation.
- **State invalidation and list freeze.** Switching display sources or receiving a new baseline ends any active recording, key gesture, and host scroll as interrupted rather than a user release. Any device input (keys, joystick, or navigation change) freezes list reordering for 5 seconds, and staying on a detail page keeps reordering frozen continuously. Page or detail changes also mark the detail as viewed on the device and stop host scroll.

[DisplayCoordinator](../../../../Sources/SlashVibeApplication/Display/DisplayCoordinator.swift) · [HostConversationScrollCoordinator](../../../../Sources/SlashVibeApplication/Display/HostConversationScrollCoordinator.swift)

## Audio

- **Identification.** `AudioInputDeviceCatalog` handles generic CoreAudio enumeration and format lookup; `SlashVibeUACDeviceCatalog` matches V6 UAC2 endpoints by USB identity (VID `0x303A`, PID `0x40A2`, and SlashVibe product/manufacturer strings). Neither adapter alters macOS default audio devices or fallback policy.
- **Microphone.** `UACAudioInputSource` captures the V6 UAC2 microphone `SV Mic` via CoreAudio, requiring native 32 kHz mono and a first non-zero audio frame within 2 seconds. Dictation and plugin microphone fanout each hold their own instance (resampling to `settings.sampleRate` and fixed 16 kHz, respectively). When dictation opens or stops capturing from `SV Mic`, `DeviceRuntimeIPCRecordingStateRelay` sends one address-1 `0x2A` notification per direction (monotonic round counter, no ACK) so the Screen plays cue tones; denied permission, failed start, fallback to another mic, or pre-start cancel sends nothing, and rounds are not resent after reconnect.
- **Speaker.** Plugin PCM arrives over PluginLink and plays through `UACSpeakerOutput` on the V6 UAC2 speaker `SV Speaker` at 32 kHz mono linear16 (scaled locally by host speaker volume). Output cuts audio into 20 ms blocks, buffers up to 10 seconds (dropping and logging overflow blocks), and stops 1 second after draining so firmware restores local cue tones. Because `SV Mic` and `SV Speaker` share one CoreAudio device, physical speaker playback requires macOS microphone permission.

For bridge routing and audio counters, see [Hardware bridge](../overview.md#hardware-bridge).

## Hardware Dictation

- **Delivery and target routing.** Normal Screen KEY1 recordings start with `delivery: .focusedInput` and run through the shared dictation pipeline (foreground paste and user confirmation; see [Voice runtime](../../VoiceInput/speech-runtime.md)). `VoiceTargetResolver` tracks `taskID → VoiceTarget` (`.focusedInput`, known conversation detail, or `.unresolvedDetail`) from each applied snapshot for idle KEY2/KEY3 gating and debugging, without changing recording delivery. While a Screen-initiated host handoff is in flight or failed, `HostSessionHandoffCoordinator.shouldBlockVoiceStart` blocks new KEY1 capture so speech does not land in the prior app.
- **Question `Other` inline dictation.** When KEY1 is pressed on a published question card's `Other` option, `DisplayCoordinator.beginScreenOtherDictation` starts capture with `delivery: .screenOther`, replies on address 1 with `0x29` `captureStarted`, and then sends `finalText` (bounded by UTF-8 byte limit) or `failed` in order, staging the text in `ScreenQuestionWorkflow` for the follow-up `0x1d` submission.
- **Capture ownership.** `ScreenVoiceInputCoordinator` obtains a capture UUID synchronously from `VoiceCapturePort.beginCapture` before asynchronous capture starts (returning `inactive` when routing is disabled or `busy` when another session is active). Subsequent press, release, and cancel events must match that UUID; disconnect or binding change interrupts only the Screen-owned capture, while the Overlay can still end or cancel explicitly.
- **Unconfirmed paste flag.** The coordinator sets `hasUnconfirmedPaste` only when dictation completes with `.pasted` (clipboard-only results do not set it). Confirm is ignored during recording; while idle, confirm forwards to the host and clears the flag when targeting `.focusedInput` or when `hasUnconfirmedPaste` is set, and single-click cancel is ignored only on `.unresolvedDetail` with no unconfirmed paste. Starting a new recording, resetting, idle cancel, or the next dictation completion clears or overwrites the flag ([ScreenVoiceInputCoordinator](../../../../Sources/SlashVibeApplication/Voice/ScreenVoiceInputCoordinator.swift)).

## Event Admission and Feedback

- **Physical keys.** Events require a completed handshake and bound device session and are filtered by binding generation. Inputs have no ACK or sequence number; the device subprocess derives key edges from adjacent state reports and stays silent while keys are held. Confirm recording, window focus, and write-back from their own business states.
- **Navigation and display.** Regular joystick navigation runs locally on the Screen; task cards and voice state travel down via snapshots ([Snapshot delivery and acknowledgement](SV-cdc-display-downlink.md#snapshot-downlink-and-acknowledgement)).

## P4 Semantic Action Reporting Interface

The Screen sends address-1 `0x1d` user actions carrying action kind, non-zero operation number, task ID, and viewed snapshot number; `returnHostSession` reuses the operation number of the `openHostSession` it undoes. Actions send once with no ACK and are deduplicated per connection, action kind, and operation number ([User actions and results](SV-cdc-display-downlink.md#user-actions-and-results)).

- **Binding validation and `0x28` replies.** Normal actions resolve the latest applied unique binding by task ID and recheck the current question, waiting ID, option ID, and write-back capability before executing (tutorial actions also check a snapshot sequence floor). Successful question submissions and previous-question navigation communicate via the rebuilt snapshot rather than `0x28`. Mac sends `0x28` only for `openHostSession` outcomes (`1` succeeded, `0` failed), explicit rejections or upstream submission failures (`0`), and stale `Other` dictation rounds on `submitWaitingOption` (`2`, keeping the question on the Screen). `returnHostSession` sends no `0x28`.
- **Open and return.** Opening resolves the unique jump anchor from the applied binding and captures the prior foreground process, replying `1` on takeover or `0` on rejection/failure. Returning matches only `taskID + operationNumber`, recording `returnRequested` if the jump is still in flight so focus restores immediately once it completes; stale returns never close another handoff ([HostSessionHandoffCoordinator](../../../../Sources/SlashVibeApplication/Display/HostSessionHandoffCoordinator.swift)).
- **Question workflow.** Submitting answers (action 1) and returning to the previous question (action 4) run through `ScreenQuestionWorkflow`: blocking multi-question prompts stage answers per question and submit the group at the final question, retaining the draft for retry and sending `0x28` failure if upstream submission fails.

## Tutorial and Diagnostics

While active, the tutorial consumes input first. Input return requires `supportsInputReturn` (true on normal V6 firmware), while practice still gates on permissions, readiness, and an acknowledged practice board. Browsing practice accepts joystick direction changes, host scroll requests, and `SVDBG:UI INPUT` diagnostics, passing on one ≥ 600 ms hold or three deflections counted on one channel (with input events taking precedence over diagnostics). Because the Screen does not report list focus, practice infers the last list slot from the task entering detail ([DeviceTutorialCoordinator](../../../../Sources/SlashVibeApplication/Onboarding/DeviceTutorialCoordinator.swift)).

Address-4 `SVDBG:UI INPUT` reads the device's admitted input counters and last direction.

## Related

- Related: [[modules/Device/overview#Hardware bridge]]
- Related: [[modules/VoiceInput/speech-runtime]]
