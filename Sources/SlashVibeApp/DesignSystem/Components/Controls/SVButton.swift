import SwiftUI

/// The only text button in the main window. Size and appearance are taken from design spec Page v2:
/// - Size: `row` = `.st-btn` inside a settings row; `page` = page header `.pg-btn`; `dialog` = dialog `.ov-btn`; `compact` = small card button `.db-btn`.
/// - Appearance and state: the "Interaction states" board (Default, Hover, Pressed, Disabled, Focus of Primary / Accent / Secondary).
/// Destructive actions use the secondary background with red text (`.ov-danger`), not a red background.
struct SVButton: View {
    enum Size { case row, page, dialog, compact }
    enum Variant { case secondary, primary, accent, danger }

    let title: String
    var size: Size = .dialog
    var variant: Variant = .secondary
    /// Asset icon (template rendering follows the text color).
    var icon: String? = nil
    var iconTemplate = true
    var systemImage: String? = nil
    /// Height outside the design spec (sign-in page 40); when nil, taken by size.
    var height: CGFloat? = nil
    /// The secondary button uses the card background color instead (sign-in page Continue with Google).
    var cardSurface = false
    var fillsWidth = false
    var isBusy = false
    var disabled = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: nightScaled(size == .page ? 8 : 6)) {
                if isBusy {
                    SVBusyIndicator()
                } else if let icon {
                    SVIcon(asset: icon, size: nightScaled(iconTemplate ? 14 : 16), template: iconTemplate)
                } else if let systemImage {
                    Image(systemName: systemImage).font(Typography.symbol(.caption, .medium))
                }
                Text(title).lineLimit(1)
            }
            .fixedSize(horizontal: !fillsWidth, vertical: false)
        }
        .buttonStyle(SVButtonStyle(size: size, variant: variant, height: height, cardSurface: cardSurface,
                                   fillsWidth: fillsWidth, isDisabled: disabled || isBusy))
        .disabled(disabled || isBusy)
        .svFocusRing(cornerRadius: SVButtonStyle.radius(size))
    }
}

/// The only small spinner: the busy state of a button, and the "in progress" mark placed beside text or buttons.
struct SVBusyIndicator: View {
    var body: some View {
        ProgressView().controlSize(.small).scaleEffect(0.7).frame(width: nightScaled(14), height: nightScaled(14))
    }
}

struct SVButtonStyle: ButtonStyle {
    let size: SVButton.Size
    let variant: SVButton.Variant
    var height: CGFloat? = nil
    var cardSurface = false
    var fillsWidth = false
    var isDisabled = false
    @State private var hovered = false

    static func radius(_ size: SVButton.Size) -> CGFloat { nightScaled(size == .dialog ? 8 : 6) }

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: Self.radius(size), style: .continuous)
        return configuration.label
            .font(Typography.geist(size: fontSize, weight: weight))
            .foregroundStyle(foreground)
            .padding(.horizontal, nightScaled(horizontalPadding))
            .frame(maxWidth: fillsWidth ? .infinity : nil)
            .frame(height: nightScaled(height ?? Self.height(size)))
            .background(fill(pressed: configuration.isPressed), in: shape)
            .overlay(shape.strokeBorder(border, lineWidth: 1))
            .opacity(disabledOpacity)
            .contentShape(shape)
            .onHover { hovered = $0 && !isDisabled }
            .animation(.linear(duration: 0.1), value: hovered)
            .animation(.linear(duration: 0.1), value: configuration.isPressed)
    }

    private var fontSize: CGFloat {
        switch size {
        case .compact: 12
        default: 13
        }
    }

    private var weight: Font.Weight {
        switch (size, variant) {
        case (.row, .secondary), (.row, .danger), (.row, .accent): .regular
        case (.dialog, .primary), (.dialog, .danger): .semibold
        default: .medium
        }
    }

    /// Design spec height. Dropdowns and inputs in a settings row take the `.row` tier, the same height as the buttons in the same row.
    static func height(_ size: SVButton.Size) -> CGFloat {
        switch size {
        case .row: 32
        case .compact: 26
        case .page, .dialog: 36
        }
    }

    private var horizontalPadding: CGFloat {
        switch size {
        case .row: 14
        case .compact: 12
        case .page, .dialog: 16
        }
    }

    private var foreground: Color {
        if isDisabled, variant == .primary { return Theme.Colors.textMuted }
        switch variant {
        case .secondary: return Theme.Colors.textPrimary
        case .primary: return Theme.Colors.onAccent
        case .accent: return Theme.Colors.accentOutlineText
        case .danger: return Theme.Colors.error
        }
    }

    /// Background: the secondary button uses the card color in the page header and the control color elsewhere; hover and press deepen level by level per the "Interaction states" board.
    private func fill(pressed: Bool) -> Color {
        switch variant {
        case .primary:
            if isDisabled { return Theme.Colors.nightControl }
            return pressed ? Theme.Colors.primaryPressed : (hovered ? Theme.Colors.primaryHover : Theme.Colors.accentFill)
        case .accent:
            // By day the accent button is a neon-green solid fill (same as the primary button); at night it is a green outline, with 10% / 18% green overlaid on hover / press.
            return pressed ? Theme.Colors.accentButtonPressed
                : (hovered ? Theme.Colors.accentButtonHover : Theme.Colors.accentButtonFill(onCard: size == .page))
        case .secondary, .danger:
            if pressed { return Theme.Colors.secondaryPressed }
            if hovered { return Theme.Colors.secondaryHover }
            return size == .page || cardSurface ? Theme.Colors.cardFill : Theme.Colors.nightControl
        }
    }

    private var border: Color {
        switch variant {
        case .primary: .clear
        case .accent: Theme.Colors.accentOutlineBorder
        case .secondary, .danger: Theme.Colors.nightBorder
        }
    }

    private var disabledOpacity: Double {
        guard isDisabled else { return 1 }
        switch variant {
        case .primary: return 1
        case .accent: return 0.4
        case .secondary, .danger: return 0.45
        }
    }
}

extension View {
    /// Keyboard focus ring (Focus column of the interaction states board): 2px neon-green stroke, 2px gap from the control. It can take over the system focus style only from macOS 14.
    @ViewBuilder func svFocusRing(cornerRadius: CGFloat) -> some View {
        if #available(macOS 14.0, *) {
            modifier(SVFocusRing(cornerRadius: cornerRadius))
        } else {
            self
        }
    }
}

@available(macOS 14.0, *)
private struct SVFocusRing: ViewModifier {
    let cornerRadius: CGFloat
    @FocusState private var focused: Bool

    func body(content: Content) -> some View {
        content
            .focusable(interactions: .activate)
            .focused($focused)
            .focusEffectDisabled()
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius + 2, style: .continuous)
                    .strokeBorder(Theme.Colors.accentFill, lineWidth: 2)
                    .padding(-4)
                    .opacity(focused ? 1 : 0)
                    .allowsHitTesting(false)
            }
    }
}

private struct SVButtonInDialogKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// Set true in the button area of dialog and floating-layer cards: the `SVPageButton` inside uses the dialog button (`.ov-btn`) size.
    var svButtonInDialog: Bool {
        get { self[SVButtonInDialogKey.self] }
        set { self[SVButtonInDialogKey.self] = newValue }
    }
}
