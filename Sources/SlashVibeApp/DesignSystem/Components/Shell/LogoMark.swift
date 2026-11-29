import SwiftUI

struct LogoMark: View {
    var size: CGFloat = 22

    var body: some View {
        Image("SlashVibeLogo")
            .resizable()
            .interpolation(.high)
            .scaledToFit()
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: size * 7 / 22, style: .continuous))
            .accessibilityLabel("SlashVibe")
    }
}
