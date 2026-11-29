import Foundation

/// Rendering-only walkthroughs never activate hardware, global shortcuts or voice delivery.
/// This is separate from the real onboarding voice practice, which must use real input.
enum OnboardingVisualPreview {
    static var isEnabled: Bool {
        #if DEBUG
        ProcessInfo.processInfo.environment["SLASHVIBE_ONBOARDING_PREVIEW"] != nil
        #else
        false
        #endif
    }
}
