import SwiftUI

/// Keys of the simulated device. The window holds a key for as long as the device key and joystick are held: physical keys have a press edge and a release edge, the joystick has deflection
/// and return-to-center, the keys and arrow keys in the window correspond one to one, and a click is a very short hold.
struct DeviceWindowControls: View {
    @ObservedObject var state: DeviceWindowState

    /// The window accepts input only when the simulated device has taken over the device service. Keys can also be pressed when the screen shows a plugin: the destination is decided by the simulated device
    /// according to its current display mode; during streaming keys and joystick belong to the plugin on the slot, same as the real device.
    private var inputDisabled: Bool { !state.isSimulatorActive }

    var body: some View {
        HStack(spacing: 7) {
            // Same as the physical keys: from left to right, keys 4 · 3 · 2 · 1.
            sourceSwitchKey
            Group {
                key(AppCopy.deviceWindowKey3, glyph: "OnboardingHardwareCancel", number: 3)
                key(AppCopy.deviceWindowKey2, glyph: "OnboardingHardwareSend", number: 2)
                voiceKey
            }
            .disabled(inputDisabled).opacity(inputDisabled ? 0.45 : 1)
            Spacer(minLength: Theme.Spacing.md)
            Group {
                ForEach([("arrow.left", AppCopy.deviceWindowLeft, UInt16(123)), ("arrow.up", AppCopy.deviceWindowUp, UInt16(126)),
                         ("arrow.down", AppCopy.deviceWindowDown, UInt16(125)), ("arrow.right", AppCopy.deviceWindowRight, UInt16(124))],
                        id: \.0) { icon, label, code in
                    holdableKey(label: label, width: 25, onPressingChanged: { pressed in
                        state.setDirection(code, pressed: pressed)
                    }, appearance: {
                        Image(systemName: icon).frame(width: 25, height: 25)
                    })
                }
            }
            .disabled(inputDisabled).opacity(inputDisabled ? 0.45 : 1)
        }
        .font(Typography.caption(.medium))
        .foregroundStyle(Theme.Colors.textSecondary)
        .padding(.horizontal, Theme.Spacing.md)
        .background(Theme.Colors.cardFill)
    }

    /// Key 4 is the host's display source switch key and does not drive the built-in picture: it can also be pressed when the screen shows a plugin, otherwise there would be no way back to the built-in source.
    private var sourceSwitchKey: some View {
        Button { state.pressSourceSwitch() } label: {
            Image(systemName: "arrow.left.arrow.right")
                .frame(width: 28, height: 25)
        }
        .buttonStyle(.plain).focusable(false)
        .background(Theme.Colors.nightControl, in: RoundedRectangle(cornerRadius: 5))
        .help(AppCopy.deviceWindowKey4).accessibilityLabel(AppCopy.deviceWindowKey4)
        .disabled(inputDisabled).opacity(inputDisabled ? 0.45 : 1)
    }

    /// Keys 2 and 3 in the window: hold-type like the physical keys; press reports a press edge, release reports a release edge.
    private func key(_ label: String, glyph: String, number: Int) -> some View {
        holdableKey(label: label, width: 28, onPressingChanged: { pressed in
            state.setKey(number, pressed: pressed)
        }, appearance: {
            keyGlyph(glyph)
        })
    }

    /// The voice key (KEY1) is hold-type like the physical keys: press edge starts recording, release edge sends (PTT), highlighted while held.
    private var voiceKey: some View {
        holdableKey(label: AppCopy.deviceWindowKey1, width: 28, onPressingChanged: { pressed in
            state.setVoiceKey(pressed: pressed)
        }, appearance: {
            keyGlyph("OnboardingHardwareDictate")
                .foregroundStyle(state.isVoiceKeyHeld ? Theme.Colors.logoAccent : Theme.Colors.textSecondary)
        })
    }

    private func keyGlyph(_ glyph: String) -> some View {
        Image(glyph).resizable().scaledToFit().frame(width: 15, height: 15)
    }

    /// Appearance and gesture of a hold-type key: callback true on press and false on release — releasing after moving off the key also counts as release.
    private func holdableKey<Appearance: View>(
        label: String,
        width: CGFloat,
        onPressingChanged: @escaping (Bool) -> Void,
        @ViewBuilder appearance: () -> Appearance
    ) -> some View {
        appearance()
            .frame(width: width, height: 25)
            .background(Theme.Colors.nightControl, in: RoundedRectangle(cornerRadius: 5))
            .contentShape(Rectangle())
            .onLongPressGesture(
                minimumDuration: 0, maximumDistance: 20, perform: {},
                onPressingChanged: onPressingChanged)
            .help(label)
            .accessibilityLabel(label)
            .focusable(false)
    }
}
