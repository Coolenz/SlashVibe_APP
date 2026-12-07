import AppKit
import SlashVibeApplication
import SlashVibeDeviceProtocols
import SlashVibeDomain
import SlashVibeInfrastructure
import SwiftUI

/// Firmware update dialog host: shared by the Settings page and the shell badge (`SVDialog`, drawn at the window layer, can pop up detached from the Settings page's original position).
struct FirmwarePageView: View {

    @Environment(\.locale) private var interfaceLocale
    @StateObject private var model: ScreenFirmwareUpdateModel
    let onBack: () -> Void
    let onUpdateApp: () -> Void
    let device: DisplayCoordinator
    init(coordinator: DeviceFirmwareWorkflowCoordinator,
         remoteFlow: DeviceFirmwareRemoteUpdateFlow,
         device: DisplayCoordinator,
         isServiceActive: @escaping () -> Bool,
         onBack: @escaping () -> Void,
         onUpdateApp: @escaping () -> Void) {
        _model = StateObject(wrappedValue: ScreenFirmwareUpdateModel(
            coordinator: coordinator, remoteFlow: remoteFlow, isServiceActive: isServiceActive))
        self.onBack = onBack
        self.onUpdateApp = onUpdateApp
        self.device = device
    }
    var body: some View {
        Group {
            let _ = interfaceLocale
            FirmwarePageContent(model: model, device: device, onBack: onBack, onUpdateApp: onUpdateApp)
        }.debugUIHotReloadable()
    }
}
