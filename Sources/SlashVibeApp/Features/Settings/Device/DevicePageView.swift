import SwiftUI
import SlashVibeApplication

struct DevicePageView: View {

    @Environment(\.locale) private var interfaceLocale
    var showsPageHeader: Bool = true
    /// Controller power details, initialization (pairing and Hall range), Hall calibration, and the diagnostic items in each section are engineering features: shown only when developer mode is on.
    var showsEngineering = true
    @ObservedObject var audioInputSettings: AudioInputSettingsStore
    @ObservedObject var audioInputRoutingDiagnostics: AudioInputRoutingDiagnosticsStore
    @ObservedObject var screenSettings: ScreenSettingsModel
    @ObservedObject var initialization: DeviceInitializationModel
    @ObservedObject var wirelessHall: WirelessHallCalibrationModel
    let txPower: TXPowerCoordinator
    let boardLED: ScreenLEDCoordinator

    var body: some View {
        let _ = interfaceLocale
        VStack(alignment: .leading, spacing: 0) {
            if showsPageHeader {
                SVPageHeader(
                    title: L10n.AppDevice.deviceTitle,
                    metadata: L10n.AppDevice.deviceSubtitle
                )
            }

            AudioInputSettingsSection(
                settings: audioInputSettings,
                routingDiagnostics: audioInputRoutingDiagnostics,
                showsEngineering: showsEngineering
            )
            ScreenSettingsSection(model: screenSettings, showsEngineering: showsEngineering)
            ScreenLEDSection(coordinator: boardLED, showsEngineering: showsEngineering).padding(.top, Theme.Spacing.md)
            if showsEngineering {
                TXPowerSection(coordinator: txPower)
                DeviceInitializationSection(model: initialization)
                WirelessHallCalibrationSection(model: wirelessHall)
            }
        }
    }

}
