import SwiftUI

/// "Connection help" when the device is not connected: connection steps and a troubleshooting checklist, not permanently placed on the device page.
struct DeviceConnectionHelpDialog: View {
    let onClose: () -> Void

    var body: some View {
        SVDialog(title: AppCopy.deviceHelpGroup, onClose: onClose) {
            VStack(alignment: .leading, spacing: Theme.Spacing.lg) {
                list([AppCopy.deviceHelpStep1, AppCopy.deviceHelpStep2, AppCopy.deviceHelpStep3], numbered: true)
                Text(AppCopy.deviceTroubleGroup).font(Typography.control(.medium))
                    .foregroundStyle(Theme.Colors.textPrimary)
                list([AppCopy.deviceTrouble1, AppCopy.deviceTrouble2, AppCopy.deviceTrouble3], numbered: false)
            }
        } footer: {
            SVOverlayButton(title: L10n.Common.actionClose, action: onClose)
        }
    }

    private func list(_ lines: [String], numbered: Bool) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
            ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.sm) {
                    Text(numbered ? "\(index + 1)." : "•").monospacedDigit() // l10n-exempt: list index
                        .foregroundStyle(Theme.Colors.textMuted)
                    Text(line).foregroundStyle(Theme.Colors.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .font(Typography.body())
    }
}
