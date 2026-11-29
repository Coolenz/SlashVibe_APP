import SwiftUI

/// Shell of floating layers such as the avatar menu and status panel (does not dim the page).
struct SVPopoverSurface<Content: View>: View {
    var padding: CGFloat = 6
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(padding)
            .floatingSurface(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
    }
}
