import SwiftUI
import SlashVibeDeviceProtocols
import SlashVibeInfrastructure
import SlashVibeDomain

struct AudioInputSettingsSection: View {

    @Environment(\.locale) private var interfaceLocale
    @ObservedObject var settings: AudioInputSettingsStore
    @ObservedObject var routingDiagnostics: AudioInputRoutingDiagnosticsStore

    /// Route diagnostics (current route, UAC) and manual refresh are for troubleshooting and are shown only in developer mode.
    var showsEngineering = true

    var body: some View {
        let _ = interfaceLocale
        SVSettingsGroupLabel(AppCopy.deviceMicrophone).padding(.top, Theme.Spacing.md)
        SVSettingsCard {
            SVSettingsRow(title: L10n.AppDevice.deviceAudioSource, showsDivider: showsEngineering) {
                SVSelect(values: sourceOptions, selection: selectionBinding)
            }
            if showsEngineering {
                SVSettingsRow(title: L10n.AppDevice.deviceAudioCurrentRoute) {
                    Text(currentRouteText).foregroundStyle(routeStatusColor).lineLimit(1).textSelection(.enabled)
                }
                SVSettingsRow(title: L10n.AppDevice.deviceAudioUACStatus,
                              hint: routingDiagnostics.snapshot.fallbackReason.map { "\(L10n.AppDevice.deviceAudioFallback): \($0)" },
                              hintBelow: true, showsDivider: false) {
                    SVSettingsValue(settings.slashVibeUACDevice?.name ?? L10n.AppDevice.deviceAudioUnavailable)
                    SVSmallButton(title: L10n.AppDevice.deviceAudioRefresh) { settings.refreshAvailableDevices() }
                }
            }
        }
    }

    private var sourceOptions: [(String, String)] {
        [(AudioInputSettingsStore.automaticSelectionID, L10n.AppDevice.deviceAudioAutomatic),
         (AudioInputSettingsStore.slashVibeUACSelectionID, L10n.AppDevice.deviceAudioSlashVibeUAC),
         (AudioInputSettingsStore.systemDefaultSelectionID, L10n.AppDevice.deviceAudioSystemDefault)]
            + nonUACDevices.map { ($0.uid, $0.name) }
    }

    private var selectionBinding: Binding<String> {
        Binding(
            get: { settings.selectedSelectionID },
            set: { settings.selectedSelectionID = $0 }
        )
    }

    private var nonUACDevices: [SlashVibeUACAudioDeviceDescriptor] {
        settings.availableDevices.filter { !$0.isSlashVibeUAC }
    }

    private var currentRouteText: String {
        let snapshot = routingDiagnostics.snapshot
        switch snapshot.phase {
        case .idle:
            return L10n.AppDevice.deviceAudioIdle
        case .starting:
            return routeLabel(snapshot.route) + " · " + L10n.AppDevice.deviceAudioStarting
        case .active:
            var details = [routeLabel(snapshot.route)]
            if snapshot.sessionID > 0 {
                details.append("#\(snapshot.sessionID)")
            }
            if let sampleRate = snapshot.outputSampleRateHz {
                details.append("\(sampleRate / 1_000) kHz")
            }
            return details.joined(separator: " · ")
        case .failed:
            return routeLabel(snapshot.route) + " · " + L10n.AppDevice.deviceAudioFailed
        }
    }

    private var routeStatusColor: Color {
        switch routingDiagnostics.snapshot.phase {
        case .failed: Theme.Colors.error
        case .active: Theme.Colors.textPrimary
        case .idle, .starting: Theme.Colors.textMuted
        }
    }

    private func routeLabel(_ route: AudioInputRoute?) -> String {
        switch route {
        case .uac: L10n.AppDevice.deviceAudioRouteUAC
        case .system: L10n.AppDevice.deviceAudioRouteSystem
        case nil: L10n.AppDevice.deviceAudioIdle
        }
    }
}
