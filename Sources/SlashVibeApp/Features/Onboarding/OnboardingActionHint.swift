import SwiftUI

/// One clear hardware action uses the same brand slash and type as joystick guidance.
/// Key names inside the text carry their glyph (see `OnboardingKeyText`).
struct OnboardingActionHint: View {
    let text: String

    var body: some View {
        HStack(alignment: .center, spacing: Theme.Layout.night(10)) {
            if !text.isEmpty {
                OnboardingBrandSlash(height: Theme.Layout.night(32))
            }
            OnboardingKeyText.text(text, iconSize: Theme.Layout.night(28))
                .font(Typography.onboarding(size: 28, weight: .medium))
                .foregroundStyle(Color(hex: 0xE8EEF1))
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
