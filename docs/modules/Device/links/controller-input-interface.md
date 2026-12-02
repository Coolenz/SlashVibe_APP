# Screen Input, Audio and Host App Feedback

This page describes actions by the logical key names Mac receives. The mapping between physical key silkscreen and GPIO is determined by the firmware. The mappings below apply to the regular running mode of the current App; the tutorial intercepts practice input first.

## Input Path

The Screen's KEY1–KEY3 and five-state joystick are reported over P4's USB CDC: the device subprocess `CDCTransport` → runtime IPC event stream → `DisplayCoordinator`. Key edges are handed to `ScreenInputRouter`; joystick directions, host scroll requests and navigation changes are dispatched per event; Screen semantic actions (`0x1d`) are handled per current task, and the result is returned to the device with `0x28`. For the Mac-side transport rules see [CDC Screen downlink](SV-cdc-display-downlink.md); the wire format is implemented in `Sources/SlashVibeDeviceProtocols/USBHDLC/`.

The product topology is AW TX ↔ RX ↔ P4 ↔ Mac, and Mac connects only to P4 over USB. Screen recording and playback go over UAC2; see [Audio](#audio).

## From Input to Mac Action

| Input | Mac action |
| --- | --- |
| KEY1 press / release | Handled as a pair, `key1Down` / `key1Up`, producing a pair of PTT events. The device recording coordinator hands over the press and release by the current recording ID, and ownership lasts until the session wraps up. |
| KEY2 press | `pressSecondary`. Confirm is ignored while P4's own recording is in progress; when idle, it is handed to the host only if the target is a focused input or there is a paste awaiting confirmation. |
| KEY3 single click | After `key3Down`, only the matching release is accepted, and the gesture rules produce `dismissSelected`. A recording owned by this device is cancelled first; when idle it is handed to the host; if the detail identity is unresolved and there is no paste awaiting confirmation, it is ignored. |
| KEY3 double click | Calls `undoCurrentInput()` to undo the current input; a double click delivers the undo action only once. |
| KEY4 press | Switches the display source: built-in source → plugin 1 → … → built-in source (candidates are enabled plugins; rules are in [plugin-link-v1](../../Plugins/plugin-link-v1.md), "Display source switching"). Consumed by the host itself, not forwarded to plugins, and does not go through key mapping. |
| Joystick left / right | Regular navigation is handled locally on the Screen, and Mac produces no action. |
| Joystick up / down | Regular navigation is handled locally on the Screen. On the detail page the device also raises a host scroll request, and Mac finds the handed-over session by the task in the request and then scrolls. |

**KEY1 depends on hold duration, KEY3 on click count.** The short-press / long-press decision window of the voice key is 400 ms: after a short press is released, recording continues and the next press ends it; after a long press is released, recording ends. After the first KEY3 release it waits 350 ms to decide a single click; pressing again within the window cancels the pending single click, and only the second release triggers a double click. Gesture state is reset on disconnect. [Input router](../../../../Sources/SlashVibeApplication/Display/ScreenInputRouter.swift) · [KEY3 gesture decision](../../../../Sources/SlashVibeApplication/Voice/Button3GestureCoordinator.swift) · [Hardware dictation](#hardware-dictation)

For how gesture callbacks and voice intents are actually wired up, see [P4 device recording composition](../../../../Sources/SlashVibeApp/Composition/AgentComposition.swift) and [host voice action dispatch](../../../../Sources/SlashVibeApplication/Voice/VoiceSessionCoordinator.swift).

## Input and Navigation via P4

P4 reports state, not individual actions: `0x19` is the full state of the four keys and the five-state joystick, and `0x1a` is the current page and detail task. The device gives a baseline when the binding is established, then reports only on state changes, staying silent while a key is held. For how the transport side turns state into events, see [Input and navigation](SV-cdc-display-downlink.md#input-and-navigation).

- **Keys.** Key edges first pass through `KeymapInputGate`: keys changed in the user's key mapping are judged there for single click, double click, long press and combinations, and the rest pass through unchanged. `ScreenInputRouter` then produces the events in the table above according to context. When the tutorial is present, the tutorial consumes them first.
- **Joystick direction.** Deflecting up or down and returning to center are each a direction change. During regular operation navigation is completed locally on the device and Mac produces no action; the direction only serves as practice evidence for the tutorial.
- **Host scroll.** When the joystick is deflected up or down on the detail page, the device also raises a host scroll request, carrying the task and the snapshot number seen. `HostConversationScrollCoordinator` finds the handed-over session by the task and starts scrolling: first at 480 px/s, and after 1 second ramps linearly to 1920 px/s over 0.5 seconds, decelerating to a stop after the joystick returns to center. It stops when the request ends, the page changes, the detail task changes, the session is returned, a selectable question appears or the connection drops. A task with a selectable question has the device scroll the options itself, and does not drive the host session.
- **Input state invalidation.** When the device switches source or provides a new baseline, a recording in progress, key gestures and host scroll that were being held are wrapped up as interrupted, not treated as the user letting go.
- **Navigation change.** When the page or detail task changes, Mac records that detail as seen on the device, the list does not reorder for 5 seconds, and host scroll stops.

[Display coordinator](../../../../Sources/SlashVibeApplication/Display/DisplayCoordinator.swift) · [Scroll coordinator](../../../../Sources/SlashVibeApplication/Display/HostConversationScrollCoordinator.swift)

## Audio

- **Identification.** `AudioInputDeviceCatalog` provides generic CoreAudio enumeration, device UID lookup, and format reading; `SlashVibeUACDeviceCatalog` consumes it to identify the V6 UAC2 endpoints by USB product identity. None of these adapters change the macOS system default microphone, system default output, device selection, or audio fallback policy.
- **Microphone.** The V6 UAC2 microphone `SV Mic` is captured by `UACAudioInputSource` through CoreAudio, with a native format of 32 kHz, mono, 16-bit. Dictation and plugin microphone distribution each hold an instance (outputting at `settings.sampleRate` and a fixed 16 kHz, respectively). When the Mac actually opens or stops capturing from the Screen microphone it notifies the device once per direction on address 1 (`0x2A`, one round per recording), and the device plays the start and stop prompt tones from these notifications; a denied permission, a failed start, a fallback to another microphone or a round cancelled before start completed sends nothing, and rounds are not resent after a reconnect.
- **Speaker.** PCM from the device slot holder is sent to the host through PluginLink, and `UACSpeakerOutput` uses the same USB identification to bind and play it on the V6 UAC2 speaker `SV Speaker`.

For the link and troubleshooting, see [Hardware bridge](../overview.md#hardware-bridge).

## Hardware Dictation

**Paste target.** The destination of this dictation is frozen when recording starts. A key without a task target is ordinary dictation: it goes through Mac's ordinary dictation flow, with the foreground input box captured at recording start as the paste target, and the user confirms submission after pasting. A key with a task target is resolved against the projection Mac has accepted: if it hits a Codex session it is delivered to that session; if it cannot, the text is kept and a prompt is shown, with no fallback to foreground paste. No target is a normal route choice, not an error.

**Ownership rules.** The target arrives with the key press on the address-1 input state, and the destination is frozen at the physical press edge: a navigation action queued but not yet presented does not count as entering the detail page, and the frozen destination does not wait for later-arriving input or look at the Mac's foreground UI. The detail identity is the detail task ID, not a list index or title. The target belongs to that one press: release carries no target and does not change the destination already frozen, and a late target for one task does not pull navigation that has already moved to another task back. Entering a detail page is not a precondition for recording; leaving the detail clears the lock on subsequent recordings, and known non-Codex details do not enable targeted delivery. Missing, malformed or ambiguous ownership while a Codex detail route is established is an unresolved targeted destination — keep the text and prompt about the problem, do not guess, and do not paste into the foreground; it is not equivalent to being explicitly off a detail page. Ownership is consumed when the input is admitted; the frozen destination is held by this voice interaction until delivery ends and is not placed in the current navigation's cache. The target is identified by the task, not by the original snapshot: a reply update advances the snapshot number and does not change the session delivered to. In tap-to-toggle mode the second press ends the existing recording and creates no new binding.

When the user starts a host session jump from the device, a pending or failed jump for the matching task defers a new recording, to avoid capturing the previous app. When jumping to Claude Desktop, input is handed over only after the input box of the corresponding Code session has focus. Context collection follows the privacy settings, and transcription, polish, paste and clipboard results are handled by the shared dictation flow. [Voice runtime](../../VoiceInput/speech-runtime.md)

**Recording ownership.** When P4 starts a recording, `ScreenVoiceInputCoordinator` first obtains the UUID of this recording synchronously through `VoiceCapturePort.beginCapture`, and then the host starts capture asynchronously. When event routing is not enabled it returns `inactive`, and when a recording or a start operation is already queued it returns `busy`. Subsequent press, release, end and cancel from the device must match that UUID; operations arriving before startup are held first, and cancel can take effect before ASR opens. A disconnect or a binding change interrupts only the recording owned by that device, and the Overlay can still explicitly end or cancel the current session. Ownership is released after the shared engine wraps up. [Recording control implementation](../../../../Sources/SlashVibeApplication/Voice/VoiceSessionCoordinator.swift)

**Pending-confirmation state.** The coordinator subscribes to the dictation completion event, and sets `hasUnconfirmedPaste` only when the result is `.pasted`; copying to the clipboard alone does not set it. The flag can be kept once across detail page switches. The confirm key is ignored during recording; when idle, if the target is a focused input or there is a paste awaiting confirmation, the confirm key clears the flag and hands over to the host. When the identity is unresolved and there is no paste awaiting confirmation, a single-click cancel is also ignored. The flag is also cleared when a new device recording is allowed to start, the device resets, or an idle cancel is handed to the host. [Device recording coordinator](../../../../Sources/SlashVibeApplication/Voice/ScreenVoiceInputCoordinator.swift)

## Event Admission and Feedback

- **P4 physical keys.** The session must complete the handshake and bind device business, and events are filtered by connection generation. Input has no ACK or sequence number: the device subprocess compares two adjacent input states to derive key edges, and nothing is reported while a key is held. Recording, window focus or write-back should be confirmed from their own business state.
- **Navigation.** Regular joystick navigation is completed locally by the device, and Mac only responds to host scroll requests on the detail page. The tasks and voice state shown on the Screen are delivered separately via snapshots. [Bridge and receiver](../overview.md#hardware-bridge) · [Snapshot delivery and confirmation](SV-cdc-display-downlink.md#snapshot-downlink-and-acknowledgement)

## P4 Semantic Action Reporting Interface

The device sends `0x1d` user action, and Mac replies with `0x28` operation result. One frame carries the action, a non-zero operation number, the task and the snapshot number seen; return reuses the operation number of the open it undoes. A user action is sent only once with no ACK, and Mac de-duplicates by current connection, action and operation number. For bytes see `Sources/SlashVibeDeviceProtocols/USBHDLC/`; for handling on the transport side, see [User actions and results](SV-cdc-display-downlink.md#user-actions-and-results).

- **Binding validation.** Ordinary interaction hits the most recently applied unique binding by task ID; the displayed snapshot number is used for diagnostics, and the tutorial sets its own generation lower bound. Before execution, the current question, waiting ID, option ID and write-back capability are rechecked.
- **Open or return.** On open, the current unique jump target is resolved from the applied binding and the original window is recorded; result 0 is returned if it could not be accepted or the jump failed, and 1 if the takeover succeeded. Return undoes, by task and operation number, only the takeover matching it, and needs no result; if the jump is still in progress, the return request is recorded first. A return event from an old session cannot close another handoff.
- **Question actions.** Submitting an answer (action 1) and going back to the previous question (action 4) run through the question workflow owned by `ScreenQuestionWorkflow`: the action is executed only when it matches the currently published question binding (waiting ID, option ID), and otherwise failure is returned to the device. Opening the Mac input box for a specific question returns failure when no matching question is published. The final text of an Other dictation round is returned to the device with `0x29`; a round that is no longer available reports result 2 and the device keeps the question. [Session handoff and return](../../../../Sources/SlashVibeApplication/Display/HostSessionHandoffCoordinator.swift)

## Tutorial and Diagnostics

The tutorial consumes input first. Whether input return is available depends on whether the device declares `supportsInputReturn`; an available channel does not mean practice is possible: permissions, connection and committing the practice dashboard on the device remain tutorial gates. Browsing practice uses joystick direction changes, host scroll requests and input diagnostics as evidence, and one 600 ms long hold or three deflections pass it, with the same gesture counted only once. The device does not report list focus, so practice infers the list position just left from the task that was entered into detail. [Tutorial coordinator](../../../../Sources/SlashVibeApplication/Onboarding/DeviceTutorialCoordinator.swift)

Input diagnostics are read through `SVDBG:UI INPUT` on address 4, and the content is the input count and direction the device has admitted.

## Related

- Related: [[modules/Device/overview#Hardware bridge]]
- Related: [[modules/VoiceInput/speech-runtime]]
