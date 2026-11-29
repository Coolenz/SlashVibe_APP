---
doc_type: architecture
status: accepted
project: slashvibe
module: SlashVibeApp
tags:
  - permissions
  - tcc
  - macos
---

# System Permissions List

The master table of macOS TCC permissions SlashVibe depends on. Authorization identity is bound to the team-signed designated requirement (certificate class + bundle id): rebuilding, building on another machine, and CI rebuilds do not trigger re-authorization; only changing the bundle id / certificate class / team does. For troubleshooting and reset commands see Team signing and macOS permissions.

## Current Implementation

| Permission | TCC category | Purpose | Key implementation | Behavior when not authorized |
|------|----------|------|----------|------------|
| Accessibility | Accessibility | Focused input field capture and text insertion, global PTT / knob / right Command key, window switching, AI scene determination (browser URL) | `AccessibilityPermissionManager` (`AXIsProcessTrusted` + prompt dedup); `AXIsProcessTrusted` fail-fast at the entry of each global key source | Text insertion and global keys are unavailable; guide the user to authorize |
| Microphone | Microphone | Capture path of the device (V6's UAC2 microphone) and the system microphone; output to the device speaker also depends on it — the microphone and speaker are the same audio device, and the system manages it under the microphone permission | `UACAudioInputSource` / `SystemMicCaptureSource` (both via CoreAudio/AVAudioEngine, which trigger the system dialog on first launch) | On denial a privacy error is returned directly; the device microphone and the system microphone are subject to the same permission |
| Input Monitoring | ListenEvent | Some global keyboard capture paths (CGEventTap) | `GlobalRightCommandPushToTalkSource`, `GlobalRotaryKeyTestSource`, `CGEventTapInstallRetry` | The corresponding global keys degrade to unavailable |
| Screen Recording | Screen Recording | Freeze the focused window screenshot → Vision OCR → upload `screenLines` (polish context + the AX-empty fallback line of `context.asr`) | `ScreenRecordingPermissionManager` (`CGPreflightScreenCaptureAccess` / `CGRequestScreenCaptureAccess`) + the Settings page "Screen text (OCR)" switch (`VoicePageModel.setUseOCRContext`) | Visual context is treated as off (`permissionDenied`), and the session proceeds as ordinary dictation |

Usage descriptions are in `Config/Info.plist`: `NSAccessibilityUsageDescription`, `NSMicrophoneUsageDescription`, `NSScreenCaptureUsageDescription`. The app does not enable App Sandbox and has no entitlements dependency.

## Screen Recording (integrated in v14)

- Strongly depends on the Settings page "Screen text (OCR)" switch (`useScreenOCRContext`, default off): turning the switch on requests system authorization; it is persisted as on only after authorization succeeds. When unauthorized or revoked, visual context is treated as off and does not silently degrade to another capture method. Capture looks only at this switch and is decoupled from the polish / scene-awareness chain — screenshots are taken even when the polish chain is off (besides polish, OCR lines also fall back to feed the second pass of `context.asr` recognition).
- The authorization adapter belongs to Infrastructure (OS types do not leave the Domain); for the capture implementation see `VisionHostScreenLineCaptureAdapter` (freeze a single window → single-frame screenshot → OCR).
- After Screen Recording authorization succeeds the app must be restarted before screenshots continue. `ApplicationShell` listens only for the first unauthorized→authorized change of Screen Recording, saves the onboarding checkpoint and waits for the old process to exit, then reopens the current bundle through LaunchServices; it does not go through development scripts and does not clear the permission just obtained. A cold start that is already authorized does not restart again.
- After Accessibility authorization succeeds the current process and onboarding window are kept: AX calls read the current trust state, and while the global event tap is not granted, installation is retried every 2 seconds. Permissions are rechecked on returning to the app, and Accessibility authorization does not cause a restart.
- On returning from System Settings it rechecks immediately; if the old process's CoreGraphics permission result has not yet refreshed, a read-only probe process of the same signed executable checks the new state (preflight only, no screenshot, no authorization dialog, no business startup), and it restarts automatically once granted. Probe errors are logged and must not be treated as authorization success.
- Quit first stops the business asynchronously, then calls native terminate and returns terminateNow; do not call terminate from a MainActor Task and then wait with terminateLater on another MainActor Task (the native nested event loop would prevent the cleanup task from running, so the old PID would never exit).
- The onboarding page's round trips to System Settings for Accessibility / Screen Recording stay at the normal window level and do not repeatedly switch normal/floating on app activation/deactivation; window order is left to macOS, avoiding jumping to the top before authorization and dropping back. The microphone system dialog also stays at the normal level. After a permission is explicitly requested, only when the system / user hands focus back to SlashVibe is makeKeyAndOrderFront performed once on an onboarding window that is still visible, not minimized, and not yet key; a window that already has focus is not reordered, the callback does not force activation or take back focus from other apps, and ordinary activation does not bring it to the top again. Permission polling publishes only actual changes and does not refresh the page repeatedly for identical check results.
- After revocation the switch is not written back (the user preference is kept): the capture adapter checks permission before every capture, and on failure it proceeds as no visual context with dictation as usual, with only a debug log; when the home page permission banner (`DashboardPageView.permissionBanner`) polls a revocation it offers a re-authorization entry, and after re-authorization `ApplicationShell` restarts automatically to take effect.
- Privacy boundary: the capture target is only the focused single window (a single frame of `SCContentFilter(desktopIndependentWindow:)`), the image stays in memory, is not written to disk, and is not uploaded; only OCR text lines leave the machine (for the exit list see the privacy boundary section of [scene-routing](../VoiceInput/scene-routing.md)).

## Related

- Related: [[modules/VoiceInput/scene-routing]]
- Implemented by: `Sources/SlashVibeInfrastructure/HostEnvironment/AccessibilityPermissionManager.swift`
- Implemented by: `Sources/SlashVibeInfrastructure/Voice/Audio/SystemMicCaptureSource.swift`
- Implemented by: `Sources/SlashVibeInfrastructure/HostEnvironment/ScreenRecordingPermissionManager.swift`
- Implemented by: `Sources/SlashVibeInfrastructure/Voice/SceneRouting/VisionHostScreenLineCaptureAdapter.swift`
- Implemented by: `Config/Info.plist`
