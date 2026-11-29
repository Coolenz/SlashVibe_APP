import SwiftUI

/// "Re-pair controller" for ordinary users: goes through the same pair-and-calibrate flow as in developer mode, with the Hall range at default values and engineering parameters not exposed.
struct DeviceRepairDialog: View {
    @StateObject private var model: DeviceInitializationModel
    let onClose: () -> Void

    init(coordinator: any DeviceInitializationCoordination, onClose: @escaping () -> Void) {
        _model = StateObject(wrappedValue: DeviceInitializationModel(coordinator: coordinator))
        self.onClose = onClose
    }

    var body: some View {
        SVDialog(title: AppCopy.repairTitle, subtitle: L10n.AppDevice.initializationCalibrationHint,
                 dismissOnScrim: !model.uiState.isWorking, onClose: onClose) {
            VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
                HStack(spacing: Theme.Spacing.sm) {
                    if model.uiState.isWorking { ProgressView().controlSize(.small) }
                    Text(model.uiState.statusText).font(Typography.body()).foregroundStyle(Theme.Colors.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ReservedMessageLine(text: errorText, lines: 2)
            }
        } footer: {
            SVOverlayButton(title: L10n.AppDevice.initializationCheck) { model.perform(checkOnly: true) }
                .disabled(!model.uiState.isHydrated || model.uiState.isWorking)
            SVOverlayButton(title: L10n.AppDevice.initializationStart, kind: .primary, disabled: !model.uiState.canStart) {
                model.perform(checkOnly: false)
            }
        }
        .task { await model.observe() }
    }

    private var errorText: String? {
        guard let error = model.uiState.actionError ?? model.uiState.snapshot.failure,
              !(error == .timeout && model.uiState.snapshot.phase == .timedOut) else { return nil }
        return DeviceInitializationModel.errorText(error)
    }
}
