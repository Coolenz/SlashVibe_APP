import SwiftUI

struct StatusBarExtraContent: View {
    @ObservedObject var root: AppCompositionRoot
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        StatusBarRootView(
            power: root.appServices.txPowerCoordinator,
            navigate: { destination in
                dismiss()
                AppMenuNavigation.shared.open(destination)
            },
            quitAction: { root.applicationShell.quit() }
        )
    }
}
