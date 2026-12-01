import SlashVibeDomain
import SwiftUI

/// Which microphone a dictation captures from (docs/adr/0013-dictation-microphone-policy.md): the three policies, and a hint
/// that says what the selected one does. The recognition service reads the same audio whichever microphone is chosen.
struct DictationMicrophoneRow: View {
    @ObservedObject var settings: AudioInputSettingsStore

    var body: some View {
        SVSettingsRow(title: L10n.AppDevice.deviceAudioSource, hint: Self.hint(settings.microphonePolicy), hintBelow: true) {
            SVSelect(values: DictationMicrophonePolicy.allCases.map { ($0, Self.title($0)) },
                     selection: Binding(get: { settings.microphonePolicy },
                                        set: { settings.setMicrophonePolicy($0) }))
        }
    }

    private static func title(_ policy: DictationMicrophonePolicy) -> String {
        switch policy {
        case .automatic: L10n.AppVoice.voiceMicrophoneAutomatic
        case .preferDevice: L10n.AppVoice.voiceMicrophonePreferDevice
        case .systemOnly: L10n.AppVoice.voiceMicrophoneSystemOnly
        }
    }

    private static func hint(_ policy: DictationMicrophonePolicy) -> String {
        switch policy {
        case .automatic: L10n.AppVoice.voiceMicrophoneAutomaticHint
        case .preferDevice: L10n.AppVoice.voiceMicrophonePreferDeviceHint
        case .systemOnly: L10n.AppVoice.voiceMicrophoneSystemOnlyHint
        }
    }
}
