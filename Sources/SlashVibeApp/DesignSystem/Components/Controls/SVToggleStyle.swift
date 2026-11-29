import SlashVibeDeviceProtocols
import SwiftUI

struct SVToggleStyle: ToggleStyle {
    var accessibilityTitle: String = CreatorCopy.clipboard
    /// false = draw only the switch itself (`SVSwitch`), without the left text or the spacer.
    var showsLabel = true
    func makeBody(configuration: Configuration) -> some View {
        HStack {
            if showsLabel {
                configuration.label
                Spacer(minLength: 24)
            }
            SVToggleTrack(isOn: configuration.$isOn, accessibilityTitle: accessibilityTitle)
        }
    }
}

/// Switch track and knob (design spec `.st-tg`): on = light-green track + green knob, off = control background + gray knob;
/// the knob slides and the background transitions over 160ms ease-in-out (switches instantly when reduce motion is on).
private struct SVToggleTrack: View {
    @Binding var isOn: Bool
    let accessibilityTitle: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false

    var body: some View {
        Button { isOn.toggle() } label: {
            Capsule().fill(isOn ? Theme.Colors.accentFill.opacity(hovered ? 0.36 : 0.28)
                                : (hovered ? Theme.Colors.secondaryHover : Theme.Colors.nightControl))
                .frame(width: nightScaled(32), height: nightScaled(18))
                .overlay(alignment: isOn ? .trailing : .leading) {
                    Circle().fill(isOn ? Theme.Colors.accentFill : Theme.Colors.textMuted)
                        .frame(width: nightScaled(12), height: nightScaled(12)).padding(Theme.Spacing.xxs)
                }
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: isOn)
                .contentShape(Capsule())
        }
        .buttonStyle(.svPress)
        .onHover { hovered = $0 }
        .svFocusRing(cornerRadius: Theme.Radius.card)
        .accessibilityLabel(accessibilityTitle).accessibilityValue(isOn ? "1" : "0")
    }
}
