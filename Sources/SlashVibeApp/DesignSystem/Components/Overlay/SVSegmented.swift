import SwiftUI

/// Small segmented switch (Dark / Light in the avatar menu).
struct SVSegmented<Value: Hashable>: View {
    let options: [(value: Value, title: String)]
    @Binding var selection: Value

    var body: some View {
        HStack(spacing: nightScaled(0)) {
            ForEach(options, id: \.value) { option in
                Button { selection = option.value } label: {
                    Text(option.title)
                        .font(Typography.caption())
                        .foregroundStyle(selection == option.value ? Theme.Colors.textPrimary : Theme.Colors.textMuted)
                        .fixedSize()
                        .padding(.horizontal, Theme.Spacing.sm).padding(.vertical, Theme.Spacing.xxs)
                        .background(selection == option.value ? Theme.Colors.nightControl : .clear,
                                    in: RoundedRectangle(cornerRadius: Theme.Radius.control))
                }
                .buttonStyle(.svSurface(nightScaled(5)))
                .accessibilityAddTraits(selection == option.value ? .isSelected : [])
            }
        }
        .padding(Theme.Spacing.xxs)
        .background(Theme.Colors.mainBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.control))
    }
}
