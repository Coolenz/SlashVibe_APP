import SwiftUI

/// Body of the plugin detail: the device screen preview on top, with the tab content scrolling below it.
/// The preview is outside the scroll area and does not scroll away with the content, and is shown in full at the device screen's proportions at any scroll position.
/// When the height cannot fit both, the preview is scaled down proportionally and centered, and the scroll area keeps at least `scrollMinHeight`.
struct PluginDetailBody<Preview: View, Content: View>: View {
    /// Minimum height of the scroll area: the tab bar plus one row of content.
    static var scrollMinHeight: CGFloat { nightScaled(120) }

    @ViewBuilder let preview: Preview
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.lg) {
            // The preview gets its height first: if it fits it fills the panel width, and only if it does not fit is it scaled down proportionally.
            preview
                .frame(maxWidth: .infinity)
                .layoutPriority(1)
            ScrollView(.vertical, showsIndicators: false) {
                content.frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: Self.scrollMinHeight)
        }
    }
}
