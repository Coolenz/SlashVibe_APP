import SlashVibeDeviceProtocols
import SwiftUI

/// A measured accordion whose intrinsic content is laid out before its visible
/// height changes.
///
/// Single body tree: the caller mounts one content view for both collapsed and
/// expanded states and toggles it (e.g. `lineLimit`, conditional sections).
/// When the content's natural height changes, the accordion tweens its
/// displayed height from the current value — content stays top-aligned and is
/// clipped, so expansion reads as "growing downward from the same line".
struct IslandMeasuredAccordion<Content: View>: View {
    let heightAnimation: Animation?
    @ViewBuilder let content: () -> Content

    @State private var hasMeasurement = false
    @State private var measuredHeight: CGFloat = 0
    @State private var displayedHeight: CGFloat = 0

    init(
        heightAnimation: Animation?,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.heightAnimation = heightAnimation
        self.content = content
    }

    var body: some View {
        content()
            .fixedSize(horizontal: false, vertical: true)
            .background {
                GeometryReader { proxy in
                    Color.clear.preference(
                        key: IslandAccordionHeightPreferenceKey.self,
                        value: proxy.size.height
                    )
                }
            }
            .frame(
                height: displayedHeight,
                alignment: .top
            )
            .clipped()
            .onPreferenceChange(IslandAccordionHeightPreferenceKey.self) { height in
                updateMeasuredHeight(height)
            }
    }

    private func updateMeasuredHeight(_ height: CGFloat) {
        guard height >= 0 else { return }

        if !hasMeasurement {
            hasMeasurement = true
            measuredHeight = height
            displayedHeight = height
            return
        }

        guard abs(measuredHeight - height) > 0.5 else { return }

        measuredHeight = height
        if let heightAnimation {
            withAnimation(heightAnimation) {
                displayedHeight = height
            }
        } else {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                displayedHeight = height
            }
        }
    }
}

private struct IslandAccordionHeightPreferenceKey: PreferenceKey {
    static let defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}
