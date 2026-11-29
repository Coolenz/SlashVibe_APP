import SlashVibeDeviceProtocols
import SwiftUI

/// Page-header button (default, `.pg-btn`) or dialog button (`inDialog`, `.ov-btn`): appearance and state are unified by `SVButton`.
/// `primary` is an emphasis button in the page header (night: green outline, day: solid fill) and a neon-green solid primary button in a dialog.
struct SVPageButton: View {
    let title: String
    var systemImage: String? = nil
    var primary = false
    var destructive = false
    var fillsWidth = false
    var disabled = false
    var inDialog = false
    let action: () -> Void
    @Environment(\.svButtonInDialog) private var environmentInDialog

    var body: some View {
        let inDialog = inDialog || environmentInDialog
        SVButton(title: title, size: inDialog ? .dialog : .page,
                 variant: destructive ? .danger : primary ? (inDialog ? .primary : .accent) : .secondary,
                 systemImage: systemImage, fillsWidth: fillsWidth, disabled: disabled, action: action)
    }
}
