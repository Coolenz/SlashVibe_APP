import SwiftUI

/// The exported onboarding brand vector; never a font's slash glyph.
struct OnboardingBrandSlash: View {
    @ObserveDebugUIHotReload private var uiHotReload
    let height: CGFloat

    var body: some View {
        Group {
            Image("OnboardingAction")
                .renderingMode(.template)
                .resizable()
                .foregroundStyle(Theme.Colors.logoAccent)
                .frame(width: height * 23.2035 / 46.835, height: height)
                .accessibilityHidden(true)
        }.debugUIHotReloadable()
    }
}
