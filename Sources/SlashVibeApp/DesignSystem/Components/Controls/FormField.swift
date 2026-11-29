import SlashVibeDeviceProtocols
import SwiftUI

struct FormField<Field: Hashable>: View {

    @Environment(\.locale) private var interfaceLocale
    let label: String
    @Binding var text: String
    var isSecure: Bool = false
    var field: Field
    var revealedField: Field? = nil
    var focus: FocusState<Field?>.Binding
    var night = false
    var axis: Axis = .horizontal
    var lineLimit: ClosedRange<Int> = 1...1
    var onSubmit: (() -> Void)? = nil

    @State private var isRevealed = false

    var body: some View {
        let _ = interfaceLocale
        // Night version (design spec login page `.lg-lab / .lg-in`): label in gray 12, 6 spacing to the input; input with card background, 1px stroke, corner radius 8, height 40.
        VStack(alignment: .leading, spacing: night ? nightScaled(6) : 6) {
            Text(label)
                .font(night ? Typography.caption() : Typography.caption())
                .foregroundStyle(night ? Theme.Colors.textMuted : Theme.Colors.textSecondary)
                // Chinese fonts have a taller line height; use a fixed line height so switching language does not shift the input below.
                .frame(height: night ? 16 : nil, alignment: .leading)

            HStack(spacing: Theme.Spacing.sm) {
                Group {
                    if isSecure {
                        passwordTextField
                    } else {
                        TextField(label, text: $text, axis: axis)
                            .lineLimit(lineLimit)
                            .focused(focus, equals: field)
                            .onSubmit { onSubmit?() }
                    }
                }
                .textFieldStyle(.plain)
                .font(night ? Typography.body() : Typography.control())
                .foregroundStyle(Theme.Colors.ink)
                .autocorrectionDisabled()

                if isSecure {
                    SVIconButton(systemImage: isRevealed ? "eye.slash" : "eye", label: isRevealed
                            ? L10n.Common.hidePassword
                            : L10n.Common.showPassword
                    ) {
                        togglePasswordVisibility()
                    }
                }
            }
            .padding(.leading, night ? nightScaled(12) : 10)
            .padding(.trailing, night ? nightScaled(12) : (isSecure ? 4 : 10))
            .padding(.vertical, night ? 0 : 8)
            .frame(height: night ? nightScaled(40) : nil)
            .modifier(FormFieldChrome(night: night))
        }
    }

    /// Plain/secure text uses conditional rendering rather than an opacity overlay: the hidden one does not join the Tab focus ring,
    /// and whichever way (click / Tab / programmatic focus) focus arrives, it lands on the visible field and the caret is always visible.
    /// On toggle, the toggle explicitly resets focus; the hidden side is removed and does not lose the caret.
    private var passwordTextField: some View {
        ZStack(alignment: .leading) {
            if isRevealed {
                TextField(label, text: $text)
                    .textContentType(.password)
                    .focused(focus, equals: revealedField)
                    .onSubmit { onSubmit?() }
            } else {
                SecureField(label, text: $text)
                    .textContentType(.password)
                    .focused(focus, equals: field)
                    .onSubmit { onSubmit?() }
            }
        }
    }

    private func togglePasswordVisibility() {
        isRevealed.toggle()
        focus.wrappedValue = isRevealed ? revealedField : field
    }
}

private struct FormFieldChrome: ViewModifier {
    let night: Bool
    func body(content: Content) -> some View {
        if night {
            content
                .background(Theme.Colors.cardFill, in: RoundedRectangle(cornerRadius: Theme.Radius.control))
                .overlay(RoundedRectangle(cornerRadius: Theme.Radius.control).stroke(Theme.Colors.nightBorder, lineWidth: 1))
        } else {
            content.appBordered(cornerRadius: Theme.Radius.control, fill: Theme.Colors.window, showsBorder: true)
        }
    }
}
