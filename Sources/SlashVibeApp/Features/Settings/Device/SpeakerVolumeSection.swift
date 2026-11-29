import SwiftUI

/// Speaker volume in the device chapter (always shown): when the host forwards plugin PCM it scales the sample amplitude by it, and the slider style
/// is the same set as the screen brightness row (plugin-link-v1 "Speaker channel › Host output").
struct SpeakerVolumeSection: View {

    @Environment(\.locale) private var interfaceLocale
    @AppStorage(AppPreferenceKeys.DeviceSpeaker.volume) private var volume = SpeakerVolume.defaultValue

    var body: some View {
        let _ = interfaceLocale
        VStack(alignment: .leading, spacing: Theme.Spacing.md) {
            SVSettingsGroupLabel(L10n.AppDevice.deviceSpeakerTitle)
            SVSettingsCard {
                Group {
                    SVSettingsRow(title: L10n.AppDevice.deviceSpeakerVolume,
                                  hint: L10n.AppDevice.deviceSpeakerVolumeHint,
                                  hintBelow: true, showsDivider: false) {
                        Text(volumePercent).foregroundStyle(Theme.Colors.textMuted).monospacedDigit()
                        Slider(value: $volume, in: 0...1)
                            .frame(width: nightScaled(160)).tint(Theme.Colors.accentFill)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var volumePercent: String {
        "\(Int((volume * 100).rounded()))%"
    }
}
