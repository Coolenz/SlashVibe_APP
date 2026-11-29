import SlashVibeDeviceProtocols
import SwiftUI

struct OnboardingGlowButtonStyle: ButtonStyle {
    var capsule = false
    var completed = false

    func makeBody(configuration: Configuration) -> some View {
        GlowBody(configuration: configuration, capsule: capsule, completed: completed)
    }

    private struct GlowBody: View {
        let configuration: ButtonStyle.Configuration
        let capsule: Bool
        let completed: Bool
        @Environment(\.isEnabled) private var isEnabled
        @State private var hovered = false

        var body: some View {
            Group {
                let shape = RoundedRectangle(cornerRadius: capsule ? 100 : 10.033)
                let green = Theme.Colors.logoAccent
                let border = LinearGradient(
                    colors: [green, green.opacity(0.6)],
                    startPoint: .leading, endPoint: .trailing
                )
                let glowOpacity = isEnabled && (hovered || configuration.isPressed) ? 1.0 : 0.8
                configuration.label
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .foregroundStyle(completed ? Color(hex: 0x010101) : Color(hex: 0xE8EEF1))
                    .background {
                        ZStack {
                            shape.strokeBorder(border, lineWidth: 1.672).blur(radius: 7.943).opacity(0.3 * glowOpacity)
                            shape.strokeBorder(border, lineWidth: 1.672).blur(radius: 1.881).opacity(0.6 * glowOpacity)
                            shape.fill(Color(hex: 0x010101))
                            if completed { shape.fill(green) }
                            shape.strokeBorder(border, lineWidth: 1.672)
                        }
                        .allowsHitTesting(false)
                    }
                    .contentShape(shape)
                    // Flatten before dimming so the black face still masks the glow.
                    .compositingGroup()
                    .opacity(isEnabled || completed ? 1 : 0.55)
                    .onHover { hovered = $0 }
            }.debugUIHotReloadable()
        }
    }
}
