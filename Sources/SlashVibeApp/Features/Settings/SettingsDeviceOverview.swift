import AppKit
import SlashVibeApplication
import SlashVibeDeviceProtocols
import SlashVibeDomain
import SlashVibeInfrastructure
import SwiftUI

struct SettingsDeviceOverview: View {

    @Environment(\.locale) private var interfaceLocale
    @ObservedObject var device: DisplayCoordinator
    @ObservedObject var updateBadge: UpdateBadgeStore
    @AppStorage(AppPreferenceKeys.Developer.mode, store: AppPreferenceStore.current) private var developerMode = false
    let power: TXPowerCoordinator
    let isFirmwarePresented: Bool
    let onFirmware: () -> Void
    let onRepair: () -> Void
    let onConnectionHelp: () -> Void
    @State private var readout = DeviceFirmwareReadout()
    var body: some View {
        Group {
            let _ = interfaceLocale
            // Ordinary users need only three things: whether it is connected, which firmware version, whether there is an update.
            // Device identifier, controller battery (the home page's top right already has it), and last received time are for troubleshooting and are shown only in developer mode.
            VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                SVSettingsGroupLabel(CreatorCopy.overview)
                SVSettingsCard {
                    Group {
                        SVSettingsRow(title: CreatorCopy.connection) {
                            Text(readout.isConnected ? CreatorCopy.connected : CreatorCopy.disconnected)
                                .foregroundStyle(Theme.Colors.textMuted).lineLimit(1)
                            if !readout.isConnected { SVSmallButton(title: AppCopy.connectionHelp, kind: .accent, action: onConnectionHelp) }
                        }
                        row(CreatorCopy.runningVersion, value: Self.shownVersion(readout.info?.firmwareVersion))
                        SVSettingsRow(title: CreatorCopy.firmwareOnlineStatus, hint: CreatorCopy.firmwareOneClickHint,
                                      hintBelow: true, showsDivider: developerMode || readout.isConnected) {
                            // When no device is connected the running version cannot be read and "whether there is an update" cannot be judged: show that connection is needed first and offer no update entry.
                            if readout.isConnected {
                                Text(firmwareStatusText).foregroundStyle(Theme.Colors.textMuted).lineLimit(1)
                                SVSmallButton(title: firmwareHasUpdate ? AppCopy.update : CreatorCopy.firmwareCheck, action: onFirmware)
                            } else {
                                Text(AppCopy.firmwareNeedsDevice).foregroundStyle(Theme.Colors.textMuted).lineLimit(1)
                            }
                        }
                        if readout.isConnected {
                            SVSettingsRow(title: AppCopy.repairTitle, showsDivider: developerMode) {
                                SVSmallButton(title: AppCopy.repairButton, action: onRepair)
                            }
                        }
                        if developerMode {
                            row(CreatorCopy.identifier, value: readout.info?.deviceID ?? CreatorCopy.notRetrieved)
                            SVSettingsRow(title: L10n.AppDevice.txPowerTitle) { TXPowerIndicator(coordinator: power) }
                            row(CreatorCopy.firmwareLastReceived,
                                value: readout.receivedAt?.formatted(date: .abbreviated, time: .shortened) ?? CreatorCopy.notRetrieved, last: true)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .onAppear { readout.receive(device.connectionState, isFirmwarePresented: isFirmwarePresented) }
        .task { await power.load() }
        .onChange(of: device.connectionState) { value in
            readout.receive(value, isFirmwarePresented: isFirmwarePresented)
        }
        .onChange(of: isFirmwarePresented) { presented in
            readout.receive(device.connectionState, isFirmwarePresented: presented)
        }
        .debugUIHotReloadable()
    }
    /// When the device reports no version it gives an empty string or `unknown`: both are shown as "Not available", and the placeholder word is not treated as a version number.
    private static func shownVersion(_ raw: String?) -> String {
        guard let raw, !raw.isEmpty, raw.lowercased() != "unknown" else { return CreatorCopy.notRetrieved }
        return raw
    }

    private var firmwareHasUpdate: Bool {
        switch updateBadge.firmwarePlanStatus {
        case .update, .staging, .staged: true
        default: false
        }
    }

    private var firmwareStatusText: String {
        switch updateBadge.firmwarePlanStatus {
        case .update, .staging, .staged: CreatorCopy.firmwareDownloadAvailable
        case .upToDate: CreatorCopy.firmwareLatest
        case .requiresAppUpdate: CreatorCopy.firmwareRequiresAppUpdate
        case .failed: CreatorCopy.firmwareDownloadFailed
        default: CreatorCopy.firmwareNotCheckedStatus
        }
    }
    private func row(_ title: String, value: String, last: Bool = false) -> some View {
        SVSettingsRow(title: title, showsDivider: !last) {
            Text(value).foregroundStyle(Theme.Colors.textMuted).textSelection(.enabled).lineLimit(1)
        }
    }
}
