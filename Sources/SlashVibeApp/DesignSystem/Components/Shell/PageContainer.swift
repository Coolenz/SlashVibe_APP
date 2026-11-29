import SwiftUI

/// Uniform outer frame for main-window pages: left/right margins, top and bottom spacing use `Theme.Layout.page*`.
/// When `maxWidth` is nil it fills the width (main pages); settings pages pass `Theme.Layout.settingsContentMaxWidth`, and the body is centered in the main area (design spec `.st-main>*`).
/// Handles only the outer frame; scrolling, background, and overlays are placed outside by each page.
struct PageContainer<Content: View>: View {
    var maxWidth: CGFloat? = nil
    var top: CGFloat = Theme.Layout.pageTop
    var bottom: CGFloat = Theme.Layout.pageBottom
    @ViewBuilder let content: Content

    var body: some View {
        content
            .frame(maxWidth: maxWidth ?? .infinity, alignment: .topLeading)
            .padding(.horizontal, Theme.Layout.pageMarginH)
            .padding(.top, top)
            .padding(.bottom, bottom)
            .frame(maxWidth: .infinity, alignment: maxWidth == nil ? .topLeading : .top)
    }
}
