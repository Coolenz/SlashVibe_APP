import SlashVibeDeviceProtocols
import SwiftUI

/// Original Figma brand vectors, not the slash glyph of the surrounding font.
struct SVBrandSlash: View {
    enum Position { case metadata, device }
    let position: Position

    var body: some View {
        Image(position == .metadata ? "NightBrandSlashMetadata" : "NightBrandSlashDevice")
            .renderingMode(.template)
            .resizable()
            .frame(width: Theme.Layout.night(position == .metadata ? 5.92723 : 5.59058),
                   height: Theme.Layout.night(position == .metadata ? 10.6022 : 10))
            .foregroundStyle(Theme.Colors.logoAccent)
            .accessibilityHidden(true)
    }
}
