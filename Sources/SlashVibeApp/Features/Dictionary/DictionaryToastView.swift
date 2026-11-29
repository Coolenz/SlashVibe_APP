import SlashVibeDomain
import SlashVibeDeviceProtocols
import SwiftUI

struct DictionaryToastView: View {
    let message: String
    let canUndo: Bool
    let undoTitle: String
    let onUndo: () -> Void

    var body: some View {
        HStack(spacing: Theme.Spacing.lg) {
            Text(message)
                .font(Typography.body())
                .foregroundStyle(Theme.Colors.inkPrimary)

            if canUndo {
                Button(action: onUndo) {
                    Text(undoTitle)
                        .font(Typography.control(.medium))
                        .fontWeight(.semibold)
                        .foregroundStyle(Theme.Colors.logoAccent)
                        .padding(.horizontal, Theme.Spacing.sm)
                        .frame(height: 30)
                        .background(
                            Theme.Colors.controlTint,
                            in: RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous)
                        )
                }
                .buttonStyle(.svSurface(6))
                .focusable(false)
            }
        }
        .padding(.leading, Theme.Spacing.md)
        .padding(.trailing, canUndo ? 9 : 14)
        .frame(minHeight: 42)
        .background(
            Theme.Colors.surfaceStrong,
            in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
        )
    }
}
