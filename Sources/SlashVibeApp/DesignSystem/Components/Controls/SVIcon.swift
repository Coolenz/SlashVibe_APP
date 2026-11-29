import SwiftUI

struct SVIcon: View {
    let asset: String
    var size: CGFloat = 20
    var template = true

    var body: some View {
        Image(asset)
            .renderingMode(template ? .template : .original)
            .resizable().scaledToFit()
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}
