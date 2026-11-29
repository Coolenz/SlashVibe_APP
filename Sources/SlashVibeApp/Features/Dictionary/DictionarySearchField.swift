import SlashVibeDomain
import SlashVibeDeviceProtocols
import SwiftUI

struct DictionarySearchField: View {
    @Binding var text: String
    let placeholder: String
    let clearAccessibilityLabel: String

    @FocusState private var isFocused: Bool
    @State private var isHovered = false
    @State private var isClearHovered = false

    var body: some View {
        // The design mock's search field has no magnifier icon, only placeholder text.
        HStack(spacing: Theme.Spacing.sm) {
            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .font(Typography.body())
                .foregroundStyle(Theme.Colors.inkPrimary)
                .focused($isFocused)
                .autocorrectionDisabled()

            if !text.isEmpty {
                Button {
                    text = ""
                    isFocused = true
                } label: {
                    Image(systemName: "xmark")
                        .font(Typography.symbol(.micro, .semibold))
                        .foregroundStyle(isClearHovered ? Theme.Colors.inkPrimary : Theme.Colors.inkMuted)
                        .frame(width: 30, height: 30)
                        .background(
                            isClearHovered ? Theme.Colors.controlTint : Color.clear,
                            in: RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous)
                        )
                }
                .buttonStyle(.svPress)
                .focusable(false)
                .accessibilityLabel(clearAccessibilityLabel).help(clearAccessibilityLabel)
                .onHover { isClearHovered = $0 }
            }
        }
        .padding(.leading, Theme.Spacing.md)
        .padding(.trailing, text.isEmpty ? 12 : 5)
        .frame(height: nightScaled(RecordsPageView.filterHeight))
        .background(Theme.Colors.nightControl)
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous)
                .stroke(borderColor, lineWidth: 1)
        }
        .onHover { isHovered = $0 }
    }

    private var borderColor: Color {
        if isFocused {
            return Theme.Colors.logoAccent.opacity(0.68)
        }
        return Theme.Colors.inkPrimary.opacity(isHovered ? 0.20 : 0.12)
    }
}
