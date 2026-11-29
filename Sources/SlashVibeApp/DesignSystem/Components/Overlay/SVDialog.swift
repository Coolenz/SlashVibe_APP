import SwiftUI

/// The only dialog (design spec "Dialogs and floating layers · unified spec"): dim layer + centered card, with title, subtitle, close at top right, and footer buttons right-aligned.
/// Drawn at the window layer (`SVWindowOverlay`); popped from a page's `.overlay`, it still covers the whole window.
/// - When `height` is nil the card follows content height; when a height is given it is fixed in three sections: title and footer stay put, only the middle content scrolls, and it shrinks when exceeding the window.
/// - When `onClose` is nil there is no close button, and neither Esc nor clicking the dim layer closes (saving, importing).
/// - Esc is equivalent to the close button's cancel; when `dismissOnScrim == false`, clicking the dim layer does not close (sign-out confirmation, to prevent accidental touches).
struct SVDialog<Content: View, Footer: View>: View {
    enum Width {
        case medium, large
        /// Window points, not scaled by night (keeps the original size of fixed-height dialogs).
        case points(CGFloat)

        var value: CGFloat {
            switch self {
            case .medium: nightScaled(560)
            case .large: nightScaled(800)
            case .points(let value): value
            }
        }
    }

    let title: String
    var subtitle: String?
    var width: Width
    var height: CGFloat?
    var dismissOnScrim: Bool
    var footnote: String?
    let onClose: (() -> Void)?
    private let showsFooter: Bool
    private let content: Content
    private let footer: Footer
    @State private var appeared = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.overlayPresentation) private var presentation

    init(title: String, subtitle: String? = nil, width: Width = .medium, height: CGFloat? = nil,
         dismissOnScrim: Bool = true, footnote: String? = nil, onClose: (() -> Void)?,
         @ViewBuilder content: () -> Content, @ViewBuilder footer: () -> Footer) {
        self.init(title: title, subtitle: subtitle, width: width, height: height, dismissOnScrim: dismissOnScrim,
                  footnote: footnote, onClose: onClose, showsFooter: true, content: content, footer: footer)
    }

    fileprivate init(title: String, subtitle: String?, width: Width, height: CGFloat?, dismissOnScrim: Bool,
                     footnote: String?, onClose: (() -> Void)?, showsFooter: Bool,
                     @ViewBuilder content: () -> Content, @ViewBuilder footer: () -> Footer) {
        self.title = title
        self.subtitle = subtitle
        self.width = width
        self.height = height
        self.dismissOnScrim = dismissOnScrim
        self.footnote = footnote
        self.onClose = onClose
        self.showsFooter = showsFooter
        self.content = content()
        self.footer = footer()
    }

    /// Appearance progress: when driven by the `OverlayMotion.dialog` transition it follows the transition (including reverse on close); otherwise it runs its own open animation.
    private var progress: Double { presentation ?? (appeared || reduceMotion ? 1 : 0) }

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: Theme.Radius.dialog, style: .continuous) }

    var body: some View {
        SVWindowOverlay {
            GeometryReader { geometry in
                ZStack {
                    Theme.Colors.scrim
                        .ignoresSafeArea()
                        .contentShape(Rectangle())
                        .onTapGesture { if dismissOnScrim { onClose?() } }
                        .opacity(progress)
                    card(in: geometry.size)
                }
                .frame(width: geometry.size.width, height: geometry.size.height)
            }
        }
        .onAppear {
            guard presentation == nil else { return }
            withAnimation(reduceMotion ? nil : OverlayMotion.dialogIn) { appeared = true }
        }
    }

    private func card(in canvas: CGSize) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xl) {
            header
            if let height {
                ScrollView(.vertical, showsIndicators: false) {
                    content.frame(maxWidth: .infinity, alignment: .topLeading)
                }
                .scrollIndicators(.never)
                .frame(maxHeight: .infinity)
            } else {
                content
            }
            if showsFooter {
                HStack(spacing: Theme.Spacing.sm) {
                    if let footnote {
                        Text(footnote).font(Typography.control())
                            .foregroundStyle(Theme.Colors.textMuted)
                    }
                    Spacer(minLength: 0)
                    footer
                }
                .environment(\.svButtonInDialog, true)
                .padding(.top, Theme.Spacing.lg)
                .overlay(alignment: .top) { Rectangle().fill(Theme.Colors.popoverLine).frame(height: 1) }
            }
        }
        .padding(Theme.Spacing.xxl)
        .frame(width: min(width.value, canvas.width - 48),
               height: height.map { min($0, canvas.height - 48) }, alignment: .topLeading)
        .foregroundStyle(Theme.Colors.textPrimary)
        .floatingSurface(shape)
        .scaleEffect(0.98 + 0.02 * progress)
        .opacity(progress)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .onExitCommand { onClose?() }
        // When no view has focus (after the file panel closes), `onExitCommand` does not receive Esc, and the window-level routing fills in.
        .background(SVModalEscapeAnchor(onEscape: onClose))
    }

    private var header: some View {
        HStack(alignment: .top, spacing: Theme.Spacing.md) {
            VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                Text(title).font(Typography.chapterTitle())
                    .foregroundStyle(Theme.Colors.textPrimary)
                    .lineLimit(2)
                    .accessibilityAddTraits(.isHeader)
                if let subtitle {
                    Text(subtitle).font(Typography.control())
                        .foregroundStyle(Theme.Colors.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            if let onClose {
                // The ✕ has equal top and right margins: the button is 6 larger than the icon on each side, extending 6 up and 6 right, so the icon lands exactly on the inner-padding corner.
                SVIconButton.close(label: CreatorCopy.close, action: onClose)
                    .padding(.trailing, -6).padding(.top, -6)
            }
        }
    }
}


extension SVDialog where Footer == EmptyView {
    /// Dialog without a footer (progress, read-only notice).
    init(title: String, subtitle: String? = nil, width: Width = .medium, height: CGFloat? = nil,
         dismissOnScrim: Bool = true, onClose: (() -> Void)?, @ViewBuilder content: () -> Content) {
        self.init(title: title, subtitle: subtitle, width: width, height: height, dismissOnScrim: dismissOnScrim,
                  footnote: nil, onClose: onClose, showsFooter: false, content: content, footer: { EmptyView() })
    }
}
