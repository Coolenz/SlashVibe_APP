import AppKit
import SlashVibeApplication
import SlashVibeDeviceProtocols
import SlashVibeDomain
import SlashVibeInfrastructure
import SwiftUI

/// Software update dialog host: shared by the Settings page and the shell badge (`SVDialog`, drawn at the window layer, can pop up detached from the Settings page's original position).
struct SoftwareUpdatePageView: View {

    @Environment(\.locale) private var interfaceLocale
    @StateObject private var model: SoftwareUpdateModel
    let relaunch: () -> Void
    let onBack: () -> Void
    init(coordinator: SoftwareUpdateCoordinator,
         relaunch: @escaping () -> Void,
         onBack: @escaping () -> Void) {
        _model = StateObject(wrappedValue: SoftwareUpdateModel(coordinator: coordinator))
        self.relaunch = relaunch
        self.onBack = onBack
    }
    var body: some View {
        Group {
            let _ = interfaceLocale
            SoftwareUpdatePageContent(model: model, relaunch: relaunch, onBack: onBack)
        }.debugUIHotReloadable()
    }
}
