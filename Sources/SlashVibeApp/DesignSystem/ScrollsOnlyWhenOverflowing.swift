import SwiftUI

extension View {
    /// When the content fits, the scroll container does not respond to scrolling and does not bounce; it can scroll only when content exceeds the visible area.
    /// Applies to all ScrollViews below it, applied uniformly at the window root.
    @ViewBuilder func scrollsOnlyWhenOverflowing() -> some View {
        if #available(macOS 13.3, *) {
            scrollBounceBehavior(.basedOnSize)
        } else {
            self
        }
    }
}
