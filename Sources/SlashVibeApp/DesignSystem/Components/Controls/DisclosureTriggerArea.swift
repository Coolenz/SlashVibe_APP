import SwiftUI

extension View {
    /// Click area for an expand / collapse trigger row: full row width (`fillsWidth`), at least `minHeight` tall; when not tall enough the click area extends above and below,
    /// with layout and appearance unchanged (the parent view must not clip within the extension). On hover the content moves toward the body color (same as `.svText`).
    /// Buttons within the row (copy, approve, jump, etc.) take click priority and are not swallowed by the whole row.
    func disclosureTriggerArea(minHeight: CGFloat = 32, fillsWidth: Bool = true,
                               action: @escaping () -> Void) -> some View {
        modifier(DisclosureTriggerArea(minHeight: minHeight, fillsWidth: fillsWidth, action: action))
    }
}

private struct DisclosureTriggerArea: ViewModifier {
    let minHeight: CGFloat
    let fillsWidth: Bool
    let action: () -> Void
    @State private var height: CGFloat = 0
    @State private var hovered = false
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let outset = max(0, (minHeight - height) / 2)
        content
            .brightness(hovered ? (colorScheme == .dark ? 0.22 : -0.22) : 0)
            .frame(maxWidth: fillsWidth ? .infinity : nil, alignment: .leading)
            .background {
                GeometryReader { proxy in
                    Color.clear
                        .onAppear { height = proxy.size.height }
                        .onChange(of: proxy.size.height) { height = $0 }
                }
            }
            .padding(.vertical, outset)
            .contentShape(Rectangle())
            .onTapGesture(perform: action)
            .onHover { hovered = $0 }
            .padding(.vertical, -outset)
            .animation(.linear(duration: 0.1), value: hovered)
    }
}
