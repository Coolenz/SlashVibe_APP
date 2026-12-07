import SwiftUI
import SlashVibeApplication
import SlashVibeDeviceProtocols

/// Speaker volume in the device chapter (always shown): when the host forwards plugin PCM it scales the sample amplitude by it, and the slider style
/// is the same set as the screen brightness row (plugin-link-v1 "Speaker channel › Host output").
struct SpeakerVolumeSection: View {
    private static let maximumPercentage = 100.0
    private static let basisPointsPerPercent =
        Double(EmbeddedScreenSpeakerVolume.maximumBasisPoints) / maximumPercentage

    @Environment(\.locale) private var interfaceLocale
    @AppStorage(AppPreferenceKeys.DeviceSpeaker.volume) private var hostVolume = SpeakerVolume.defaultValue
    @StateObject private var model: ScreenSettingsModel
    @ObservedObject var device: DisplayCoordinator
    @State private var isEditing = false
    @State private var dragPercentage: Double?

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
                            get: { dragPercentage ?? percentage ?? 0 },
                            set: { value in
                                let wholePercentage = value.rounded()
                                guard wholePercentage != (dragPercentage ?? percentage) else { return }
                                if isEditing { dragPercentage = wholePercentage }
                                if usesHostVolume {
                                    hostVolume = wholePercentage / Self.maximumPercentage
                                } else {
                                    model.setSpeakerVolume(UInt16((wholePercentage * Self.basisPointsPerPercent).rounded()))
                                }
                            }
                        ), in: 0...Self.maximumPercentage) { editing in
                            isEditing = editing
                            if !editing {
                                model.flushSpeakerVolume()
                                dragPercentage = nil
                            }
                        }
                        .frame(width: nightScaled(160)).tint(Theme.Colors.accentFill)
                        .disabled(percentage == nil)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .onChange(of: model.snapshot.speakerVolumeBindingGeneration) { _ in dragPercentage = nil }
        .onChange(of: usesHostVolume) { _ in dragPercentage = nil }
        .task { await model.start() }
    }

    private var usesHostVolume: Bool {
        device.connectionState.isLoopback || model.snapshot.speakerVolume == .legacy
    }

    private var percentage: Double? {
        if usesHostVolume {
            let position = hostVolume.isFinite ? min(max(hostVolume, 0), 1) : SpeakerVolume.defaultValue
            return (position * Self.maximumPercentage).rounded()
        }
        let basisPoints: UInt16? = switch model.snapshot.speakerVolume {
        case .ready(let value), .saving(let value): value
        case .unsaved(let value): value
        case .unknown, .legacy, .unavailable:
            nil
        }
        return basisPoints.map { (Double($0) / Self.basisPointsPerPercent).rounded() }
    }

    private var volumePercent: String {
        guard let value = percentage else { return L10n.AppDevice.deviceAudioUnavailable }
        let position = (dragPercentage ?? value) / Self.maximumPercentage
        return position.formatted(.percent.precision(.fractionLength(0)).locale(interfaceLocale))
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
