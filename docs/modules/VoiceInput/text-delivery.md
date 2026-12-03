# Text delivery

This page answers one question: how recognized text is written into the app the user is working in. Delivery is done by `FocusedTextTranscriptPublisher.publish`, and the contract is **one publish writes the target field at most once**. Where delivery is triggered and when a recording is discarded are in [capture-settlement](capture-settlement.md#settlement-rules). Returning text to the Screen's "Other" row is a different destination, described in [controller-input-interface](../Device/links/controller-input-interface.md).

## Publish order

1. **Trial speaking in the tutorial does not deliver for real.** `publish` returns `.pasted` at once: no clipboard write, no target activation, no Cmd+V. The text goes only to the tutorial's own preview.
2. **Suppress duplicate publishes.** Within 1 second of the last successful publish, publishing the same text to the same target process with a verified target input returns the previous result instead.
3. **Prepare the clipboard restore point.** When Accessibility is trusted and the setting does not keep the transcript in clipboard history, the current clipboard is snapshotted first.
4. **Write the clipboard.** Put the `org.nspasteboard.TransientType` marker first, then the text. No call that may yield, such as a settings read, may sit between the two steps: clipboard-history tools sample the instant changeCount changes and would catch a gap of "content present, marker absent". The marker keeps macOS 26 clipboard history from recording the text; the target app's paste reads the plain string and is unaffected. A failed write → `.clipboardWriteFailed`, and Cmd+V is not sent.
5. **Without Accessibility trust** → `.copiedToClipboard`. The text stays on the clipboard, and the outcome reports "copied" as it is.
6. **Focus.** When the target app is already frontmost, activation and window restore are skipped. Only when focus has drifted is the target app activated and waited for.
7. **Paste once.** First wait for the Command, Control and Option modifiers to be released, up to 3 seconds. When focus must be restored, activate the app and raise the recorded window first, with no element-level AXPress or forced focus, because Electron composers often lose the text field when poked that way. Then post Cmd+V once, on a single HID tap: posting to several taps makes some apps paste the same Cmd+V more than once.
8. **Outcome.** Cmd+V posted → `.pasted`; not posted → `.copiedToClipboard`.

## Landing confirmation and clipboard restore

A posted Cmd+V only means the event entered the system queue; it does not mean the target app has read the clipboard. So the old clipboard content is **restored only after the target app is confirmed to have pasted**, otherwise a slow app would read the old content and paste that instead.

The confirmation condition: the input's value read before the paste and the value read after are both read successfully, the value changed, and the new value contains the full transcript. It is checked every 40 ms for up to 800 ms. Any failed read counts as unconfirmed. A changed value that does not contain the transcript (a dashboard streaming refresh, a React re-render swapping nodes) does not count either.

The confirmation **decides only whether the clipboard is restored, not the delivery outcome**. Browser web inputs, Electron and terminals cannot expose an AX value, so confirmation necessarily fails for them, yet Cmd+V has been delivered and the outcome is still `.pasted`. With no AX probe, or when confirmation times out, the restore is skipped and the transcript stays on the clipboard. The restore write carries the transient marker too, so clipboard-history tools do not treat it as a new copy.

## Target capture

At recording start (`captureCurrentTarget`) the focus target is recorded, and delivery uses it to decide which app and window to activate. The recording overlay does not activate itself, so in the normal flow focus never leaves the target.

- A system-wide focused element that belongs to this app is ignored, and the previous external app is used instead: the app's own UI is not a delivery target.
- The accessibility tree of Electron and Chromium is lazily activated. When the focused element cannot be read, the target app is switched on with `AXEnhancedUserInterface=true`. The setting is kept, so later dictations in that app can read context at once.

## What the user sees

`TranscriptDeliveryOutcome` has three values.

| Outcome | Meaning | Overlay | Copy |
|---|---|---|---|
| `pasted` | Cmd+V was posted | Completion state | `voice.outcome.pasted` ("Pasted into the focused app"); when polish failed, `voice.outcome.pastedPolishFailed` ("Original inserted (unpolished)") |
| `copiedToClipboard` | The text is on the clipboard, nothing was pasted | Clipboard capsule for 3 seconds | `voice.outcome.copied` ("Copied to clipboard"); when polish failed, `voice.outcome.copiedPolishFailed` ("Copied original (unpolished)") |
| `clipboardWriteFailed` | The clipboard write failed | Failure notice | `voice.error.clipboardWriteFailed` ("Copy failed / Transcription complete"); the recording is kept and the session ends as a failure |

## Forbidden

Using AX to write the text into the input field (`SetAttributeValue` on `kAXValueAttribute`) as a second attempt, before or after Cmd+V: the same text would appear twice. AX is used only to restore focus, by setting the app's and the window's frontmost and main attributes, never the field's value.

## Related

- Related: [[modules/VoiceInput/capture-settlement]]
- Related: [[modules/VoiceInput/overview]]
- Related: [[modules/Device/links/controller-input-interface]]
- Implemented by: `Sources/SlashVibeInfrastructure/Voice/FocusedTextTranscriptPublisher.swift`; the overlay is in `Sources/SlashVibeApp/Overlays/Recording/`
- Tests: `Tests/SlashVibeLogicTests/App/Voice/FocusedTextTranscriptPublisherSingleWriteTests.swift`
