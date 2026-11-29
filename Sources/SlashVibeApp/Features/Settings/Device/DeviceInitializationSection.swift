import SlashVibeDomain
import SlashVibeDeviceProtocols
import SwiftUI

struct DeviceInitializationSection: View {
    @ObservedObject var model: DeviceInitializationModel
    @State private var confirming = false

    var body: some View {
        SectionLabel(title: L10n.AppDevice.initializationTitle, topSpacingAmount: 24, bottomSpacing: 16)
        ConfigCard {
            VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                Text(L10n.AppDevice.initializationCombined)
                    .font(Typography.body(.medium)).foregroundStyle(Theme.Colors.textPrimary)
                Text(L10n.AppDevice.initializationCalibrationHint)
                    .font(Typography.caption()).foregroundStyle(Theme.Colors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Text(L10n.AppDevice.initializationHallRange)
                        .font(Typography.body(.medium))
                    TextField("15", text: Binding(
                        get: { model.uiState.hallRangeInput },
                        set: { model.setHallRangeInput($0) }
                    ))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 90)
                    .disabled(model.uiState.isWorking)
                    .accessibilityLabel(L10n.AppDevice.initializationHallRange)
                    Text(verbatim: "mV")
                }
                Text(L10n.AppDevice.initializationHallRangeHint)
                    .font(Typography.caption()).foregroundStyle(Theme.Colors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                ReservedMessageLine(text: model.uiState.hallRangeError.map(DeviceInitializationModel.errorText),
                                    color: Theme.Colors.error, lines: 2)
                if let requested = model.uiState.snapshot.requestedHallRange {
                    Text(L10n.AppDevice.initializationRequestedHallRange(requested.millivolts))
                        .font(Typography.caption()).foregroundStyle(Theme.Colors.textSecondary)
                }
                Text(model.uiState.statusText).font(Typography.body(.medium)).foregroundStyle(Theme.Colors.textPrimary)
                if let capabilities = model.uiState.snapshot.capabilities {
                    Text(verbatim: L10n.AppDevice.initializationControllerRevision(Self.version(capabilities.txRevision)))
                        .font(Typography.caption()).foregroundStyle(Theme.Colors.textSecondary)
                }
                if model.uiState.isWorking { ProgressView().controlSize(.small) }
                if let error = model.uiState.actionError ?? model.uiState.snapshot.failure,
                   !(error == .timeout && model.uiState.snapshot.phase == .timedOut) {
                    Text(DeviceInitializationModel.errorText(error))
                        .font(Typography.caption()).foregroundStyle(Theme.Colors.error)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.vertical, SettingsChrome.rowVerticalPadding)
            SettingsDivider()
            HStack(spacing: Theme.Spacing.md) {
                SVPageButton(title: L10n.AppDevice.initializationCheck) { model.perform(checkOnly: true) }
                    .disabled(!model.uiState.isHydrated || model.uiState.isWorking)
                SVPageButton(title: L10n.AppDevice.initializationStart, systemImage: "wrench.and.screwdriver", primary: true, disabled: !model.uiState.canStart) {
                    confirming = true
                }
            }
            .padding(.vertical, SettingsChrome.rowVerticalPadding)
        }
        .task { await model.observe() }
        .overlay {
            if confirming {
                SVConfirmDialog(title: L10n.AppDevice.initializationCombined,
                                message: model.uiState.hallRange.map {
                                    L10n.AppDevice.initializationCalibrationHint + "\n" +
                                        L10n.AppDevice.initializationRequestedHallRange($0.millivolts)
                                } ?? "",
                                confirm: L10n.AppDevice.initializationStart,
                                onCancel: { confirming = false },
                                onConfirm: {
                                    confirming = false
                                    model.perform(checkOnly: false)
                                })
            }
        }
    }


    private static func version(_ revision: UInt32) -> String {
        [24, 16, 8, 0].map { String((revision >> $0) & 0xFF) }.joined(separator: ".")
    }
}

extension DeviceInitializationUIState {
    var statusText: String {
        switch snapshot.phase {
        case .idle:
            if let capabilities = snapshot.capabilities {
                capabilities.supportsCombinedInitialization ? L10n.AppDevice.initializationReady : L10n.AppDevice.initializationUnsupportedFirmware
            } else {
                L10n.AppDevice.initializationUnchecked
            }
        case .checking, .preparing: L10n.AppDevice.initializationPreparing
        case .running: L10n.AppDevice.initializationRunning
        case .succeeded: L10n.AppDevice.initializationSucceeded
        case .failed: L10n.AppDevice.initializationFailed
        case .timedOut: L10n.AppDevice.initializationTimeout
        case .outcomeUnknown: L10n.AppDevice.initializationUnknown
        }
    }
}
