import SwiftUI
import SlashVibeApplication
import SlashVibeDomain

struct SettingsDeviceSection: View {
    @ObservedObject private var audioInputSettings: AudioInputSettingsStore
    @ObservedObject private var audioInputRoutingDiagnostics: AudioInputRoutingDiagnosticsStore
    @StateObject private var wirelessHall: WirelessHallCalibrationModel
    @StateObject private var initialization: DeviceInitializationModel
    @StateObject private var screenSettings: ScreenSettingsModel
    private let txPowerCoordinator: TXPowerCoordinator
    private let screenBoardLEDCoordinator: ScreenLEDCoordinator
    private let showsEngineering: Bool

    init(
        audioInputSettings: AudioInputSettingsStore,
        audioInputRoutingDiagnostics: AudioInputRoutingDiagnosticsStore,
        screenSettingsCoordinator: ScreenSettingsCoordinator,
        wirelessHallCoordinator: WirelessHallCalibrationCoordinator,
        initializationCoordinator: DeviceInitializationCoordinator,
        txPowerCoordinator: TXPowerCoordinator,
        screenBoardLEDCoordinator: ScreenLEDCoordinator,
        showsEngineering: Bool = true
    ) {
        self.showsEngineering = showsEngineering
        self.txPowerCoordinator = txPowerCoordinator
        self.screenBoardLEDCoordinator = screenBoardLEDCoordinator
        self.audioInputSettings = audioInputSettings
        _wirelessHall = StateObject(wrappedValue: WirelessHallCalibrationModel(coordinator: wirelessHallCoordinator))
        _initialization = StateObject(wrappedValue: DeviceInitializationModel(coordinator: initializationCoordinator))
        self.audioInputRoutingDiagnostics = audioInputRoutingDiagnostics
        _screenSettings = StateObject(wrappedValue: ScreenSettingsModel(
            coordinator: screenSettingsCoordinator
        ))
    }

    var body: some View {
        DevicePageView(
            showsPageHeader: false,
            showsEngineering: showsEngineering,
            audioInputSettings: audioInputSettings,
            audioInputRoutingDiagnostics: audioInputRoutingDiagnostics,
            screenSettings: screenSettings,
            initialization: initialization,
            wirelessHall: wirelessHall,
            txPower: txPowerCoordinator,
            boardLED: screenBoardLEDCoordinator
        )
        .task { await screenSettings.start() }
        .task {
            while !Task.isCancelled {
                audioInputSettings.refreshAvailableDevices()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }
}
