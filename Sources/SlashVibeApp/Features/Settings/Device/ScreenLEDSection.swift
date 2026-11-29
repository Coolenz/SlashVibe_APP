import SlashVibeApplication
import SwiftUI

struct ScreenLEDSection: View {
    @ObservedObject var coordinator: ScreenLEDCoordinator

    /// "Re-read" is for troubleshooting and is shown only in developer mode.
    var showsEngineering = true

    var body: some View {
        SVSettingsCard {
            SVSettingsRow(title: L10n.AppDevice.boardLEDTitle, hint: hintText, hintBelow: true, showsDivider: false) {
                if showsEngineering {
                    SVSmallButton(title: L10n.AppDevice.deviceSettingsReload, disabled: coordinator.snapshot.state == .working) {
                        coordinator.refresh()
                    }
                }
                SVSwitch(isOn: Binding(get: { coordinator.snapshot.enabled ?? false }, set: { coordinator.setEnabled($0) }),
                         label: L10n.AppDevice.boardLEDTitle, disabled: coordinator.snapshot.state != .available)
            }
        }
        .task { coordinator.appear() }
        .onDisappear { coordinator.disappear() }
    }

    /// When usable, write only the description; when not usable, write the reason (not connected, firmware unsupported, read failed), and do not write "on / off" — the switch itself already expresses that.
    private var hintText: String {
        switch coordinator.snapshot.state {
        case .available, .working: L10n.AppDevice.boardLEDHint
        default: statusText
        }
    }

    private var statusText: String {
        switch coordinator.snapshot.state {
        case .available: coordinator.snapshot.enabled == true ? L10n.AppDevice.boardLEDOn : L10n.AppDevice.boardLEDOff
        case .working: L10n.AppDevice.boardLEDWorking
        case .unknown: L10n.AppDevice.boardLEDUnknown
        case .disconnected: L10n.AppDevice.boardLEDDisconnected
        case .busy: L10n.AppDevice.boardLEDBusy
        case .unsupported: L10n.AppDevice.boardLEDUnsupported
        case .failed: L10n.AppDevice.boardLEDFailed
        }
    }
}
