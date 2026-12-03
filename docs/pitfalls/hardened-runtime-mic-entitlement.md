# Hardened runtime missing audio-input entitlement silently denies microphone

## Symptom

- With hardened runtime enabled, the microphone permission prompt never appears and `AVCaptureDevice.requestAccess(for: .audio)` immediately returns `granted = false`.
- Accessibility and Screen Recording work normally; only microphone capture (and device speaker output, which shares the same audio-device permission) fails.
- `tccutil reset Microphone`, `killall tccd`, and rebooting all have no effect; `TCC.db` contains no microphone entry at all.

## Root cause

When hardened runtime (`flags=0x10000(runtime)`) is enabled, macOS enforces an **entitlement gate** ahead of TCC for microphone and camera access. Without `com.apple.security.device.audio-input` in the signature, `tccd` rejects the request before presenting a prompt or writing a TCC record, which is why resetting TCC does nothing.

This gate applies regardless of signing identity (Apple Development, Developer ID, and local certificates alike). Accessibility and Screen Recording are not entitlement-gated, so the failure appears as "only microphone broke" and is easily misdiagnosed as a TCC inheritance problem after a signing change.

## Clues

```bash
codesign -dv dist/SlashVibe.app 2>&1 | grep flags        # 0x10000(runtime) = hardened runtime active
codesign -d --entitlements :- --xml dist/SlashVibe.app    # missing com.apple.security.device.audio-input confirms the cause
```

When no prompt appears and `TCC.db` has no microphone entry, inspect the signed entitlements before investigating TCC.

## Rules

- Keep `com.apple.security.device.audio-input` in every entitlements file passed to the main app's `CODE_SIGN_ENTITLEMENTS` (`Config/SlashVibe.entitlements`, `Config/SlashVibe.debug.entitlements`, `Config/SlashVibe.local.entitlements`, and any future build-override file). This entitlement works with Developer ID distribution and needs no provisioning profile.
- Add the corresponding entitlement whenever introducing another hardened-runtime-gated capability (such as `com.apple.security.device.camera`).
- Test targets do not enable hardened runtime, so unit tests and ad-hoc test builds will not catch a missing entitlement; verify the signed `.app` bundle after editing any entitlements file.

## Related

- Related: [[pitfalls/local-signing-and-permissions]]
- Related: [[modules/App/permissions]]
- Implemented by: `Config/SlashVibe.entitlements`
- Implemented by: `Config/SlashVibe.debug.entitlements`
- Implemented by: `Config/SlashVibe.local.entitlements`
