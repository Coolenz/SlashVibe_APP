import SlashVibeDeviceProtocols
import SwiftUI

/// Text link (design spec `.db-lnk / .pg-lnk`): Geist 12 medium, .02em tracking; neon-green text at night, black text with a neon-green underline by day.
struct SVLink: View {
    let title: String
    var color = Theme.Colors.accentGreen
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(title).font(Typography.caption(.medium)).tracking(nightScaled(0.24))
                .foregroundStyle(color).v2LinkUnderline().contentShape(Rectangle())
        }
        .buttonStyle(.svText).focusable(false)
    }
}
