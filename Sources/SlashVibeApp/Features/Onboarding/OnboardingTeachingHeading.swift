import SwiftUI

/// Stable slots for peer tutorial headings. Empty eyebrows/actions reserve their
/// space so text does not jump when changing steps or recording states.
struct OnboardingTeachingHeading: View {
    @ObserveDebugUIHotReload private var uiHotReload
    var eyebrow = ""
    let title: String
    let subtitle: String
    var action = ""
    var containsWindow = false

    var body: some View {
        Group {
            VStack(alignment: .leading, spacing: Theme.Layout.night(8)) {
                Text(title)
                    .font(Typography.onboarding(size: 48, weight: .medium))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: Theme.Layout.night(56), alignment: .topLeading)
                OnboardingKeyText.text(subtitle, iconSize: Theme.Layout.night(24))
                    .font(Typography.onboarding(size: 24, weight: .light))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: Theme.Layout.night(containsWindow ? 52 : 80), alignment: .topLeading)
                if !containsWindow || !action.isEmpty {
                    OnboardingActionHint(text: action)
                        .frame(height: Theme.Layout.night(42), alignment: .topLeading)
                }
            }
            .overlay(alignment: .topLeading) {
                if !containsWindow && !eyebrow.isEmpty {
                    Text(eyebrow)
                        .font(Typography.onboarding(size: 20))
                        .foregroundStyle(Theme.Colors.logoAccent)
                        .offset(y: -Theme.Layout.night(32))
                }
            }
        }.debugUIHotReloadable()
    }
}
