import SwiftUI
import SlashVibeApplication

/// Screen brightness in the device chapter (always shown): the slider has the same form as the speaker volume row. Brightness is a configuration the host sends
/// down to the device — dragging writes to the configuration and sends it down (any integer in the protocol quantization of 20–100), without waiting for confirmation or showing
/// negotiation state; when the device is temporarily unreachable or in flight the coordinator records the desired value and delivers it automatically after recovery.
struct ScreenBrightnessSection: View {

    @Environment(\.locale) private var interfaceLocale
    @StateObject private var model: ScreenSettingsModel
    @AppStorage(AppPreferenceKeys.DeviceScreen.brightness, store: AppPreferenceStore.current) private var brightness = Int(AppPreferenceKeys.DeviceScreen.defaultBrightness)
    /// Continuous value while dragging: slider rendering follows it by hand, and the quantized integer is committed only when crossing an integer boundary,
    /// to avoid rounding write-back and read-back making the thumb bounce between two integers.
    @State private var draggingBrightness: Double?

    init(screenSettingsCoordinator: ScreenSettingsCoordinator) {
        _model = StateObject(wrappedValue: ScreenSettingsModel(coordinator: screenSettingsCoordinator))
    }

    var body: some View {
        let _ = interfaceLocale
        VStack(alignment: .leading, spacing: Theme.Spacing.md) {
            SVSettingsGroupLabel(L10n.AppDevice.deviceScreenTitle)
            SVSettingsCard {
                Group {
                    SVSettingsRow(title: L10n.AppDevice.deviceBrightness, showsDivider: false) {
                        Text("\(brightness)%").foregroundStyle(Theme.Colors.textMuted).monospacedDigit()
                        Slider(value: Binding(
                            get: { draggingBrightness ?? Double(brightness) },
                            set: { newValue in
                                draggingBrightness = newValue
                                let percent = Int(newValue.rounded())
                                guard percent != brightness else { return }
                                brightness = percent
                                model.setBrightness(UInt8(percent))
                            }
                        ), in: 20...100) { editing in
                            if !editing { draggingBrightness = nil }
                        }
                        .frame(width: nightScaled(160)).tint(Theme.Colors.accentFill)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .task { await model.start() }
    }
}
