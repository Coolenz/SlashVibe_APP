import SwiftUI

extension View {
    /// Locks SwiftUI `colorScheme` to dark for Theme-token surfaces (main window, StatusBar, sheets).
    /// Floating `NSPanel`s lock via `SwiftUIFloatingPanelHost` instead — do not duplicate on overlay leaves.
    func appLockedAppearance() -> some View {
        modifier(AppAppearanceModifier())
    }

    func appPresentationBackground() -> some View {
        modifier(AppPresentationBackgroundModifier())
    }

    func appBordered(
        cornerRadius: CGFloat = Theme.Radius.card,
        fill: Color = Theme.Colors.cardFill,
        showsBorder: Bool = false
    ) -> some View {
        modifier(AppBorderedModifier(cornerRadius: cornerRadius, fill: fill, showsBorder: showsBorder))
    }
}

/// A single presentation boundary for every SwiftUI surface. Changing language
/// invalidates the environment without rebuilding tutorial/runtime ownership.
private struct AppAppearanceModifier: ViewModifier {
    @AppStorage(AppLocale.preferenceKey, store: AppPreferenceStore.current) private var language = ""
    @AppStorage(AppAppearance.preferenceKey, store: AppPreferenceStore.current) private var appearance = "dark"

    func body(content: Content) -> some View {
        let _ = language
        return content
            .environment(\.locale, AppLocale.resolutionLocale)
            .preferredColorScheme(AppAppearance.effectiveScheme(for: appearance))
            .onAppear { AppAppearance.apply(appearance) }
            .onChange(of: appearance) { AppAppearance.apply($0) }
    }
}

private struct AppPresentationBackgroundModifier: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 13.3, *) {
            content.presentationBackground(Theme.Colors.window)
        } else {
            content.background(Theme.Colors.window)
        }
    }
}

struct AppSurface<Content: View>: View {
    var padding: CGFloat = 16
    var cornerRadius: CGFloat = Theme.Radius.card
    var fill: Color = Theme.Colors.cardFill
    var showsBorder: Bool = false
    @ViewBuilder let content: Content

    var body: some View {
        content
            .padding(padding)
            .background(fill, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay {
                if showsBorder {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .stroke(Theme.Colors.ruleSoft, lineWidth: 1)
                }
            }
    }
}

private struct AppBorderedModifier: ViewModifier {
    var cornerRadius: CGFloat
    var fill: Color
    var showsBorder: Bool

    func body(content: Content) -> some View {
        content
            .background(fill, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay {
                if showsBorder {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .stroke(Theme.Colors.ruleSoft, lineWidth: 1)
                }
            }
    }
}
