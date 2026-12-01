---
doc_type: adr
status: accepted
project: slashvibe
tags:
  - voice-input
  - microphone
  - settings
---

# 0013 Which microphone a dictation captures from

A dictation can be started from the device's own keys or from the Mac, and there are two microphones to capture from: the device's and the Mac's. This decision fixes three policies for that choice, makes the choice a setting for every user under Settings › Voice, and replaces the input-source picker that only developer mode showed. The capture chain itself is unchanged ([audio-capture](../modules/VoiceInput/audio-capture.md)); the device's microphones and the plugin subscription to them are [ADR 0008](0008-source-switching-and-audio-session.md).

## Context

- Before this decision the setting was one value with four kinds of choice — automatic, the SlashVibe USB microphone, the macOS default, or one named input device — and two of them behaved the same: "automatic" and "SlashVibe USB microphone" both captured from the device whenever it was available and fell back to the Mac otherwise.
- The picker sat in the Device chapter and was shown only in developer mode. A fresh install stored "macOS default", and nothing selected "automatic" for the user, so the option designed for ordinary users was one they could not reach.
- Independently of the setting, a dictation started by the Screen's own key was already forced onto the device's microphone (`SwitchableAudioInputSource`): the default already followed the trigger without saying so.
- Where the key is pressed says which microphone the user is speaking into: a key on the device is pressed by someone holding the device, a shortcut on the Mac by someone at the Mac. Voice products with their own hardware route the same way (iOS hands the microphone to an accessory as soon as it is attached), and conferencing apps offer "same as system" as the default and an explicit device as the exception.

## Decision

1. **Three policies, one setting.** `DictationMicrophonePolicy` is stored under `audio.input.selectedDeviceUID` and shown under Settings › Voice › Input source to every user:

| Policy | Key on the device | Shortcut or button on the Mac | Device not connected |
|---|---|---|---|
| Automatic (default) | Device microphone | Mac microphone | Mac microphone |
| Device microphone first | Device microphone | Device microphone | Mac microphone |
| Mac microphone only | Mac microphone | Mac microphone | Mac microphone |

2. **A key on the device keeps the device microphone unless the user says otherwise.** Under automatic and device-first, a dictation started by the Screen's own key is forced onto the device's microphone, and a start failure is terminal: what is said into the device is not picked up by another microphone, so a fallback would record silence. Only Mac-only overrides it.
3. **Only the explicit choice falls back.** Under device-first, a Mac trigger whose device capture cannot start uses the Mac microphone instead and the user is told (the existing fallback notice). The device being absent is not a failure and raises no notice.
4. **The Mac microphone's device is a separate setting.** `audio.input.macDeviceUID` names the Mac input device the Mac microphone means; none is the macOS default. It is chosen under developer mode and applies to every policy that uses the Mac microphone.
5. **A stored value keeps behaving as it did.** The values of the old picker are read as the policy that behaved like them: "macOS default" and a missing value as automatic, "automatic" and "SlashVibe USB microphone" as device-first. A stored device identifier is moved to `audio.input.macDeviceUID` on first read ([`AppPreferenceKeys.AudioInput`](../../Sources/SlashVibeApp/Stores/AppPreferenceKeys.swift)).
6. **Device plugins are not part of this.** A plugin keeps choosing `deviceMic` or `systemMic` when it subscribes (ADR 0008 "One exclusive display/input/speaker surface; shared microphone subscription").

## Consequences

- Positive: the default behavior did not change — automatic is what a fresh install already did — and the UI now says so. A user whose device microphone is broken, or who dictates into a headset on the Mac while pressing the device key, can say so in one place.
- Positive: the two options that behaved the same are one. The Device chapter keeps only what is needed for troubleshooting: the Mac input device and the route diagnostics.
- Negative: under Mac-only, a key on the device records from the Mac; the hint under the setting says so.
- Negative: the stored key `audio.input.selectedDeviceUID` now holds a policy and keeps its old name, because a renamed key would read as missing on every installed Mac.
- Verified by: `DictationMicrophonePolicyTests` (the stored values and the policy table), `AudioInputSettingsStoreTests` (the move of a stored device identifier, a device that is unplugged), `SwitchableAudioInputSourceTests` (the forced route and its override).
