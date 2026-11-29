import SwiftUI

/// Confirmation dialog: one line of description + Cancel / Confirm (destructive actions in red).
struct SVConfirmDialog: View {
    let title: String
    let message: String
    let confirm: String
    var destructive = false
    let onCancel: () -> Void
    let onConfirm: () -> Void

    var body: some View {
        SVDialog(title: title, onClose: onCancel) {
            Text(message).font(Typography.body()).foregroundStyle(Theme.Colors.textMuted)
                .fixedSize(horizontal: false, vertical: true)
        } footer: {
            SVOverlayButton(title: CreatorCopy.cancel, action: onCancel)
            SVOverlayButton(title: confirm, kind: destructive ? .danger : .primary, action: onConfirm)
        }
    }
}
