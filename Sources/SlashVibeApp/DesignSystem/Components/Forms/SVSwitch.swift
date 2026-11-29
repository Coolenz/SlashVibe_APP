import SwiftUI

/// The only switch in settings (`.st-tg`). Used for settings that take effect immediately; changes that need confirmation first use a picker plus "Apply".
struct SVSwitch: View {
    @Binding var isOn: Bool
    /// Name for screen readers (the title of this row).
    let label: String
    var disabled = false

    var body: some View {
        Toggle("", isOn: $isOn).labelsHidden()
            .toggleStyle(SVToggleStyle(accessibilityTitle: label, showsLabel: false))
            .fixedSize()
            .disabled(disabled).opacity(disabled ? 0.45 : 1)
    }
}
