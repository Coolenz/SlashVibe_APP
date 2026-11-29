import SwiftUI

/// Dialog button (`.ov-btn`) and page-header button (`.pg-btn`): appearance and state are unified by `SVButton`.
struct SVOverlayButton: View {
    /// `page / pageAccent` = page-header buttons; `surface` = secondary button with the card background color (sign-in page Continue with Google); the rest are dialog buttons.
    enum Kind { case secondary, primary, danger, accentOutline, page, pageAccent, surface }
    let title: String
    var kind: Kind = .secondary
    var icon: String? = nil
    /// false = use the icon's original colors (such as the Google color logo), not following the text color.
    var iconTemplate = true
    var height: CGFloat? = nil
    var isBusy = false
    var disabled = false
    var fillsWidth = false
    let action: () -> Void

    var body: some View {
        SVButton(title: title, size: kind == .page || kind == .pageAccent ? .page : .dialog, variant: variant,
                 icon: icon, iconTemplate: iconTemplate, height: height, cardSurface: kind == .surface,
                 fillsWidth: fillsWidth, isBusy: isBusy, disabled: disabled, action: action)
    }

    private var variant: SVButton.Variant {
        switch kind {
        case .secondary, .page, .surface: .secondary
        case .primary: .primary
        case .danger: .danger
        case .accentOutline, .pageAccent: .accent
        }
    }
}
