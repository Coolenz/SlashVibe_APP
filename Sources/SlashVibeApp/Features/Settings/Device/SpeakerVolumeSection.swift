import SwiftUI
import SlashVibeApplication
import SlashVibeDeviceProtocols

/// Speaker volume in the device chapter (always shown): when the host forwards plugin PCM it scales the sample amplitude by it, and the slider style
/// is the same set as the screen brightness row (plugin-link-v1 "Speaker channel › Host output").
struct SpeakerVolumeSection: View {

    @Environment(\.locale) private var interfaceLocale
    @AppStorage(AppPreferenceKeys.DeviceSpeaker.volume) private var hostVolume = SpeakerVolume.defaultValue
    @StateObject private var model: ScreenSettingsModel
    @ObservedObject var device: DisplayCoordinator
    @State private var isEditing = false
    @State private var dragPosition: Double?

    init(screenSettingsCoordinator: ScreenSettingsCoordinator, device: DisplayCoordinator) {
        _model = StateObject(wrappedValue: ScreenSettingsModel(coordinator: screenSettingsCoordinator))
        self.device = device
    }

    var body: some View {
        let _ = interfaceLocale
        VStack(alignment: .leading, spacing: Theme.Spacing.md) {
            SVSettingsGroupLabel(L10n.AppDevice.deviceSpeakerTitle)
            SVSettingsCard {
                Group {
                    SVSettingsRow(title: L10n.AppDevice.deviceSpeakerVolume,
                                  hint: volumeHint, hintBelow: true, showsDivider: false) {
                        Text(volumePercent).foregroundStyle(Theme.Colors.textMuted).monospacedDigit()
                        Slider(value: Binding(
                            get: { dragPosition ?? position ?? 0 },
                            set: { value in
                                if isEditing { dragPosition = value }
                                if usesHostVolume {
                                    hostVolume = value
                                } else {
                                    model.setSpeakerVolume(UInt16((value * maximum).rounded()))
                                }
                            }
                        ), in: 0...1) { editing in
                            isEditing = editing
                            if !editing {
                                model.flushSpeakerVolume()
                                dragPosition = nil
                            }
                        }
                        .frame(width: nightScaled(160)).tint(Theme.Colors.accentFill)
                        .disabled(position == nil)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .onChange(of: model.snapshot.speakerVolumeBindingGeneration) { _ in dragPosition = nil }
        .onChange(of: usesHostVolume) { _ in dragPosition = nil }
        .task { await model.start() }
    }

    private var usesHostVolume: Bool {
        device.connectionState.isLoopback || model.snapshot.speakerVolume == .legacy
    }

    private var maximum: Double { Double(EmbeddedScreenSpeakerVolume.maximumBasisPoints) }

    private var position: Double? {
        if usesHostVolume { return hostVolume.isFinite ? min(max(hostVolume, 0), 1) : SpeakerVolume.defaultValue }
        switch model.snapshot.speakerVolume {
        case .ready(let basisPoints), .saving(let basisPoints):
            return Double(basisPoints) / maximum
        case .unsaved(let basisPoints):
            return basisPoints.map { Double($0) / maximum }
        case .unknown, .legacy, .unavailable:
            return nil
        }
    }

    private var volumePercent: String {
        guard let value = position else { return L10n.AppDevice.deviceAudioUnavailable }
        let digits = usesHostVolume ? 0...0 : 0...2
        return (dragPosition ?? value).formatted(.percent.precision(.fractionLength(digits)).locale(interfaceLocale))
    }

    private var volumeHint: String {
        if usesHostVolume { return L10n.AppDevice.deviceSpeakerVolumeHint }
        let effect = L10n.AppDevice.deviceSpeakerMasterVolumeHint
        switch model.snapshot.speakerVolume {
        case .saving:
            return effect + " " + L10n.AppDevice.deviceSettingsStatusSaving
        case .unsaved:
            return effect + " " + L10n.AppDevice.deviceSpeakerVolumeUnsaved
        default:
            return effect
        }
    }
}
